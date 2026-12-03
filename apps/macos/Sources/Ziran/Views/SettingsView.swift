// WHY: Implements the macOS Settings window (⌘,) with Scene, Brush, and Servers tabs matching Mac-Settings.dc.html.
// WHAT: SettingsView hosting appearance override, 12-painting scene picker, default backend/model/effort, notifications, and server management.
// WHERE: Views/SettingsView.swift — mounted in ZiranApp's Settings scene.
// INVARIANTS: Paper/ink theme; zero red/orange; settings persist via SettingsStore.

import SwiftUI

public struct SettingsView: View {
    @Bindable var appState: AppState

    public init(appState: AppState) {
        self.appState = appState
    }

    public var body: some View {
        ZStack {
            ZiranColor.paper.ignoresSafeArea()
            PaperGrainOverlay()

            TabView {
                sceneTab
                    .tabItem {
                        Label("Scene", systemImage: "mountain.2")
                    }

                brushTab
                    .tabItem {
                        Label("Brush", systemImage: "paintbrush")
                    }

                serversTab
                    .tabItem {
                        Label("Servers", systemImage: "server.rack")
                    }
            }
            .padding(24)
        }
        .frame(width: 760, height: 500)
        .preferredColorScheme(appState.settings.appearance.colorScheme)
    }

    // MARK: - Scene Tab

    private var sceneTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                HStack {
                    Text("Appearance")
                        .font(ZiranFont.serif(18, weight: .medium))
                        .foregroundStyle(ZiranColor.ink)
                    Spacer()
                    Picker("Appearance", selection: Binding(
                        get: { appState.settings.appearance },
                        set: { appState.settings.appearance = $0 }
                    )) {
                        ForEach(AppearancePreference.allCases) { pref in
                            Text(pref.title).tag(pref)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 280)
                }

                HStack(alignment: .firstTextBaseline) {
                    Text("Scene for new threads")
                        .font(ZiranFont.serif(18, weight: .medium))
                        .foregroundStyle(ZiranColor.ink)
                    Spacer()
                    Text("a thread keeps the scene it began with")
                        .font(ZiranFont.serif(13.5, italic: true))
                        .foregroundStyle(ZiranColor.ink3)
                }

                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 14), count: 4), spacing: 16) {
                    ForEach(SceneKind.allCases) { scene in
                        sceneTile(scene)
                    }
                }
            }
            .padding(6)
        }
    }

    private func sceneTile(_ scene: SceneKind) -> some View {
        let isSelected = appState.settings.defaultScene == scene
        return Button {
            appState.settings.defaultScene = scene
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
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(isSelected ? ZiranColor.seal : ZiranColor.line, lineWidth: isSelected ? 2 : 1)
                )

                Text(scene.displayName)
                    .font(ZiranFont.serif(13.5))
                    .foregroundStyle(isSelected ? ZiranColor.ink : ZiranColor.ink2)
            }
        }
        .buttonStyle(.plain)
    }

    // MARK: - Brush Tab

    private var brushTab: some View {
        Form {
            Section {
                Picker("Default backend", selection: Binding(
                    get: { appState.settings.defaultBackendID },
                    set: { appState.settings.defaultBackendID = $0 }
                )) {
                    if appState.backends.isEmpty {
                        Text("jcode").tag("jcode")
                        Text("pu").tag("pu")
                    } else {
                        ForEach(appState.backends) { backend in
                            Text("\(backend.name) (\(backend.id))").tag(backend.id)
                        }
                    }
                }

                let routes = appState.modelsByBackend[appState.settings.defaultBackendID] ?? []
                if !routes.isEmpty {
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
                }

                if appState.capabilities(for: appState.settings.defaultBackendID).reasoningEffort {
                    Picker("Reasoning effort", selection: Binding(
                        get: { appState.settings.defaultEffort ?? "" },
                        set: { appState.settings.defaultEffort = $0.isEmpty ? nil : $0 }
                    )) {
                        Text("Default").tag("")
                        Text("low").tag("low")
                        Text("medium").tag("medium")
                        Text("high").tag("high")
                    }
                }
            } header: {
                Text("Brush")
                    .font(ZiranFont.serif(16, weight: .medium))
            }

            Section {
                Toggle("Turn finished alerts", isOn: pushBinding(\.turns))
                Toggle("Turn failure alerts", isOn: pushBinding(\.failures))
                Toggle("Tool approval requests", isOn: pushBinding(\.approvals))
            } header: {
                Text("Notifications when Ziran is in the background")
                    .font(ZiranFont.serif(16, weight: .medium))
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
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
                        .font(ZiranFont.serif(18, weight: .medium))
                        .foregroundStyle(ZiranColor.ink)
                    Text("QUIC on UDP 7645 is primary; WebSocket on TCP 7644 is the silent fallback.")
                        .font(ZiranFont.serif(13.5, italic: true))
                        .foregroundStyle(ZiranColor.ink3)
                }
                Spacer()
                if !appState.connectionStatus.isConnected {
                    Button("Use local") {
                        Task { try? await appState.connectLocalAdapter() }
                    }
                }
                Button("Pair server…") {
                    appState.showStartSheet = true
                }
            }

            Toggle("Prefer WebSocket fallback instead of QUIC", isOn: Binding(
                get: { appState.settings.preferWebSocket },
                set: { appState.settings.preferWebSocket = $0 }
            ))
            .font(ZiranFont.serif(14))

            if appState.settings.servers.isEmpty {
                Text("No paired servers yet.")
                    .font(ZiranFont.serif(15, italic: true))
                    .foregroundStyle(ZiranColor.ink3)
                    .padding(.top, 16)
            } else {
                List {
                    ForEach(appState.settings.servers) { srv in
                        HStack {
                            Circle()
                                .fill(srv.id == appState.settings.activeServerID && appState.connectionStatus.isConnected ? ZiranColor.green : ZiranColor.ink3.opacity(0.5))
                                .frame(width: 8, height: 8)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(srv.name)
                                    .font(ZiranFont.serif(15, weight: .medium))
                                Text("\(srv.displayAddress) · quic \(srv.quicPort)")
                                    .font(ZiranFont.mono(11))
                                    .foregroundStyle(ZiranColor.ink3)
                            }
                            Spacer()
                            if srv.id == appState.settings.activeServerID {
                                Text(appState.connectionStatus.statusText)
                                    .font(ZiranFont.mono(11))
                                    .foregroundStyle(ZiranColor.seal)
                            } else {
                                Button("Connect") {
                                    if let tok = appState.credentials.loadToken(forServerID: srv.id) {
                                        appState.settings.activeServerID = srv.id
                                        Task { await appState.connect(to: srv, token: tok) }
                                    }
                                }
                            }
                            Button("Forget") {
                                appState.credentials.deleteToken(forServerID: srv.id)
                                appState.settings.removeServer(id: srv.id)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
                .scrollContentBackground(.hidden)
                .background(ZiranColor.paper2.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
            }
            Spacer()
        }
    }
}
