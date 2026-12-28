import SwiftUI

struct GroupEditorSheet: View {
    @ObservedObject var store: AgentStore
    @ObservedObject var groups: JobGroupStore
    let onSaved: (JobGroup) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var draft: JobGroup
    @State private var opensAtLaunch: Bool
    @State private var search = ""
    private let isNew: Bool

    init(
        group: JobGroup?,
        store: AgentStore,
        groups: JobGroupStore,
        onSaved: @escaping (JobGroup) -> Void = { _ in }
    ) {
        self.store = store
        self.groups = groups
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

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(isNew ? "New Group" : "Edit Group")
                .font(.headline)
            TextField("Group name", text: $draft.name)
                .textFieldStyle(.roundedBorder)
            Toggle("Show this group when Tellurion opens", isOn: $opensAtLaunch)

            TextField("Filter jobs by label or path", text: $search)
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
            }
            .listStyle(.bordered)

            HStack {
                Text(verbatim: "\(draft.members.count) selected")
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
