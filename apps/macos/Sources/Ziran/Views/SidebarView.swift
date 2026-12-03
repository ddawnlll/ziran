// WHY: Renders the left sidebar matching Mac-Main.dc.html (painting header, server status, places, grouped threads, bottom bar).
// WHAT: SidebarView with 178px painting header, Places nav, threads grouped by project (with per-project new-thread +), seals & backend pills, sort/archive controls, and new-thread footer.
// WHERE: Views/SidebarView.swift — left column of MainWindowView's NavigationSplitView.
// INVARIANTS: Each row is at least 48pt tall with backend badge (`jcode`/`pu`) and trigram seal; footer includes Settings (⌘,) and New thread (⌘N).

import SwiftUI

public struct SidebarView: View {
    @Bindable var appState: AppState
    @Binding var renamingSession: SessionSummary?
    @Environment(\.openSettings) private var openSettings

    public init(appState: AppState, renamingSession: Binding<SessionSummary?>) {
        self.appState = appState
        self._renamingSession = renamingSession
    }

    private var activeScene: SceneKind {
        if let sid = appState.selectedSessionID {
            return appState.settings.scene(for: sid, serverID: appState.settings.activeServerID)
        }
        return appState.settings.defaultScene
    }

    public var body: some View {
        VStack(spacing: 0) {
            SidebarPaintingHeader(scene: activeScene)

            serverRow
                .padding(.horizontal, 14)
                .padding(.top, 4)
                .padding(.bottom, 6)

            placesNav
                .padding(.horizontal, 10)

            Divider()
                .overlay(ZiranColor.line)
                .padding(.horizontal, 14)
                .padding(.vertical, 6)

            sortFilterBar
                .padding(.horizontal, 14)
                .padding(.bottom, 4)

            threadList

            Divider().overlay(ZiranColor.line)
            bottomBar
        }
        .background(ZiranColor.side.ignoresSafeArea())
    }

