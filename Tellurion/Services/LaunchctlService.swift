import Foundation

struct LaunchctlService {
    var shell: ShellRunner
    var privilege: PrivilegeService

    init(shell: ShellRunner = DefaultShellRunner(),
         privilege: PrivilegeService = PrivilegeService()) {
        self.shell = shell
        self.privilege = privilege
    }

    // MARK: - List

    func listAll() throws -> [String: (pid: Int?, exitCode: Int?)] {
        let output = try shell.run("/bin/launchctl", arguments: ["list"])
        return parseListOutput(output)
    }

    func parseListOutput(_ output: String) -> [String: (pid: Int?, exitCode: Int?)] {
        var result: [String: (pid: Int?, exitCode: Int?)] = [:]
        let lines = output.components(separatedBy: "\n").dropFirst()
        for line in lines {
            let cols = line.components(separatedBy: "\t")
            guard cols.count == 3 else { continue }
            let pidStr  = cols[0].trimmingCharacters(in: .whitespaces)
            let codeStr = cols[1].trimmingCharacters(in: .whitespaces)
            let label   = cols[2].trimmingCharacters(in: .whitespaces)
            guard !label.isEmpty else { continue }
            result[label] = (pid: pidStr == "-" ? nil : Int(pidStr),
                             exitCode: Int(codeStr))
        }
        return result
    }

    /// Status of jobs in the system domain. `launchctl list` only covers the caller's own
    /// domain, so LaunchDaemons never appear there; `print system` needs no privileges.
    func listSystem() throws -> [String: (pid: Int?, exitCode: Int?)] {
        let output = try shell.run("/bin/launchctl", arguments: ["print", "system"])
        return Self.parseSystemServices(output)
    }

    /// Parses the `services = { pid  status  label }` block of `launchctl print system`.
    static func parseSystemServices(_ output: String) -> [String: (pid: Int?, exitCode: Int?)] {
        var result: [String: (pid: Int?, exitCode: Int?)] = [:]
        var inServices = false
        for line in output.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if !inServices {
                inServices = trimmed == "services = {"
                continue
            }
            if trimmed == "}" { break }
            let cols = trimmed.split(maxSplits: 2, whereSeparator: \.isWhitespace)
            guard cols.count == 3, let pid = Int(cols[0]) else { continue }
            let label = cols[2].trimmingCharacters(in: .whitespaces)
            result[label] = (pid: pid > 0 ? pid : nil, exitCode: Int(cols[1]))
        }
        return result
    }

    // MARK: - Bootstrap / Bootout

    func bootstrap(_ url: URL, scope: LaunchItem.Scope) throws {
        let domain = launchdDomain(for: scope)
        if scope.requiresPrivilege {
            try privilege.run("/bin/launchctl bootstrap \(domain) \(ShellQuote.quote(url.path))")
        } else {
            _ = try shell.run("/bin/launchctl", arguments: ["bootstrap", domain, url.path])
        }
    }

    func bootout(_ url: URL, scope: LaunchItem.Scope) throws {
        let domain = launchdDomain(for: scope)
        if scope.requiresPrivilege {
            try privilege.run("/bin/launchctl bootout \(domain) \(ShellQuote.quote(url.path))")
        } else {
            _ = try shell.run("/bin/launchctl", arguments: ["bootout", domain, url.path])
        }
    }

    // MARK: - Start / Stop (kickstart / kill)

    func start(_ label: String, scope: LaunchItem.Scope) throws {
        let target = serviceTarget(label: label, scope: scope)
        if scope.requiresPrivilege {
            try privilege.run("/bin/launchctl kickstart \(ShellQuote.quote(target))")
        } else {
            _ = try shell.run("/bin/launchctl", arguments: ["kickstart", target])
        }
    }

    func stop(_ label: String, scope: LaunchItem.Scope, signal: String = "SIGTERM") throws {
        let target = serviceTarget(label: label, scope: scope)
        // kill returns non-zero when process isn't running — treat as success
        if scope.requiresPrivilege {
            do {
                try privilege.run("/bin/launchctl kill \(signal) \(ShellQuote.quote(target))")
            } catch PrivilegeError.cancelled {
                throw PrivilegeError.cancelled
            } catch {}
        } else {
            _ = try? shell.run("/bin/launchctl", arguments: ["kill", signal, target])
        }
    }

    // MARK: - Several jobs at once

    func script(_ action: JobAction, items: [LaunchItem], loadedLabel: String? = nil) -> String {
        JobScript.make(action, jobs: items.map {
            JobScript.Job(
                domain: launchdDomain(for: $0.scope), label: $0.label, plistPath: $0.plistURL.path,
                isDisabled: $0.isDisabledByOverride, loadedLabel: loadedLabel
            )
        })
    }

    /// Runs one script for all items, which must agree on whether they need privileges.
    /// Returns errors by index into `items`.
    func perform(_ action: JobAction, items: [LaunchItem], loadedLabel: String? = nil) throws -> [Int: String] {
        guard let first = items.first else { return [:] }
        let script = script(action, items: items, loadedLabel: loadedLabel)
        let output = first.scope.requiresPrivilege
            ? try privilege.run(script)
            : try shell.run("/bin/sh", arguments: ["-c", script])
        return JobScript.failures(in: output)
    }

    // MARK: - Override database

    func disabledLabels(domain: String) throws -> Set<String> {
        let output = try shell.run("/bin/launchctl", arguments: ["print-disabled", domain])
        return Self.parseDisabledLabels(output)
    }

    static func parseDisabledLabels(_ output: String) -> Set<String> {
        var labels = Set<String>()
        for line in output.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            // Current macOS prints "=> disabled"; older releases print "=> true".
            guard trimmed.hasSuffix("=> disabled") || trimmed.hasSuffix("=> true") else { continue }
            guard let start = trimmed.firstIndex(of: "\""),
                  let end = trimmed[trimmed.index(after: start)...].firstIndex(of: "\"") else { continue }
            let label = String(trimmed[trimmed.index(after: start)..<end])
            if !label.isEmpty { labels.insert(label) }
        }
        return labels
    }

    // MARK: - Helpers

    private func serviceTarget(label: String, scope: LaunchItem.Scope) -> String {
        "\(launchdDomain(for: scope))/\(label)"
    }

    private func launchdDomain(for scope: LaunchItem.Scope) -> String {
        switch scope {
        case .systemDaemon:         return "system"
        case .userAgent, .systemAgent: return "gui/\(getuid())"
        }
    }
}
