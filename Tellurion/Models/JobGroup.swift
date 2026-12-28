import Foundation

/// Identifies a job across refreshes. The same label can exist in more than one scope.
struct JobRef: Codable, Hashable {
    var scope: LaunchItem.Scope
    var label: String
}

/// A user-defined set of jobs and Docker items. launchd has no such concept, so this lives in app settings only.
struct JobGroup: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var members: Set<JobRef> = []
    var docker: [DockerMember] = []

    init(id: UUID = UUID(), name: String, members: Set<JobRef> = [], docker: [DockerMember] = []) {
        self.id = id
        self.name = name
        self.members = members
        self.docker = docker
    }

    /// Groups saved before Docker support have no `docker` key.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        name = try values.decode(String.self, forKey: .name)
        members = try values.decode(Set<JobRef>.self, forKey: .members)
        docker = try values.decodeIfPresent([DockerMember].self, forKey: .docker) ?? []
    }

    func jobs(in items: [LaunchItem]) -> [LaunchItem] {
        items.filter { members.contains($0.ref) }
    }

    /// Members whose plist is no longer on disk.
    func missingMembers(in items: [LaunchItem]) -> [JobRef] {
        members.subtracting(items.map(\.ref)).sorted { $0.label < $1.label }
    }
}
