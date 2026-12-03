// WHY: Hosts the Go-To command palette (⌘K), Model/Effort brush popover (⇧⌘M), New Thread sheet (⌘N), and Rename sheet.
// WHAT: GoToPaletteView, BrushPopoverView, NewThreadSheet, and RenameThreadSheet.
// WHERE: Views/Overlays.swift — presented from MainWindowView and SidebarView.
// INVARIANTS: Keyboard navigation via @FocusState + onKeyPress; effort controls hidden when backend lacks reasoning_effort.

import SwiftUI

// MARK: - Go To Palette (⌘K)

public struct GoToPaletteView: View {
    @Bindable var appState: AppState
    @FocusState private var isFocused: Bool
    @State private var query: String = ""
    @State private var selectedIndex: Int = 0

    public init(appState: AppState) {
        self.appState = appState
    }

    private enum PaletteEntry: Identifiable {
        case session(SessionSummary)
        case place(SidebarPlace, String)

        var id: String {
            switch self {
            case .session(let s): return "s-\(s.id)"
            case .place(let p, _): return "p-\(p.rawValue)"
            }
        }
    }

    private var entries: [PaletteEntry] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let sessions = appState.visibleSessions.filter { s in
            q.isEmpty || (s.title ?? s.id).lowercased().contains(q) || s.resolvedBackendID.lowercased().contains(q)
        }.map { PaletteEntry.session($0) }

