// WHY: Hosts the three-column macOS workspace (Sidebar, center Thread/Plan/Swarm, right Inspector) matching Mac-Main.dc.html.
// WHAT: MainWindowView with NavigationSplitView, .inspector, transparent unified toolbar, capability-gated segmented tabs, and Go-To overlay.
// WHERE: Views/MainWindowView.swift — root view inside WindowGroup(id: "main").
// INVARIANTS: Paper + tiled grain background; Plan & Swarm tabs hidden when backend capability is false; closing window never cancels agent work.

import SwiftUI

public struct MainWindowView: View {
    @Bindable var appState: AppState
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @State private var renamingSession: SessionSummary?
    @State private var localPairError: String?
    @State private var isPairingLocal: Bool = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(appState: AppState) {
        self.appState = appState
        self._columnVisibility = State(initialValue: appState.settings.isSidebarOpen ? .all : .detailOnly)
    }

    private var activeScene: SceneKind {
        if let sid = appState.selectedSessionID {
            return appState.settings.scene(for: sid, serverID: appState.settings.activeServerID)
        }
        return appState.settings.defaultScene
    }

    private var availableSubViews: [ThreadSubView] {
        let caps = appState.currentBackendCapabilities
        var tabs: [ThreadSubView] = [.thread]
        if caps.plan { tabs.append(.plan) }
        if caps.swarm { tabs.append(.swarm) }
        return tabs
    }

    public var body: some View {
        splitView
            .overlay { overlaysLayer }
            .background(ZiranColor.paper.ignoresSafeArea())
            .animation(ZiranMotion.ease(ZiranMotion.popoverDuration, reducedMotion: reduceMotion), value: appState.showGoToPalette)
            .animation(ZiranMotion.ease(ZiranMotion.popoverDuration, reducedMotion: reduceMotion), value: appState.showNewThreadSheet)
            .frame(minWidth: 640, minHeight: 480)
            .preferredColorScheme(appState.settings.appearance.colorScheme)
            .modifier(WindowDragBehaviorModifier())
            .sheet(isPresented: $appState.showStartSheet) {
                StartView(appState: appState)
            }
            .sheet(item: $renamingSession) { session in
                RenameThreadSheet(appState: appState, session: session)
            }
    }

