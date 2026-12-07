import Foundation

// STUB: interface is fixed; the implementation replaces the body.
final class ProcessManager: @unchecked Sendable {
    static let shared = ProcessManager()

    /// Apply an action with the current user's rights.
    /// Throws ProcessActionError(needsPrivileges: true) when only an administrator can do it.
    func perform(_ action: ProcessAction, on pid: Int32) throws {}

    /// Same action, run through an administrator-password prompt.
    func performWithAdmin(_ action: ProcessAction, on pid: Int32) async throws {}

    /// Free inactive memory (`purge`), asks for an administrator password.
    func purgeMemory() async throws {}

    /// Flush the DNS cache (dscacheutil + mDNSResponder), asks for an administrator password.
    func flushDNSCache() async throws {}
}
