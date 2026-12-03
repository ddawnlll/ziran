// WHY: Renders the right inspector column matching Mac-Main.dc.html (steps, files touched, backend capabilities, brush, scene).
// WHAT: InspectorView showing live steps, touched files, capability chips for jcode/pu, current brush, and scene switcher.
// WHERE: Views/InspectorView.swift — mounted inside MainWindowView's `.inspector(isPresented:)`.
// INVARIANTS: Capability chips reflect actual declared BackendCapabilities (pu hides plan/swarm/steering/permissions/effort and shows checkpoints).

import SwiftUI

public struct InspectorView: View {
    @Bindable var appState: AppState
    public let sessionID: String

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
                        .font(ZiranFont.serif(13, italic: true))
                        .foregroundStyle(ZiranColor.ink3)
                    Spacer()
                    if caps.plan && !plan.isEmpty {
                        Button("the whole plan") {
                            appState.threadSubView = .plan
                        }
                        .buttonStyle(.plain)
                        .font(ZiranFont.serif(12.5, italic: true))
                        .foregroundStyle(ZiranColor.seal)
                    }
                }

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

    private func stepTimelineRow(label: String, text: String, isDone: Bool, isActive: Bool) -> some View {
        HStack(spacing: 8) {
            Circle()
                .fill(isDone ? ZiranColor.seal : Color.clear)
                .overlay(
                    Circle()
                        .stroke(isDone ? ZiranColor.seal : (isActive ? ZiranColor.blue : ZiranColor.ink3), lineWidth: 1.4)
                )
                .frame(width: 9, height: 9)

            Text(label)
                .font(ZiranFont.mono(10.5))
                .foregroundStyle(ZiranColor.ink3)
                .frame(width: 44, alignment: .leading)
                .lineLimit(1)

            Text(text)
                .font(ZiranFont.serif(14))
                .foregroundStyle(isDone || isActive ? ZiranColor.ink2 : ZiranColor.ink3)
                .lineLimit(1)
        }
    }

    // MARK: - Files Touched

    @ViewBuilder
    private var filesTouchedSection: some View {
        let files = record?.filesTouched ?? []
        if !files.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("files touched")
                    .font(ZiranFont.serif(13, italic: true))
                    .foregroundStyle(ZiranColor.ink3)

                ForEach(files) { f in
                    HStack {
                        Text(f.path)
                            .font(ZiranFont.mono(11))
                            .foregroundStyle(ZiranColor.ink2)
                            .lineLimit(1)
                            .truncationMode(.head)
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
                        .font(ZiranFont.mono(10.5))
                    }
                }
            }
        }
    }

    // MARK: - Backend & Capabilities

    private var backendSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("backend")
                .font(ZiranFont.serif(13, italic: true))
                .foregroundStyle(ZiranColor.ink3)

            HStack(spacing: 6) {
                Text(backendID)
                    .font(ZiranFont.mono(12, weight: .medium))
                    .foregroundStyle(ZiranColor.ink)
                Text("via ziran-v5")
                    .font(ZiranFont.mono(11))
                    .foregroundStyle(ZiranColor.ink3)
            }

            FlowChipLayout(spacing: 5) {
                ForEach(caps.inspectorFlags, id: \.name) { item in
                    Text(item.name)
                        .font(ZiranFont.mono(10))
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
        VStack(alignment: .leading, spacing: 6) {
            Text("brush")
                .font(ZiranFont.serif(13, italic: true))
                .foregroundStyle(ZiranColor.ink3)

            let model = record?.selectedModel ?? appState.settings.defaultModel ?? "default"
            Text(model)
                .font(ZiranFont.mono(12))
                .foregroundStyle(ZiranColor.ink)

            if caps.reasoningEffort {
                let effort = record?.selectedEffort ?? appState.settings.defaultEffort ?? "medium"
                HStack(spacing: 5) {
                    let level = effort == "high" ? 3 : (effort == "low" ? 1 : 2)
                    ForEach(0..<3, id: \.self) { idx in
                        Circle()
                            .fill(idx < level ? ZiranColor.ink2 : ZiranColor.line)
                            .frame(width: 7, height: 7)
                    }
                    Text(effort)
                        .font(ZiranFont.mono(10.5))
                        .foregroundStyle(ZiranColor.ink3)
                }
            }
        }
    }

    // MARK: - Scene

    private var sceneSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("scene")
                .font(ZiranFont.serif(13, italic: true))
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
                    .font(ZiranFont.serif(14.5))
                    .foregroundStyle(ZiranColor.ink)
                Spacer()
                Menu("change") {
                    ForEach(SceneKind.allCases) { candidate in
                        Button(candidate.displayName) {
                            appState.settings.setScene(candidate, for: sessionID, serverID: appState.settings.activeServerID)
                        }
                    }
                }
                .menuStyle(.borderlessButton)
                .font(ZiranFont.serif(13, italic: true))
                .foregroundStyle(ZiranColor.seal)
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
