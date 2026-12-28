import Foundation

@MainActor
final class AgentStore: ObservableObject {
    /// Used by both the window and the menu bar.
    static let shared = AgentStore()

    enum Viewer { case window, menuBar }

    @Published var items: [LaunchItem] = []
    @Published var invalidItems: [InvalidPlist] = []
    @Published var pendingOperations: [String: PendingOperation] = [:]

    let groups: JobGroupStore
    /// Runs alongside each status check, at the same pace.
    var onStatusPoll: (() -> Void)?
    private let plistService: PlistService
    private let launchctlService: LaunchctlService
    private let privilegeService: PrivilegeService
    private var directoryWatcher: DirectoryWatcher?
    private var statusGeneration: UInt64 = 0
    private var statusPollingTask: Task<Void, Never>?
    private var isStatusRefreshing = false
    private var activeViewers: Set<Viewer> = []
    /// Exit codes left behind by stopping a job here, so they don't count as failures.
    private var expectedExitCodes: [String: Int] = [:]

    init(plistService: PlistService = PlistService(),
         launchctlService: LaunchctlService = LaunchctlService(),
         privilegeService: PrivilegeService = PrivilegeService(),
         groups: JobGroupStore? = nil) {
        self.groups = groups ?? .shared
        self.plistService = plistService
        self.launchctlService = launchctlService
        self.privilegeService = privilegeService
    }

    func startWatching() {
        guard directoryWatcher == nil else { return }
        let paths = LaunchItem.Scope.allCases.map { plistService.directoryURL(for: $0) }
        let watcher = DirectoryWatcher { [weak self] in
            Task { @MainActor in self?.refresh() }
        }
        watcher.start(watching: paths)
        directoryWatcher = watcher
    }

    func stopWatching() {
        directoryWatcher?.stop()
        directoryWatcher = nil
    }

    /// Checks status every 4 seconds while someone is looking, otherwise every 30 seconds.
    func setViewer(_ viewer: Viewer, active: Bool) {
        let wasWatched = !activeViewers.isEmpty
        if active { activeViewers.insert(viewer) } else { activeViewers.remove(viewer) }
        guard wasWatched != !activeViewers.isEmpty || statusPollingTask == nil else { return }
        stopStatusPolling()
        startStatusPolling()
    }

    var pollingInterval: Duration { activeViewers.isEmpty ? .seconds(30) : .seconds(4) }

    func hasFailed(_ item: LaunchItem) -> Bool {
        item.lastRunFailed && expectedExitCodes[item.id] != item.lastExitCode
    }

    /// Idempotent: no-op if already polling. Refreshes right away, then at `pollingInterval`.
    func startStatusPolling() {
        guard statusPollingTask == nil else { return }
        statusPollingTask = Task { [weak self] in
            self?.onStatusPoll?()
            await self?.refreshRuntimeStatus()
            while !Task.isCancelled {
                guard let interval = self?.pollingInterval else { break }
                try? await Task.sleep(for: interval)
                guard !Task.isCancelled else { break }
                self?.onStatusPoll?()
                await self?.refreshRuntimeStatus()
            }
        }
    }

    func stopStatusPolling() {
        bumpStatusGeneration()
        statusPollingTask?.cancel()
        statusPollingTask = nil
    }

    /// Light refresh: `launchctl list` only — updates pid / exit / loaded. Does not rescan plists.
    func refreshRuntimeStatus() async {
        guard !isStatusRefreshing else { return }
        isStatusRefreshing = true
        defer { isStatusRefreshing = false }

        let generation = statusGeneration
        let service = launchctlService
        let includeSystem = items.contains { $0.scope == .systemDaemon }

        let result: Result<RuntimeStatuses, Error> = await Task.detached {
            Result { try RuntimeStatuses.load(from: service, includeSystem: includeSystem) }
        }.value

        guard !Task.isCancelled, generation == statusGeneration else { return }

        switch result {
        case .failure:
            return
        case .success(let statuses):
            applyRuntimeStatuses(statuses)
        }
    }

    func refresh() {
        bumpStatusGeneration()
        let (scanned, invalid) = plistService.scanAll()
        let includeSystem = scanned.contains { $0.scope == .systemDaemon }
        let statuses = RuntimeStatuses(
            gui: (try? launchctlService.listAll()) ?? [:],
            system: includeSystem ? (try? launchctlService.listSystem()) ?? [:] : [:]
        )
        let disabledLabels = fetchDisabledLabels()
        items = scanned.map { item in
            var copy = item
            if let s = statuses.status(for: item) {
                copy.isLoaded     = true
                copy.pid          = s.pid
                copy.lastExitCode = s.exitCode
            }
            copy.isDisabledByOverride = item.scope == .systemDaemon
                ? disabledLabels.system.contains(item.label) : disabledLabels.gui.contains(item.label)
            return copy
        }
        invalidItems = invalid
        forgetExpectedExits(for: items)
    }

