import Foundation

enum JobAction: Equatable {
    case load
    case unload
    /// Unload, wait for the job to exit, then load its plist again.
    case reload
    case enableAtLogin
    case disableAtLogin
}

/// One shell script covering many jobs, so a set of system jobs needs a single password prompt.
/// A failing job doesn't stop the others; `failures(in:)` maps errors back to job indexes.
struct JobScript {
    struct Job {
        var domain: String
        var label: String
        var plistPath: String
        /// launchd refuses to load a disabled job, so it is enabled just for the load.
        var isDisabled: Bool
        /// The loaded label, if the plist's label has been edited since.
        var loadedLabel: String?
    }

    private static let marker = "TELLURION_FAIL"

    private static let functions = """
    ctl() { /bin/launchctl "$@"; }
    fail() { printf '\(marker) %s %s\\n' "$1" "$(printf '%s' "$2" | tr '\\r\\n' '  ')"; }
    simple() { i=$1; shift; out=$(ctl "$@" 2>&1) || fail "$i" "$out"; }
    load() {
      n=0
      until out=$(ctl bootstrap "$2" "$3" 2>&1); do
        n=$((n+1)); if [ "$n" -ge "$4" ]; then fail "$1" "$out"; return; fi
        sleep 0.5
      done
    }
    unload() {
      out=$(ctl bootout "$2" 2>&1); n=0
      while ctl print "$2" >/dev/null 2>&1; do
        n=$((n+1)); if [ "$n" -ge 100 ]; then fail "$1" "$out"; return 1; fi
        sleep 0.25
      done
    }
    """

    static func make(_ action: JobAction, jobs: [Job]) -> String {
        let steps = jobs.enumerated().map { index, job -> String in
            let domain = ShellQuote.quote(job.domain)
            let path = ShellQuote.quote(job.plistPath)
            let target = ShellQuote.quote("\(job.domain)/\(job.label)")
            let loadedTarget = ShellQuote.quote("\(job.domain)/\(job.loadedLabel ?? job.label)")

            func load(attempts: Int) -> String {
                let load = "load \(index) \(domain) \(path) \(attempts)"
                guard job.isDisabled else { return load }
                return "simple \(index) enable \(target); \(load); simple \(index) disable \(target)"
            }

            switch action {
            case .load: return load(attempts: 1)
            case .unload: return "unload \(index) \(loadedTarget)"
            case .reload: return "if unload \(index) \(loadedTarget); then \(load(attempts: 4)); fi"
            case .enableAtLogin: return "simple \(index) enable \(target)"
            case .disableAtLogin: return "simple \(index) disable \(target)"
            }
        }
        return ([functions] + steps + ["exit 0"]).joined(separator: "\n")
    }

    /// First error per job index.
    static func failures(in output: String) -> [Int: String] {
        var result: [Int: String] = [:]
        // `do shell script` returns CR line endings.
        for line in output.components(separatedBy: .newlines) {
            let parts = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: false)
            guard parts.count == 3, parts[0] == marker, let index = Int(parts[1]) else { continue }
            if result[index] == nil {
                result[index] = parts[2].trimmingCharacters(in: .whitespaces)
            }
        }
        return result
    }
}
