import Foundation

// The rule table is the single source of truth for the cleaner: `scan` expands the
// patterns into items and `clean` refuses any path that does not match one of them.
// A pattern ends at the item itself, so a pattern's parent folders can never be deleted.

enum CleanBase: Sendable {
    case home                        // the user's home directory
    case temporary                   // the per-user $TMPDIR
}

enum CleanSegment: Sendable {
    case name(String)                // exactly this entry
    case any(except: Set<String>)    // every entry but these (lower-cased)
}

struct CleanRule: Sendable {
    var category: String
    var base: CleanBase
    var pattern: [CleanSegment]
    var label: String?               // display prefix; wildcard matches are appended
    var nameFrom: Int                // without a label: item name = path components from this index
    var minimumAge: TimeInterval?    // only entries with nothing modified more recently than this

    /// Names matched by the wildcard segments, or nil when `components` is not this rule's item.
    func displayName(matching components: [String]) -> String? {
        guard components.count == pattern.count else { return nil }
        var wildcards: [String] = []
        for (segment, component) in zip(pattern, components) {
            switch segment {
            case .name(let name):
                if name.caseInsensitiveCompare(component) != .orderedSame { return nil }
            case .any(let except):
                if !Self.isListable(component) || except.contains(component.lowercased()) { return nil }
                wildcards.append(component)
            }
        }
        guard let label else { return components.dropFirst(nameFrom).joined(separator: "/") }
        return ([label] + wildcards).joined(separator: " · ")
    }

    static func isListable(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && name != ".DS_Store" && name != ".localized"
    }
}

struct CleanCategorySpec: Sendable {
    var id: String
    var name: String
    var detail: String
    var symbol: String
    var risk: CleanRisk
}

enum CleanRules {
    static let temporaryAge: TimeInterval = 3 * 24 * 3600

    static let categories: [CleanCategorySpec] = [
        CleanCategorySpec(id: "app-caches", name: "应用缓存", detail: "应用生成的缓存，需要时会自动重建",
                          symbol: "square.stack.3d.up", risk: .safe),
        CleanCategorySpec(id: "browser-caches", name: "浏览器缓存", detail: "网页缓存，不含书签、历史记录和 Cookie",
                          symbol: "globe", risk: .safe),
        CleanCategorySpec(id: "logs", name: "日志文件", detail: "应用日志与崩溃报告",
                          symbol: "doc.text", risk: .safe),
        CleanCategorySpec(id: "xcode", name: "Xcode 构建数据", detail: "删除后下次构建或连接设备时重新生成",
                          symbol: "hammer", risk: .moderate),
        CleanCategorySpec(id: "dev-caches", name: "开发工具缓存", detail: "包管理器缓存，删除后需要重新下载",
                          symbol: "shippingbox", risk: .moderate),
        CleanCategorySpec(id: "temp", name: "临时文件", detail: "超过 3 天未修改的临时文件",
                          symbol: "clock.arrow.circlepath", risk: .caution),
        CleanCategorySpec(id: "trash", name: "废纸篓", detail: "清空后无法恢复",
                          symbol: "trash", risk: .caution),
    ]

    static let all: [CleanRule] = browser + developer + xcode + logs + appCaches + temporaryAndTrash

    // MARK: Builders

    /// One fixed folder is one item.
    private static func folder(_ category: String, _ path: String, _ label: String) -> CleanRule {
        CleanRule(category: category, base: .home, pattern: segments(path), label: label,
                  nameFrom: 0, minimumAge: nil)
    }

    /// Every entry directly inside `path` is one item. `nameFrom` defaults to the entry's own name.
    private static func children(_ category: String, _ path: String, except: [String] = [],
                                 nameFrom: Int? = nil, label: String? = nil) -> CleanRule {
        let parent = segments(path)
        let wildcard = CleanSegment.any(except: Set(except.map { $0.lowercased() }))
        return CleanRule(category: category, base: .home, pattern: parent + [wildcard], label: label,
                         nameFrom: nameFrom ?? parent.count, minimumAge: nil)
    }

    private static func segments(_ path: String) -> [CleanSegment] {
        path.split(separator: "/").map { $0 == "*" ? .any(except: []) : .name(String($0)) }
    }

    // MARK: Tables

