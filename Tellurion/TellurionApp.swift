import AppKit
import SwiftUI

extension Notification.Name {
    static let showAbout = Notification.Name("showAbout")
}

@main
struct TellurionApp: App {
    static let mainWindowID = "main"

    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @ObservedObject private var store = AgentStore.shared
    @ObservedObject private var groups = JobGroupStore.shared
    @ObservedObject private var docker = DockerStore.shared

    var body: some Scene {
        Window("Tellurion", id: Self.mainWindowID) {
            ContentView(store: store)
                .frame(minWidth: 700, minHeight: 450)
                .onAppear { NSApp.setActivationPolicy(.regular) }
        }
        .windowStyle(.titleBar)
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(replacing: .newItem) { }
            CommandGroup(replacing: .appInfo) {
                Button("关于 Tellurion") {
                    NotificationCenter.default.post(name: .showAbout, object: nil)
                }
            }
            CommandGroup(replacing: .help) { }
        }

        MenuBarExtra {
            MenuBarView(store: store, groups: groups, docker: docker)
        } label: {
            MenuBarLabel(store: store, groups: groups, docker: docker)
        }
        .menuBarExtraStyle(.window)
    }
}

/// Keeps the app in the menu bar when its window closes, with a Dock icon only while it's open.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        AgentStore.shared.refresh()
        AgentStore.shared.startWatching()
        AgentStore.shared.onStatusPoll = { Task { await DockerStore.shared.refresh() } }
        AgentStore.shared.startStatusPolling()

        NotificationCenter.default.addObserver(
            self, selector: #selector(windowWillClose), name: NSWindow.willCloseNotification, object: nil
        )
        let launchedAtLogin = Self.launchedAtLogin
        Task {
            // Give SwiftUI time to open the window, if it's going to.
            try? await Task.sleep(for: .seconds(1))
            if launchedAtLogin { Self.mainWindows.forEach { $0.close() } }
            Self.hideDockIconIfNoWindow()
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    @objc private func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, Self.isMain(window) else { return }
        // Changing the policy during the close can leave the window on screen.
        DispatchQueue.main.async { Self.hideDockIconIfNoWindow() }
    }

    private static func hideDockIconIfNoWindow() {
        if !mainWindows.contains(where: { $0.isVisible || $0.isMiniaturized }) {
            NSApp.setActivationPolicy(.accessory)
        }
    }

    private static func isMain(_ window: NSWindow) -> Bool {
        window.identifier?.rawValue.hasPrefix(TellurionApp.mainWindowID) == true
    }

    private static var mainWindows: [NSWindow] { NSApp.windows.filter(isMain) }

    private static var launchedAtLogin: Bool {
        let event = NSAppleEventManager.shared().currentAppleEvent
        return event?.eventID == kAEOpenApplication
            && event?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    }
}
