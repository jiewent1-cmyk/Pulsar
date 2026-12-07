import AppKit
import Darwin
import Foundation

final class ProcessManager: @unchecked Sendable {
    static let shared = ProcessManager()

    // <sys/resource.h> values, declared here so we do not depend on how Swift imports the macros.
    private static let prioProcess: Int32 = 0
    private static let prioDarwinProcess: Int32 = 4
    private static let prioDarwinBG: Int32 = 0x1000

    /// NSAppleScript is not thread safe: run one script at a time, away from the main thread.
    private let scriptQueue = DispatchQueue(label: "com.pulsar.monitor.admin-script", qos: .userInitiated)

    /// Apply an action with the current user's rights.
    /// Throws ProcessActionError(needsPrivileges: true) when only an administrator can do it.
    func perform(_ action: ProcessAction, on pid: Int32) throws {
        try validate(pid)
        switch action {
        case .terminate:
            try probe(pid)
            if let app = NSRunningApplication(processIdentifier: pid), app.terminate() { return }
            try check(kill(pid, SIGTERM))
        case .forceKill:
            try probe(pid)
            if let app = NSRunningApplication(processIdentifier: pid), app.forceTerminate() { return }
            try check(kill(pid, SIGKILL))
        case .suspend:
            try check(kill(pid, SIGSTOP))
        case .resume:
            try check(kill(pid, SIGCONT))
        case .background(let on):
            try check(setpriority(Self.prioDarwinProcess, id_t(pid), on ? Self.prioDarwinBG : 0))
        case .setNice(let value):
            try check(setpriority(Self.prioProcess, id_t(pid), Self.clampNice(value)))
        }
    }

    /// Same action, run through an administrator-password prompt.
    func performWithAdmin(_ action: ProcessAction, on pid: Int32) async throws {
        try validate(pid)
        // Do not ask for a password if there is nothing left to act on.
        if kill(pid, 0) != 0, errno == ESRCH { throw Self.error(for: ESRCH) }
        try await runAsAdmin(Self.shellCommand(for: action, pid: pid))
    }

    /// Free inactive memory (`purge`), asks for an administrator password.
    func purgeMemory() async throws {
        try await runAsAdmin("/usr/sbin/purge")
    }

    /// Flush the DNS cache (dscacheutil + mDNSResponder), asks for an administrator password.
    func flushDNSCache() async throws {
        try await runAsAdmin("/usr/bin/dscacheutil -flushcache; /usr/bin/killall -HUP mDNSResponder")
    }

    // MARK: - Helpers

    private func validate(_ pid: Int32) throws {
        // pid 0 and negative values address whole process groups; pid 1 is launchd.
        if pid <= 1 {
            throw ProcessActionError(message: "不能操作系统核心进程（PID \(pid)）", needsPrivileges: false)
        }
        if pid == getpid() {
            throw ProcessActionError(message: "不能对 Pulsar 自身执行此操作", needsPrivileges: false)
        }
    }

    /// NSRunningApplication only returns a Bool, so ask the kernel first whether we may signal the process.
    private func probe(_ pid: Int32) throws {
        try check(kill(pid, 0))
    }

    private func check(_ result: Int32) throws {
        if result != 0 { throw Self.error(for: errno) }
    }

    private static func error(for code: Int32) -> ProcessActionError {
        switch code {
        case EPERM, EACCES:
            return ProcessActionError(message: "需要管理员权限", needsPrivileges: true)
        case ESRCH:
            return ProcessActionError(message: "进程已退出", needsPrivileges: false)
        default:
            return ProcessActionError(message: String(cString: strerror(code)), needsPrivileges: false)
        }
    }

    private static func clampNice(_ value: Int32) -> Int32 {
        min(20, max(-20, value))
    }

    /// Built from integers and constant text only, so nothing can be injected.
    static func shellCommand(for action: ProcessAction, pid: Int32) -> String {
        switch action {
        case .terminate: return "/bin/kill -TERM \(pid)"
        case .forceKill: return "/bin/kill -KILL \(pid)"
        case .suspend: return "/bin/kill -STOP \(pid)"
        case .resume: return "/bin/kill -CONT \(pid)"
        case .background(let on): return "/usr/sbin/taskpolicy \(on ? "-b" : "-B") -p \(pid)"
        // No `-n`: on macOS that means "add to the current value", not "set to".
        case .setNice(let value): return "/usr/bin/renice \(clampNice(value)) -p \(pid)"
        }
    }

    private func runAsAdmin(_ command: String) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            scriptQueue.async {
                let source = "do shell script \"\(command)\" with administrator privileges"
                guard let script = NSAppleScript(source: source) else {
                    continuation.resume(throwing: ProcessActionError(message: "无法创建授权脚本", needsPrivileges: false))
                    return
                }
                var info: NSDictionary?
                script.executeAndReturnError(&info)
                guard let info else {
                    continuation.resume()
                    return
                }
                continuation.resume(throwing: Self.scriptError(info))
            }
        }
    }

    private static func scriptError(_ info: NSDictionary) -> ProcessActionError {
        if (info[NSAppleScript.errorNumber] as? Int) == -128 {
            return ProcessActionError(message: "已取消", needsPrivileges: false)
        }
        let text = (info[NSAppleScript.errorMessage] as? String) ?? ""
        if text.contains("No such process") { return error(for: ESRCH) }
        return ProcessActionError(message: text.isEmpty ? "管理员命令执行失败" : "管理员命令执行失败：\(text)",
                                  needsPrivileges: false)
    }
}
