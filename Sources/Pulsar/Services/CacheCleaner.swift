import Foundation

final class CacheCleaner: @unchecked Sendable {
    private let home: String
    private let temporary: String

    convenience init() {
        self.init(home: FileManager.default.homeDirectoryForCurrentUser.path,
                  temporaryDirectory: NSTemporaryDirectory())
    }

    /// Testing hook: run the same rules against a throwaway directory tree.
    init(home: String, temporaryDirectory: String) {
        self.home = Self.trimmed(home)
        self.temporary = Self.trimmed(temporaryDirectory)
    }

    /// Walk every known cache location and size it. `progress` receives the location being scanned.
    func scan(progress: @escaping @Sendable (String) -> Void) async -> [CleanCategory] {
        await withTaskGroup(of: (Int, CleanCategory?).self) { group in
            for (index, spec) in CleanRules.categories.enumerated() {
                group.addTask {
                    // Directory walks block, so keep them off the cooperative thread pool.
                    await withCheckedContinuation { continuation in
                        DispatchQueue.global(qos: .userInitiated).async {
                            continuation.resume(returning: (index, self.scan(spec, progress: progress)))
                        }
                    }
                }
            }
            var found: [(Int, CleanCategory)] = []
            for await (index, category) in group {
                if let category { found.append((index, category)) }
            }
            return found.sorted { $0.0 < $1.0 }.map(\.1)
        }
    }

    /// Delete the given items (only ones a previous scan returned). Never throws: failures are reported.
    func clean(_ items: [CleanItem]) async -> CleanReport {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: self.delete(items))
            }
        }
    }

    // MARK: - Scan

    /// nil when none of the category's locations exist.
    private func scan(_ spec: CleanCategorySpec, progress: @Sendable (String) -> Void) -> CleanCategory? {
        var items: [CleanItem] = []
        var denied = false
        var exists = false
        for rule in CleanRules.all where rule.category == spec.id {
            for components in expand(rule, exists: &exists, denied: &denied) {
                autoreleasepool {
                    if let item = item(for: rule, components: components, progress: progress, denied: &denied) {
                        items.append(item)
                    }
                }
            }
        }
        guard exists else { return nil }
        items.sort { $0.size != $1.size ? $0.size > $1.size : $0.url.path < $1.url.path }
        return CleanCategory(id: spec.id, name: spec.name, detail: spec.detail, symbol: spec.symbol,
                             risk: spec.risk, items: items, accessDenied: denied)
    }

    /// All paths (as components below the rule's base) that currently match the rule.
    private func expand(_ rule: CleanRule, exists: inout Bool, denied: inout Bool) -> [[String]] {
        let base = root(rule.base)
        var matches: [[String]] = [[]]
        for (index, segment) in rule.pattern.enumerated() {
            var next: [[String]] = []
            for prefix in matches {
                let parent = prefix.reduce(base, CleanFS.join)
                switch segment {
                case .name(let name):
                    switch CleanFS.lookup(CleanFS.join(parent, name)) {
                    case .found(let entry):
                        // A symlinked folder would lead somewhere we have no business deleting.
                        if entry.kind != .symlink { next.append(prefix + [name]) }
                    case .denied:
                        exists = true
                        denied = true
                    case .missing:
                        break
                    }
                case .any(let except):
                    guard case .found(let entry) = CleanFS.lookup(parent), entry.kind == .directory else { continue }
                    // The location itself exists even if it turns out to be empty or unreadable.
                    if index == rule.pattern.count - 1 { exists = true }
                    let listing = CleanFS.list(parent)
                    if listing.denied { denied = true }
                    for name in listing.names
                    where CleanRule.isListable(name) && !except.contains(name.lowercased()) {
                        next.append(prefix + [name])
                    }
                }
            }
            matches = next
        }
        if !matches.isEmpty { exists = true }
        return matches
    }

    private func item(for rule: CleanRule, components: [String], progress: @Sendable (String) -> Void,
                      denied: inout Bool) -> CleanItem? {
        let base = root(rule.base)
        let path = components.reduce(base, CleanFS.join)
        guard case .found(let entry) = CleanFS.lookup(path), entry.kind != .symlink,
              CleanFS.isDirect(base: base, components: components),
              let name = rule.displayName(matching: components) else { return nil }
        let cutoff = rule.minimumAge.map { Date().addingTimeInterval(-$0) }
        if let cutoff, entry.modified > cutoff { return nil }

        progress(path)
        let measure = CleanFS.measure(path)
        if measure.denied { denied = true }
        // A folder's own date misses edits deeper down, so also check the newest file inside.
        if let cutoff, measure.newest > cutoff { return nil }
        guard measure.size > 0, !measure.containsVolume else { return nil }
        return CleanItem(url: URL(fileURLWithPath: path, isDirectory: entry.kind == .directory),
                         name: name, size: measure.size, modified: entry.modified)
    }

    // MARK: - Clean

    private func delete(_ items: [CleanItem]) -> CleanReport {
        var report = CleanReport(freedBytes: 0, removedCount: 0, failures: [])
        var seen = Set<String>()
        for item in items {
            let path = item.url.path
            guard seen.insert(path).inserted else { continue }
            autoreleasepool {
                delete(item.url, into: &report)
            }
        }
        return report
    }

    private func delete(_ url: URL, into report: inout CleanReport) {
        let path = url.path
        func refuse(_ reason: String) {
            report.failures.append(CleanFailure(path: path, reason: reason))
        }
        guard url.isFileURL, let (rule, base, components) = match(path) else {
            return refuse("不在允许清理的范围内")
        }
        let target = components.reduce(base, CleanFS.join)
        switch CleanFS.lookup(target) {
        case .missing: return                       // already gone: nothing freed, nothing failed
        case .denied: return refuse("没有权限")
        case .found(let entry):
            if entry.kind == .symlink { return refuse("是符号链接，已跳过") }
        }
        guard CleanFS.isDirect(base: base, components: components) else {
            return refuse("路径经由符号链接指向别处，已拒绝")
        }
        let before = CleanFS.measure(target)
        if before.containsVolume { return refuse("内部挂载了磁盘卷，已跳过") }
        if let age = rule.minimumAge, before.newest > Date().addingTimeInterval(-age) {
            return refuse("最近有修改，已跳过")
        }

        let failures = CleanFS.remove(target)
        var remaining: UInt64 = 0
        if case .found = CleanFS.lookup(target) {
            remaining = CleanFS.measure(target).size
        } else {
            report.removedCount += 1
        }
        report.freedBytes += before.size > remaining ? before.size - remaining : 0
        report.failures += failures
    }

    /// The rule that allows deleting `path`, matched on the literal path (no `.`/`..` tricks).
    private func match(_ path: String) -> (CleanRule, String, [String])? {
        for rule in CleanRules.all {
            let base = root(rule.base)
            guard !base.isEmpty, base != "/", path.hasPrefix(base + "/") else { continue }
            let components = path.dropFirst(base.count + 1)
                .split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            if components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
               rule.displayName(matching: components) != nil {
                return (rule, base, components)
            }
        }
        return nil
    }

    private func root(_ base: CleanBase) -> String {
        switch base {
        case .home: return home
        case .temporary: return temporary
        }
    }

    private static func trimmed(_ path: String) -> String {
        var result = path
        while result.count > 1, result.hasSuffix("/") { result.removeLast() }
        return result
    }
}
