import Foundation

enum PrivilegeError: LocalizedError {
    case cancelled
    case executionFailed(String)

    var errorDescription: String? {
        switch self {
        case .cancelled: return String(localized: "操作已取消")
        case .executionFailed(let msg): return String(localized: "执行失败：\(msg)")
        }
    }
}

struct PrivilegeService {
    /// Injectable so tests can inspect commands without an admin prompt.
    var execute: @Sendable (String) throws -> String = PrivilegeService.runAsAdministrator

    /// Runs a command as root through `/bin/sh` and returns its output.
    /// Quote interpolated values with `ShellQuote`.
    @discardableResult
    func run(_ shellCommand: String) throws -> String {
        try execute(shellCommand)
    }

    static func appleScript(for shellCommand: String) -> String {
        let escaped = shellCommand
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "do shell script \"\(escaped)\""
    }

    @Sendable
    private static func runAsAdministrator(_ shellCommand: String) throws -> String {
        let source = appleScript(for: shellCommand) + " with administrator privileges"
        var errorDict: NSDictionary?
        let result = NSAppleScript(source: source)?.executeAndReturnError(&errorDict)
        guard let err = errorDict else { return result?.stringValue ?? "" }
        let code = err[NSAppleScript.errorNumber] as? Int ?? 0
        if code == -128 { throw PrivilegeError.cancelled }
        let msg = err[NSAppleScript.errorMessage] as? String ?? "\(err)"
        throw PrivilegeError.executionFailed(msg)
    }
}
