import XCTest
@testable import Tellurion

private final class CommandRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [String] = []
    var commands: [String] { lock.withLock { recorded } }

    var privilege: PrivilegeService {
        PrivilegeService(execute: { [self] command in lock.withLock { recorded.append(command) }; return "" })
    }
}

/// Runs a recorded admin command unprivileged, with the system tools stubbed out, and
/// reports whether the injected payload executed.
private func payloadRuns(in command: String, marker: URL) throws -> Bool {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/sh")
    process.arguments = ["-c", "rm() { :; }; " + command.replacingOccurrences(of: "/bin/launchctl", with: "false")]
    try process.run()
    process.waitUntilExit()
    return FileManager.default.fileExists(atPath: marker.path)
}

private func makeItem(label: String, url: URL, scope: LaunchItem.Scope, pid: Int? = nil) -> LaunchItem {
    LaunchItem(
        label: label, plistURL: url, scope: scope,
        program: "/bin/echo", programArguments: [], calendarIntervals: [],
        startInterval: nil, watchPaths: [], runAtLoad: false, keepAlive: false,
        standardOutPath: nil, standardErrorPath: nil, workingDirectory: nil,
        isLoaded: true, pid: pid, lastExitCode: nil
    )
}

final class PrivilegedCommandTests: XCTestCase {
    private var tmpDir: URL!
    private var marker: URL!

    override func setUpWithError() throws {
        tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        marker = tmpDir.appendingPathComponent("pwned")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: tmpDir)
    }

    private var hostileText: String { "x; touch \(marker.path); '; touch \(marker.path); '" }

    func test_payloadCheck_detectsUnquotedInjection() throws {
        XCTAssertTrue(try payloadRuns(in: "/bin/launchctl kickstart \(hostileText)", marker: marker))
    }

    func test_launchctlCommands_doNotExecuteLabelOrPath() throws {
        let recorder = CommandRecorder()
        let service = LaunchctlService(privilege: recorder.privilege)
        let url = URL(fileURLWithPath: "/Library/LaunchDaemons/" + hostileText)
        try service.start(hostileText, scope: .systemDaemon)
        try service.stop(hostileText, scope: .systemDaemon)
        try service.bootstrap(url, scope: .systemDaemon)
        try service.bootout(url, scope: .systemDaemon)

        var item = makeItem(label: hostileText, url: url, scope: .systemDaemon)
        item.isDisabledByOverride = true
        for action in [JobAction.load, .unload, .reload, .enableAtLogin, .disableAtLogin] {
            _ = try service.perform(action, items: [item])
        }

        XCTAssertEqual(recorder.commands.count, 9)
        for command in recorder.commands {
            XCTAssertFalse(try payloadRuns(in: command, marker: marker), command)
        }
    }

    @MainActor
    func test_deleteCommands_doNotExecutePath() throws {
        let recorder = CommandRecorder()
        let url = URL(fileURLWithPath: "/Library/LaunchDaemons/" + hostileText)
        try PlistService().delete(
            makeItem(label: "x", url: url, scope: .systemDaemon),
            launchctl: LaunchctlService(), privilege: recorder.privilege
        )
        let store = AgentStore(
            plistService: PlistService(scopeDirectoryOverrides: [
                .userAgent: tmpDir, .systemAgent: tmpDir, .systemDaemon: tmpDir,
            ]),
            privilegeService: recorder.privilege
        )
        try store.deleteInvalid(InvalidPlist(url: url, scope: .systemDaemon))

        XCTAssertEqual(recorder.commands.count, 2)
        for command in recorder.commands {
            XCTAssertFalse(try payloadRuns(in: command, marker: marker), command)
        }
    }

    func test_stop_propagatesCancelledPrompt() {
        let service = LaunchctlService(privilege: PrivilegeService(execute: { _ in throw PrivilegeError.cancelled }))
        XCTAssertThrowsError(try service.stop("com.test", scope: .systemDaemon))
    }
}

