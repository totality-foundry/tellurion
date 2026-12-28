import Foundation

@MainActor
final class JobGroupStore: ObservableObject {
    static let shared = JobGroupStore()

    @Published private(set) var groups: [JobGroup]
    /// Group shown when the app opens; nil opens the full job list.
    @Published private(set) var startupGroupID: UUID?

    private let defaults: UserDefaults
    private let groupsKey = "jobGroups"
    private let startupKey = "startupJobGroup"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let decoded = defaults.data(forKey: groupsKey)
            .flatMap { try? JSONDecoder().decode([JobGroup].self, from: $0) } ?? []
        groups = decoded
        startupGroupID = defaults.string(forKey: startupKey)
            .flatMap(UUID.init(uuidString:))
            .flatMap { id in decoded.contains { $0.id == id } ? id : nil }
    }

    func group(_ id: UUID) -> JobGroup? {
        groups.first { $0.id == id }
    }

    /// Adds the group, or replaces the one with the same id.
    func save(_ group: JobGroup) {
        if let index = groups.firstIndex(where: { $0.id == group.id }) {
            groups[index] = group
        } else {
            groups.append(group)
        }
        persist()
    }

    func delete(_ id: UUID) {
        groups.removeAll { $0.id == id }
        if startupGroupID == id { setStartupGroup(nil) }
        persist()
    }

    func setMember(_ ref: JobRef, of id: UUID, included: Bool) {
        guard var group = group(id) else { return }
        if included {
            group.members.insert(ref)
        } else {
            group.members.remove(ref)
        }
        save(group)
    }

    /// Keeps memberships when a job's label is edited.
    func replaceMember(_ old: JobRef, with new: JobRef) {
        guard old != new else { return }
        for index in groups.indices where groups[index].members.remove(old) != nil {
            groups[index].members.insert(new)
        }
        persist()
    }

    func setStartupGroup(_ id: UUID?) {
        startupGroupID = id
        defaults.set(id?.uuidString, forKey: startupKey)
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(groups) else { return }
        defaults.set(data, forKey: groupsKey)
    }
}
