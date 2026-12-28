import Foundation

enum DockerStatus: Equatable {
    /// Docker for this context isn't running or can't be reached.
    case unavailable
    case unknown
    /// A project with no containers yet, or a container that no longer exists.
    case notCreated
    case containers([DockerContainer])
}

@MainActor
final class DockerStore: ObservableObject {
    static let shared = DockerStore()

    /// Containers per context; nil means Docker couldn't be reached.
    @Published private(set) var containers: [String: [DockerContainer]?] = [:]
    @Published private(set) var pending: [String: PendingOperation] = [:]
    @Published private(set) var currentContext: String?

    private let service: DockerService
    private let groups: JobGroupStore
    private var isRefreshing = false
    /// Exit codes left by stopping something here, by container id, so they don't count as failures.
    private var expectedExitCodes: [String: Int] = [:]

    init(service: DockerService = DockerService(), groups: JobGroupStore? = nil) {
        self.service = service
        self.groups = groups ?? .shared
    }

    // MARK: - Status

    /// Does nothing unless a group uses Docker, or `includeCurrent` asks for everything available.
    func refresh(includeCurrent: Bool = false) async {
        var contexts = Set(groups.groups.flatMap(\.docker).map(\.context))
        guard !isRefreshing, includeCurrent || !contexts.isEmpty else { return }
        isRefreshing = true
        defer { isRefreshing = false }

        let service = service
        if includeCurrent, let current = try? await Task.detached(operation: { try service.currentContext() }).value {
            currentContext = current
            contexts.insert(current)
        }
        for context in contexts.sorted() {
            let result = await Task.detached { Result { try service.containers(context: context) } }.value
            apply(try? result.get(), context: context)
        }
    }

    private func apply(_ latest: [DockerContainer]?, context: String) {
        for container in latest ?? [] where container.isRunning { expectedExitCodes[container.id] = nil }
        if containers[context] != .some(latest) { containers[context] = .some(latest) }
    }

    func status(of member: DockerMember) -> DockerStatus {
        guard let known = containers[member.context] else { return .unknown }
        guard let all = known else { return .unavailable }
        let own = all.filter {
            member.kind == .container ? $0.name == member.name : $0.project == member.name && !$0.isOneOff
        }
        return own.isEmpty ? .notCreated : .containers(own.sorted { $0.label < $1.label })
    }

    private func ownContainers(_ member: DockerMember) -> [DockerContainer] {
        if case .containers(let own) = status(of: member) { return own }
        return []
    }

    func isRunning(_ member: DockerMember) -> Bool {
        ownContainers(member).contains(where: \.isRunning)
    }

    /// Something is running, and whatever isn't has finished normally.
    func isLoaded(_ member: DockerMember) -> Bool {
        let own = ownContainers(member)
        return own.contains(where: \.isRunning) && own.allSatisfy { $0.isRunning || ($0.state == "exited" && $0.exitCode == 0) }
    }

    func hasFailed(_ container: DockerContainer) -> Bool {
        container.failed && (container.isRunning || expectedExitCodes[container.id] != container.exitCode)
    }

    func hasFailed(_ member: DockerMember) -> Bool {
        ownContainers(member).contains(where: hasFailed)
    }

    func canLoad(_ member: DockerMember) -> Bool {
        switch status(of: member) {
        case .unavailable, .unknown: return false
        case .notCreated: return member.kind == .project && !member.configFiles.isEmpty
        case .containers: return !isLoaded(member)
        }
    }

    func statusText(_ member: DockerMember) -> String {
        switch status(of: member) {
        case .unavailable: return "Docker isn't running"
        case .unknown: return "Checking…"
        case .notCreated: return member.kind == .project ? "Not created" : "Container not found"
        case .containers(let own):
            if member.kind == .container { return own[0].statusText }
            let failed = own.filter(hasFailed).count
            let running = "\(own.filter(\.isRunning).count) of \(own.count) running"
            return failed > 0 ? "\(running), \(failed) failed" : running
        }
    }

    // MARK: - Choosing members

    /// Everything Docker currently knows about, as possible group members.
    var available: [DockerMember] {
        containers.sorted { $0.key < $1.key }.flatMap { context, containers -> [DockerMember] in
            let all = (containers ?? []).filter { !$0.isOneOff }
            let projects = Dictionary(grouping: all.filter { $0.project != nil }, by: { $0.project ?? "" })
                .sorted { $0.key < $1.key }
                .map { Self.projectMember($0.key, context: context, from: $0.value[0]) }
            let singles = all.filter { $0.project == nil }.sorted { $0.name < $1.name }
                .map { DockerMember(context: context, kind: .container, name: $0.name) }
            return projects + singles
        }
    }

    private static func projectMember(_ name: String, context: String, from container: DockerContainer) -> DockerMember {
        DockerMember(
            context: context, kind: .project, name: name, configFiles: container.configFiles,
            workingDirectory: container.workingDirectory, environmentFiles: container.environmentFiles
        )
    }

    func project(at url: URL) async throws -> DockerMember {
        let service = service
        return try await Task.detached {
            try service.project(at: url, context: service.currentContext())
        }.value
    }

    // MARK: - Actions

    func load(_ members: [DockerMember], onError: @escaping (String) -> Void) {
        perform(members.filter(canLoad), .loading, failure: "Couldn't load", onError: onError) { try $0.load($1) }
    }

    func unload(_ members: [DockerMember], onError: @escaping (String) -> Void) {
        perform(members.filter(isRunning), .unloading, failure: "Couldn't unload", onError: onError) { try $0.unload($1) }
    }

    private func perform(
        _ members: [DockerMember],
        _ operation: PendingOperation,
        failure: String,
        onError: @escaping (String) -> Void,
        action: @escaping @Sendable (DockerService, DockerMember) throws -> Void
    ) {
        let members = members.filter { pending[$0.id] == nil }
        guard !members.isEmpty else { return }
        for member in members { pending[member.id] = operation }
        let service = service
        Task {
            for member in members {
                // Prefer the paths Docker reports now, in case the project has moved.
                var target = member
                if member.kind == .project, let own = ownContainers(member).first, !own.configFiles.isEmpty {
                    target = Self.projectMember(member.name, context: member.context, from: own)
                }
                let request = target
                let result = await Task.detached { Result { try action(service, request) } }.value
                if let latest = await Task.detached(operation: { try? service.containers(context: request.context) }).value {
                    apply(latest, context: request.context)
                    if operation == .unloading {
                        for container in ownContainers(member) where !container.isRunning {
                            expectedExitCodes[container.id] = container.exitCode
                        }
                        objectWillChange.send()
                    }
                }
                pending[member.id] = nil
                if case .failure(let error) = result {
                    let detail = error.localizedDescription.split(whereSeparator: \.isNewline).suffix(4).joined(separator: "\n")
                    onError("\(failure) \(member.name):\n\n\(detail)")
                }
            }
        }
    }
}