final class LabelValidationTests: XCTestCase {
    private let dir = URL(fileURLWithPath: "/tmp/agents")

    func test_rejectsLabelsThatEscapeTheDirectory() {
        for label in ["", "../evil", "a/b", "/etc/evil", ".hidden", "..", "a\nb", "a\0b"] {
            XCTAssertThrowsError(try PlistService.plistURL(forLabel: label, in: dir), label)
        }
    }

    func test_acceptsOrdinaryLabels() throws {
        for label in ["com.example.job", "dev.3000.next-js", "My Backup Job", "备份"] {
            XCTAssertEqual(try PlistService.plistURL(forLabel: label, in: dir).lastPathComponent, "\(label).plist")
        }
    }

    @MainActor
    func test_import_rejectsTraversalLabel() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let agents = root.appendingPathComponent("agents")
        try FileManager.default.createDirectory(at: agents, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source.plist")
        let data = try PropertyListSerialization.data(
            fromPropertyList: ["Label": "../escaped", "Program": "/bin/echo"], format: .xml, options: 0)
        try data.write(to: source)

        let store = AgentStore(plistService: PlistService(scopeDirectoryOverrides: [.userAgent: agents]))
        XCTAssertThrowsError(try store.importPlist(from: source, scope: .userAgent, overwrite: true))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("escaped.plist").path))
    }
}

final class SystemStatusTests: XCTestCase {
    private static let printOutput = """
    system = {
    \ttype = system
    \tservices = {
    \t\t       0      0 \tus.zoom.ZoomDaemon
    \t\t   84716      - \tcom.adobe.ARMDC.Communicator
    \t\t   21843   (pe) \tcom.apple.kernelmanager_helper
    \t}

    \tendpoints = {
    \t\t0x176813    M   D   com.example.endpoint
    \t}
    }
    """

    func test_parseSystemServices() {
        let result = LaunchctlService.parseSystemServices(Self.printOutput)
        XCTAssertEqual(result.count, 3)
        XCTAssertEqual(result["com.adobe.ARMDC.Communicator"]?.pid, 84716)
        XCTAssertNil(result["us.zoom.ZoomDaemon"]?.pid)
        XCTAssertEqual(result["us.zoom.ZoomDaemon"]?.exitCode, 0)
    }

    @MainActor
    func test_daemonUsesSystemDomain_agentUsesGuiDomain() async {
        struct Shell: ShellRunner {
            func run(_ path: String, arguments: [String]) throws -> String {
                switch arguments {
                case ["list"]: return "PID\tStatus\tLabel\n5\t0\tshared\n"
                case ["print", "system"]: return "\tservices = {\n\t\t 9 - \tshared\n\t}\n"
                default: return ""
                }
            }
        }
        let store = AgentStore(launchctlService: LaunchctlService(shell: Shell()))
        let url = URL(fileURLWithPath: "/tmp/shared.plist")
        store.items = [
            makeItem(label: "shared", url: url, scope: .userAgent),
            makeItem(label: "shared", url: url, scope: .systemDaemon),
        ]
        await store.refreshRuntimeStatus()
        XCTAssertEqual(store.items.map(\.pid), [5, 9])
    }
}

final class ShellAndLogTests: XCTestCase {
    func test_shellRunner_handlesOutputLargerThanPipeBuffer() throws {
        let output = try DefaultShellRunner().run(
            "/bin/sh", arguments: ["-c", "head -c 300000 /dev/zero | tr '\\0' e >&2; head -c 300000 /dev/zero | tr '\\0' x"])
        XCTAssertEqual(output.count, 300_000)
    }

    func test_truncate_keepsFileAttachedToOpenWriter() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let fd = open(url.path, O_WRONLY | O_CREAT | O_APPEND, 0o600)
        defer { close(fd) }
        write(fd, "before", 6)
        try LogFile.truncate(atPath: url.path)
        write(fd, "after", 5)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "after")
    }
}
