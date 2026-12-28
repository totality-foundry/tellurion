import SwiftUI

struct SidebarView: View {
    @Binding var selection: SidebarSelection?
    @ObservedObject var store: AgentStore
    @ObservedObject var groups: JobGroupStore
    @ObservedObject var docker: DockerStore

    @State private var editor: GroupEditorRequest?
    @State private var groupToDelete: JobGroup?

    private struct GroupEditorRequest: Identifiable {
        let id = UUID()
        var group: JobGroup?
    }

    var body: some View {
        VStack(spacing: 0) {
            List {
                Section("Groups") {
                    ForEach(groups.groups) { group in
                        SidebarRowButton(
                            selection: $selection,
                            tag: .group(group.id),
                            title: Text(verbatim: group.name),
                            subtitle: Text(verbatim: GroupActions(group: group, store: store, docker: docker).statusSummary),
                            icon: "square.stack.3d.up",
                            badge: 0
                        )
                        .contextMenu {
                            Button("Edit…") { editor = GroupEditorRequest(group: group) }
                            Button("Delete Group…", role: .destructive) { groupToDelete = group }
                        }
                    }
                    Button {
                        editor = GroupEditorRequest()
                    } label: {
                        Label("New Group…", systemImage: "plus")
                            .foregroundStyle(.secondary)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                Section("This Mac") {
                    SidebarRowButton(
                        selection: $selection,
                        tag: .agents,
                        title: Text("Launch Agents"),
                        subtitle: Text("用户 · 全局 · 系统"),
                        icon: "list.bullet.rectangle",
                        badge: store.items.count + store.invalidItems.count
                    )
                    SidebarRowButton(
                        selection: $selection,
                        tag: .services,
                        title: Text("Services"),
                        subtitle: Text("本地开发环境"),
                        icon: "bolt.fill",
                        badge: 0
                    )
                }
            }
            .listStyle(.sidebar)
            .navigationTitle("Tellurion")

            Divider()

            HStack {
                Spacer()
                Text(verbatim: AppVersion.current)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
        .navigationSplitViewColumnWidth(min: 230, ideal: 240)
        .sheet(item: $editor) { request in
            GroupEditorSheet(group: request.group, store: store, groups: groups, docker: docker) { saved in
                selection = .group(saved.id)
            }
        }
        .confirmationDialog(
            "Delete the group “\(groupToDelete?.name ?? "")”?",
            isPresented: Binding(
                get: { groupToDelete != nil },
                set: { if !$0 { groupToDelete = nil } }
            ),
            titleVisibility: .visible,
            presenting: groupToDelete
        ) { group in
            Button("Delete Group", role: .destructive) {
                if selection == .group(group.id) { selection = .agents }
                groups.delete(group.id)
            }
        } message: { _ in
            Text("Its jobs and containers aren't changed or stopped.")
        }
    }
}

private struct SidebarRowButton: View {
    @Binding var selection: SidebarSelection?
    let tag: SidebarSelection
    let title: Text
    let subtitle: Text
    let icon: String
    let badge: Int

    private var isSelected: Bool { selection == tag }

    var body: some View {
        Button {
            selection = tag
        } label: {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .frame(width: 20)
                VStack(alignment: .leading, spacing: 1) {
                    title
                        .lineLimit(1)
                    subtitle
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                if badge > 0 {
                    Text(verbatim: "\(badge)")
                        .font(.caption2)
                        .monospacedDigit()
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowBackground(isSelected ? Color.accentColor : nil)
    }
}
