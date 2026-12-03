// WHY: Implements the macOS Settings window (⌘,) with Scene, Brush, and Servers tabs matching Mac-Settings.dc.html.
// WHAT: SettingsView hosting appearance override, 12-painting scene picker, default backend/model/effort, notifications, and server management.
// WHERE: Views/SettingsView.swift — mounted in ZiranApp's Settings scene.
// INVARIANTS: Paper/ink theme; zero red/orange; settings persist via SettingsStore.

import SwiftUI

public struct SettingsView: View {
    @Bindable var appState: AppState
    @State private var activeTab: SettingsTab = .scene
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private enum SettingsTab: String, CaseIterable, Identifiable {
        case scene = "Scene"
        case brush = "Brush"
        case servers = "Servers"

        var id: String { rawValue }
        var icon: String {
            switch self {
            case .scene: return "mountain.2"
            case .brush: return "paintbrush"
            case .servers: return "server.rack"
            }
        }
    }

    public init(appState: AppState) {
        self.appState = appState
    }

    public var body: some View {
        ZStack {
            ZiranColor.paper.ignoresSafeArea()

            VStack(spacing: 0) {
                tabHeader
                Divider().overlay(ZiranColor.line)

                Group {
                    switch activeTab {
                    case .scene: sceneTab
                    case .brush: brushTab
                    case .servers: serversTab
                    }
                }
                .padding(.horizontal, 30)
                .padding(.vertical, 22)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .animation(ZiranMotion.ease(ZiranMotion.controlDuration, reducedMotion: reduceMotion), value: activeTab)
            }
        }
        .frame(width: 760, height: 520)
        .preferredColorScheme(appState.settings.appearance.colorScheme)
    }

