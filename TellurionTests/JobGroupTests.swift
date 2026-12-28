import XCTest
@testable import Tellurion

private func job(
    _ label: String, _ scope: LaunchItem.Scope = .userAgent,
    loaded: Bool = false, disabled: Bool = false
) -> LaunchItem {
    LaunchItem(
        label: label, plistURL: URL(fileURLWithPath: "/tmp/\(label).plist"), scope: scope,
        program: "/bin/echo", programArguments: [], calendarIntervals: [],
        startInterval: nil, watchPaths: [], runAtLoad: false, keepAlive: false,
        standardOutPath: nil, standardErrorPath: nil, workingDirectory: nil,
        isLoaded: loaded, isDisabledByOverride: disabled, pid: nil, lastExitCode: nil
    )
}

/// Runs a script with `ctl` replaced by a stub that logs its arguments. Returns (log, output).
private func dryRun(_ script: String, stub: String = "return 0") throws -> (log: [String], output: String) {
    let log = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try Data().write(to: log)
    defer { try? FileManager.default.removeItem(at: log) }
    let real = #"ctl() { /bin/launchctl "$@"; }"#
    XCTAssertTrue(script.contains(real))
    let stubbed = script.replacingOccurrences(
        of: real, with: "ctl() { echo \"$*\" >> \(ShellQuote.quote(log.path)); \(stub); }"
    )
    let output = try DefaultShellRunner().run("/bin/sh", arguments: ["-c", stubbed])
    let lines = try String(contentsOf: log, encoding: .utf8).split(separator: "\n").map(String.init)
    return (lines, output)
}

@MainActor
final class JobGroupStoreTests: XCTestCase {
    private var defaults: UserDefaults!
    private let suite = "tellurion.tests.groups"

    override func setUp() {
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
    }

    func test_groupsAndStartupGroupPersist() {
        let store = JobGroupStore(defaults: defaults)
        let group = JobGroup(name: "Homelab", members: [job("a").ref, job("a", .systemDaemon).ref])
        store.save(group)
        store.setStartupGroup(group.id)

        let reopened = JobGroupStore(defaults: defaults)
        XCTAssertEqual(reopened.groups, [group])
        XCTAssertEqual(reopened.startupGroupID, group.id)

        reopened.delete(group.id)
        let afterDelete = JobGroupStore(defaults: defaults)
        XCTAssertTrue(afterDelete.groups.isEmpty)
        XCTAssertNil(afterDelete.startupGroupID)
    }

    func test_membershipDistinguishesScopeAndReportsMissingJobs() {
        let group = JobGroup(name: "g", members: [job("a").ref, job("gone").ref])
        let items = [job("a"), job("a", .systemDaemon), job("b")]
        XCTAssertEqual(group.jobs(in: items), [items[0]])
        XCTAssertEqual(group.missingMembers(in: items), [job("gone").ref])
    }

    func test_replaceMember_updatesOnlyGroupsThatHadIt() {
        let store = JobGroupStore(defaults: defaults)
        let with = JobGroup(name: "with", members: [job("old").ref])
        let without = JobGroup(name: "without", members: [job("x").ref])
        store.save(with)
        store.save(without)
        store.replaceMember(job("old").ref, with: job("new").ref)
        XCTAssertEqual(store.group(with.id)?.members, [job("new").ref])
        XCTAssertEqual(store.group(without.id)?.members, [job("x").ref])
    }
}

final class JobScriptTests: XCTestCase {
    private let gui = "gui/\(getuid())"

    func test_load_enablesDisabledJobOnlyForTheLoad() throws {
        let script = LaunchctlService().script(.load, items: [job("on"), job("off", disabled: true)])
        let (log, output) = try dryRun(script)
        XCTAssertEqual(log, [
            "bootstrap \(gui) /tmp/on.plist",
            "enable \(gui)/off", "bootstrap \(gui) /tmp/off.plist", "disable \(gui)/off",
        ])
        XCTAssertTrue(JobScript.failures(in: output).isEmpty)
    }

    func test_failingJobIsReportedAndOthersStillRun() throws {
        let script = LaunchctlService().script(.load, items: [job("bad", disabled: true), job("good")])
        let (log, output) = try dryRun(
            script, stub: #"case "$*" in *bad.plist) printf 'no\ngood\n' >&2; return 5;; esac"#
        )
        XCTAssertEqual(JobScript.failures(in: output), [0: "no good"])
        XCTAssertTrue(log.contains("disable \(gui)/bad"))
        XCTAssertTrue(log.contains("bootstrap \(gui) /tmp/good.plist"))
    }

