import SwiftUI

struct AgentRowView: View {
    let item: LaunchItem
    @ObservedObject var store: AgentStore
    @ObservedObject var groups: JobGroupStore
    @Binding var errorMessage: String?

    @State private var isExpanded = false
    @State private var showingEdit = false
    @State private var showingClone = false
    @State private var showingLog  = false
    @State private var showingDeleteConfirm = false
    @State private var pulseOpacity = false

    private var pending: PendingOperation? {
        store.pendingOperations[item.id]
    }

    private var isRowLocked: Bool {
        pending != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Circle()
                    .fill(item.statusColor(isBusy: pending != nil))
                    .frame(width: 8, height: 8)
                    .opacity(isRowLocked ? (pulseOpacity ? 1.0 : 0.35) : 1.0)
                    .animation(
                        isRowLocked ? .easeInOut(duration: 0.8).repeatForever(autoreverses: true) : .default,
                        value: pulseOpacity
                    )
                    .onAppear { pulseOpacity = true }
                    .onChange(of: isRowLocked) { _, locked in
                        pulseOpacity = locked
                    }
                    .help(Text(item.statusText))
                Text(item.label)
                    .font(.system(.body, design: .monospaced))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                JobActionButton(item: item, store: store) { errorMessage = $0 }
                Button { showingEdit = true } label: {
                    Image(systemName: "pencil")
                }
                .buttonStyle(.borderless)
                .disabled(isRowLocked)
                Button(role: .destructive) {
                    showingDeleteConfirm = true
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
                .disabled(isRowLocked)
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) { isExpanded.toggle() }
                } label: {
                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .disabled(isRowLocked)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            if isExpanded {
                Divider()
                VStack(alignment: .leading, spacing: 4) {
                    detailRow("程序", FilePathNormalizer.display(([item.program] + item.programArguments).joined(separator: " ")))
                    detailRow("触发", triggerDescription)
                    detailRow("路径", FilePathNormalizer.display(item.plistURL.path))
                    HStack(spacing: 8) {
                        if item.isLoaded {
                            Button("移除") {
                                store.bootout(item) { errorMessage = $0 }
                            }
                            .buttonStyle(.bordered).controlSize(.small)
                            .disabled(isRowLocked)
                        }
                        Button("复制…") { showingClone = true }
                            .buttonStyle(.bordered).controlSize(.small)
                            .disabled(isRowLocked)
                        Button("查看日志") { showingLog = true }
                            .buttonStyle(.bordered).controlSize(.small)
                            .disabled(isRowLocked)
                        Menu("Groups") { groupMenuItems }
                            .controlSize(.small)
                            .fixedSize()
                        Toggle("Start at login", isOn: Binding(
                            get: { !item.isDisabledByOverride },
                            set: { store.setStartsAtLogin($0, for: [item]) { errorMessage = $0 } }
                        ))
                        .toggleStyle(.checkbox)
                        .disabled(isRowLocked)
                        .help("When off, launchd won't load this job at login.")
                    }
                    .padding(.top, 4)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color(nsColor: .controlBackgroundColor))
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(Color(nsColor: .windowBackgroundColor))
                .shadow(color: .black.opacity(0.06), radius: 2, y: 1)
        )
        .contextMenu {
            Menu("Groups") { groupMenuItems }
        }
        .sheet(isPresented: $showingEdit) {
            EditAgentSheet(
                existingItem: item, defaultScope: item.scope, store: store,
                onReloadError: { errorMessage = $0 }
            )
        }
        .sheet(isPresented: $showingClone) {
            CloneAgentSheet(item: item, store: store, errorMessage: $errorMessage)
        }
        .sheet(isPresented: $showingLog) {
            LogViewerSheet(item: item)
        }
        .confirmationDialog(
            String(localized: "确认删除 \(item.label)？"),
            isPresented: $showingDeleteConfirm,
            titleVisibility: .visible
        ) {
            Button("删除", role: .destructive) {
                do { try store.delete(item) }
                catch { errorMessage = error.localizedDescription }
            }
        } message: {
            Text("此操作将 bootout 并永久删除 plist 文件，无法撤销。")
        }
    }

    @ViewBuilder
    private var groupMenuItems: some View {
        if groups.groups.isEmpty {
            Text("No groups yet. Add one in the sidebar.")
        }
        ForEach(groups.groups) { group in
            Toggle(isOn: Binding(
                get: { group.members.contains(item.ref) },
                set: { groups.setMember(item.ref, of: group.id, included: $0) }
            )) {
                Text(verbatim: group.name)
            }
        }
    }

    private func detailRow(_ label: LocalizedStringKey, _ value: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(label)
                .foregroundStyle(.secondary)
                .frame(width: 56, alignment: .leading)
            Text(value)
                .font(.system(.caption, design: .monospaced))
                .textSelection(.enabled)
        }
        .font(.caption)
    }

    private var triggerDescription: String {
        item.triggerSummaryLines.joined(separator: "\n")
    }
}