    private static let browser: [CleanRule] = {
        let id = "browser-caches"
        var rules = [
            folder(id, "Library/Caches/com.apple.Safari", "Safari"),
            children(id, "Library/Containers/com.apple.Safari/Data/Library/Caches", label: "Safari"),
            folder(id, "Library/Caches/Google/Chrome", "Chrome"),
            folder(id, "Library/Caches/com.google.Chrome", "Chrome (com.google.Chrome)"),
            folder(id, "Library/Caches/Microsoft Edge", "Edge"),
            folder(id, "Library/Caches/com.microsoft.edgemac", "Edge (com.microsoft.edgemac)"),
            folder(id, "Library/Caches/BraveSoftware/Brave-Browser", "Brave"),
            folder(id, "Library/Caches/com.brave.Browser", "Brave (com.brave.Browser)"),
            folder(id, "Library/Caches/Arc", "Arc"),
            folder(id, "Library/Caches/company.thebrowser.Browser", "Arc (company.thebrowser.Browser)"),
            folder(id, "Library/Caches/Firefox/Profiles/*/cache2", "Firefox"),
        ]
        // Chromium profiles: only these cache subfolders, never anything else in a profile.
        let chromium = [
            ("Chrome", "Library/Application Support/Google/Chrome"),
            ("Edge", "Library/Application Support/Microsoft Edge"),
            ("Brave", "Library/Application Support/BraveSoftware/Brave-Browser"),
            ("Arc", "Library/Application Support/Arc/User Data"),
        ]
        for (label, root) in chromium {
            for (sub, suffix) in [("Service Worker/CacheStorage", "Service Worker"),
                                  ("Code Cache", "Code Cache"), ("GPUCache", "GPUCache")] {
                // "Chrome Code Cache · Default"
                rules.append(folder(id, "\(root)/*/\(sub)", "\(label) \(suffix)"))
            }
        }
        return rules
    }()

    private static let developer: [CleanRule] = [
        ("npm", ".npm/_cacache"),
        ("pip", "Library/Caches/pip"),
        ("pip (~/.cache)", ".cache/pip"),
        ("Homebrew", "Library/Caches/Homebrew"),
        ("Yarn", "Library/Caches/Yarn"),
        ("Go build", "Library/Caches/go-build"),
        ("Gradle", ".gradle/caches"),
        ("CocoaPods", "Library/Caches/CocoaPods"),
        ("Cargo registry", ".cargo/registry/cache"),
        ("pnpm", "Library/Caches/pnpm"),
        ("pnpm store", "Library/pnpm/store"),
    ].map { folder("dev-caches", $0.1, $0.0) }

    private static let xcode: [CleanRule] = [
        children("xcode", "Library/Developer/Xcode/DerivedData"),
        children("xcode", "Library/Developer/Xcode/iOS DeviceSupport"),
        folder("xcode", "Library/Developer/CoreSimulator/Caches", "模拟器缓存"),
    ]

    private static let logs: [CleanRule] = [
        children("logs", "Library/Logs", except: ["DiagnosticReports"]),
        children("logs", "Library/Logs/DiagnosticReports", nameFrom: 2),
        children("logs", "Library/Application Support/CrashReporter", nameFrom: 2),
    ]

    private static let appCaches: [CleanRule] = {
        // Vendor folders shared between a claimed browser cache and other apps: list their other entries.
        let shared = ["Google", "BraveSoftware"]
        // Whatever another rule claims directly under Library/Caches, plus things we never touch.
        var claimed = ["com.pulsar.monitor", "ms-playwright"]
        var claimedInShared: [String: [String]] = [:]
        for rule in browser + developer {
            guard rule.pattern.count >= 3,
                  case .name("Library") = rule.pattern[0],
                  case .name("Caches") = rule.pattern[1],
                  case .name(let child) = rule.pattern[2] else { continue }
            claimed.append(child)
            if shared.contains(child), rule.pattern.count > 3, case .name(let grandchild) = rule.pattern[3] {
                claimedInShared[child, default: []].append(grandchild)
            }
        }
        var rules = [children("app-caches", "Library/Caches", except: claimed)]
        for vendor in shared {
            rules.append(children("app-caches", "Library/Caches/\(vendor)",
                                  except: claimedInShared[vendor] ?? [], nameFrom: 2))
        }
        return rules
    }()

    private static let temporaryAndTrash: [CleanRule] = [
        CleanRule(category: "temp", base: .temporary,
                  pattern: [.any(except: ["com.pulsar.monitor"])], label: nil, nameFrom: 0,
                  minimumAge: temporaryAge),
        children("trash", ".Trash"),
    ]
}
