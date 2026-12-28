//
//  ContentView.swift
//  Tellurion
//
//  Created by Shi-Cheng Ma on 2026/4/22.
//

import AppKit
import SwiftUI

struct ContentView: View {
    @ObservedObject var store: AgentStore
    @ObservedObject private var groups = JobGroupStore.shared
    @ObservedObject private var docker = DockerStore.shared
    @StateObject private var serviceStore = ServiceStore()
    @Environment(\.scenePhase) private var scenePhase
    @State private var selection = JobGroupStore.shared.startupGroupID.map(SidebarSelection.group) ?? SidebarSelection?.some(.agents)
    @State private var showingNewAgent = false
    @State private var showingNewFromXml = false
    @State private var newAgentScope: LaunchItem.Scope = .userAgent
    @State private var serviceLaunchDraft: LaunchAgentDraft?
    @State private var searchText = ""
    @State private var errorMessage: String?
    @State private var showAbout = false

    private var isAgentsView: Bool {
        selection != .services
    }

    var body: some View {
        NavigationSplitView {
            SidebarView(
                selection: $selection,
                store: store,
                groups: groups,
                docker: docker
            )
        } detail: {
            detailView
        }
        .modifier(ConditionalSearchable(
            isEnabled: isAgentsView,
            text: $searchText,
            prompt: "搜索 Label 或路径"
        ))
        .onAppear { syncScanning() }
        .onDisappear {
            store.setViewer(.window, active: false)
            serviceStore.stopPolling()
        }
        .onChange(of: scenePhase) { _, phase in
            syncScanning(active: phase == .active)
        }
        .onChange(of: selection) { _, newSelection in
            searchText = ""
            syncAgentStatusPolling(active: scenePhase == .active)
            if newSelection == .services { serviceStore.refreshNow() }
        }
        .sheet(isPresented: $showAbout) {
            AboutView()
        }
        .onReceive(NotificationCenter.default.publisher(for: .showAbout)) { _ in
            showAbout = true
        }
        .sheet(isPresented: $showingNewAgent) {
            EditAgentSheet(
                existingItem: nil,
                defaultScope: newAgentScope,
                store: store
            )
        }
        .sheet(isPresented: $showingNewFromXml) {
            EditAgentSheet(
                existingItem: nil,
                defaultScope: newAgentScope,
                store: store,
                initialXml: newAgentInitialXml
            )
        }
        .sheet(item: $serviceLaunchDraft) { draft in
            EditAgentSheet(
                existingItem: nil,
                defaultScope: .userAgent,
                store: store,
                draft: draft
            )
        }
        .alert("错误", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("确定") { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private var newAgentInitialXml: String {
        if let clip = NSPasteboard.general.string(forType: .string),
           clip.contains("<plist") {
            return clip
        }
        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict>
            <key>Label</key><string>com.example.myagent</string>
            <key>ProgramArguments</key>
            <array><string>/path/to/program</string></array>
            <key>RunAtLoad</key><true/>
        </dict></plist>
        """
    }

    @ViewBuilder
    private var detailView: some View {
        switch selection {
        case .services:
            ServicesListView(
                store: serviceStore,
                errorMessage: $errorMessage,
                onCreateLaunchAgent: { draft in serviceLaunchDraft = draft }
            )
        case .agents, .group, .none:
            AgentListView(
                store: store,
                groups: groups,
                docker: docker,
                group: selectedGroup,
                searchText: searchText,
                newAgentScope: $newAgentScope,
                showingNewAgent: $showingNewAgent,
                showingNewFromXml: $showingNewFromXml,
                errorMessage: $errorMessage
            )
            .id(selection)
        }
    }

    private var selectedGroup: JobGroup? {
        guard case .group(let id) = selection else { return nil }
        return groups.group(id)
    }

    private func syncScanning(active: Bool = true) {
        store.refresh()
        syncAgentStatusPolling(active: active)

        if active {
            serviceStore.startPolling(isActive: true)
        } else {
            serviceStore.stopPolling()
        }
    }

    /// Agents list visible + app active → frequent status polling; otherwise occasional.
    private func syncAgentStatusPolling(active: Bool) {
        store.setViewer(.window, active: isAgentsView && active)
    }
}

/// Applies `.searchable` when listing launchd agents.
private struct ConditionalSearchable: ViewModifier {
    let isEnabled: Bool
    @Binding var text: String
    let prompt: LocalizedStringKey

    func body(content: Content) -> some View {
        if isEnabled {
            content.searchable(text: $text, prompt: prompt)
        } else {
            content
        }
    }
}
