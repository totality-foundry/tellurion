import XCTest
@testable import Tellurion

/// Answers docker commands from canned containers and records everything else.
private final class FakeDocker: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [[String]] = []
    private var lines: [String] = []
    private var error: String?
    var onAction: (([String]) -> Void)?

    var actions: [[String]] { lock.withLock { recorded } }
    func set(_ value: [String]) { lock.withLock { lines = value } }
    func fail(_ message: String?) { lock.withLock { error = message } }

    var service: DockerService {
        DockerService(run: { [self] arguments in
            if arguments == ["context", "show"] { return "ctx\n" }
            if let error = lock.withLock({ error }) { throw ShellError.nonZeroExit(code: 1, output: error) }
            if arguments.contains("ps") { return lock.withLock { lines }.map { String($0.prefix(1)) }.joined(separator: "\n") }
            if arguments.contains("inspect") { return lock.withLock { lines }.joined(separator: "\n") }
            lock.withLock { recorded.append(arguments) }
            onAction?(arguments)
            return ""
        })
    }
}

private func line(
    _ id: String, _ name: String, state: String = "running", exit: Int = 0, oom: Bool = false, health: String = "",
    project: String = "<no value>", service: String = "<no value>", oneOff: String = "False", files: String = "<no value>"
) -> String {
    [id, "/\(name)", state, "\(exit)", "\(oom)", health, "no", project, service, oneOff, files, "/w", "<no value>"].joined(separator: "\t")
}

@MainActor
final class DockerGroupTests: XCTestCase {
    private let suite = "tellurion.tests.docker"
    private var defaults: UserDefaults!
    private var groups: JobGroupStore!
    private var fake: FakeDocker!
    private var store: DockerStore!
    private let web = DockerMember(context: "ctx", kind: .project, name: "web")

    override func setUp() {
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
        groups = JobGroupStore(defaults: defaults)
        fake = FakeDocker()
        store = DockerStore(service: fake.service, groups: groups)
    }

    override func tearDown() { defaults.removePersistentDomain(forName: suite) }