    private var splitView: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            SidebarView(appState: appState, renamingSession: $renamingSession)
                .navigationSplitViewColumnWidth(min: 210, ideal: 244, max: 310)
        } detail: {
            centerContent
                .animation(ZiranMotion.ease(ZiranMotion.popoverDuration, reducedMotion: reduceMotion), value: appState.selectedSessionID)
                .inspector(isPresented: Binding(
                    get: { appState.settings.isInspectorOpen },
                    set: { appState.settings.isInspectorOpen = $0 }
                )) {
                    Group {
                        if let sid = appState.selectedSessionID, appState.selectedPlace == nil {
                            InspectorView(appState: appState, sessionID: sid)
                        } else {
                            ZiranColor.side
                        }
                    }
                    .inspectorColumnWidth(min: 210, ideal: 248, max: 300)
                }
        }
        .onChange(of: columnVisibility) { _, vis in
            let isOpen = (vis != .detailOnly)
            if appState.settings.isSidebarOpen != isOpen {
                appState.settings.isSidebarOpen = isOpen
            }
        }
        .toolbar {
            toolbarItems
        }
        .toolbarBackground(.hidden, for: .windowToolbar)
    }

    @ViewBuilder
    private var overlaysLayer: some View {
        if appState.showGoToPalette {
            GoToPaletteView(appState: appState)
                .transition(.opacity)
        }
        if appState.showNewThreadSheet {
            NewThreadSheet(appState: appState)
                .transition(.opacity)
        }
    }

    // MARK: - Center Content

    private var centerContent: some View {
        VStack(spacing: 0) {
            if let err = appState.lastConnectionError, !err.isEmpty, appState.connectionStatus.isConnected {
                HStack(spacing: 8) {
                    Text(err)
                        .font(ZiranFont.status)
                        .foregroundStyle(ZiranColor.seal)
                        .lineLimit(2)
                    Spacer()
                    Button("Dismiss") {
                        appState.lastConnectionError = nil
                    }
                    .buttonStyle(.plain)
                    .font(ZiranFont.metadata)
                    .foregroundStyle(ZiranColor.ink3)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(ZiranColor.panel.opacity(0.92))
                .overlay(alignment: .bottom) {
                    Rectangle().fill(ZiranColor.line).frame(height: 1)
                }
            }

            Group {
                if let place = appState.selectedPlace {
                    UnavailablePlaceView(appState: appState, place: place)
                } else if let sid = appState.selectedSessionID {
                    switch appState.threadSubView {
                    case .thread:
                        ThreadView(appState: appState, sessionID: sid)
                    case .plan where appState.capabilities(forSessionID: sid).plan:
                        PlanView(appState: appState, sessionID: sid)
                    case .swarm where appState.capabilities(forSessionID: sid).swarm:
                        SwarmView(appState: appState, sessionID: sid)
                    default:
                        ThreadView(appState: appState, sessionID: sid)
                    }
                } else {
                    emptyWorkspaceState
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(alignment: .top) {
            ZStack(alignment: .top) {
                ZiranColor.paper
                ThreadWashHeader(scene: activeScene)
                PaperGrainOverlay()
                    .frame(height: 150)
            }
            .ignoresSafeArea()
        }
    }

    private var emptyWorkspaceState: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(appState.connectionStatus.isConnected ? "Select or begin a thread" : "Not connected")
                .font(ZiranFont.title)
                .foregroundStyle(ZiranColor.ink)

            Text(appState.connectionStatus.isConnected
                 ? "Press ⌘N to start a thread with jcode or pu, or pick one from the sidebar."
                 : "Pair with your local or remote Ziran adapter to begin.")
                .font(ZiranFont.body)
                .foregroundStyle(ZiranColor.ink2)

            if !appState.connectionStatus.isConnected {
                HStack(spacing: 10) {
                    Button(appState.localLaunchStatus ?? (isPairingLocal ? "Starting & pairing locally…" : "Use local")) {
                        Task { await pairLocalFromEmptyState() }
                    }
                    .buttonStyle(.plain)
                    .font(ZiranFont.navigation)
                    .foregroundStyle(ZiranColor.onSeal)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(ZiranColor.seal, in: RoundedRectangle(cornerRadius: 7))
                    .disabled(isPairingLocal)

                    Button("Pair with server…") {
                        appState.showStartSheet = true
                    }
                    .buttonStyle(.plain)
                    .font(ZiranFont.body)
                    .foregroundStyle(ZiranColor.ink2)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(ZiranColor.panel, in: RoundedRectangle(cornerRadius: 7))
                    .overlay(RoundedRectangle(cornerRadius: 7).stroke(ZiranColor.line, lineWidth: 1))
                }

                if let localPairError {
                    Text(localPairError)
                        .font(ZiranFont.status)
                        .foregroundStyle(ZiranColor.seal)
                }
            }
            Spacer()
        }
        .padding(.horizontal, 36)
        .padding(.top, 36)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: - Unified Toolbar

    @ToolbarContentBuilder
    private var toolbarItems: some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            Button {
                appState.beginNewThread()
            } label: {
                Image(systemName: "square.and.pencil")
                    .foregroundStyle(ZiranColor.ink2)
            }
            .help("New thread (⌘N)")
        }

        ToolbarItem(placement: .principal) {
            if availableSubViews.count > 1 && appState.selectedPlace == nil && appState.selectedSessionID != nil {
                let tabs = availableSubViews
                Picker("Thread view", selection: Binding(
                    get: { tabs.contains(appState.threadSubView) ? appState.threadSubView : .thread },
                    set: { appState.threadSubView = $0 }
                )) {
                    ForEach(tabs) { tab in
                        Text(tab.rawValue).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
        }

        ToolbarItemGroup(placement: .primaryAction) {
            if let sid = appState.selectedSessionID, appState.capabilities(forSessionID: sid).models {
                Button {
                    appState.showBrushPopover.toggle()
                } label: {
                    HStack(spacing: 6) {
                        Circle().fill(ZiranColor.ink3).frame(width: 6, height: 6)
                        Text(brushChipLabel(for: sid))
                            .font(ZiranFont.metadata)
                            .foregroundStyle(ZiranColor.ink2)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(ZiranColor.paper2.opacity(0.6), in: RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
                .popover(isPresented: $appState.showBrushPopover, arrowEdge: .bottom) {
                    BrushPopoverView(appState: appState, sessionID: sid)
                }
                .help("Model & effort (⇧⌘M)")
            }

            Button {
                appState.showGoToPalette.toggle()
            } label: {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(ZiranColor.ink2)
            }
            .help("Go to… (⌘K)")

            Button {
                // The inspector column animates itself; wrapping it in a custom curve made both columns jump.
                appState.settings.isInspectorOpen.toggle()
            } label: {
                Image(systemName: "sidebar.right")
                    .foregroundStyle(appState.settings.isInspectorOpen ? ZiranColor.seal : ZiranColor.ink2)
            }
            .help("Toggle inspector (⌥⌘0)")
        }
    }

    private func pairLocalFromEmptyState() async {
        isPairingLocal = true
        localPairError = nil
        defer { isPairingLocal = false }
        do {
            try await appState.connectLocalAdapter()
        } catch {
            localPairError = error.localizedDescription
        }
    }

    private func brushChipLabel(for sessionID: String) -> String {
        let model = appState.threads[sessionID]?.selectedModel ?? appState.settings.defaultModel ?? "brush"
        if appState.capabilities(forSessionID: sessionID).reasoningEffort {
            let effort = appState.threads[sessionID]?.selectedEffort ?? appState.settings.defaultEffort ?? "medium"
            return "\(model) · \(effort)"
        }
        return model
    }
}
