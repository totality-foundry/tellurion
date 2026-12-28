import Foundation

/// Identifies a job across refreshes. The same label can exist in more than one scope.
struct JobRef: Codable, Hashable {
    var scope: LaunchItem.Scope
    var label: String
}

/// A user-defined set of jobs. launchd has no such concept, so this lives in app settings only.
struct JobGroup: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var members: Set<JobRef> = []

    func jobs(in items: [LaunchItem]) -> [LaunchItem] {
        items.filter { members.contains($0.ref) }
    }

    /// Members whose plist is no longer on disk.
    func missingMembers(in items: [LaunchItem]) -> [JobRef] {
        members.subtracting(items.map(\.ref)).sorted { $0.label < $1.label }
    }
}
