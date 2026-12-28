import SwiftUI

enum SidebarSelection: Hashable {
    case agents
    case services
    case group(UUID)
}

enum AgentListFilter: Hashable {
    case all
    case scope(LaunchItem.Scope)

    var chipTitle: LocalizedStringKey {
        switch self {
        case .all: return "全部"
        case .scope(let scope):
            switch scope {
            case .userAgent: return "用户级"
            case .systemAgent: return "全局"
            case .systemDaemon: return "Daemon"
            }
        }
    }
}
