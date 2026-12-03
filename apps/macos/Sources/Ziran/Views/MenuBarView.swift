// WHY: Implements the macOS MenuBarExtra companion matching design/ziran-macos/boards/Mac-MenuBar.dc.html.
// WHAT: Shows active approvals (allow/deny in place), working threads, finished threads, and quick Open/New/Quit actions.
// WHERE: Views/MenuBarView.swift — hosted in ZiranApp's MenuBarExtra(.window).
// INVARIANTS: Approving/denying from the menu bar never steals focus or cancels work; uses paper/ink tokens only.

import AppKit
import SwiftUI

public struct MenuBarView: View {
    @Bindable var appState: AppState
    @Environment(\.openWindow) private var openWindow
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(appState: AppState) {
        self.appState = appState
    }

    private var waitingSessions: [SessionSummary] {
        appState.visibleSessions.filter { appState.visualState(for: $0) == .waitingForYou }
    }

    private var workingSessions: [SessionSummary] {
        appState.visibleSessions.filter { appState.visualState(for: $0) == .working }
    }

    private var finishedSessions: [SessionSummary] {
        Array(appState.visibleSessions.filter { appState.visualState(for: $0) == .finished }.prefix(3))
    }

    public var body: some View {
        ZStack {
            ZiranColor.panel.ignoresSafeArea()

            VStack(alignment: .leading, spacing: 12) {
                headerRow
                Divider().overlay(ZiranColor.line)

                if appState.visibleSessions.isEmpty {
                    Text(appState.connectionStatus.isConnected ? "No threads yet." : appState.connectionStatus.statusText)
                        .font(ZiranFont.status)
                        .foregroundStyle(ZiranColor.ink3)
                        .padding(.vertical, 8)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 10) {
                            if !waitingSessions.isEmpty {
                                sectionHeader("waiting for you")
                                ForEach(waitingSessions) { sess in
                                    waitingCard(sess)
                                }
                            }
                            if !workingSessions.isEmpty {
                                sectionHeader("working")
                                ForEach(workingSessions) { sess in
                                    compactRow(sess, state: .working)
                                }
                            }
                            if !finishedSessions.isEmpty {
                                sectionHeader("finished")
                                ForEach(finishedSessions) { sess in
                                    compactRow(sess, state: .finished)
                                }
                            }
                        }
                    }
                    .frame(maxHeight: 340)
                }

                Divider().overlay(ZiranColor.line)
                footerActions
            }
            .padding(14)
            .animation(ZiranMotion.ease(ZiranMotion.controlDuration, reducedMotion: reduceMotion), value: waitingSessions.map(\.id))
            .animation(ZiranMotion.ease(ZiranMotion.controlDuration, reducedMotion: reduceMotion), value: workingSessions.map(\.id))
        }
        .frame(width: 340)
        .preferredColorScheme(appState.settings.appearance.colorScheme)
    }

    private var headerRow: some View {
        HStack {
            ConnectionStatusDot(status: appState.connectionStatus)
            Text(appState.serverName)
                .font(ZiranFont.metadata)
                .foregroundStyle(ZiranColor.ink)
            Spacer()
            Text(summaryText)
                .font(ZiranFont.status)
                .foregroundStyle(ZiranColor.ink3)
        }
    }

    private var summaryText: String {
        var parts: [String] = []
        if !workingSessions.isEmpty { parts.append("\(workingSessions.count) at work") }
        if !waitingSessions.isEmpty { parts.append("\(waitingSessions.count) waiting") }
        return parts.isEmpty ? "quiet" : parts.joined(separator: ", ")
    }

    private func sectionHeader(_ text: String) -> some View {
        Text(text)
            .font(ZiranFont.status)
            .foregroundStyle(ZiranColor.ink3)
    }

    private func waitingCard(_ sess: SessionSummary) -> some View {
        let tr = appState.threads[sess.id]
        let prompt = tr?.pendingPermissions.first
        let kind = AgentKind.resolve(label: sess.agentLabel, fallbackID: sess.id)

        return VStack(alignment: .leading, spacing: 8) {
            Button {
                NSApp.activate(ignoringOtherApps: true)
                openWindow(id: "main")
                Task { await appState.openSession(sess.id) }
            } label: {
                HStack(spacing: 8) {
                    SealView(kind: kind, size: 22)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(sess.title ?? sess.id)
                            .font(ZiranFont.navigation)
                            .foregroundStyle(ZiranColor.ink)
                            .lineLimit(1)
                        Text(prompt != nil ? "asks to run a command" : "waiting for you")
                            .font(ZiranFont.status)
                            .foregroundStyle(ZiranColor.ink3)
                    }
                    Spacer()
                    ThreadStatusMark(state: .waitingForYou)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if let prompt {
                Text(prompt.description)
                    .font(ZiranFont.body)
                    .foregroundStyle(ZiranColor.ink2)
                    .lineLimit(2)

                HStack(spacing: 8) {
                    Button {
                        Task {
                            await appState.respondPermission(sessionID: sess.id, requestID: prompt.requestID, allow: true)
                        }
                    } label: {
                        Text("Allow")
                            .font(ZiranFont.navigation)
                            .foregroundStyle(ZiranColor.onSeal)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 5)
                            .background(ZiranColor.seal, in: RoundedRectangle(cornerRadius: 6))
                    }
                    .buttonStyle(WuPressButtonStyle())

                    Button {
                        Task {
                            await appState.respondPermission(sessionID: sess.id, requestID: prompt.requestID, allow: false)
                        }
                    } label: {
                        Text("Deny")
                            .font(ZiranFont.body)
                            .foregroundStyle(ZiranColor.ink2)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 5)
                            .background(ZiranColor.paper2, in: RoundedRectangle(cornerRadius: 6))
                            .overlay(RoundedRectangle(cornerRadius: 6).stroke(ZiranColor.line, lineWidth: 1))
                    }
                    .buttonStyle(WuPressButtonStyle())
                }
                .padding(.leading, 30)
            }
        }
        .padding(8)
        .background(ZiranColor.paper.opacity(0.6), in: RoundedRectangle(cornerRadius: 8))
    }

    private func compactRow(_ sess: SessionSummary, state: ThreadVisualState) -> some View {
        let kind = AgentKind.resolve(label: sess.agentLabel, fallbackID: sess.id)
        return Button {
            NSApp.activate(ignoringOtherApps: true)
            openWindow(id: "main")
            Task { await appState.openSession(sess.id) }
        } label: {
            HStack(spacing: 8) {
                SealView(kind: kind, size: 22)
                VStack(alignment: .leading, spacing: 1) {
                    Text(sess.title ?? sess.id)
                        .font(ZiranFont.body)
                        .foregroundStyle(ZiranColor.ink)
                        .lineLimit(1)
                    Text(sess.resolvedBackendID)
                        .font(ZiranFont.metadata)
                        .foregroundStyle(ZiranColor.ink3)
                }
                Spacer()
                ThreadStatusMark(state: state)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 5)
            .wuHoverSurface(cornerRadius: 7)
            .contentShape(Rectangle())
        }
        .buttonStyle(WuPressButtonStyle())
    }

    private var footerActions: some View {
        VStack(spacing: 2) {
            footerButton(title: "Open Ziran", shortcut: "⌘O") {
                NSApp.activate(ignoringOtherApps: true)
                openWindow(id: "main")
            }
            footerButton(title: "New thread", shortcut: "⌘N") {
                NSApp.activate(ignoringOtherApps: true)
                openWindow(id: "main")
                appState.beginNewThread()
            }
            footerButton(title: "Quit Ziran", shortcut: "⌘Q") {
                NSApp.terminate(nil)
            }
        }
    }

    private func footerButton(title: String, shortcut: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(title)
                    .font(ZiranFont.body)
                    .foregroundStyle(ZiranColor.ink)
                Spacer()
                Text(shortcut)
                    .font(ZiranFont.metadata)
                    .foregroundStyle(ZiranColor.ink3)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(ZiranColor.line, lineWidth: 1))
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 5)
            .wuHoverSurface(cornerRadius: 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(WuPressButtonStyle())
    }
}
