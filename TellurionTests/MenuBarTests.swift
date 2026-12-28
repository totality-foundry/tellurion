import XCTest
@testable import Tellurion

private func job(_ label: String, exit: Int?, pid: Int? = nil, loaded: Bool = true) -> LaunchItem {
    LaunchItem(
        label: label, plistURL: URL(fileURLWithPath: "/tmp/\(label).plist"), scope: .userAgent,
        program: "/bin/echo", programArguments: [], calendarIntervals: [],
        startInterval: nil, watchPaths: [], runAtLoad: false, keepAlive: false,
        standardOutPath: nil, standardErrorPath: nil, workingDirectory: nil,
        isLoaded: loaded, pid: pid, lastExitCode: exit
    )
}

/// Reports one job. `kill` ends it with exit code 1, like a server that exits uncleanly when stopped.
private final class OneJobShell: ShellRunner, @unchecked Sendable {
    private let lock = NSLock()
    private var line = "42\t0\tj"
    func set(_ value: String) { lock.withLock { line = value } }
    func run(_ path: String, arguments: [String]) throws -> String {
        if arguments.first == "kill" { set("-\t1\tj") }
        return arguments.first == "list" ? "PID\tStatus\tLabel\n" + lock.withLock { line } + "\n" : ""
    }
}

@MainActor
final class MenuBarTests: XCTestCase {
    func test_lastRunFailed_ignoresDeliberateStops() {
        for code in [1, 78, 127, -6, -11] { XCTAssertTrue(job("j", exit: code).lastRunFailed, "\(code)") }
        for code in [0, -15, -9, -2, 143, 137, 130] { XCTAssertFalse(job("j", exit: code).lastRunFailed, "\(code)") }
        XCTAssertFalse(job("j", exit: nil).lastRunFailed)
        XCTAssertFalse(job("j", exit: 1, pid: 5).lastRunFailed)
        XCTAssertFalse(job("j", exit: 1, loaded: false).lastRunFailed)
    }

    func test_stoppingAJobIsNotAFailure_butItsNextCrashIs() async throws {
        let shell = OneJobShell()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let plists = PlistService(scopeDirectoryOverrides: [.userAgent: dir, .systemAgent: dir.appendingPathComponent("a"), .systemDaemon: dir.appendingPathComponent("d")])
        let store = AgentStore(plistService: plists, launchctlService: LaunchctlService(shell: shell))
        try store.saveRoot(["Label": "j", "Program": "/bin/echo"], to: dir.appendingPathComponent("j.plist"), scope: .userAgent, openedRoot: nil)
        XCTAssertEqual(store.items.first?.pid, 42)

        store.stop(store.items[0])
        for _ in 0..<200 where !store.pendingOperations.isEmpty { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(store.items[0].lastExitCode, 1)
        XCTAssertFalse(store.hasFailed(store.items[0]))

        shell.set("43\t1\tj")
        await store.refreshRuntimeStatus()
        shell.set("-\t1\tj")
        await store.refreshRuntimeStatus()
        XCTAssertTrue(store.hasFailed(store.items[0]))
    }

    func test_pollingSpeedsUpWhileAnyViewIsOpen() {
        let store = AgentStore(launchctlService: LaunchctlService(shell: OneJobShell()))
        XCTAssertEqual(store.pollingInterval, .seconds(30))
        store.setViewer(.window, active: true)
        store.setViewer(.menuBar, active: true)
        store.setViewer(.window, active: false)
        XCTAssertEqual(store.pollingInterval, .seconds(4))
        store.setViewer(.menuBar, active: false)
        XCTAssertEqual(store.pollingInterval, .seconds(30))
        store.stopStatusPolling()
    }

    func test_shortNamesDropOnlyTheSharedPrefix() {
        XCTAssertEqual(JobGroup.shortNames(for: ["a.b.ollama", "a.b.x.sync"]), ["a.b.ollama": "ollama", "a.b.x.sync": "x.sync"])
        XCTAssertEqual(JobGroup.shortNames(for: ["a.b", "a.b.c"]), ["a.b": "b", "a.b.c": "b.c"])
        XCTAssertEqual(JobGroup.shortNames(for: ["com.x.solo"]), ["com.x.solo": "com.x.solo"])
        // The same label can appear in two scopes.
        XCTAssertEqual(JobGroup.shortNames(for: ["a.b", "a.b"]), ["a.b": "a.b"])
    }

    func test_iconWatchesTheStartupGroup_orAllGroupsWhenNoneIsChosen() {
        let suite = "tellurion.tests.menubar"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let groups = JobGroupStore(defaults: defaults)
        let one = JobGroup(name: "1"), two = JobGroup(name: "2")
        groups.save(one)
        groups.save(two)
        XCTAssertEqual(groups.monitoredGroups, [one, two])
        groups.setStartupGroup(two.id)
        XCTAssertEqual(groups.monitoredGroups, [two])
    }

    func test_menuIconRendersAsATemplateImage() throws {
        let image = TellurionMenuIcon.image
        XCTAssertTrue(image.isTemplate)
        XCTAssertEqual(image.size, NSSize(width: 19, height: 18))
        let bitmap = try XCTUnwrap(NSBitmapImageRep(data: XCTUnwrap(image.tiffRepresentation)))
        let drawn = (0..<bitmap.pixelsWide).contains { x in
            (0..<bitmap.pixelsHigh).contains { y in (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.5 }
        }
        XCTAssertTrue(drawn)
    }
}
