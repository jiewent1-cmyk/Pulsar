import Darwin
import Foundation

/// File-system primitives for the cleaner. None of them follows symbolic links.
enum CleanFS {
    enum Kind { case directory, file, symlink }

    struct Entry {
        var kind: Kind
        var modified: Date
        var device: dev_t
    }

    enum Lookup {
        case found(Entry)
        case missing
        case denied
    }

    struct Measure {
        var size: UInt64 = 0         // allocated bytes
        var newest = Date.distantPast
        var denied = false
        var containsVolume = false   // something is mounted inside
    }

    static func lookup(_ path: String) -> Lookup {
        var info = stat()
        if lstat(path, &info) != 0 {
            return errno == EPERM || errno == EACCES ? .denied : .missing
        }
        let kind: Kind
        switch info.st_mode & S_IFMT {
        case S_IFDIR: kind = .directory
        case S_IFLNK: kind = .symlink
        default: kind = .file
        }
        let seconds = Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1e9
        return .found(Entry(kind: kind, modified: Date(timeIntervalSince1970: seconds), device: info.st_dev))
    }

    static func resolve(_ path: String) -> String? {
        guard let pointer = realpath(path, nil) else { return nil }
        defer { free(pointer) }
        return String(cString: pointer)
    }

    static func join(_ parent: String, _ child: String) -> String {
        parent.hasSuffix("/") ? parent + child : parent + "/" + child
    }

    /// True when `base/components` is reached without passing through any symbolic link below `base`.
    static func isDirect(base: String, components: [String]) -> Bool {
        guard let resolvedBase = resolve(base),
              let resolved = resolve(components.reduce(base, join)) else { return false }
        return resolved == components.reduce(resolvedBase, join)
    }

    static func list(_ path: String) -> (names: [String], denied: Bool) {
        do {
            return (try FileManager.default.contentsOfDirectory(atPath: path), false)
        } catch {
            return ([], isPermission(error))
        }
    }

    static func measure(_ path: String) -> Measure {
        var result = Measure()
        guard case .found(let entry) = lookup(path) else { return result }
        let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey,
                                         .contentModificationDateKey, .isVolumeKey]
        func add(_ url: URL) {
            guard let values = try? url.resourceValues(forKeys: keys) else { return }
            result.size += UInt64(max(0, values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? 0))
            if let date = values.contentModificationDate, date > result.newest { result.newest = date }
        }
        let root = URL(fileURLWithPath: path, isDirectory: entry.kind == .directory)
        add(root)
        guard entry.kind == .directory else { return result }

        var denied = false
        let enumerator = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: Array(keys), options: [],
            errorHandler: { _, error in
                if isPermission(error) { denied = true }
                return true
            })
        guard let enumerator else { return result }
        while true {
            // The enumerator hands out autoreleased objects; drain them on large trees.
            let more: Bool = autoreleasepool {
                guard let url = enumerator.nextObject() as? URL else { return false }
                if (try? url.resourceValues(forKeys: [.isVolumeKey]))?.isVolume == true {
                    result.containsVolume = true
                    enumerator.skipDescendants()
                } else {
                    add(url)
                }
                return true
            }
            if !more { break }
        }
        result.denied = denied
        return result
    }

    /// Delete `path`. When a folder cannot be removed whole, delete what can be and return the rest.
    static func remove(_ path: String) -> [CleanFailure] {
        guard case .found(let entry) = lookup(path) else { return [] }
        var failures: [CleanFailure] = []
        remove(path, device: entry.device, into: &failures)
        return failures
    }

    private static func remove(_ path: String, device: dev_t, into failures: inout [CleanFailure]) {
        do {
            try FileManager.default.removeItem(atPath: path)
            return
        } catch {
            guard case .found(let entry) = lookup(path) else { return }   // gone after all
            if entry.kind == .directory, entry.device == device {
                let (names, _) = list(path)
                if !names.isEmpty {
                    let before = failures.count
                    for name in names { remove(join(path, name), device: device, into: &failures) }
                    // The children explain the failure; only report the folder if they do not.
                    if rmdir(path) == 0 || failures.count > before { return }
                }
            }
            failures.append(CleanFailure(path: path, reason: reason(for: error)))
        }
    }

    private static func posixCode(_ error: Error) -> Int32? {
        var current: NSError? = error as NSError
        while let item = current {
            if item.domain == NSPOSIXErrorDomain { return Int32(item.code) }
            current = item.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return nil
    }

    private static func isPermission(_ error: Error) -> Bool {
        if let code = posixCode(error) { return code == EPERM || code == EACCES }
        let cocoa = error as NSError
        return cocoa.domain == NSCocoaErrorDomain
            && (cocoa.code == NSFileReadNoPermissionError || cocoa.code == NSFileWriteNoPermissionError)
    }

    private static func reason(for error: Error) -> String {
        if isPermission(error) { return "没有权限或文件已锁定" }
        switch posixCode(error) {
        case EBUSY: return "文件正在使用"
        case ENOTEMPTY: return "目录中还有无法删除的文件"
        case EROFS: return "位于只读磁盘上"
        default: return "删除失败：\(error.localizedDescription)"
        }
    }
}
