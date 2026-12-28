import Foundation

/// A Compose project or single container in a group.
struct DockerMember: Codable, Identifiable, Hashable {
    enum Kind: String, Codable { case project, container }

    /// Docker context, so an item from Docker Desktop isn't confused with one from OrbStack.
    var context: String
    var kind: Kind
    var name: String
    /// Needed to recreate a project after `docker compose down`.
    var configFiles: [String] = []
    var workingDirectory: String?
    var environmentFiles: [String] = []

    var id: String { "\(context)/\(kind.rawValue)/\(name)" }
}

struct DockerContainer: Identifiable, Hashable {
    var id: String
    var name: String
    var state: String
    var exitCode: Int
    var wasOutOfMemory: Bool
    var health: String
    var restartPolicy: String
    var project: String?
    var service: String?
    /// Left by `docker compose run`; not part of the project's normal set.
    var isOneOff: Bool
    var configFiles: [String]
    var workingDirectory: String?
    var environmentFiles: [String]

    var label: String { service ?? name }
    var isRunning: Bool { state == "running" }

    /// Finished on purpose: exit 0, or a code left by SIGINT, SIGKILL or SIGTERM.
    var failed: Bool {
        if isRunning { return health == "unhealthy" }
        guard ["exited", "dead", "restarting"].contains(state) else { return false }
        return wasOutOfMemory || ![0, 130, 137, 143].contains(exitCode)
    }

    var statusText: String {
        switch state {
        case "running": return health.isEmpty ? "Running" : "Running (\(health))"
        case "exited", "dead", "restarting":
            let reason = wasOutOfMemory ? "ran out of memory" : "exit code \(exitCode)"
            return state == "restarting" ? "Restarting (\(reason))" : "Exited (\(reason))"
        default: return state.capitalized
        }
    }
}