    private func waitUntilIdle() async throws {
        for _ in 0..<200 where !store.pending.isEmpty { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(store.pending.isEmpty)
    }

    // MARK: - Saved groups

    func test_groupsSavedBeforeDockerSupportStillLoad() throws {
        let id = UUID()
        let old = #"[{"id":"\#(id.uuidString)","name":"Ephemeris","members":[{"scope":"userAgent","label":"a"}]}]"#
        defaults.set(Data(old.utf8), forKey: "jobGroups")
        let group = try XCTUnwrap(JobGroupStore(defaults: defaults).group(id))
        XCTAssertEqual(group.members, [JobRef(scope: .userAgent, label: "a")])
        XCTAssertTrue(group.docker.isEmpty)
    }

    func test_dockerMembersPersist() {
        let group = JobGroup(name: "g", docker: [web])
        groups.save(group)
        XCTAssertEqual(JobGroupStore(defaults: defaults).groups, [group])
    }

    // MARK: - Status

    func test_failureRules() {
        func failed(_ line: String) -> Bool { DockerService.parse(line)[0].failed }
        XCTAssertTrue(failed(line("1", "a", state: "exited", exit: 1)))
        XCTAssertTrue(failed(line("1", "a", state: "restarting", exit: 1)))
        XCTAssertTrue(failed(line("1", "a", state: "exited", exit: 137, oom: true)))
        XCTAssertTrue(failed(line("1", "a", health: "unhealthy")))
        XCTAssertFalse(failed(line("1", "a", state: "exited", exit: 0, health: "unhealthy")))
        XCTAssertFalse(failed(line("1", "a", state: "exited", exit: 143)))
        XCTAssertFalse(failed(line("1", "a", state: "created")))
    }

    func test_projectWithFinishedMigrationCountsAsLoaded() async {
        groups.save(JobGroup(name: "g", docker: [web]))
        fake.set([
            line("1", "web-app-1", project: "web", service: "app"),
            line("2", "web-migrate-1", state: "exited", project: "web", service: "migrate"),
            line("3", "web-run-x", state: "exited", exit: 1, project: "web", service: "app", oneOff: "True"),
        ])
        await store.refresh()
        XCTAssertTrue(store.isLoaded(web))
        XCTAssertFalse(store.hasFailed(web))
        XCTAssertEqual(store.statusText(web), "1 of 2 running")
    }

    func test_dockerNotRunningIsNotAFailure() async {
        groups.save(JobGroup(name: "g", docker: [web]))
        fake.fail("Cannot connect to the Docker daemon")
        await store.refresh()
        XCTAssertEqual(store.status(of: web), .unavailable)
        XCTAssertFalse(store.hasFailed(web))
        XCTAssertFalse(store.canLoad(web))
    }

    func test_nothingIsQueriedWhenNoGroupUsesDocker() async {
        await store.refresh()
        XCTAssertTrue(store.containers.isEmpty)
    }

    func test_availableListsProjectsThenSingleContainers() async {
        fake.set([line("1", "solo"), line("2", "web-app-1", project: "web", service: "app", files: "/w/a.yml,/w/b.yml")])
        await store.refresh(includeCurrent: true)
        XCTAssertEqual(store.available.map(\.id), ["ctx/project/web", "ctx/container/solo"])
        XCTAssertEqual(store.available[0].configFiles, ["/w/a.yml", "/w/b.yml"])
    }

    // MARK: - Actions

    func test_loadUsesComposeFilesWhenPresent_andUnloadNeverRemoves() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).yml")
        try Data().write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        var member = web
        member.workingDirectory = "/w"
        member.environmentFiles = ["/w/.env"]
        member.configFiles = [file.path]
        try fake.service.load(member)
        member.configFiles = ["/missing.yml"]
        try fake.service.load(member)
        try fake.service.unload(member)
        try fake.service.unload(DockerMember(context: "ctx", kind: .container, name: "solo"))
        XCTAssertEqual(fake.actions, [
            ["--context", "ctx", "compose", "-p", "web", "--project-directory", "/w", "--env-file", "/w/.env", "-f", file.path, "up", "-d"],
            ["--context", "ctx", "compose", "-p", "web", "start"],
            ["--context", "ctx", "compose", "-p", "web", "stop"],
            ["--context", "ctx", "stop", "solo"],
        ])
    }

    func test_exitCodeFromUnloadingIsNotAFailure_butALaterCrashIs() async throws {
        groups.save(JobGroup(name: "g", docker: [web]))
        let running = line("1", "web-app-1", project: "web", service: "app")
        let exited = line("1", "web-app-1", state: "exited", exit: 1, project: "web", service: "app")
        fake.set([running])
        await store.refresh()
        fake.onAction = { [fake] _ in fake?.set([exited]) }
        store.unload([web]) { XCTFail($0) }
        try await waitUntilIdle()
        XCTAssertFalse(store.isRunning(web))
        XCTAssertFalse(store.hasFailed(web))

        fake.set([running])
        await store.refresh()
        fake.set([exited])
        await store.refresh()
        XCTAssertTrue(store.hasFailed(web))
    }

    func test_cancelledPasswordPromptAlsoSkipsDocker() async throws {
        let daemon = LaunchItem(
            label: "d", plistURL: URL(fileURLWithPath: "/tmp/d.plist"), scope: .systemDaemon,
            program: "/bin/echo", programArguments: [], calendarIntervals: [], startInterval: nil, watchPaths: [],
            runAtLoad: false, keepAlive: false, standardOutPath: nil, standardErrorPath: nil, workingDirectory: nil, isLoaded: false
        )
        struct Quiet: ShellRunner { func run(_ path: String, arguments: [String]) throws -> String { "" } }
        for cancelled in [true, false] {
            let admin = PrivilegeService(execute: { _ in if cancelled { throw PrivilegeError.cancelled }; return "" })
            let jobs = AgentStore(launchctlService: LaunchctlService(shell: Quiet(), privilege: admin), privilegeService: admin, groups: groups)
            var ran = false
            jobs.load([daemon], then: { ran = true })
            for _ in 0..<200 where !jobs.pendingOperations.isEmpty { try await Task.sleep(nanoseconds: 10_000_000) }
            XCTAssertEqual(ran, !cancelled)
        }
    }
}