    func bootstrap(_ item: LaunchItem, onError: @escaping (String) -> Void = { _ in }) {
        if item.isDisabledByOverride {
            load([item], onError: onError)
            return
        }
        bumpStatusGeneration()
        runPending(item.id, .loading, operationName: String(localized: "载入"), onError: onError) {
            try await self.runLaunchctl(scope: item.scope) {
                try self.launchctlService.bootstrap(item.plistURL, scope: item.scope)
            }
            await self.refresh()
        }
    }

    func bootout(_ item: LaunchItem, onError: @escaping (String) -> Void = { _ in }) {
        bumpStatusGeneration()
        runPending(item.id, .unloading, operationName: String(localized: "移除"), onError: onError) {
            try await self.runLaunchctl(scope: item.scope) {
                try self.launchctlService.bootout(item.plistURL, scope: item.scope)
            }
            await self.refresh()
        }
    }

    func start(_ item: LaunchItem, onError: @escaping (String) -> Void = { _ in }) {
        bumpStatusGeneration()
        runPending(item.id, .starting, operationName: String(localized: "启动"), onError: onError) {
            try await self.runLaunchctl(scope: item.scope) {
                try self.launchctlService.start(item.label, scope: item.scope)
            }
            await self.refresh()
            try? await Task.sleep(nanoseconds: 800_000_000)
            await self.refresh()
        }
    }

    func stop(_ item: LaunchItem, onError: @escaping (String) -> Void = { _ in }) {
        bumpStatusGeneration()
        runPending(item.id, .stopping, operationName: String(localized: "停止"), onError: onError) {
            try await self.runLaunchctl(scope: item.scope) {
                try self.launchctlService.stop(item.label, scope: item.scope)
            }
            await self.waitUntilStopped(item)
            if let stopped = self.items.first(where: { $0.id == item.id }), stopped.pid == nil {
                self.expectedExitCodes[item.id] = stopped.lastExitCode
            }
        }
    }

    // MARK: - Several jobs at once

    /// Loads every job in `jobs` that isn't loaded. Disabled jobs load but stay off at login.
    /// `then` runs once any password prompt has been accepted, and not at all if it's cancelled.
    func load(_ jobs: [LaunchItem], onError: @escaping (String) -> Void = { _ in }, then: @escaping () -> Void = {}) {
        perform(.load, on: jobs.filter { !$0.isLoaded }, .loading, failure: "Couldn't load", onError: onError, then: then)
    }

    func unload(_ jobs: [LaunchItem], onError: @escaping (String) -> Void = { _ in }, then: @escaping () -> Void = {}) {
        perform(.unload, on: jobs.filter(\.isLoaded), .unloading, failure: "Couldn't unload", onError: onError, then: then)
    }

    /// Changes what happens at the next login; running jobs are left alone.
    func setStartsAtLogin(_ starts: Bool, for jobs: [LaunchItem], onError: @escaping (String) -> Void = { _ in }) {
        perform(
            starts ? .enableAtLogin : .disableAtLogin,
            on: jobs.filter { $0.isDisabledByOverride == starts },
            .updating, failure: "Couldn't change the login setting for", onError: onError
        )
    }

    private func perform(
        _ action: JobAction,
        on jobs: [LaunchItem],
        _ operation: PendingOperation,
        failure: String,
        onError: @escaping (String) -> Void,
        then: @escaping () -> Void = {}
    ) {
        let jobs = jobs.filter { pendingOperations[$0.id] == nil }
        guard !jobs.isEmpty else {
            then()
            return
        }
        bumpStatusGeneration()
        for job in jobs { pendingOperations[job.id] = operation }

        Task {
            defer { for job in jobs { pendingOperations.removeValue(forKey: job.id) } }
            // Let the pending state draw before an admin prompt blocks the main thread.
            await Task.yield()
            var errors: [String] = []
            // System jobs first: cancelling the password prompt then cancels the whole action.
            for privileged in [true, false] {
                if !privileged { then() }
                let batch = jobs.filter { $0.scope.requiresPrivilege == privileged }
                guard !batch.isEmpty else { continue }
                do {
                    let service = launchctlService
                    let failures = privileged
                        ? try service.perform(action, items: batch)
                        : try await Task.detached { try service.perform(action, items: batch) }.value
                    errors += failures.sorted { $0.key < $1.key }.map { "\(batch[$0.key].label): \($0.value)" }
                } catch PrivilegeError.cancelled {
                    break
                } catch {
                    errors += batch.map { "\($0.label): \(error.localizedDescription)" }
                }
            }
            refresh()
            if !errors.isEmpty {
                onError("\(failure) \(errors.count) of \(jobs.count):\n\n" + errors.joined(separator: "\n"))
            }
        }
    }

