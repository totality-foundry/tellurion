import SwiftUI

extension DockerMember {
    var kindText: String { kind == .project ? "Compose project" : "Container" }
}

/// Status and the main button on one line; shared by the group list and the menu bar.
struct DockerSummaryRow: View {
    let member: DockerMember
    @ObservedObject var docker: DockerStore
    @Binding var errorMessage: String?

    private var color: Color {
        if docker.pending[member.id] != nil { return .yellow }
        if docker.hasFailed(member) { return .red }
        return docker.isRunning(member) ? .green : Color(nsColor: .tertiaryLabelColor)
    }

    var body: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(color)
                .frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: member.name)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(verbatim: docker.statusText(member))
                    .font(.caption)
                    .foregroundStyle(docker.hasFailed(member) ? .red : .secondary)
                    .lineLimit(1)
            }
            .help(Text(verbatim: "\(member.kindText) in \(member.context)"))
            Spacer()
            if let pending = docker.pending[member.id] {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(pending.localizedLabel).font(.caption)
                }
            } else if docker.isLoaded(member) {
                Button("Unload") { docker.unload([member], onError: $errorMessage.append) }
                    .controlSize(.small)
            } else {
                Button("Load") { docker.load([member], onError: $errorMessage.append) }
                    .controlSize(.small)
                    .disabled(!docker.canLoad(member))
            }
        }
    }
}

struct DockerRowView: View {
    let member: DockerMember
    @ObservedObject var docker: DockerStore
    @Binding var errorMessage: String?

    @State private var isExpanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                DockerSummaryRow(member: member, docker: docker, errorMessage: $errorMessage)
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) { isExpanded.toggle() }
                } label: {
                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(isExpanded ? "Hide details" : "Show details")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            if isExpanded {
                Divider()
                VStack(alignment: .leading, spacing: 6) {
                    if case .containers(let containers) = docker.status(of: member) {
                        ForEach(containers) { container in
                            HStack {
                                Text(verbatim: container.label)
                                Spacer()
                                Text(verbatim: "\(container.statusText) · restart: \(container.restartPolicy)")
                                    .foregroundStyle(docker.hasFailed(container) ? .red : .secondary)
                            }
                        }
                    }
                    ForEach(member.configFiles, id: \.self) { path in
                        Text(verbatim: FilePathNormalizer.display(path))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                    HStack {
                        Text(verbatim: "\(member.kindText) in \(member.context)")
                            .foregroundStyle(.secondary)
                        Spacer()
                        // A partly running project offers Load above, so it needs a way to stop too.
                        if docker.isRunning(member) && !docker.isLoaded(member) {
                            Button("Unload") { docker.unload([member], onError: $errorMessage.append) }
                                .controlSize(.small)
                                .disabled(docker.pending[member.id] != nil)
                        }
                    }
                }
                .font(.caption)
                .padding(12)
                .background(Color(nsColor: .controlBackgroundColor))
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(Color(nsColor: .windowBackgroundColor))
                .shadow(color: .black.opacity(0.06), radius: 2, y: 1)
        )
    }
}
