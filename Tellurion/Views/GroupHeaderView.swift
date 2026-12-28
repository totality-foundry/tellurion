import SwiftUI

/// Status and whole-group actions, shown above the group's jobs.
struct GroupHeaderView: View {
    let group: JobGroup
    @ObservedObject var store: AgentStore
    @ObservedObject var docker: DockerStore
    @Binding var errorMessage: String?
    let onEdit: () -> Void

    private var actions: GroupActions { GroupActions(group: group, store: store, docker: docker) }
    private var jobs: [LaunchItem] { actions.jobs }
    private var offAtLogin: Int { jobs.filter(\.isDisabledByOverride).count }

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: actions.statusSummary)
                    .font(.callout)
                if offAtLogin > 0 && offAtLogin < jobs.count {
                    Text(verbatim: "\(offAtLogin) of \(jobs.count) don't start at login")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            Toggle("Start at login", isOn: Binding(
                get: { !jobs.isEmpty && offAtLogin == 0 },
                set: { store.setStartsAtLogin($0, for: jobs) { errorMessage = $0 } }
            ))
            .toggleStyle(.switch)
            .controlSize(.small)
            .disabled(actions.isBusy || jobs.isEmpty)
            .help("When off, launchd won't load these jobs at login, so they run only after you load them here. This setting belongs to each job, so it also applies in other groups. Docker items follow their own restart setting.")
            Button("Load All") {
                actions.load(errorMessage: $errorMessage)
            }
            .disabled(!actions.canLoad)
            .help("Load everything in this group. Jobs set to run at load start now; scheduled jobs wait for their next run. Compose projects are brought up, which can download or rebuild images.")
            Button("Unload All") {
                actions.unload(errorMessage: $errorMessage)
            }
            .disabled(!actions.canUnload)
            .help("Stop everything in this group. Job files, containers and Docker data are kept.")
            Button("Edit…", action: onEdit)
        }
        .controlSize(.small)
    }
}

/// Loads or unloads everything in a group: launchd jobs and Docker items.
@MainActor
struct GroupActions {
    let group: JobGroup
    let store: AgentStore
    let docker: DockerStore

    var jobs: [LaunchItem] { group.jobs(in: store.items) }

    var isBusy: Bool {
        jobs.contains { store.pendingOperations[$0.id] != nil } || group.docker.contains { docker.pending[$0.id] != nil }
    }

    var canLoad: Bool { !isBusy && (jobs.contains { !$0.isLoaded } || group.docker.contains(where: docker.canLoad)) }
    var canUnload: Bool { !isBusy && (jobs.contains(where: \.isLoaded) || group.docker.contains(where: docker.isRunning)) }

    func load(errorMessage: Binding<String?>) {
        store.load(jobs, onError: errorMessage.append) { docker.load(group.docker, onError: errorMessage.append) }
    }

    func unload(errorMessage: Binding<String?>) {
        store.unload(jobs, onError: errorMessage.append) { docker.unload(group.docker, onError: errorMessage.append) }
    }

    var statusSummary: String {
        let total = jobs.count + group.docker.count
        guard total > 0 else { return "Nothing here yet" }
        let running = jobs.filter { $0.pid != nil }.count + group.docker.filter(docker.isRunning).count
        let loaded = jobs.filter(\.isLoaded).count + group.docker.filter(docker.isLoaded).count
        return "\(running) running · \(loaded) of \(total) loaded"
    }
}

extension Binding<String?> {
    /// Launchd and Docker can both report a problem; keep each message.
    func append(_ message: String) {
        wrappedValue = [wrappedValue, message].compactMap { $0 }.joined(separator: "\n\n")
    }
}