    func save(_ item: LaunchItem) throws {
        try plistService.save(item, privilege: privilegeService)
        refresh()
    }

    /// Writes the plist and, if `replacing` is loaded, reloads it so the change takes effect.
    func saveRoot(
        _ root: [String: Any],
        to url: URL,
        scope: LaunchItem.Scope,
        openedRoot: [String: Any]?,
        replacing existing: LaunchItem? = nil,
        onReloadError: @escaping (String) -> Void = { _ in }
    ) throws {
        try saveAndReload(existing, newLabel: root["Label"] as? String, onReloadError) { followUp in
            try plistService.saveRoot(
                root, to: url, scope: scope, privilege: privilegeService,
                openedRoot: openedRoot, followUp: followUp
            )
        }
    }

    func saveRawXml(
        _ xml: String,
        to url: URL,
        scope: LaunchItem.Scope,
        replacing existing: LaunchItem? = nil,
        onReloadError: @escaping (String) -> Void = { _ in }
    ) throws {
        let label = (try? plistService.validateXml(xml).get())?["Label"] as? String
        try saveAndReload(existing, newLabel: label, onReloadError) { followUp in
            try plistService.saveRawXml(xml, to: url, scope: scope, privilege: privilegeService, followUp: followUp)
        }
    }

    /// `write` returns nil if the file didn't change, otherwise the output of the follow-up script.
    private func saveAndReload(
        _ existing: LaunchItem?,
        newLabel: String?,
        _ onError: @escaping (String) -> Void,
        write: (String?) throws -> String?
    ) throws {
        guard let existing else {
            _ = try write(nil)
            refresh()
            return
        }
        // The sheet's copy may be stale: the job can start or stop while it is open.
        let current = items.first { $0.id == existing.id } ?? existing
        var saved = current
        saved.label = newLabel ?? current.label

        let service = launchctlService
        let privileged = current.scope.requiresPrivilege
        // System jobs reload in the same admin prompt as the write.
        let followUp = current.isLoaded && privileged
            ? service.script(.reload, items: [saved], loadedLabel: current.label) : nil
        let output = try write(followUp)
        groups.replaceMember(current.ref, with: saved.ref)
        refresh()
        guard let output, current.isLoaded else { return }

        func report(_ detail: String) {
            onError("The file was saved, but \(saved.label) couldn't be reloaded:\n\n\(detail)")
        }
        if privileged {
            if let detail = JobScript.failures(in: output)[0] { report(detail) }
            return
        }
        pendingOperations[saved.id] = .reloading
        bumpStatusGeneration()
        Task {
            defer { pendingOperations.removeValue(forKey: saved.id) }
            do {
                let failures = try await Task.detached {
                    try service.perform(.reload, items: [saved], loadedLabel: current.label)
                }.value
                refresh()
                if let detail = failures[0] { report(detail) }
            } catch {
                refresh()
                report(error.localizedDescription)
            }
        }
    }

    func delete(_ item: LaunchItem) throws {
        try plistService.delete(item, launchctl: launchctlService, privilege: privilegeService)
        refresh()
    }

    func deleteInvalid(_ item: InvalidPlist) throws {
        if item.scope.requiresPrivilege {
            try privilegeService.run("rm \(ShellQuote.quote(item.url.path))")
        } else {
            try FileManager.default.removeItem(at: item.url)
        }
        refresh()
    }

    func cloneItem(_ item: LaunchItem, newLabel: String, scope: LaunchItem.Scope) throws {
        let dest = try plistService.plistURL(forLabel: newLabel, scope: scope)
        if FileManager.default.fileExists(atPath: dest.path) {
            throw PlistValidationError.invalidFormat(String(localized: "Label 已存在"))
        }
        _ = try plistService.clonePlist(
            from: item.plistURL,
            newLabel: newLabel,
            targetScope: scope,
            privilege: privilegeService
        )
        refresh()
    }

