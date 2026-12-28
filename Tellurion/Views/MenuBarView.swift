import ServiceManagement
import SwiftUI

extension JobGroupStore {
    /// Groups the menu bar icon reports on: the startup group, or every group if none is chosen.
    var monitoredGroups: [JobGroup] {
        startupGroupID.flatMap(group).map { [$0] } ?? groups
    }
}

extension JobGroup {
    /// Labels without the dot-separated prefix all jobs share, e.g. "ollama" and "sync".
    static func shortNames(for labels: [String]) -> [String: String] {
        let parts = Set(labels).map { $0.split(separator: ".", omittingEmptySubsequences: false) }
        var shared = 0
        if parts.count > 1, let first = parts.first {
            while parts.allSatisfy({ $0.count > shared + 1 && $0[shared] == first[shared] }) { shared += 1 }
        }
        return Dictionary(uniqueKeysWithValues: parts.map {
            ($0.joined(separator: "."), $0.dropFirst(shared).joined(separator: "."))
        })
    }
}

struct MenuBarLabel: View {
    @ObservedObject var store: AgentStore
    @ObservedObject var groups: JobGroupStore
    @ObservedObject var docker: DockerStore

    private var failures: Int {
        let refs = groups.monitoredGroups.reduce(into: Set<JobRef>()) { $0.formUnion($1.members) }
        let members = groups.monitoredGroups.reduce(into: Set<DockerMember>()) { $0.formUnion($1.docker) }
        return store.items.filter { refs.contains($0.ref) && store.hasFailed($0) }.count
            + members.filter(docker.hasFailed).count
    }

    var body: some View {
        Group {
            if failures > 0 {
                Image(systemName: "exclamationmark.triangle.fill")
            } else {
                Image(nsImage: TellurionMenuIcon.image)
            }
        }
        .accessibilityLabel(failures > 0 ? Text("Tellurion, \(failures) failed") : Text("Tellurion"))
    }
}

/// A compact, monochrome tellurion for the menu bar.
struct TellurionMenuIcon: View {
    /// Menu bar labels show only images and text; shapes used directly come out blank.
    @MainActor static let image: NSImage = {
        let renderer = ImageRenderer(content: TellurionMenuIcon())
        renderer.scale = 2
        let image = renderer.nsImage ?? NSImage()
        image.isTemplate = true
        return image
    }()

    var body: some View {
        ZStack {
            Ellipse()
                .stroke(lineWidth: 1.35)
                .frame(width: 15, height: 8)
                .rotationEffect(.degrees(-25))
                .offset(y: -1.5)
            Ellipse()
                .stroke(lineWidth: 1.35)
                .frame(width: 15, height: 8)
                .rotationEffect(.degrees(-65))
                .offset(y: -1.5)
            Circle()
                .frame(width: 4.3, height: 4.3)
                .offset(y: -1.5)
            Capsule()
                .frame(width: 1.35, height: 6)
                .offset(y: 3)
            Capsule()
                .frame(width: 6, height: 1.35)
                .offset(y: 6)
        }
        .frame(width: 19, height: 18)
    }
}

struct MenuBarView: View {
    @ObservedObject var store: AgentStore
    @ObservedObject var groups: JobGroupStore
    @ObservedObject var docker: DockerStore
    @Environment(\.openWindow) private var openWindow

    @State private var chosenGroupID: UUID?
    @State private var errorMessage: String?
    @State private var opensAtLogin = false

    private var group: JobGroup? {
        chosenGroupID.flatMap(groups.group) ?? groups.monitoredGroups.first
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let group {
                groupSection(group)
            } else {
                Text("No groups yet")
                    .font(.headline)
                Text("Open Tellurion and add a group to see its jobs here.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            if let errorMessage {
                HStack(alignment: .top) {
                    Text(verbatim: errorMessage)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .lineLimit(8)
                        .textSelection(.enabled)
                    Spacer()
                    Button { self.errorMessage = nil } label: { Image(systemName: "xmark") }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Dismiss")
                }
            }

            Divider()

            HStack {
                Toggle("Open at login", isOn: Binding(get: { opensAtLogin }, set: setOpensAtLogin))
                    .toggleStyle(.checkbox)
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
                    .help("Your jobs keep running.")
                Button("Open Tellurion") {
                    NSApp.setActivationPolicy(.regular)
                    openWindow(id: TellurionApp.mainWindowID)
                    NSApp.activate()
                }
            }
            .controlSize(.small)
        }
        .padding(14)
        .frame(width: 340)
        .onAppear {
            opensAtLogin = SMAppService.mainApp.status == .enabled
            store.setViewer(.menuBar, active: true)
        }
        .onDisappear { store.setViewer(.menuBar, active: false) }
    }

    @ViewBuilder
    private func groupSection(_ group: JobGroup) -> some View {
        let actions = GroupActions(group: group, store: store, docker: docker)
        let jobs = actions.jobs
        let names = JobGroup.shortNames(for: jobs.map(\.label))

        HStack {
            if groups.groups.count > 1 {
                Picker("Group", selection: Binding(get: { group.id }, set: { chosenGroupID = $0 })) {
                    ForEach(groups.groups) { Text(verbatim: $0.name).tag($0.id) }
                }
                .labelsHidden()
                .fixedSize()
            } else {
                Text(verbatim: group.name)
                    .font(.headline)
            }
            Spacer()
            Text(verbatim: actions.statusSummary)
                .font(.caption)
                .foregroundStyle(.secondary)
        }

        ScrollView {
            VStack(spacing: 8) {
                ForEach(jobs) { job in
                    jobRow(job, name: names[job.label] ?? job.label)
                }
                ForEach(group.docker) { member in
                    DockerSummaryRow(member: member, docker: docker, errorMessage: $errorMessage)
                        .frame(height: 32)
                }
            }
        }
        .frame(height: min(CGFloat(jobs.count + group.docker.count) * 40, 360))

        HStack {
            Button("Load All") { actions.load(errorMessage: $errorMessage) }
                .disabled(!actions.canLoad)
            Button("Unload All") { actions.unload(errorMessage: $errorMessage) }
                .disabled(!actions.canUnload)
        }
        .controlSize(.small)
    }

    private func jobRow(_ job: LaunchItem, name: String) -> some View {
        let failed = store.hasFailed(job)
        return HStack(spacing: 8) {
            Circle()
                .fill(failed ? .red : job.statusColor(isBusy: store.pendingOperations[job.id] != nil))
                .frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: name)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(verbatim: failed ? "Failed. \(job.statusText)" : job.statusText)
                    .font(.caption)
                    .foregroundStyle(failed ? .red : .secondary)
                    .lineLimit(1)
            }
            .help(Text(verbatim: job.label))
            Spacer()
            JobActionButton(item: job, store: store) { errorMessage = $0 }
        }
        .frame(height: 32)
    }

    private func setOpensAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            errorMessage = "Couldn't change the login setting: \(error.localizedDescription)"
        }
        opensAtLogin = SMAppService.mainApp.status == .enabled
        if enabled && SMAppService.mainApp.status == .requiresApproval {
            errorMessage = "Allow Tellurion in System Settings › General › Login Items to finish."
        }
    }
}