        let places: [PaletteEntry] = [
            .place(.swarm, "Swarm"),
            .place(.background, "Background"),
            .place(.context, "Memory, tools, accounts"),
        ].filter { entry in
            if case .place(_, let title) = entry {
                return q.isEmpty || title.lowercased().contains(q)
            }
            return false
        }
        return sessions + places
    }

    public var body: some View {
        ZStack {
            Color.black.opacity(0.22)
                .ignoresSafeArea()
                .onTapGesture { appState.showGoToPalette = false }

            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 13))
                        .foregroundStyle(ZiranColor.ink3)
                    TextField("Go to thread or place…", text: $query)
                        .textFieldStyle(.plain)
                        .font(ZiranFont.serif(17))
                        .foregroundStyle(ZiranColor.ink)
                        .focused($isFocused)
                    Text("esc")
                        .font(ZiranFont.mono(10.5))
                        .foregroundStyle(ZiranColor.ink3)
                        .padding(.horizontal, 5)
                        .overlay(RoundedRectangle(cornerRadius: 4).stroke(ZiranColor.line, lineWidth: 1))
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)

                Divider().overlay(ZiranColor.line)

                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(Array(entries.enumerated()), id: \.element.id) { idx, entry in
                            paletteRow(entry, isActive: idx == selectedIndex)
                                .onTapGesture { activate(entry) }
                        }
                    }
                    .padding(8)
                }
                .frame(maxHeight: 290)
            }
            .frame(width: 500)
            .background(ZiranColor.panel, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(ZiranColor.line, lineWidth: 1))
            .padding(.top, 70)
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .onAppear {
            isFocused = true
            selectedIndex = 0
        }
        .onKeyPress(.upArrow) {
            selectedIndex = max(0, selectedIndex - 1)
            return .handled
        }
        .onKeyPress(.downArrow) {
            selectedIndex = min(max(0, entries.count - 1), selectedIndex + 1)
            return .handled
        }
        .onKeyPress(.return) {
            if entries.indices.contains(selectedIndex) {
                activate(entries[selectedIndex])
            }
            return .handled
        }
        .onKeyPress(.escape) {
            appState.showGoToPalette = false
            return .handled
        }
    }

    private func paletteRow(_ entry: PaletteEntry, isActive: Bool) -> some View {
        HStack(spacing: 10) {
            switch entry {
            case .session(let s):
                SealView(kind: AgentKind.resolve(label: s.agentLabel, fallbackID: s.id), size: 20)
                Text(s.title ?? s.id)
                    .font(ZiranFont.serif(15.5))
                    .foregroundStyle(ZiranColor.ink)
                    .lineLimit(1)
                Spacer()
                Text(s.resolvedBackendID)
                    .font(ZiranFont.mono(10.5))
                    .foregroundStyle(ZiranColor.ink3)
            case .place(_, let title):
                Image(systemName: "arrow.turn.down.right")
                    .font(.system(size: 12))
                    .foregroundStyle(ZiranColor.ink3)
                Text(title)
                    .font(ZiranFont.serif(15.5))
                    .foregroundStyle(ZiranColor.ink)
                Spacer()
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(isActive ? ZiranColor.selection : Color.clear, in: RoundedRectangle(cornerRadius: 7))
        .contentShape(Rectangle())
    }

    private func activate(_ entry: PaletteEntry) {
        appState.showGoToPalette = false
        switch entry {
        case .session(let s):
            Task { await appState.openSession(s.id) }
        case .place(let p, _):
            appState.selectedPlace = p
        }
    }
}

// MARK: - Model & Effort Brush Popover (⇧⌘M)

public struct BrushPopoverView: View {
    @Bindable var appState: AppState
    public let sessionID: String

    public init(appState: AppState, sessionID: String) {
        self.appState = appState
        self.sessionID = sessionID
    }

    private var backendID: String {
        appState.threads[sessionID]?.session.resolvedBackendID ?? appState.settings.defaultBackendID
    }

    private var caps: BackendCapabilities {
        appState.capabilities(forSessionID: sessionID)
    }

    private var routes: [ModelRoute] {
        appState.modelsByBackend[backendID] ?? []
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Brush · \(backendID)")
                .font(ZiranFont.serif(16, weight: .medium))
                .foregroundStyle(ZiranColor.ink)

            if !caps.models {
                Text("This backend does not expose model selection.")
                    .font(ZiranFont.serif(14, italic: true))
                    .foregroundStyle(ZiranColor.ink3)
            } else if routes.isEmpty {
                Text("No models advertised by \(backendID).")
                    .font(ZiranFont.serif(14, italic: true))
                    .foregroundStyle(ZiranColor.ink3)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(routes) { route in
                            let current = appState.threads[sessionID]?.selectedModel ?? appState.settings.defaultModel
                            let isSelected = current == route.model
                            Button {
                                Task {
                                    await appState.setModel(
                                        sessionID: sessionID,
                                        model: route.model,
                                        provider: route.provider,
                                        effort: appState.threads[sessionID]?.selectedEffort
                                    )
                                }
                            } label: {
                                HStack {
                                    Circle()
                                        .fill(isSelected ? ZiranColor.seal : Color.clear)
                                        .overlay(Circle().stroke(ZiranColor.seal, lineWidth: 1.2))
                                        .frame(width: 8, height: 8)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(route.model)
                                            .font(ZiranFont.mono(12))
                                            .foregroundStyle(ZiranColor.ink)
                                        Text(route.provider)
                                            .font(ZiranFont.mono(10))
                                            .foregroundStyle(ZiranColor.ink3)
                                    }
                                    Spacer()
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 6)
                                .background(isSelected ? ZiranColor.selection : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .frame(maxHeight: 220)
            }

            if caps.reasoningEffort {
                Divider().overlay(ZiranColor.line)
                HStack {
                    Text("effort")
                        .font(ZiranFont.serif(13.5, italic: true))
                        .foregroundStyle(ZiranColor.ink3)
                    Spacer()
                    ForEach(["low", "medium", "high"], id: \.self) { level in
                        let currentEffort = appState.threads[sessionID]?.selectedEffort ?? appState.settings.defaultEffort ?? "medium"
                        Button(level) {
                            let model = appState.threads[sessionID]?.selectedModel ?? routes.first?.model ?? ""
                            let provider = appState.threads[sessionID]?.selectedProvider ?? routes.first?.provider ?? ""
                            Task {
                                await appState.setModel(sessionID: sessionID, model: model, provider: provider, effort: level)
                            }
                        }
                        .buttonStyle(.plain)
                        .font(ZiranFont.mono(11))
                        .foregroundStyle(currentEffort == level ? ZiranColor.onSeal : ZiranColor.ink2)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(currentEffort == level ? ZiranColor.seal : ZiranColor.paper2, in: RoundedRectangle(cornerRadius: 5))
                    }
                }
            }
        }
        .padding(14)
        .frame(width: 310)
        .background(ZiranColor.panel)
    }
}

// MARK: - New Thread Sheet (⌘N)

public struct NewThreadSheet: View {
    @Bindable var appState: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var selectedBackend: String
    @State private var title: String = ""
    @State private var workingDir: String = ""

    public init(appState: AppState) {
        self.appState = appState
        self._selectedBackend = State(initialValue: appState.settings.defaultBackendID)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("New thread")
                .font(ZiranFont.serif(22, weight: .medium))
                .foregroundStyle(ZiranColor.ink)

            VStack(alignment: .leading, spacing: 6) {
                Text("backend")
                    .font(ZiranFont.serif(13, italic: true))
                    .foregroundStyle(ZiranColor.ink3)
                Picker("Backend", selection: $selectedBackend) {
                    if appState.backends.isEmpty {
                        Text("jcode").tag("jcode")
                        Text("pu").tag("pu")
                    } else {
                        ForEach(appState.backends) { b in
                            Text("\(b.name) (\(b.id))").tag(b.id)
                        }
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("title (optional)")
                    .font(ZiranFont.serif(13, italic: true))
                    .foregroundStyle(ZiranColor.ink3)
                TextField("e.g. Adapter v5 reconnect", text: $title)
                    .textFieldStyle(.roundedBorder)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("working directory (optional)")
                    .font(ZiranFont.serif(13, italic: true))
                    .foregroundStyle(ZiranColor.ink3)
                TextField("~/src/project", text: $workingDir)
                    .textFieldStyle(.roundedBorder)
                    .font(ZiranFont.mono(12))
            }

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Start thread") {
                    Task {
                        await appState.createSession(
                            backendID: selectedBackend,
                            title: title.isEmpty ? nil : title,
                            workingDir: workingDir.isEmpty ? nil : workingDir
                        )
                        dismiss()
                    }
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 400)
        .background(ZiranColor.panel)
    }
}

// MARK: - Rename Thread Sheet

public struct RenameThreadSheet: View {
    @Bindable var appState: AppState
    public let session: SessionSummary
    @Environment(\.dismiss) private var dismiss
    @State private var title: String

    public init(appState: AppState, session: SessionSummary) {
        self.appState = appState
        self.session = session
        self._title = State(initialValue: session.title ?? "")
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Rename thread")
                .font(ZiranFont.serif(20, weight: .medium))
                .foregroundStyle(ZiranColor.ink)
            TextField("Title", text: $title)
                .textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") {
                    Task {
                        await appState.renameSession(sessionID: session.id, title: title)
                        dismiss()
                    }
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 360)
        .background(ZiranColor.panel)
    }
}
