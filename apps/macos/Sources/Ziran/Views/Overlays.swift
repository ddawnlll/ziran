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

        var allPlaces: [PaletteEntry] = [
            .place(.background, "Background"),
            .place(.context, "Memory, tools, accounts"),
        ]
        if !appState.connectionStatus.isConnected || appState.backends.contains(where: { $0.capabilities.swarm }) {
            allPlaces.insert(.place(.swarm, "Swarm"), at: 0)
        }
        let places = allPlaces.filter { entry in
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
                        .font(ZiranFont.body)
                        .foregroundStyle(ZiranColor.ink)
                        .focused($isFocused)
                    Text("esc")
                        .font(ZiranFont.metadata)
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
                                .font(ZiranFont.status)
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
                .font(ZiranFont.metadata)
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
                    .font(ZiranFont.body)
                    .foregroundStyle(ZiranColor.ink)
                    .lineLimit(1)
                Spacer()
                Text(s.resolvedBackendID)
                    .font(ZiranFont.metadata)
                    .foregroundStyle(ZiranColor.ink3)
            case .command(_, let title, let icon, let shortcut):
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .light))
                    .foregroundStyle(ZiranColor.ink2)
                    .frame(width: 20, height: 20)
                    .overlay(RoundedRectangle(cornerRadius: 5).stroke(ZiranColor.line, lineWidth: 1))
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
            case .place(_, let title):
                Image(systemName: "arrow.turn.down.right")
                    .font(.system(size: 12))
                    .foregroundStyle(ZiranColor.ink3)
                    .frame(width: 20)
                Text(title)
                    .font(ZiranFont.body)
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
            appState.toggleSidebarPlace(p)
        }
    }
}

// MARK: - Model & Effort Brush Popover (⇧⌘M)

