// WHY: Hosts the Go-To command palette (⌘K), Model/Effort brush popover (⇧⌘M), New Thread sheet (⌘N), and Rename sheet.
// WHAT: GoToPaletteView, BrushPopoverView, NewThreadSheet, and RenameThreadSheet.
// WHERE: Views/Overlays.swift — presented from MainWindowView and SidebarView.
// INVARIANTS: Keyboard navigation via @FocusState + onKeyPress; effort controls hidden when backend lacks reasoning_effort.

import AppKit
import SwiftUI

// MARK: - Go To Palette (⌘K)

public struct GoToPaletteView: View {
    @Bindable var appState: AppState
    @Environment(\.openSettings) private var openSettings
    @FocusState private var isFocused: Bool
    @State private var query: String = ""
    @State private var selectedIndex: Int = 0

    public init(appState: AppState) {
        self.appState = appState
    }

    private enum PaletteCommand: String {
        case newThread
        case brush
        case settings
    }

    private enum PaletteEntry: Identifiable {
        case session(SessionSummary)
        case command(PaletteCommand, title: String, icon: String, shortcut: String)
        case place(SidebarPlace, String)

        var id: String {
            switch self {
            case .session(let s): return "s-\(s.id)"
            case .command(let c, _, _, _): return "c-\(c.rawValue)"
            case .place(let p, _): return "p-\(p.rawValue)"
            }
        }
    }

    private var entries: [PaletteEntry] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let sessions = appState.visibleSessions.filter { s in
            q.isEmpty || (s.title ?? s.id).lowercased().contains(q) || s.resolvedBackendID.lowercased().contains(q)
        }.map { PaletteEntry.session($0) }

