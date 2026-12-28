import Foundation

enum ShellQuote {
    /// Single-quotes a value so `/bin/sh` treats it as one literal argument.
    /// Every value interpolated into a `PrivilegeService` command must go through this.
    static func quote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