    func importPlist(from sourceURL: URL, scope: LaunchItem.Scope, overwrite: Bool) throws -> LaunchItem {
        let xml = try plistService.readXml(from: sourceURL)
        guard case .success(let dict) = plistService.validateXml(xml),
              let label = dict["Label"] as? String else {
            throw PlistValidationError.missingLabel
        }
        let dest = try plistService.plistURL(forLabel: label, scope: scope)
        if FileManager.default.fileExists(atPath: dest.path) && !overwrite {
            throw PlistValidationError.invalidFormat(String(localized: "文件已存在"))
        }
        try plistService.saveRawXml(xml, to: dest, scope: scope, privilege: privilegeService)
        refresh()
        guard let item = items.first(where: { $0.label == label && $0.scope == scope }) else {
            throw PlistValidationError.invalidFormat("Import succeeded but item not found")
        }
        return item
    }

    // MARK: - Private

    private func bumpStatusGeneration() {
        statusGeneration &+= 1
    }

    private func applyRuntimeStatuses(_ statuses: RuntimeStatuses) {
        let updated = items.map { item -> LaunchItem in
            var copy = item
            if let s = statuses.status(for: item) {
                copy.isLoaded = true
                copy.pid = s.pid
                copy.lastExitCode = s.exitCode
            } else {
                copy.isLoaded = false
                copy.pid = nil
                copy.lastExitCode = nil
            }
            return copy
        }
        forgetExpectedExits(for: updated)
        if updated != items {
            items = updated
        }
    }

    /// Once a job runs again, its next exit code is news.
    private func forgetExpectedExits(for items: [LaunchItem]) {
        for item in items where item.pid != nil { expectedExitCodes[item.id] = nil }
    }

    private func fetchDisabledLabels() -> (gui: Set<String>, system: Set<String>) {
        ((try? launchctlService.disabledLabels(domain: "gui/\(getuid())")) ?? [],
         (try? launchctlService.disabledLabels(domain: "system")) ?? [])
    }

    private func runPending(
        _ id: String,
        _ operation: PendingOperation,
        operationName: String,
        onError: @escaping (String) -> Void,
        work: @escaping () async throws -> Void
    ) {
        guard pendingOperations[id] == nil else { return }
        pendingOperations[id] = operation
        Task {
            defer { pendingOperations.removeValue(forKey: id) }
            do {
                try await work()
            } catch PrivilegeError.cancelled {
                // user dismissed admin dialog — no alert
            } catch let error as ShellError {
                onError(LaunchctlErrorFormatter.message(operation: operationName, detail: error.launchctlUserMessage))
            } catch {
                onError(LaunchctlErrorFormatter.message(operation: operationName, detail: error.localizedDescription))
            }
        }
    }

    private func runLaunchctl(
        scope: LaunchItem.Scope,
        _ block: @escaping @Sendable () throws -> Void
    ) async throws {
        if scope.requiresPrivilege {
            try await MainActor.run { try block() }
        } else {
            try await Task.detached { try block() }.value
        }
    }

    private func currentPID(of item: LaunchItem) -> Int? {
        items.first { $0.label == item.label && $0.scope == item.scope }?.pid
    }

    /// Poll until the original process is gone (max ~3s), then SIGKILL if needed.
    /// launchd may already have restarted a KeepAlive job under a new PID; leave that one alone.
    private func waitUntilStopped(_ item: LaunchItem) async {
        guard let originalPID = item.pid else {
            refresh()
            return
        }
        for _ in 0..<20 {
            refresh()
            if currentPID(of: item) != originalPID { return }
            try? await Task.sleep(nanoseconds: 150_000_000)
        }
        try? await runLaunchctl(scope: item.scope) {
            try self.launchctlService.stop(item.label, scope: item.scope, signal: "SIGKILL")
        }
        for _ in 0..<10 {
            refresh()
            if currentPID(of: item) != originalPID { return }
            try? await Task.sleep(nanoseconds: 150_000_000)
        }
    }
}

/// Job status per launchd domain, so an agent and a daemon sharing a label don't mix.
private struct RuntimeStatuses {
    var gui: [String: (pid: Int?, exitCode: Int?)]
    var system: [String: (pid: Int?, exitCode: Int?)]

    static func load(from service: LaunchctlService, includeSystem: Bool) throws -> RuntimeStatuses {
        RuntimeStatuses(
            gui: try service.listAll(),
            system: includeSystem ? try service.listSystem() : [:]
        )
    }

    func status(for item: LaunchItem) -> (pid: Int?, exitCode: Int?)? {
        item.scope == .systemDaemon ? system[item.label] : gui[item.label]
    }
}