    /// Server status indicator, registered backend names, and calm inline reconnect status when offline.
    private var serverRow: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 7) {
                ConnectionStatusDot(status: appState.connectionStatus)
                Text(appState.serverName)
                    .font(ZiranFont.mono(11.5))
                    .foregroundStyle(ZiranColor.ink)
                    .lineLimit(1)
                    .help(appState.serverName)
                Spacer()
                Text(appState.backends.map(\.id).joined(separator: " · "))
                    .font(ZiranFont.mono(10.5))
                    .foregroundStyle(ZiranColor.ink3)
            }

            if !appState.connectionStatus.isConnected {
                HStack(spacing: 6) {
                    Text(appState.connectionStatus.statusText)
                        .font(ZiranFont.serif(12.5, italic: true))
                        .foregroundStyle(ZiranColor.ink3)
                        .lineLimit(1)
                    Spacer()
                    if appState.hasStoredTokenForActiveServer {
                        Button("reconnect") {
                            Task { await appState.reconnectActiveServer() }
                        }
                        .buttonStyle(.plain)
                        .font(ZiranFont.mono(10))
                        .foregroundStyle(ZiranColor.seal)
                        .underline()
                    } else {
                        Button("pair…") {
                            appState.showStartSheet = true
                        }
                        .buttonStyle(.plain)
                        .font(ZiranFont.mono(10))
                        .foregroundStyle(ZiranColor.seal)
                        .underline()
                    }
                }
                .transition(.opacity)
            }
        }
        .animation(ZiranMotion.ease(ZiranMotion.controlDuration), value: appState.connectionStatus)
        .help(appState.connectionStatus.statusText)
    }

    /// Top places navigation above the thread groups.
    private var placesNav: some View {
        VStack(spacing: 2) {
            if appState.backends.contains(where: { $0.capabilities.swarm }) || appState.backends.isEmpty {
                placeButton(.swarm, title: "Swarm", icon: "circle.hexagongrid")
            }
            placeButton(.background, title: "Background", icon: "clock")
            placeButton(.context, title: "Memory, tools, accounts", icon: "book.closed")
        }
    }

    /// Renders one sidebar place row; clicking an already-selected place toggles back to the workspace.
    private func placeButton(_ place: SidebarPlace, title: String, icon: String) -> some View {
        let isSelected = appState.selectedPlace == place
        return Button {
            appState.toggleSidebarPlace(place)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .light))
                    .foregroundStyle(ZiranColor.ink2)
                    .frame(width: 18)
                Text(title)
                    .font(ZiranFont.ui(13))
                    .foregroundStyle(ZiranColor.ink)
                    .lineLimit(1)
                Spacer()
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .wuHoverSurface(selected: isSelected, cornerRadius: 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(WuPressButtonStyle())
    }

    /// Sort order and archived visibility controls.
    private var sortFilterBar: some View {
        HStack(spacing: 8) {
            Menu {
                ForEach(SessionSortOrder.allCases) { order in
                    Button {
                        appState.settings.sessionSort = order
                    } label: {
                        if appState.settings.sessionSort == order {
                            Label(order.label, systemImage: "checkmark")
                        } else {
                            Text(order.label)
                        }
                    }
                }
            } label: {
                Text("sort: \(appState.settings.sessionSort.label.lowercased()) ▾")
                    .font(ZiranFont.mono(10))
                    .foregroundStyle(ZiranColor.ink3)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 2)
                    .wuHoverSurface(cornerRadius: 4)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()

            Spacer()

            Button {
                appState.settings.showArchived.toggle()
            } label: {
                Text(appState.settings.showArchived ? "hiding archived: off" : "archived")
                    .font(ZiranFont.mono(10))
                    .foregroundStyle(appState.settings.showArchived ? ZiranColor.seal : ZiranColor.ink3)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 2)
                    .wuHoverSurface(selected: appState.settings.showArchived, cornerRadius: 4)
            }
            .buttonStyle(WuPressButtonStyle())
        }
    }

    /// Thread list grouped by project; per-row status marks still show waiting / working / finished / resting.
    private var threadList: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                if appState.groupedSessions.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(appState.connectionStatus.isConnected ? "No threads yet. Press ⌘N to begin." : "Connect to a server to view threads.")
                            .font(ZiranFont.serif(14, italic: true))
                            .foregroundStyle(ZiranColor.ink3)

                        if !appState.connectionStatus.isConnected {
                            Button("Pair or use local…") {
                                appState.selectedPlace = nil
                                appState.showStartSheet = true
                            }
                            .buttonStyle(.plain)
                            .font(ZiranFont.mono(11))
                            .foregroundStyle(ZiranColor.seal)
                            .underline()
                        }
                    }
                    .padding(14)
                } else {
                    ForEach(appState.groupedSessions, id: \.group) { group in
                        HStack(spacing: 6) {
                            Text(AppState.projectName(group.group))
                                .font(ZiranFont.serif(13, italic: true))
                                .foregroundStyle(ZiranColor.ink3)
                                .lineLimit(1)
                                .help(group.group.isEmpty ? "Threads started without a working directory" : group.group)
                            Spacer()
                            if !group.group.isEmpty {
                                Button {
                                    Task { await appState.startNewThread(project: group.group) }
                                } label: {
                                    Image(systemName: "plus")
                                        .font(.system(size: 11, weight: .light))
                                        .foregroundStyle(ZiranColor.ink3)
                                        .frame(width: 20, height: 20)
                                        .wuHoverSurface(cornerRadius: 4)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(WuPressButtonStyle())
                                .help("New thread in \(AppState.projectName(group.group))")
                            }
                        }
                        .padding(.leading, 12)
                        .padding(.trailing, 6)
                        .padding(.top, 12)
                        .padding(.bottom, 3)

                        ForEach(group.items) { session in
                            threadRow(session)
                        }
                    }

                    if appState.sessionsHasMore {
                        Button("Load more threads…") {
                            Task { await appState.loadMoreSessionsPage() }
                        }
                        .buttonStyle(.plain)
                        .font(ZiranFont.mono(11))
                        .foregroundStyle(ZiranColor.seal)
                        .padding(12)
                    }
                }
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 10)
        }
    }

    /// Renders a single 48pt thread row with trigram seal, backend tag, status note, and context menu.
    private func threadRow(_ session: SessionSummary) -> some View {
        let isSelected = appState.selectedPlace == nil && appState.selectedSessionID == session.id
        let visual = appState.visualState(for: session)
        let kind = AgentKind.resolve(label: session.agentLabel, fallbackID: session.id)

        return Button {
            Task { await appState.openSession(session.id) }
        } label: {
            HStack(spacing: 10) {
                SealView(kind: kind, size: 22)

                VStack(alignment: .leading, spacing: 2) {
                    Text(session.displayTitle)
                        .font(ZiranFont.ui(13, weight: isSelected ? .medium : .regular))
                        .foregroundStyle(ZiranColor.ink)
                        .lineLimit(1)

                    HStack(spacing: 5) {
                        Text(session.resolvedBackendID)
                            .font(ZiranFont.mono(9.5))
                            .foregroundStyle(ZiranColor.ink3)
                            .padding(.horizontal, 3)
                            .overlay(RoundedRectangle(cornerRadius: 3).stroke(ZiranColor.line, lineWidth: 1))

                        Text(statusSummary(for: session, visual: visual))
                            .font(ZiranFont.meta(11))
                            .foregroundStyle(ZiranColor.ink3)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 4)
                ThreadStatusMark(state: visual)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(minHeight: 48)
            .opacity(visual == .resting ? 0.65 : 1.0)
            .wuHoverSurface(selected: isSelected, cornerRadius: 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(WuPressButtonStyle())
        .help(session.displayTitle)
        .contextMenu {
            Button("Rename…") {
                renamingSession = session
            }
            if session.archived ?? false {
                Button("Restore") {
                    Task { await appState.setArchived(sessionID: session.id, archived: false) }
                }
            } else {
                Button("Archive") {
                    Task { await appState.setArchived(sessionID: session.id, archived: true) }
                }
            }
            Menu("Scene") {
                ForEach(SceneKind.allCases) { scene in
                    Button(scene.displayName) {
                        appState.settings.setScene(scene, for: session.id, serverID: appState.settings.activeServerID)
                    }
                }
            }
        }
    }

    private func statusSummary(for session: SessionSummary, visual: ThreadVisualState) -> String {
        if let tr = appState.threads[session.id], let perm = tr.pendingPermissions.first {
            return "asks to run \(perm.toolName)"
        }
        if let tr = appState.threads[session.id], let activeTool = tr.liveTools.last(where: { !$0.isDone }) {
            return "running \(activeTool.name)"
        }
        if session.archived ?? false {
            return "archived"
        }
        switch visual {
        case .waitingForYou: return "waiting for you"
        case .working: return "working"
        case .finished: return relativeTime(ms: session.updatedAtMs)
        case .resting: return "resting · \(relativeTime(ms: session.updatedAtMs))"
        }
    }

    private func relativeTime(ms: Int64) -> String {
        guard ms > 0 else { return "idle" }
        let sec = max(0, Int(Date().timeIntervalSince1970) - Int(ms / 1000))
        if sec < 60 { return "just now" }
        if sec < 3600 { return "\(sec / 60)m ago" }
        if sec < 86400 { return "\(sec / 3600)h ago" }
        return "\(sec / 86400)d ago"
    }

    private var bottomBar: some View {
        HStack(spacing: 8) {
            Button {
                appState.beginNewThread()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "square.and.pencil")
                        .font(.system(size: 13, weight: .light))
                    Text("new thread")
                        .font(ZiranFont.ui(13))
                    Spacer()
                    Text("⌘N")
                        .font(ZiranFont.mono(10.5))
                        .foregroundStyle(ZiranColor.ink3)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .overlay(RoundedRectangle(cornerRadius: 4).stroke(ZiranColor.line, lineWidth: 1))
                }
                .foregroundStyle(ZiranColor.ink2)
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .wuHoverSurface(cornerRadius: 7)
                .contentShape(Rectangle())
            }
            .buttonStyle(WuPressButtonStyle())

            Button {
                openSettings()
            } label: {
                Image(systemName: "mountain.2")
                    .font(.system(size: 14, weight: .light))
                    .foregroundStyle(ZiranColor.ink2)
                    .frame(width: 32, height: 32)
                    .wuHoverSurface(cornerRadius: 7)
                    .contentShape(Rectangle())
            }
            .buttonStyle(WuPressButtonStyle())
            .help("Settings (⌘,)")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }
}
