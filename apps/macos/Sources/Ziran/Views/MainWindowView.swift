// WHY: Hosts the three-column macOS workspace (Sidebar, center Thread/Plan/Swarm, right Inspector) matching Mac-Main.dc.html.
// WHAT: MainWindowView with NavigationSplitView, .inspector, transparent unified toolbar, capability-gated segmented tabs, and Go-To overlay.
// WHERE: Views/MainWindowView.swift — root view inside WindowGroup(id: "main").
// INVARIANTS: Paper + tiled grain background; Plan & Swarm tabs hidden when backend capability is false; closing window never cancels agent work.

import SwiftUI

public struct MainWindowView: View {
    @Bindable var appState: AppState
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @State private var inspectorVisible: Bool = true
    @State private var renamingSession: SessionSummary?
    @State private var localPairError: String?
    @State private var isPairingLocal: Bool = false
    @State private var didAppear: Bool = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(appState: AppState) {
        self.appState = appState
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
        ZStack {
            NavigationSplitView(columnVisibility: $columnVisibility) {
                SidebarView(appState: appState, renamingSession: $renamingSession)
                    .navigationSplitViewColumnWidth(min: 230, ideal: 260, max: 320)
            } detail: {
                centerContent
                    .inspector(isPresented: $inspectorVisible) {
                        Group {
                            if let sid = appState.selectedSessionID, appState.selectedPlace == nil {
                                InspectorView(appState: appState, sessionID: sid)
                            } else {
                                ZiranColor.side
                            }
                        }
                        .inspectorColumnWidth(min: 220, ideal: 256, max: 310)
                    }
            }
            .toolbar {
                toolbarItems
            }
            .toolbarBackground(.hidden, for: .windowToolbar)

            if appState.showGoToPalette {
                GoToPaletteView(appState: appState)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.985, anchor: .top)))
            }
        }
        .opacity(didAppear ? 1 : 0)
        .offset(y: didAppear || reduceMotion ? 0 : 4)
        .animation(ZiranMotion.ease(ZiranMotion.popoverDuration, reducedMotion: reduceMotion), value: appState.showGoToPalette)
        .onAppear {
            withAnimation(ZiranMotion.ease(ZiranMotion.threadSwitchDuration, reducedMotion: reduceMotion)) {
                didAppear = true
            }
        }
        .frame(minWidth: 900, minHeight: 620)
        .preferredColorScheme(appState.settings.appearance.colorScheme)
        .modifier(WindowDragBehaviorModifier())
        .sheet(isPresented: $appState.showStartSheet) {
            StartView(appState: appState)
        }
        .sheet(isPresented: $appState.showNewThreadSheet) {
            NewThreadSheet(appState: appState)
        }
        .sheet(item: $renamingSession) { session in
            RenameThreadSheet(appState: appState, session: session)
        }
    }

    // MARK: - Center Content

    private var centerContent: some View {
        Group {
            if let place = appState.selectedPlace {
                UnavailablePlaceView(place: place)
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
        .animation(ZiranMotion.ease(ZiranMotion.controlDuration, reducedMotion: reduceMotion), value: appState.threadSubView)
        .animation(ZiranMotion.ease(ZiranMotion.controlDuration, reducedMotion: reduceMotion), value: appState.selectedPlace)
        .background(alignment: .top) {
            ZStack(alignment: .top) {
                ZiranColor.paper
                ThreadWashHeader(scene: activeScene)
                PaperGrainOverlay()
            }
            .ignoresSafeArea()
        }
    }

    private var emptyWorkspaceState: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(appState.connectionStatus.isConnected ? "Select or begin a thread" : "Not connected")
                .font(ZiranFont.serif(28, weight: .medium))
                .foregroundStyle(ZiranColor.ink)

            Text(appState.connectionStatus.isConnected
                 ? "Press ⌘N to start a thread with jcode or pu, or pick one from the sidebar."
                 : "Pair with your local or remote Ziran adapter to begin.")
                .font(ZiranFont.serif(16))
                .foregroundStyle(ZiranColor.ink2)

            if !appState.connectionStatus.isConnected {
                HStack(spacing: 10) {
                    Button(isPairingLocal ? "Pairing locally…" : "Use local") {
                        Task { await pairLocalFromEmptyState() }
                    }
                    .buttonStyle(.plain)
                    .font(ZiranFont.serif(15, weight: .medium))
                    .foregroundStyle(ZiranColor.onSeal)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(ZiranColor.seal, in: RoundedRectangle(cornerRadius: 7))
                    .disabled(isPairingLocal)

                    Button("Pair with server…") {
                        appState.showStartSheet = true
                    }
                    .buttonStyle(.plain)
                    .font(ZiranFont.serif(15))
                    .foregroundStyle(ZiranColor.ink2)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(ZiranColor.panel, in: RoundedRectangle(cornerRadius: 7))
                    .overlay(RoundedRectangle(cornerRadius: 7).stroke(ZiranColor.line, lineWidth: 1))
                }

                if let localPairError {
                    Text(localPairError)
                        .font(ZiranFont.serif(14, italic: true))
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
                appState.showNewThreadSheet = true
            } label: {
                Image(systemName: "square.and.pencil")
                    .foregroundStyle(ZiranColor.ink2)
            }
            .help("New thread (⌘N)")
        }

        ToolbarItem(placement: .principal) {
            if availableSubViews.count > 1 && appState.selectedPlace == nil && appState.selectedSessionID != nil {
                HStack(spacing: 2) {
                    ForEach(availableSubViews) { tab in
                        let isOn = appState.threadSubView == tab
                        Button(tab.rawValue) {
                            withAnimation(ZiranMotion.ease(0.22, reducedMotion: reduceMotion)) {
                                appState.threadSubView = tab
                            }
                        }
                        .buttonStyle(.plain)
                        .font(ZiranFont.serif(13.5))
                        .foregroundStyle(isOn ? ZiranColor.ink : ZiranColor.ink2)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                        .background(isOn ? ZiranColor.panel : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                    }
                }
                .padding(2)
                .background(ZiranColor.paper2.opacity(0.85), in: RoundedRectangle(cornerRadius: 8))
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
                            .font(ZiranFont.mono(11.5))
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
                withAnimation(ZiranMotion.ease(ZiranMotion.columnFoldDuration, reducedMotion: reduceMotion)) {
                    inspectorVisible.toggle()
                }
            } label: {
                Image(systemName: "sidebar.right")
                    .foregroundStyle(ZiranColor.ink2)
            }
            .keyboardShortcut("0", modifiers: [.option, .command])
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