        var commands: [PaletteEntry] = [
            .command(.newThread, title: "New thread", icon: "square.and.pencil", shortcut: "⌘N"),
            .command(.settings, title: "Settings", icon: "mountain.2", shortcut: "⌘,"),
        ]
        if let sid = appState.selectedSessionID, appState.capabilities(forSessionID: sid).models {
            commands.insert(.command(.brush, title: "Change model or effort", icon: "paintbrush", shortcut: "⇧⌘M"), at: 1)
        }
        let filteredCommands = commands.filter { entry in
            if case .command(_, let title, _, _) = entry {
                return q.isEmpty || title.lowercased().contains(q)
            }
            return false
        }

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
        return sessions + filteredCommands + places
    }

    public var body: some View {
        ZStack {
            ZiranColor.paper.opacity(0.55)
                .ignoresSafeArea()
                .onTapGesture { appState.showGoToPalette = false }

            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 13))
                        .foregroundStyle(ZiranColor.ink3)
                    TextField("Go to a thread, or run a command", text: $query)
                        .textFieldStyle(.plain)
                        .font(ZiranFont.serif(17))
                        .foregroundStyle(ZiranColor.ink)
                        .focused($isFocused)
                    Text("esc")
                        .font(ZiranFont.mono(10.5))
                        .foregroundStyle(ZiranColor.ink3)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .overlay(RoundedRectangle(cornerRadius: 4).stroke(ZiranColor.line, lineWidth: 1))
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)

                Divider().overlay(ZiranColor.line)

                ScrollView {
                    LazyVStack(spacing: 2) {
                        if entries.isEmpty {
                            Text("Nothing by that name.")
                                .font(ZiranFont.serif(15, italic: true))
                                .foregroundStyle(ZiranColor.ink3)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 16)
                        } else {
                            ForEach(Array(entries.enumerated()), id: \.element.id) { idx, entry in
                                paletteRow(entry, isActive: idx == selectedIndex)
                                    .onHover { hovering in
                                        if hovering && selectedIndex != idx {
                                            selectedIndex = idx
                                        }
                                    }
                                    .onTapGesture { activate(entry) }
                            }
                        }
                    }
                    .padding(8)
                }
                .frame(maxHeight: 290)

                Divider().overlay(ZiranColor.line)
                HStack(spacing: 16) {
                    Text("↑↓ move")
                    Text("↩ open")
                    Text("esc close")
                    Spacer()
                }
                .font(ZiranFont.mono(10.5))
                .foregroundStyle(ZiranColor.ink3)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
            }
            .frame(width: 520)
            .background(ZiranColor.panel, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(ZiranColor.line, lineWidth: 1))
            .padding(.top, 70)
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .onAppear {
            isFocused = true
            selectedIndex = 0
        }
        .onChange(of: query) { _, _ in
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
            case .command(_, let title, let icon, let shortcut):
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .light))
                    .foregroundStyle(ZiranColor.ink2)
                    .frame(width: 20, height: 20)
                    .overlay(RoundedRectangle(cornerRadius: 5).stroke(ZiranColor.line, lineWidth: 1))
                Text(title)
                    .font(ZiranFont.serif(15.5))
                    .foregroundStyle(ZiranColor.ink)
                Spacer()
                Text(shortcut)
                    .font(ZiranFont.mono(10.5))
                    .foregroundStyle(ZiranColor.ink3)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(ZiranColor.line, lineWidth: 1))
            case .place(_, let title):
                Image(systemName: "arrow.turn.down.right")
                    .font(.system(size: 12))
                    .foregroundStyle(ZiranColor.ink3)
                    .frame(width: 20)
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
        case .command(let cmd, _, _, _):
            switch cmd {
            case .newThread: appState.beginNewThread()
            case .brush: appState.showBrushPopover = true
            case .settings: openSettings()
            }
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
                                .wuHoverSurface(selected: isSelected, cornerRadius: 6)
                                .opacity(route.available ? 1.0 : 0.45)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(WuPressButtonStyle())
                            .disabled(!route.available)
                        }
                    }
                }
                .frame(maxHeight: 220)
            }

            if caps.reasoningEffort {
                let currentModel = appState.threads[sessionID]?.selectedModel ?? routes.first?.model
                let advertisedEfforts = routes.first(where: { $0.model == currentModel })?.efforts
                let efforts = (advertisedEfforts?.isEmpty == false ? advertisedEfforts! : ["low", "medium", "high"])
                let currentEffort = appState.threads[sessionID]?.selectedEffort ?? appState.settings.defaultEffort ?? (efforts.contains("medium") ? "medium" : efforts.first ?? "medium")

                Divider().overlay(ZiranColor.line)
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("effort")
                            .font(ZiranFont.serif(13.5, italic: true))
                            .foregroundStyle(ZiranColor.ink3)
                        Spacer()
                        Text(currentEffort)
                            .font(ZiranFont.mono(10.5))
                            .foregroundStyle(ZiranColor.ink2)
                    }
                    HStack(spacing: 6) {
                        ForEach(Array(efforts.enumerated()), id: \.element) { idx, level in
                            let isOn = currentEffort == level
                            let inkOp = 0.16 + Double(idx) / Double(max(1, efforts.count - 1)) * 0.80
                            Button {
                                let model = appState.threads[sessionID]?.selectedModel ?? routes.first?.model ?? ""
                                let provider = appState.threads[sessionID]?.selectedProvider ?? routes.first?.provider ?? ""
                                Task {
                                    await appState.setModel(sessionID: sessionID, model: model, provider: provider, effort: level)
                                }
                            } label: {
                                ZStack {
                                    Circle()
                                        .stroke(isOn ? ZiranColor.seal : Color.clear, lineWidth: 1.6)
                                        .frame(width: 28, height: 28)
                                    Circle()
                                        .fill(ZiranColor.ink.opacity(inkOp))
                                        .frame(width: 19, height: 19)
                                }
                                .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(WuPressButtonStyle())
                            .help(level)
                            .accessibilityLabel("Effort \(level)")
                        }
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
    @FocusState private var focusedField: Field?

    @State private var selectedBackend: String
    @State private var title: String = ""
    @State private var workingDir: String = ""

    private enum Field { case title, workingDir }

    public init(appState: AppState) {
        self.appState = appState
        self._selectedBackend = State(initialValue: appState.settings.defaultBackendID)
        self._workingDir = State(initialValue: appState.newThreadProject ?? "")
    }

    /// Lets the user pick a local folder as the project. Paths are sent as-is, so this only fits a local adapter.
    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url { workingDir = url.path }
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
                HStack(spacing: 3) {
                    let list = appState.backends.isEmpty
                        ? [("jcode", "jcode"), ("pu", "pu")]
                        : appState.backends.map { ($0.id, $0.name) }
                    ForEach(list, id: \.0) { id, name in
                        let isOn = selectedBackend == id
                        Button {
                            selectedBackend = id
                        } label: {
                            Text(name)
                                .font(ZiranFont.mono(12))
                                .foregroundStyle(isOn ? ZiranColor.ink : ZiranColor.ink3)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                                .background(isOn ? ZiranColor.panel : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                        }
                        .buttonStyle(WuPressButtonStyle())
                    }
                }
                .padding(3)
                .background(ZiranColor.paper2, in: RoundedRectangle(cornerRadius: 8))
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("title (optional)")
                    .font(ZiranFont.serif(13, italic: true))
                    .foregroundStyle(ZiranColor.ink3)
                TextField("e.g. Adapter v5 reconnect", text: $title)
                    .textFieldStyle(.plain)
                    .font(ZiranFont.serif(16))
                    .foregroundStyle(ZiranColor.ink)
                    .focused($focusedField, equals: .title)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(ZiranColor.paper2.opacity(0.65), in: RoundedRectangle(cornerRadius: 7))
                    .overlay(RoundedRectangle(cornerRadius: 7).stroke(ZiranColor.line, lineWidth: 1))
                    .wuFocusRing(focusedField == .title)
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("project")
                        .font(ZiranFont.serif(13, italic: true))
                        .foregroundStyle(ZiranColor.ink3)
                    Spacer()
                    Menu {
                        ForEach(appState.knownProjects, id: \.self) { dir in
                            Button(AppState.projectName(dir)) { workingDir = dir }
                        }
                        if !appState.knownProjects.isEmpty { Divider() }
                        Button("Choose folder…") { chooseFolder() }
                        Button("No project") { workingDir = "" }
                    } label: {
                        Text("pick ▾")
                            .font(ZiranFont.mono(10.5))
                            .foregroundStyle(ZiranColor.seal)
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                }
                TextField("~/src/project", text: $workingDir)
                    .textFieldStyle(.plain)
                    .font(ZiranFont.mono(12))
                    .foregroundStyle(ZiranColor.ink)
                    .focused($focusedField, equals: .workingDir)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(ZiranColor.paper2.opacity(0.65), in: RoundedRectangle(cornerRadius: 7))
                    .overlay(RoundedRectangle(cornerRadius: 7).stroke(ZiranColor.line, lineWidth: 1))
                    .wuFocusRing(focusedField == .workingDir)
            }

            HStack(spacing: 10) {
                Spacer()
                Button("Cancel") { dismiss() }
                    .buttonStyle(WuPressButtonStyle())
                    .font(ZiranFont.serif(14.5))
                    .foregroundStyle(ZiranColor.ink2)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .keyboardShortcut(.cancelAction)

                Button {
                    Task {
                        await appState.createSession(
                            backendID: selectedBackend,
                            title: title.isEmpty ? nil : title,
                            workingDir: workingDir.isEmpty ? nil : workingDir
                        )
                        dismiss()
                    }
                } label: {
                    Text("Start thread")
                        .font(ZiranFont.serif(14.5, weight: .medium))
                        .foregroundStyle(ZiranColor.onSeal)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 7)
                        .background(ZiranColor.seal, in: RoundedRectangle(cornerRadius: 7))
                }
                .buttonStyle(WuPressButtonStyle())
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 400)
        .background(ZiranColor.panel)
        .onAppear { focusedField = .title }
    }
}