    /// Paper-and-ink tab bar matching Mac-Settings.dc.html.
    private var tabHeader: some View {
        HStack(spacing: 8) {
            ForEach(SettingsTab.allCases) { tab in
                let isOn = activeTab == tab
                Button {
                    withAnimation(ZiranMotion.ease(ZiranMotion.controlDuration, reducedMotion: reduceMotion)) {
                        activeTab = tab
                    }
                } label: {
                    VStack(spacing: 4) {
                        Image(systemName: tab.icon)
                            .font(.system(size: 16, weight: .light))
                        Text(tab.rawValue)
                            .font(ZiranFont.body)
                    }
                    .foregroundStyle(isOn ? ZiranColor.ink : ZiranColor.ink3)
                    .frame(width: 78, height: 52)
                    .wuHoverSurface(selected: isOn, cornerRadius: 8)
                }
                .buttonStyle(WuPressButtonStyle())
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .background(ZiranColor.side)
    }

    // MARK: - Scene Tab

    private var sceneTab: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack {
                Text("Appearance")
                    .font(ZiranFont.navigation)
                    .foregroundStyle(ZiranColor.ink)
                Spacer()
                HStack(spacing: 2) {
                    ForEach(AppearancePreference.allCases) { pref in
                        let isOn = appState.settings.appearance == pref
                        Button(pref.title) {
                            withAnimation(ZiranMotion.ease(ZiranMotion.controlDuration, reducedMotion: reduceMotion)) {
                                appState.settings.appearance = pref
                            }
                        }
                        .buttonStyle(WuPressButtonStyle())
                        .font(ZiranFont.body)
                        .foregroundStyle(isOn ? ZiranColor.ink : ZiranColor.ink2)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                        .background(isOn ? ZiranColor.panel : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                    }
                }
                .padding(3)
                .background(ZiranColor.paper2, in: RoundedRectangle(cornerRadius: 8))
            }

            HStack(alignment: .firstTextBaseline) {
                Text("Reading text size")
                    .font(ZiranFont.navigation)
                    .foregroundStyle(ZiranColor.ink)
                Spacer()
                HStack(spacing: 10) {
                    Slider(value: Binding(
                        get: { appState.settings.proseFontSize },
                        set: { appState.settings.proseFontSize = $0 }
                    ), in: 13...20, step: 0.5)
                        .tint(ZiranColor.seal)
                        .frame(width: 150)
                    Text("\(appState.settings.proseFontSize, specifier: "%.1f") pt")
                        .font(ZiranFont.metadata)
                        .foregroundStyle(ZiranColor.ink2)
                        .frame(width: 52, alignment: .trailing)
                    Button("Reset") {
                        appState.settings.proseFontSize = Double(ZiranFont.conversationSize)
                    }
                    .buttonStyle(WuPressButtonStyle())
                    .font(ZiranFont.metadata)
                    .foregroundStyle(ZiranColor.seal)
                }
            }

            HStack(alignment: .firstTextBaseline) {
                Text("Scene for new threads")
                    .font(ZiranFont.navigation)
                    .foregroundStyle(ZiranColor.ink)
                Spacer()
                Text("a thread keeps the scene it began with")
                    .font(ZiranFont.metadata)
                    .foregroundStyle(ZiranColor.ink3)
            }

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 6), spacing: 16) {
                ForEach(SceneKind.allCases) { scene in
                    sceneTile(scene)
                }
            }
            Spacer(minLength: 0)
        }
    }

    private func sceneTile(_ scene: SceneKind) -> some View {
        let isSelected = appState.settings.defaultScene == scene
        return Button {
            withAnimation(ZiranMotion.ease(ZiranMotion.controlDuration, reducedMotion: reduceMotion)) {
                appState.settings.defaultScene = scene
            }
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                ZStack {
                    if let img = SceneImageCache.shared.image(named: scene.paintingFilename) {
                        Color.clear
                            .frame(height: 76)
                            .overlay {
                                Image(nsImage: img)
                                    .resizable()
                                    .scaledToFill()
                            }
                            .clipped()
                    } else {
                        ZiranColor.paper2.frame(height: 76)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 7))
                .overlay(
                    RoundedRectangle(cornerRadius: 7)
                        .stroke(isSelected ? ZiranColor.seal : ZiranColor.line, lineWidth: isSelected ? 2 : 1)
                )

                Text(scene.displayName)
                    .font(ZiranFont.body)
                    .foregroundStyle(isSelected ? ZiranColor.ink : ZiranColor.ink2)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .buttonStyle(WuPressButtonStyle())
    }

    // MARK: - Brush Tab

    private var brushTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Default brush")
                        .font(ZiranFont.heading)
                        .foregroundStyle(ZiranColor.ink)

                    HStack {
                        Text("Backend")
                            .font(ZiranFont.body)
                            .foregroundStyle(ZiranColor.ink2)
                        Spacer()
                        HStack(spacing: 2) {
                            let list = appState.backends.isEmpty
                                ? [("jcode", "jcode"), ("pu", "pu")]
                                : appState.backends.map { ($0.id, $0.name) }
                            ForEach(list, id: \.0) { id, name in
                                let isOn = appState.settings.defaultBackendID == id
                                Button(name) {
                                    appState.settings.defaultBackendID = id
                                }
                                .buttonStyle(WuPressButtonStyle())
                                .font(ZiranFont.metadata)
                                .foregroundStyle(isOn ? ZiranColor.ink : ZiranColor.ink3)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 5)
                                .background(isOn ? ZiranColor.panel : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                            }
                        }
                        .padding(3)
                        .background(ZiranColor.paper2, in: RoundedRectangle(cornerRadius: 8))
                    }

                    let routes = appState.modelsByBackend[appState.settings.defaultBackendID] ?? []
                    if !routes.isEmpty {
                        HStack {
                            Text("Model")
                                .font(ZiranFont.body)
                                .foregroundStyle(ZiranColor.ink2)
                            Spacer()
                            Picker("Default model", selection: Binding(
                                get: { appState.settings.defaultModel ?? "" },
                                set: { val in
                                    appState.settings.defaultModel = val.isEmpty ? nil : val
                                    appState.settings.defaultProvider = routes.first(where: { $0.model == val })?.provider
                                }
                            )) {
                                Text("Server default").tag("")
                                ForEach(routes) { route in
                                    Text("\(route.model) (\(route.provider))").tag(route.model)
                                }
                            }
                            .labelsHidden()
                            .frame(maxWidth: 280)
                        }
                    }

                    if appState.capabilities(for: appState.settings.defaultBackendID).reasoningEffort {
                        HStack {
                            Text("Reasoning effort")
                                .font(ZiranFont.body)
                                .foregroundStyle(ZiranColor.ink2)
                            Spacer()
                            HStack(spacing: 4) {
                                ForEach(["", "low", "medium", "high"], id: \.self) { level in
                                    let isOn = (appState.settings.defaultEffort ?? "") == level
                                    Button(level.isEmpty ? "default" : level) {
                                        appState.settings.defaultEffort = level.isEmpty ? nil : level
                                    }
                                    .buttonStyle(WuPressButtonStyle())
                                    .font(ZiranFont.metadata)
                                    .foregroundStyle(isOn ? ZiranColor.onSeal : ZiranColor.ink2)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 4)
                                    .background(isOn ? ZiranColor.seal : ZiranColor.paper2, in: RoundedRectangle(cornerRadius: 6))
                                }
                            }
                        }
                    }
                }
                .padding(16)
                .background(ZiranColor.panel.opacity(0.65), in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(ZiranColor.line, lineWidth: 1))

                VStack(alignment: .leading, spacing: 10) {
                    Text("Notifications when Ziran is in the background")
                        .font(ZiranFont.heading)
                        .foregroundStyle(ZiranColor.ink)
                    Toggle("Turn finished alerts", isOn: pushBinding(\.turns))
                        .font(ZiranFont.body)
                        .tint(ZiranColor.seal)
                    Toggle("Turn failure alerts", isOn: pushBinding(\.failures))
                        .font(ZiranFont.body)
                        .tint(ZiranColor.seal)
                    Toggle("Tool approval requests", isOn: pushBinding(\.approvals))
                        .font(ZiranFont.body)
                        .tint(ZiranColor.seal)
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(ZiranColor.panel.opacity(0.65), in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(ZiranColor.line, lineWidth: 1))
            }
            .frame(maxWidth: 540)
            .frame(maxWidth: .infinity)
        }
    }

    private func pushBinding(_ keyPath: WritableKeyPath<PushPreferences, Bool>) -> Binding<Bool> {
        Binding(
            get: { appState.settings.pushPreferences[keyPath: keyPath] },
            set: { newValue in
                appState.settings.pushPreferences[keyPath: keyPath] = newValue
                Task {
                    try? await appState.client.setPushPreferences(appState.settings.pushPreferences)
                }
            }
        )
    }

    // MARK: - Servers Tab

    private var serversTab: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Connected servers")
                        .font(ZiranFont.heading)
                        .foregroundStyle(ZiranColor.ink)
                    Text("QUIC on UDP 7645 is primary; WebSocket on TCP 7644 is the silent fallback.")
                        .font(ZiranFont.status)
                        .foregroundStyle(ZiranColor.ink3)
                }
                Spacer()
                if !appState.connectionStatus.isConnected {
                    Button(appState.localLaunchStatus ?? "Use local") {
                        Task {
                            do {
                                try await appState.connectLocalAdapter()
                            } catch {
                                appState.lastConnectionError = error.localizedDescription
                            }
                        }
                    }
                    .disabled(appState.localLaunchStatus != nil)
                }
                Button("Pair server…") {
                    appState.showStartSheet = true
                }
            }

            Toggle("Prefer WebSocket fallback instead of QUIC", isOn: Binding(
                get: { appState.settings.preferWebSocket },
                set: { newVal in
                    appState.settings.preferWebSocket = newVal
                    if appState.connectionStatus.isConnected {
                        Task { await appState.reconnectActiveServer() }
                    }
                }
            ))
            .font(ZiranFont.body)
            .tint(ZiranColor.seal)

            if appState.settings.servers.isEmpty {
                Text("No paired servers yet.")
                    .font(ZiranFont.status)
                    .foregroundStyle(ZiranColor.ink3)
                    .padding(.top, 16)
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(appState.settings.servers) { srv in
                            HStack(spacing: 12) {
                                Circle()
                                    .fill(srv.id == appState.settings.activeServerID && appState.connectionStatus.isConnected ? ZiranColor.green : ZiranColor.ink3.opacity(0.5))
                                    .frame(width: 8, height: 8)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(srv.name)
                                        .font(ZiranFont.navigation)
                                        .foregroundStyle(ZiranColor.ink)
                                    Text("\(srv.displayAddress) · quic \(srv.quicPort)")
                                        .font(ZiranFont.metadata)
                                        .foregroundStyle(ZiranColor.ink3)
                                }
                                Spacer()
                                if srv.id == appState.settings.activeServerID {
                                    Text(appState.connectionStatus.statusText)
                                        .font(ZiranFont.metadata)
                                        .foregroundStyle(ZiranColor.seal)
                                        .lineLimit(1)
                                    if !appState.connectionStatus.isConnected {
                                        Button("Reconnect") {
                                            Task { await appState.reconnectActiveServer() }
                                        }
                                        .buttonStyle(WuPressButtonStyle())
                                        .font(ZiranFont.metadata)
                                        .foregroundStyle(ZiranColor.seal)
                                        .underline()
                                    }
                                } else {
                                    Button("Connect") {
                                        if let tok = appState.credentials.loadToken(forServerID: srv.id) {
                                            appState.settings.activeServerID = srv.id
                                            Task { await appState.connect(to: srv, token: tok) }
                                        } else {
                                            appState.lastConnectionError = "No saved token for \(srv.name) — pair again."
                                            appState.showStartSheet = true
                                        }
                                    }
                                    .buttonStyle(WuPressButtonStyle())
                                    .font(ZiranFont.metadata)
                                    .foregroundStyle(ZiranColor.ink2)
                                }
                                Button("Forget") {
                                    appState.forgetServer(id: srv.id)
                                }
                                .buttonStyle(WuPressButtonStyle())
                                .font(ZiranFont.metadata)
                                .foregroundStyle(ZiranColor.ink3)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .overlay(alignment: .bottom) { Rectangle().fill(ZiranColor.line.opacity(0.7)).frame(height: 1) }
                        }
                    }
                    .background(ZiranColor.panel.opacity(0.65), in: RoundedRectangle(cornerRadius: 9))
                    .overlay(RoundedRectangle(cornerRadius: 9).stroke(ZiranColor.line, lineWidth: 1))
                }
            }
            Spacer()
        }
    }
}
