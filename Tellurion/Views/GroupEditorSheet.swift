import SwiftUI
import UniformTypeIdentifiers

struct GroupEditorSheet: View {
    @ObservedObject var store: AgentStore
    @ObservedObject var groups: JobGroupStore
    @ObservedObject var docker: DockerStore
    let onSaved: (JobGroup) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var draft: JobGroup
    @State private var opensAtLaunch: Bool
    @State private var search = ""
    @State private var composeError: String?
    private let isNew: Bool

    init(
        group: JobGroup?,
        store: AgentStore,
        groups: JobGroupStore,
        docker: DockerStore,
        onSaved: @escaping (JobGroup) -> Void = { _ in }
    ) {
        self.store = store
        self.groups = groups
        self.docker = docker
        self.onSaved = onSaved
        isNew = group == nil
        _draft = State(initialValue: group ?? JobGroup(name: ""))
        _opensAtLaunch = State(initialValue: group != nil && groups.startupGroupID == group?.id)
    }

    private var trimmedName: String {
        draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var visibleJobs: [LaunchItem] {
        guard !search.isEmpty else { return store.items }
        return store.items.filter {
            $0.label.localizedCaseInsensitiveContains(search)
                || $0.program.localizedCaseInsensitiveContains(search)
        }
    }

    /// Includes chosen items Docker can't see right now, so they can still be removed.
    private var visibleDocker: [DockerMember] {
        let available = docker.available
        let ids = Set(available.map(\.id))
        return (available + draft.docker.filter { !ids.contains($0.id) })
            .filter { search.isEmpty || "Docker \($0.kindText) \($0.name)".localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(isNew ? "New Group" : "Edit Group")
                .font(.headline)
            TextField("Group name", text: $draft.name)
                .textFieldStyle(.roundedBorder)
            Toggle("Show this group when Tellurion opens", isOn: $opensAtLaunch)

            TextField("Filter by name, label or path", text: $search)
                .textFieldStyle(.roundedBorder)
            List {
                ForEach(visibleJobs) { item in
                    Toggle(isOn: membership(of: item.ref)) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(verbatim: item.label)
                                .font(.system(.body, design: .monospaced))
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Text(item.scope.sectionTitle)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .toggleStyle(.checkbox)
                }
                Section("Docker") {
                    ForEach(visibleDocker) { member in
                        Toggle(isOn: membership(of: member)) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(verbatim: member.name)
                                    .lineLimit(1)
                                Text(verbatim: "\(member.kindText) · \(docker.statusText(member))")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .toggleStyle(.checkbox)
                    }
                    if visibleDocker.isEmpty && search.isEmpty {
                        Text(docker.currentContext == nil ? "Docker isn't available" : "Nothing found, or Docker isn't running")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Button("Add Compose File…", action: pickComposeFile)
                        .controlSize(.small)
                }
            }
            .listStyle(.bordered)

            if let composeError {
                Text(verbatim: composeError)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .lineLimit(4)
            }

            HStack {
                Text(verbatim: "\(draft.members.count + draft.docker.count) selected")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("取消", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("保存") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(trimmedName.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 520, height: 420)
        .task { await docker.refresh(includeCurrent: true) }
    }

    private func pickComposeFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.yaml]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        composeError = nil
        Task {
            do {
                let member = try await docker.project(at: url)
                draft.docker.removeAll { $0.id == member.id }
                draft.docker.append(member)
            } catch {
                composeError = "Couldn't read that compose file: \(error.localizedDescription)"
            }
        }
    }

    private func membership(of member: DockerMember) -> Binding<Bool> {
        Binding(
            get: { draft.docker.contains { $0.id == member.id } },
            set: { included in
                draft.docker.removeAll { $0.id == member.id }
                if included { draft.docker.append(member) }
            }
        )
    }

    private func membership(of ref: JobRef) -> Binding<Bool> {
        Binding(
            get: { draft.members.contains(ref) },
            set: { included in
                if included {
                    draft.members.insert(ref)
                } else {
                    draft.members.remove(ref)
                }
            }
        )
    }

    private func save() {
        draft.name = trimmedName
        groups.save(draft)
        if opensAtLaunch {
            groups.setStartupGroup(draft.id)
        } else if groups.startupGroupID == draft.id {
            groups.setStartupGroup(nil)
        }
        onSaved(draft)
        dismiss()
    }
}
