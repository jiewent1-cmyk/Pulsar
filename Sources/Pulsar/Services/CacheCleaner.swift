import Foundation

// STUB: interface is fixed; the implementation replaces the body.
final class CacheCleaner: @unchecked Sendable {
    init() {}

    /// Walk every known cache location and size it. `progress` receives the location being scanned.
    func scan(progress: @escaping @Sendable (String) -> Void) async -> [CleanCategory] { [] }

    /// Delete the given items (only ones a previous scan returned). Never throws: failures are reported.
    func clean(_ items: [CleanItem]) async -> CleanReport {
        CleanReport(freedBytes: 0, removedCount: 0, failures: [])
    }
}