// MARK: - Rename Thread Sheet

public struct RenameThreadSheet: View {
    @Bindable var appState: AppState
    public let session: SessionSummary
    @Environment(\.dismiss) private var dismiss
    @FocusState private var titleFocused: Bool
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
                .textFieldStyle(.plain)
                .font(ZiranFont.serif(16))
                .foregroundStyle(ZiranColor.ink)
                .focused($titleFocused)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(ZiranColor.paper2.opacity(0.65), in: RoundedRectangle(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).stroke(ZiranColor.line, lineWidth: 1))
                .wuFocusRing(titleFocused)
            HStack(spacing: 10) {
                Spacer()
                Button("Cancel") { dismiss() }
                    .buttonStyle(WuPressButtonStyle())
                    .font(ZiranFont.serif(14.5))
                    .foregroundStyle(ZiranColor.ink2)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .keyboardShortcut(.cancelAction)
                Button {
                    Task {
                        await appState.renameSession(sessionID: session.id, title: title)
                        dismiss()
                    }
                } label: {
                    Text("Save")
                        .font(ZiranFont.serif(14.5, weight: .medium))
                        .foregroundStyle(ZiranColor.onSeal)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 7)
                        .background(ZiranColor.seal, in: RoundedRectangle(cornerRadius: 7))
                }
                .buttonStyle(WuPressButtonStyle())
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 360)
        .background(ZiranColor.panel)
        .onAppear { titleFocused = true }
    }
}
