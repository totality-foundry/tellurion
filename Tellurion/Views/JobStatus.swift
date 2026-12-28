import SwiftUI

extension LaunchItem {
    /// The last run ended badly. SIGTERM, SIGINT and SIGKILL (and their 128+n shell forms) are how
    /// jobs get stopped on purpose, so they don't count.
    var lastRunFailed: Bool {
        guard isLoaded, pid == nil, let code = lastExitCode, code != 0 else { return false }
        return ![-15, -2, -9, 143, 130, 137].contains(code)
    }

    func statusColor(isBusy: Bool) -> Color {
        if isBusy { return .yellow }
        if isDisabledByOverride && pid == nil { return .orange }
        if pid != nil { return .green }
        if let code = lastExitCode {
            if code == 0 { return .blue.opacity(0.7) }
            if code > 0 { return .yellow }
        }
        return Color(nsColor: .tertiaryLabelColor)
    }

    var statusText: String {
        if isDisabledByOverride {
            return pid.map { "Running (PID \($0)), doesn't start at login" } ?? "Doesn't start at login"
        }
        if let pid { return "Running (PID \(pid))" }
        if let code = lastExitCode {
            if code == 0 { return String(localized: "上次执行：正常退出 (0)") }
            if code < 0 { return String(localized: "已停止 (信号 \(-code))") }
            return String(localized: "上次执行：退出码 \(code)")
        }
        return String(localized: isLoaded ? "已加载，等待触发" : "未加载")
    }
}

/// Start, Stop or Load, whichever applies.
struct JobActionButton: View {
    let item: LaunchItem
    @ObservedObject var store: AgentStore
    let onError: (String) -> Void

    var body: some View {
        if let pending = store.pendingOperations[item.id] {
            Button {} label: {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(pending.localizedLabel)
                }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .disabled(true)
        } else if item.pid != nil {
            Button("停止") { store.stop(item, onError: onError) }
                .buttonStyle(.borderedProminent).controlSize(.small)
        } else if item.isLoaded {
            Button("启动") { store.start(item, onError: onError) }
                .buttonStyle(.bordered).controlSize(.small)
        } else {
            Button("载入") { store.bootstrap(item, onError: onError) }
                .buttonStyle(.bordered).controlSize(.small)
        }
    }
}
