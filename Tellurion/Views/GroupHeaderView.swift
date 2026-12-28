import SwiftUI

/// Status and whole-group actions, shown above the group's jobs.
struct GroupHeaderView: View {
    let group: JobGroup
    @ObservedObject var store: AgentStore
    @Binding var errorMessage: String?
    let onEdit: () -> Void

    private var jobs: [LaunchItem] { group.jobs(in: store.items) }
    private var isBusy: Bool { jobs.contains { store.pendingOperations[$0.id] != nil } }
    private var offAtLogin: Int { jobs.filter(\.isDisabledByOverride).count }

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: group.statusSummary(in: store.items))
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
            .disabled(isBusy || jobs.isEmpty)
            .help("When off, launchd won't load these jobs at login, so they run only after you load them here. This setting belongs to each job, so it also applies in other groups.")
            Button("Load All") {
                store.load(jobs) { errorMessage = $0 }
            }
            .disabled(isBusy || jobs.allSatisfy(\.isLoaded))
            .help("Load every job in this group. Jobs set to run at load start now; scheduled jobs wait for their next run.")
            Button("Unload All") {
                store.unload(jobs) { errorMessage = $0 }
            }
            .disabled(isBusy || !jobs.contains(where: \.isLoaded))
            .help("Stop and unload every job in this group. The job files are kept.")
            Button("Edit…", action: onEdit)
        }
        .controlSize(.small)
    }
}

extension JobGroup {
    func statusSummary(in items: [LaunchItem]) -> String {
        let jobs = jobs(in: items)
        guard !jobs.isEmpty else { return "No jobs" }
        let running = jobs.filter { $0.pid != nil }.count
        let loaded = jobs.filter(\.isLoaded).count
        return "\(running) running · \(loaded) of \(jobs.count) loaded"
    }
}