    func test_reload_unloadsTheOldLabel() throws {
        let script = LaunchctlService().script(.reload, items: [job("new")], loadedLabel: "old")
        let (log, _) = try dryRun(script, stub: #"[ "$1" != print ]"#)
        XCTAssertEqual(log, ["bootout \(gui)/old", "print \(gui)/old", "bootstrap \(gui) /tmp/new.plist"])
    }

    func test_scriptSurvivesAppleScriptEscaping() throws {
        let script = LaunchctlService().script(.load, items: [job("it's \"q\" \\ x")])
            .replacingOccurrences(of: "/bin/launchctl", with: "false")
        var error: NSDictionary?
        let result = NSAppleScript(source: PrivilegeService.appleScript(for: script))?.executeAndReturnError(&error)
        XCTAssertNil(error)
        XCTAssertNotNil(JobScript.failures(in: result?.stringValue ?? "")[0])
    }

    func test_disabledLabels_ignoresLabelsContainingTheWord() {
        let output = "\t\"com.x.disabled\" => enabled\n\t\"com.x.job\" => disabled\n"
        XCTAssertEqual(LaunchctlService.parseDisabledLabels(output), ["com.x.job"])
    }
}

@MainActor
final class GroupActionTests: XCTestCase {
    private final class Log: @unchecked Sendable {
        private let lock = NSLock()
        private var entries: [String] = []
        func add(_ entry: String) { lock.withLock { entries.append(entry) } }
        var all: [String] { lock.withLock { entries } }
    }

    private struct Shell: ShellRunner {
        let log: Log
        func run(_ path: String, arguments: [String]) throws -> String {
            if path == "/bin/sh" { log.add("user") }
            return ""
        }
    }

    private func makeStore(_ log: Log, admin: @escaping @Sendable (String) throws -> String) -> AgentStore {
        let empty = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        return AgentStore(
            plistService: PlistService(scopeDirectoryOverrides: [
                .userAgent: empty, .systemAgent: empty, .systemDaemon: empty,
            ]),
            launchctlService: LaunchctlService(shell: Shell(log: log), privilege: PrivilegeService(execute: admin)),
            // Without this, saving a system job here would raise a real password prompt.
            privilegeService: PrivilegeService(execute: admin),
            groups: JobGroupStore(defaults: UserDefaults(suiteName: "tellurion.tests.actions")!)
        )
    }

    private func waitUntilIdle(_ store: AgentStore) async throws {
        for _ in 0..<200 where !store.pendingOperations.isEmpty {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(store.pendingOperations.isEmpty)
    }

    private let mixed = [job("u"), job("s1", .systemDaemon), job("s2", .systemAgent)]

    func test_systemJobsShareOnePrompt() async throws {
        let log = Log()
        let store = makeStore(log) { _ in log.add("admin"); return "" }
        store.load(mixed)
        XCTAssertEqual(store.pendingOperations.count, 3)
        try await waitUntilIdle(store)
        XCTAssertEqual(log.all, ["admin", "user"])
    }

    func test_cancellingThePromptChangesNothing() async throws {
        let log = Log()
        let store = makeStore(log) { _ in throw PrivilegeError.cancelled }
        var message: String?
        store.load(mixed) { message = $0 }
        try await waitUntilIdle(store)
        XCTAssertEqual(log.all, [])
        XCTAssertNil(message)
    }

    func test_failuresNameTheJob() async throws {
        let log = Log()
        let store = makeStore(log) { _ in "TELLURION_FAIL 1 broken\r" }
        var message: String?
        store.load(mixed) { message = $0 }
        try await waitUntilIdle(store)
        XCTAssertEqual(message, "Couldn't load 1 of 3:\n\ns2: broken")
    }

    func test_onlyJobsThatNeedChangingAreTouched() async throws {
        let log = Log()
        let store = makeStore(log) { _ in "" }
        store.load([job("a", loaded: true)])
        store.unload([job("a")])
        store.setStartsAtLogin(true, for: [job("a")])
        XCTAssertTrue(store.pendingOperations.isEmpty)
        XCTAssertEqual(log.all, [])
    }

    // MARK: - Saving reloads

    func test_savingLoadedSystemJob_reloadsInTheSamePrompt() throws {
        let log = Log()
        let store = makeStore(log) { log.add($0); return "TELLURION_FAIL 0 broken" }
        var message: String?
        try store.saveRoot(
            ["Label": "s"], to: URL(fileURLWithPath: "/Library/LaunchDaemons/s.plist"), scope: .systemDaemon,
            openedRoot: [:], replacing: job("s", .systemDaemon, loaded: true)
        ) { message = $0 }
        XCTAssertEqual(log.all.count, 1)
        XCTAssertTrue(log.all[0].hasPrefix("mv "))
        XCTAssertTrue(log.all[0].contains("load 0 'system' '/tmp/s.plist'"), log.all[0])
        XCTAssertEqual(message?.contains("broken"), true)
    }

    func test_savingUserJob_reloadsOnlyWhenLoadedAndChanged() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).plist")
        let log = Log()
        let store = makeStore(log) { _ in "" }
        func save(opened: [String: Any], loaded: Bool) async throws {
            try store.saveRoot(["Label": "u"], to: url, scope: .userAgent, openedRoot: opened, replacing: job("u", loaded: loaded))
            try await waitUntilIdle(store)
        }
        try await save(opened: ["Label": "u"], loaded: true)
        try await save(opened: [:], loaded: false)
        XCTAssertEqual(log.all, [])
        try await save(opened: [:], loaded: true)
        XCTAssertEqual(log.all, ["user"])
    }
}