public struct BrushPopoverView: View {
    @Bindable var appState: AppState
    public let sessionID: String
    @State private var query: String = ""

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
        let all = appState.modelsByBackend[backendID] ?? []
        let sorted = all.sorted { a, b in
            if a.available != b.available { return a.available && !b.available }
            return false
        }
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return sorted }
        return sorted.filter {
            $0.model.lowercased().contains(q) || $0.provider.lowercased().contains(q)
        }
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Brush · \(backendID)")
                .font(ZiranFont.heading)
                .foregroundStyle(ZiranColor.ink)

            if let err = appState.threads[sessionID]?.lastError, !err.isEmpty {
                Text(err)
                    .font(ZiranFont.status)
                    .foregroundStyle(ZiranColor.seal)
                    .lineLimit(2)
            }

            if !caps.models {
                Text("This backend does not expose model selection.")
                    .font(ZiranFont.status)
                    .foregroundStyle(ZiranColor.ink3)
            } else if (appState.modelsByBackend[backendID] ?? []).isEmpty {
                HStack(spacing: 8) {
                    Text("No models advertised by \(backendID).")
                        .font(ZiranFont.status)
                        .foregroundStyle(ZiranColor.ink3)
                    Spacer()
                    Button("Reload") {
                        Task { await appState.loadAllModels() }
                    }
                    .buttonStyle(.plain)
                    .font(ZiranFont.metadata)
                    .foregroundStyle(ZiranColor.seal)
                }
            } else {
                if (appState.modelsByBackend[backendID] ?? []).count > 8 {
                    TextField("Filter models…", text: $query)
                        .textFieldStyle(.plain)
                        .font(ZiranFont.metadata)
                        .foregroundStyle(ZiranColor.ink)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(ZiranColor.paper2.opacity(0.65), in: RoundedRectangle(cornerRadius: 6))
                }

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
                                            .font(ZiranFont.metadata)
                                            .foregroundStyle(ZiranColor.ink)
                                        Text(route.provider)
                                            .font(ZiranFont.metadata)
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
                            .font(ZiranFont.status)
                            .foregroundStyle(ZiranColor.ink3)
                        Spacer()
                        Text(currentEffort)
                            .font(ZiranFont.metadata)
                            .foregroundStyle(ZiranColor.ink2)
                    }
                    HStack(spacing: 6) {
                        ForEach(Array(efforts.enumerated()), id: \.element) { idx, level in
                            let isOn = currentEffort == level
                            let inkOp = 0.16 + Double(idx) / Double(max(1, efforts.count - 1)) * 0.80
                            Button {
                                let model = appState.threads[sessionID]?.selectedModel ?? appState.settings.defaultModel ?? routes.first?.model ?? ""
                                let provider = appState.threads[sessionID]?.selectedProvider ?? appState.settings.defaultProvider ?? routes.first?.provider ?? ""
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
        .task {
            if (appState.modelsByBackend[backendID] ?? []).isEmpty, caps.models {
                await appState.loadAllModels()
            }
        }
    }
}

// MARK: - New Thread Project Picker (⌘N)

public struct NewThreadSheet: View {
    @Bindable var appState: AppState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var searchFocused: Bool

    @State private var selectedBackend: String
    @State private var query: String = ""
    @State private var selectedIndex: Int = 0

    public init(appState: AppState) {
        self.appState = appState
        let defaultID = appState.settings.defaultBackendID
        let resolved = appState.backends.contains(where: { $0.id == defaultID })
            ? defaultID
            : (appState.backends.first?.id ?? defaultID)
        self._selectedBackend = State(initialValue: resolved)
    }

    private enum PickerRow: Identifiable {
        case personal
        case project(String)

        var id: String {
            switch self {
            case .personal: return "__personal__"
            case .project(let path): return path
            }
        }
    }

    private var filteredProjects: [String] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return appState.knownProjects }
        return appState.knownProjects.filter { path in
            AppState.projectName(path).lowercased().contains(q) || path.lowercased().contains(q)
        }
    }

    private var rows: [PickerRow] {
        var result: [PickerRow] = []
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if q.isEmpty || "personal chat".contains(q) || "no project".contains(q) {
            result.append(.personal)
        }
        result.append(contentsOf: filteredProjects.map { .project($0) })
        return result
    }

    private func dismissPicker() {
        withAnimation(ZiranMotion.ease(ZiranMotion.popoverDuration, reducedMotion: reduceMotion)) {
            appState.showNewThreadSheet = false
        }
    }

    /// Starts a new thread in `project` (nil = personal chat) and smoothly transitions to it.
    private func start(project: String?) {
        let backend = selectedBackend
        withAnimation(ZiranMotion.ease(ZiranMotion.popoverDuration, reducedMotion: reduceMotion)) {
            appState.showNewThreadSheet = false
        }
        Task {
            await appState.startNewThread(project: project, backendID: backend)
        }
    }

    /// Lets the user pick a local folder, saves it, and immediately opens a new thread in it.
    private func addAndStartProject() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Start thread"
        if panel.runModal() == .OK, let url = panel.url {
            appState.addProject(url.path)
            start(project: url.path)
        }
    }

    private func moveSelection(_ delta: Int) {
        guard !rows.isEmpty else { return }
        selectedIndex = max(0, min(rows.count - 1, selectedIndex + delta))
    }

    private func activateSelection() {
        if rows.indices.contains(selectedIndex) {
            switch rows[selectedIndex] {
            case .personal:
                start(project: nil)
            case .project(let path):
                start(project: path)
            }
            return
        }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("/") || trimmed.hasPrefix("~") {
            let expanded = (trimmed as NSString).expandingTildeInPath
            appState.addProject(expanded)
            start(project: expanded)
        }
    }

    private func displayPath(_ path: String) -> String {
        (path as NSString).abbreviatingWithTildeInPath
    }

    public var body: some View {
        ZStack {
            ZiranColor.ink.opacity(0.14)
                .ignoresSafeArea()
                .onTapGesture { dismissPicker() }

            VStack(alignment: .leading, spacing: 0) {
                headerBar
                    .padding(.horizontal, 18)
                    .padding(.top, 16)
                    .padding(.bottom, 12)

                searchField
                    .padding(.horizontal, 18)
                    .padding(.bottom, 12)

                Rectangle().fill(ZiranColor.line).frame(height: 1)

                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        let currentRows = rows
                        let personalVisible = currentRows.contains { if case .personal = $0 { return true }; return false }

                        if personalVisible {
                            pickerRowView(
                                icon: "bubble.left",
                                title: "Personal chat",
                                subtitle: "No project folder",
                                isHighlighted: selectedIndex == 0
                            ) {
                                start(project: nil)
                            }
                            .padding(.bottom, 6)
                        }

                        HStack {
                            Text("projects")
                                .font(ZiranFont.metadata)
                                .foregroundStyle(ZiranColor.ink3)
                            Spacer()
                            Button {
                                addAndStartProject()
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: "folder.badge.plus")
                                        .font(.system(size: 11, weight: .regular))
                                    Text("Add project…")
                                        .font(ZiranFont.navigation)
                                }
                                .foregroundStyle(ZiranColor.seal)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .wuHoverSurface(cornerRadius: 6)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(WuPressButtonStyle())
                        }
                        .padding(.horizontal, 8)
                        .padding(.top, 2)
                        .padding(.bottom, 2)

                        if filteredProjects.isEmpty {
                            Text(query.isEmpty ? "No projects yet — add a folder or start a personal chat." : "No matching projects.")
                                .font(ZiranFont.status)
                                .foregroundStyle(ZiranColor.ink3)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 12)
                        } else {
                            let offset = personalVisible ? 1 : 0
                            ForEach(Array(filteredProjects.enumerated()), id: \.element) { idx, path in
                                pickerRowView(
                                    icon: "folder",
                                    title: AppState.projectName(path),
                                    subtitle: displayPath(path),
                                    isHighlighted: selectedIndex == idx + offset
                                ) {
                                    start(project: path)
                                }
                            }
                        }
                    }
                    .padding(10)
                }
                .frame(maxHeight: 300)

                Rectangle().fill(ZiranColor.line).frame(height: 1)

                HStack {
                    Text("↑↓ choose  ·  ↩ start  ·  esc close")
                        .font(ZiranFont.metadata)
                        .foregroundStyle(ZiranColor.ink3)
                    Spacer()
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 9)
                .background(ZiranColor.paper2.opacity(0.6))
            }
            .frame(width: 460)
            .background(ZiranColor.paper, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(ZiranColor.line, lineWidth: 1))
        }
        .onAppear {
            searchFocused = true
            if let preselected = appState.newThreadProject,
               let idx = rows.firstIndex(where: { row in
                   if case .project(let path) = row { return path == preselected }
                   return false
               }) {
                selectedIndex = idx
            } else {
                selectedIndex = 0
            }
        }
        .onChange(of: query) { _, _ in
            selectedIndex = 0
        }
        .onKeyPress(.upArrow) { moveSelection(-1); return .handled }
        .onKeyPress(.downArrow) { moveSelection(1); return .handled }
        .onKeyPress(.return) { activateSelection(); return .handled }
        .onKeyPress(.escape) { dismissPicker(); return .handled }
    }

    private var headerBar: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("New thread")
                    .font(ZiranFont.title)
                    .foregroundStyle(ZiranColor.ink)
                Text("Pick a project or start a personal chat")
                    .font(ZiranFont.metadata)
                    .foregroundStyle(ZiranColor.ink3)
            }
            Spacer()
            if appState.backends.count > 1 {
                HStack(spacing: 2) {
                    ForEach(appState.backends, id: \.id) { backend in
                        let isOn = selectedBackend == backend.id
                        Button {
                            selectedBackend = backend.id
                        } label: {
                            Text(backend.name)
                                .font(ZiranFont.metadata)
                                .foregroundStyle(isOn ? ZiranColor.ink : ZiranColor.ink3)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(
                                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                                        .fill(isOn ? ZiranColor.paper : .clear)
                                )
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(2)
                .background(ZiranColor.paper2, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
            Button {
                dismissPicker()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(ZiranColor.ink3)
                    .frame(width: 24, height: 24)
                    .wuHoverSurface(cornerRadius: 6)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Close (Esc)")
        }
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12, weight: .light))
                .foregroundStyle(ZiranColor.ink3)
            TextField("Filter projects…", text: $query)
                .textFieldStyle(.plain)
                .font(ZiranFont.body)
                .foregroundStyle(ZiranColor.ink)
                .focused($searchFocused)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(ZiranColor.paper2, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .wuFocusRing(searchFocused, cornerRadius: 8)
    }

    private func pickerRowView(
        icon: String,
        title: String,
        subtitle: String,
        isHighlighted: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .light))
                    .foregroundStyle(isHighlighted ? ZiranColor.seal : ZiranColor.ink2)
                    .frame(width: 24, height: 24)
                    .background(ZiranColor.paper2, in: RoundedRectangle(cornerRadius: 6, style: .continuous))

                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(ZiranFont.navigation)
                        .foregroundStyle(ZiranColor.ink)
                        .lineLimit(1)
                    Text(subtitle)
                        .font(ZiranFont.metadata)
                        .foregroundStyle(ZiranColor.ink3)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer()
                Image(systemName: "arrow.right")
                    .font(.system(size: 11, weight: .regular))
                    .foregroundStyle(isHighlighted ? ZiranColor.seal : ZiranColor.ink3.opacity(0.6))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .wuHoverSurface(selected: isHighlighted, cornerRadius: 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(WuPressButtonStyle())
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
                .font(ZiranFont.title)
                .foregroundStyle(ZiranColor.ink)
            TextField("Title", text: $title)
                .textFieldStyle(.plain)
                .font(ZiranFont.body)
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
                    .font(ZiranFont.body)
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
                        .font(ZiranFont.navigation)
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
