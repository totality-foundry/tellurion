import Foundation

/// Reads and controls containers through the docker command line.
struct DockerService: Sendable {
    var run: @Sendable ([String]) throws -> String = DockerService.runDocker

    private static let noValue = "<no value>"

    /// Names only what's needed: `docker inspect` also returns environment variables, which can hold secrets.
    private static let format = [
        "{{.Id}}", "{{.Name}}", "{{.State.Status}}", "{{.State.ExitCode}}", "{{.State.OOMKilled}}",
        #"{{with index .State "Health"}}{{.Status}}{{end}}"#, "{{.HostConfig.RestartPolicy.Name}}",
        label("project"), label("service"), label("oneoff"),
        label("project.config_files"), label("project.working_dir"), label("project.environment_file"),
    ].joined(separator: "\t")

    private static func label(_ name: String) -> String {
        "{{index .Config.Labels \"com.docker.compose.\(name)\"}}"
    }

    func currentContext() throws -> String {
        try run(["context", "show"]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func containers(context: String) throws -> [DockerContainer] {
        let ids = try run(["--context", context, "ps", "-aq", "--no-trunc"]).split(whereSeparator: \.isNewline).map(String.init)
        guard !ids.isEmpty else { return [] }
        return Self.parse(try run(["--context", context, "inspect", "--type", "container", "--format", Self.format] + ids))
    }

    static func parse(_ output: String) -> [DockerContainer] {
        output.split(whereSeparator: \.isNewline).compactMap { line in
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false).map { $0 == noValue ? "" : String($0) }
            guard fields.count == 13, !fields[0].isEmpty else { return nil }
            func list(_ value: String) -> [String] { value.split(separator: ",").map(String.init) }
            return DockerContainer(
                id: fields[0],
                name: fields[1].hasPrefix("/") ? String(fields[1].dropFirst()) : fields[1],
                state: fields[2], exitCode: Int(fields[3]) ?? 0, wasOutOfMemory: fields[4] == "true",
                health: fields[5], restartPolicy: fields[6],
                project: fields[7].isEmpty ? nil : fields[7],
                service: fields[8].isEmpty ? nil : fields[8],
                isOneOff: fields[9].lowercased() == "true",
                configFiles: list(fields[10]),
                workingDirectory: fields[11].isEmpty ? nil : fields[11],
                environmentFiles: list(fields[12])
            )
        }
    }

    /// Starts a project from its compose files when they exist, which also recreates it after a `down`.
    func load(_ member: DockerMember) throws {
        switch member.kind {
        case .container:
            _ = try run(["--context", member.context, "start", member.name])
        case .project:
            let files = member.configFiles
            guard !files.isEmpty, files.allSatisfy(FileManager.default.fileExists(atPath:)) else {
                _ = try run(compose(member) + ["start"])
                return
            }
            var arguments = compose(member)
            if let directory = member.workingDirectory { arguments += ["--project-directory", directory] }
            for file in member.environmentFiles { arguments += ["--env-file", file] }
            for file in files { arguments += ["-f", file] }
            _ = try run(arguments + ["up", "-d"])
        }
    }

    /// Stops without removing anything. `docker compose down` would delete containers and networks.
    func unload(_ member: DockerMember) throws {
        switch member.kind {
        case .container: _ = try run(["--context", member.context, "stop", member.name])
        case .project: _ = try run(compose(member) + ["stop"])
        }
    }

    /// Reads a compose file that may never have been started.
    func project(at url: URL, context: String) throws -> DockerMember {
        struct Config: Decodable { var name: String }
        let output = try run(["--context", context, "compose", "-f", url.path, "config", "--format", "json"])
        let config = try JSONDecoder().decode(Config.self, from: Data(output.utf8))
        return DockerMember(
            context: context, kind: .project, name: config.name,
            configFiles: [url.path], workingDirectory: url.deletingLastPathComponent().path
        )
    }

    private func compose(_ member: DockerMember) -> [String] {
        ["--context", member.context, "compose", "-p", member.name]
    }

    @Sendable
    private static func runDocker(_ arguments: [String]) throws -> String {
        guard let docker = DockerCLI.resolveExecutable() else { throw DockerCLIError.notFound }
        // Pulling images runs credential helpers, which an app's default PATH doesn't include.
        let path = DockerCLI.augmentedPATH(existing: ProcessInfo.processInfo.environment["PATH"])
        return try DefaultShellRunner().run("/usr/bin/env", arguments: ["PATH=\(path)", docker] + arguments)
    }
}
