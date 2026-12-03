// WHY: Renders the right inspector column matching Mac-Main.dc.html (steps, files touched, backend capabilities, brush, scene).
// WHAT: InspectorView showing live steps, touched files, capability chips for jcode/pu, current brush, and scene switcher.
// WHERE: Views/InspectorView.swift — mounted inside MainWindowView's `.inspector(isPresented:)`.
// INVARIANTS: Capability chips reflect actual declared BackendCapabilities (pu hides plan/swarm/steering/permissions/effort and shows checkpoints).

import SwiftUI

public struct InspectorView: View {
    @Bindable var appState: AppState
    public let sessionID: String
    @State private var showInspectorBrushPopover: Bool = false

    public init(appState: AppState, sessionID: String) {
        self.appState = appState
        self.sessionID = sessionID
    }

    private var record: ThreadRecord? { appState.threads[sessionID] }
    private var backendID: String { record?.session.resolvedBackendID ?? appState.settings.defaultBackendID }
    private var caps: BackendCapabilities { appState.capabilities(forSessionID: sessionID) }
    private var scene: SceneKind { appState.settings.scene(for: sessionID, serverID: appState.settings.activeServerID) }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                stepsSection
                filesTouchedSection
                backendSection
                brushSection
                sceneSection
            }
            .padding(16)
        }
        .background(ZiranColor.side)
    }

    // MARK: - Steps

    @ViewBuilder
    private var stepsSection: some View {
        let tools = record?.liveTools ?? []
        let plan = record?.planSteps ?? []
        if !tools.isEmpty || !plan.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("steps")
                        .font(ZiranFont.status)
                        .foregroundStyle(ZiranColor.ink3)
                    Spacer()
                    if caps.plan && !plan.isEmpty {
                        Button("the whole plan") {
                            appState.threadSubView = .plan
                        }
                        .buttonStyle(.plain)
                        .font(ZiranFont.status)
                        .foregroundStyle(ZiranColor.seal)
                    }
                }

                ZStack(alignment: .leading) {
                    Rectangle()
                        .fill(ZiranColor.ink3.opacity(0.35))
                        .frame(width: 1)
                        .padding(.leading, 4)
                        .padding(.vertical, 10)

                    VStack(alignment: .leading, spacing: 8) {
                        if !plan.isEmpty {
                            ForEach(plan.prefix(6)) { step in
                                stepTimelineRow(label: step.owner, text: step.title, isDone: step.status == .done, isActive: step.status == .active)
                            }
                        } else {
                            ForEach(tools.suffix(6)) { tool in
                                stepTimelineRow(label: tool.name, text: tool.summary, isDone: tool.isDone, isActive: !tool.isDone)
                            }
                        }
                    }
                }
            }
        }
    }

    private func stepTimelineRow(label: String, text: String, isDone: Bool, isActive: Bool) -> some View {
        HStack(spacing: 8) {
            Circle()
                .fill(isDone ? ZiranColor.seal : ZiranColor.side)
                .overlay(
                    Circle()
                        .stroke(isDone ? ZiranColor.seal : (isActive ? ZiranColor.blue : ZiranColor.ink3), lineWidth: 1.4)
                )
                .frame(width: 9, height: 9)

            Text(label)
                .font(ZiranFont.metadata)
                .foregroundStyle(ZiranColor.ink3)
                .frame(width: 44, alignment: .leading)
                .lineLimit(1)

            Text(text)
                .font(ZiranFont.body)
                .foregroundStyle(isDone || isActive ? ZiranColor.ink2 : ZiranColor.ink3)
                .lineLimit(1)
                .help(text)
        }
    }

    // MARK: - Files Touched

    private var filesTouchedSection: some View {
        let files = record?.filesTouched ?? []
        return VStack(alignment: .leading, spacing: 6) {
            Text("files touched")
                .font(ZiranFont.status)
                .foregroundStyle(ZiranColor.ink3)

            if files.isEmpty {
                Text("nothing written yet")
                    .font(ZiranFont.status)
                    .foregroundStyle(ZiranColor.ink3)
            } else {
                ForEach(files) { f in
                    HStack {
                        Text(f.path)
                            .font(ZiranFont.metadata)
                            .foregroundStyle(ZiranColor.ink2)
                            .lineLimit(1)
                            .truncationMode(.head)
                            .help(f.path)
                        Spacer()
                        HStack(spacing: 4) {
                            if f.additions > 0 {
                                Text("+\(f.additions)")
                                    .foregroundStyle(ZiranColor.green)
                            }
                            if f.deletions > 0 {
                                Text("-\(f.deletions)")
                                    .foregroundStyle(ZiranColor.seal)
                            }
                        }
                        .font(ZiranFont.metadata)
                    }
                }
            }
        }
    }

    // MARK: - Backend & Capabilities

    private var backendSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("backend")
                .font(ZiranFont.status)
                .foregroundStyle(ZiranColor.ink3)

            HStack(spacing: 6) {
                Text(backendID)
                    .font(ZiranFont.metadata)
                    .foregroundStyle(ZiranColor.ink)
                Text("via ziran-v5")
                    .font(ZiranFont.metadata)
                    .foregroundStyle(ZiranColor.ink3)
            }

            FlowChipLayout(spacing: 5) {
                ForEach(caps.inspectorFlags, id: \.name) { item in
                    Text(item.name)
                        .font(ZiranFont.metadata)
                        .foregroundStyle(item.supported ? ZiranColor.ink2 : ZiranColor.ink3.opacity(0.45))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            RoundedRectangle(cornerRadius: 4)
                                .stroke(item.supported ? ZiranColor.line : ZiranColor.line.opacity(0.45), lineWidth: 1)
                        )
                }
            }
        }
    }

    // MARK: - Brush

    private var brushSection: some View {
        let model = record?.selectedModel ?? appState.settings.defaultModel ?? "default"
        let routes = appState.modelsByBackend[backendID] ?? []
        let activeEfforts = routes.first(where: { $0.model == model })?.efforts ?? ["low", "medium", "high"]
        let effort = record?.selectedEffort ?? appState.settings.defaultEffort ?? (activeEfforts.contains("medium") ? "medium" : activeEfforts.first ?? "medium")
        let effortIdx = activeEfforts.firstIndex(of: effort) ?? max(0, activeEfforts.count / 2)

        return VStack(alignment: .leading, spacing: 6) {
            Text("brush")
                .font(ZiranFont.status)
                .foregroundStyle(ZiranColor.ink3)

            Button {
                if caps.models { showInspectorBrushPopover.toggle() }
            } label: {
                VStack(alignment: .leading, spacing: 6) {
                    Text(model)
                        .font(ZiranFont.metadata)
                        .foregroundStyle(ZiranColor.ink)
                        .lineLimit(1)

                    if caps.reasoningEffort {
                        HStack(spacing: 5) {
                            ForEach(Array(activeEfforts.enumerated()), id: \.offset) { idx, _ in
                                let op = idx <= effortIdx ? (0.22 + Double(idx) / Double(max(1, activeEfforts.count - 1)) * 0.72) : 0.12
                                Circle()
                                    .fill(ZiranColor.ink.opacity(op))
                                    .frame(width: 9, height: 9)
                            }
                            Text(effort)
                                .font(ZiranFont.metadata)
                                .foregroundStyle(ZiranColor.ink3)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 4)
                .padding(.horizontal, 6)
                .wuHoverSurface(cornerRadius: 6)
                .contentShape(Rectangle())
            }
            .buttonStyle(WuPressButtonStyle())
            .disabled(!caps.models)
            .popover(isPresented: $showInspectorBrushPopover, arrowEdge: .leading) {
                BrushPopoverView(appState: appState, sessionID: sessionID)
            }
            .help(caps.models ? "Change model or effort (⇧⌘M)" : "Model selection unavailable on \(backendID)")
        }
    }

    // MARK: - Scene

    private var sceneSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("scene")
                .font(ZiranFont.status)
                .foregroundStyle(ZiranColor.ink3)

            if let img = SceneImageCache.shared.image(named: scene.paintingFilename) {
                Color.clear
                    .frame(height: 86)
                    .overlay {
                        Image(nsImage: img)
                            .resizable()
                            .scaledToFill()
                    }
                    .clipped()
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(ZiranColor.line, lineWidth: 1))
            }

            HStack {
                Text(scene.displayName)
                    .font(ZiranFont.body)
                    .foregroundStyle(ZiranColor.ink)
                Spacer()
                Menu {
                    ForEach(SceneKind.allCases) { candidate in
                        Button(candidate.displayName) {
                            appState.settings.setScene(candidate, for: sessionID, serverID: appState.settings.activeServerID)
                        }
                    }
                } label: {
                    Text("change")
                        .font(ZiranFont.status)
                        .foregroundStyle(ZiranColor.seal)
                        .underline(color: ZiranColor.line)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 2)
                        .wuHoverSurface(cornerRadius: 4)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
            }
        }
    }
}

/// Simple wrapping layout for capability chips inside the inspector.
private struct FlowChipLayout: Layout {
    var spacing: CGFloat = 5

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxW = proposal.width ?? 220
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowH: CGFloat = 0
        for sub in subviews {
            let s = sub.sizeThatFits(.unspecified)
            if x + s.width > maxW && x > 0 {
                x = 0
                y += rowH + spacing
                rowH = 0
            }
            x += s.width + spacing
            rowH = max(rowH, s.height)
        }
        return CGSize(width: maxW, height: y + rowH)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowH: CGFloat = 0
        for sub in subviews {
            let s = sub.sizeThatFits(.unspecified)
            if x + s.width > bounds.maxX && x > bounds.minX {
                x = bounds.minX
                y += rowH + spacing
                rowH = 0
            }
            sub.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(s))
            x += s.width + spacing
            rowH = max(rowH, s.height)
        }
    }
}
