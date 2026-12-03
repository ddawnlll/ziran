// WHY: Renders the conversation thread, viewport stubs, live tool/diff/reasoning streams, approvals, and composer.
// WHAT: ThreadView, DiffCardView, WuMarkdownBlock, PermissionCard, PendingSendRow, and SwipeThreadMonitor.
// WHERE: Views/ThreadView.swift — center column when ThreadSubView == .thread.
// INVARIANTS: Navigating/closing never cancels; Stop (⌘.) cancels only this session; reading banner never auto-scrolls; unconfirmed sends never auto-resend.

import AppKit
import SwiftUI

public struct ThreadView: View {
    @Bindable var appState: AppState
    public let sessionID: String

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var composerFocused: Bool
    @State private var sendPulse: Bool = false
    @State private var showReasoning: Bool = false
    @State private var isNearBottom: Bool = true
    @State private var viewportRequestTask: Task<Void, Never>?

    public init(appState: AppState, sessionID: String) {
        self.appState = appState
        self.sessionID = sessionID
    }

    private var record: ThreadRecord {
        appState.threads[sessionID] ?? ThreadRecord(session: SessionSummary(id: sessionID, status: "idle", updatedAtMs: 0))
    }

    private var caps: BackendCapabilities {
        appState.capabilities(forSessionID: sessionID)
    }

    private var agentKind: AgentKind {
        AgentKind.resolve(label: record.session.agentLabel, fallbackID: sessionID)
    }

    private var draftBinding: Binding<String> {
        Binding(
            get: { appState.settings.draft(for: sessionID, serverID: appState.settings.activeServerID) },
            set: { appState.settings.setDraft($0, for: sessionID, serverID: appState.settings.activeServerID) }
        )
    }

    private var isThreadEmpty: Bool {
        record.orderedIndices.isEmpty
            && record.liveTools.isEmpty
            && record.liveAssistantText.isEmpty
            && record.liveReasoningText.isEmpty
            && record.pendingSends.isEmpty
            && record.pendingPermissions.isEmpty
            && record.activeTurnID == nil
    }

    public var body: some View {
        VStack(spacing: 0) {
            threadHeader
                .frame(maxWidth: 760, alignment: .leading)
                .padding(.horizontal, 36)
                .padding(.top, 14)
                .padding(.bottom, 10)
                .frame(maxWidth: .infinity)

            if let banner = record.readingBanner {
                readingPositionBanner(banner)
                    .frame(maxWidth: 760, alignment: .leading)
                    .padding(.horizontal, 36)
                    .padding(.bottom, 10)
                    .frame(maxWidth: .infinity)
            }

            if !record.isAuthoritative || record.hasGap {
                savedStateNotice
                    .frame(maxWidth: 760, alignment: .leading)
                    .padding(.horizontal, 36)
                    .padding(.bottom, 8)
                    .frame(maxWidth: .infinity)
            }

            if let err = record.lastError, !err.isEmpty {
                errorNotice(err)
                    .frame(maxWidth: 760, alignment: .leading)
                    .padding(.horizontal, 36)
                    .padding(.bottom, 8)
                    .frame(maxWidth: .infinity)
            }

            ScrollViewReader { proxy in
                ZStack(alignment: .bottom) {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 14) {
                            if isThreadEmpty {
                                emptyThreadPlaceholder
                            }

                            ForEach(record.orderedIndices, id: \.self) { idx in
                                messageRow(at: idx)
                                    .id(idx)
                            }

                            liveTurnSection

                            ForEach(record.pendingSends) { pending in
                                PendingSendRow(
                                    pending: pending,
                                    onRetry: {
                                        Task { await appState.retryUnconfirmedSend(sessionID: sessionID, opID: pending.id) }
                                    },
                                    onEdit: {
                                        appState.editUnconfirmedSend(sessionID: sessionID, opID: pending.id)
                                    }
                                )
                            }

                            ForEach(record.pendingPermissions) { perm in
                                PermissionPromptCard(
                                    prompt: perm,
                                    allowShortcuts: !composerFocused,
                                    onAllowOnce: {
                                        Task { await appState.respondPermission(sessionID: sessionID, requestID: perm.requestID, allow: true) }
                                    },
                                    onAllowSession: {
                                        Task { await appState.respondPermission(sessionID: sessionID, requestID: perm.requestID, allow: true, alwaysInSession: true) }
                                    },
                                    onDeny: {
                                        Task { await appState.respondPermission(sessionID: sessionID, requestID: perm.requestID, allow: false) }
                                    }
                                )
                            }

                            Color.clear
                                .frame(height: 8)
                                .id("bottom")
                                .onAppear { isNearBottom = true }
                                .onDisappear { isNearBottom = false }
                        }
                        .frame(maxWidth: 760, alignment: .leading)
                        .padding(.horizontal, 36)
                        .padding(.vertical, 10)
                        .frame(maxWidth: .infinity)
                    }

                    if !isNearBottom && record.activeTurnID != nil {
                        Button {
                            withAnimation(ZiranMotion.ease(ZiranMotion.controlDuration, reducedMotion: reduceMotion)) {
                                proxy.scrollTo("bottom", anchor: .bottom)
                            }
                        } label: {
                            Text("jump to latest ↓")
                                .font(ZiranFont.mono(10.5))
                                .foregroundStyle(ZiranColor.ink)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 5)
                                .background(ZiranColor.panel, in: Capsule())
                                .overlay(Capsule().stroke(ZiranColor.line, lineWidth: 1))
                        }
                        .buttonStyle(WuPressButtonStyle())
                        .padding(.bottom, 10)
                        .transition(.opacity)
                    }
                }
                .onChange(of: appState.pendingScrollTarget?.index) { _, targetIdx in
                    guard let target = appState.pendingScrollTarget, target.sessionID == sessionID else { return }
                    withAnimation(ZiranMotion.ease(ZiranMotion.columnFoldDuration, reducedMotion: reduceMotion)) {
                        proxy.scrollTo(targetIdx ?? target.index, anchor: .center)
                    }
                    appState.pendingScrollTarget = nil
                }
                .onChange(of: record.liveAssistantText.count) { _, _ in
                    if isNearBottom {
                        proxy.scrollTo("bottom", anchor: .bottom)
                    }
                }
                .onChange(of: record.liveTools.count) { _, _ in
                    if isNearBottom {
                        withAnimation(ZiranMotion.ease(ZiranMotion.controlDuration, reducedMotion: reduceMotion)) {
                            proxy.scrollTo("bottom", anchor: .bottom)
                        }
                    }
                }
                .onChange(of: record.pendingSends.count) { _, _ in
                    withAnimation(ZiranMotion.ease(ZiranMotion.controlDuration, reducedMotion: reduceMotion)) {
                        proxy.scrollTo("bottom", anchor: .bottom)
                    }
                }
            }

            composerArea
                .frame(maxWidth: 760, alignment: .leading)
                .padding(.horizontal, 36)
                .padding(.top, 8)
                .padding(.bottom, 14)
                .frame(maxWidth: .infinity)
        }
        .background(SwipeThreadBridge { offset in
            Task { await appState.selectRelativeThread(offset: offset) }
        })
        .id(sessionID)
        .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 5)))
        .animation(ZiranMotion.ease(ZiranMotion.threadSwitchDuration, reducedMotion: reduceMotion), value: sessionID)
        .animation(ZiranMotion.ease(ZiranMotion.controlDuration, reducedMotion: reduceMotion), value: record.activeTurnID != nil)
    }

    // MARK: - Header & Banners

    private var threadHeader: some View {
        let titleText = record.session.title ?? sessionID
        return HStack(alignment: .center, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(titleText)
                    .font(ZiranFont.serif(28, weight: .medium, relativeTo: .largeTitle))
                    .foregroundStyle(ZiranColor.ink)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(titleText)

                HStack(spacing: 6) {
                    Text(agentKind.rawValue)
                    Text("·")
                    Text(record.session.resolvedBackendID)
                    Text("·")
                    Text(headerStatus)
                }
                .font(ZiranFont.mono(11.5))
                .foregroundStyle(ZiranColor.ink3)
                .lineLimit(1)
            }
            Spacer()
            SealView(kind: agentKind, size: 32)
        }
    }

    /// Calm centered prompt shown for a fresh thread with no messages yet.
    private var emptyThreadPlaceholder: some View {
        VStack(spacing: 10) {
            SealView(kind: agentKind, size: 30)
            Text("\(agentKind.rawValue) is free. Say what needs doing.")
                .font(ZiranFont.serif(16, italic: true))
                .foregroundStyle(ZiranColor.ink3)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 48)
        .padding(.bottom, 24)
    }

    private var headerStatus: String {
        if !record.pendingPermissions.isEmpty { return "waiting for you" }
        if record.activeTurnID != nil { return "working" }
        if record.session.status == "done" { return "finished" }
        return record.session.status
    }

    private func readingPositionBanner(_ pos: ReadingPosition) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "iphone")
                .font(.system(size: 13))
                .foregroundStyle(ZiranColor.ink3)
            Text("You were reading this on another device (message \(pos.messageIndex + 1)).")
                .font(ZiranFont.serif(14.5))
                .foregroundStyle(ZiranColor.ink2)
            Spacer()
            Button("go there") {
                appState.jumpToReadingPosition(sessionID: sessionID)
            }
            .buttonStyle(.plain)
            .font(ZiranFont.serif(14, italic: true))
            .foregroundStyle(ZiranColor.seal)
            .underline()

            Button {
                appState.dismissReadingBanner(sessionID: sessionID)
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11))
                    .foregroundStyle(ZiranColor.ink3)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(ZiranColor.paper2.opacity(0.7), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(ZiranColor.line, lineWidth: 1))
    }

    private var savedStateNotice: some View {
        HStack(spacing: 8) {
            Circle().fill(ZiranColor.seal).frame(width: 6, height: 6)
            Text(record.hasGap ? "Event gap detected — refreshed history from server." : "Saved on this Mac · reconciling with server…")
                .font(ZiranFont.serif(13.5, italic: true))
                .foregroundStyle(ZiranColor.ink3)
            Spacer()
        }
    }

    private func errorNotice(_ message: String) -> some View {
        HStack(spacing: 8) {
            Circle().fill(ZiranColor.seal).frame(width: 7, height: 7)
            Text(message)
                .font(ZiranFont.serif(14))
                .foregroundStyle(ZiranColor.ink2)
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(ZiranColor.paper2.opacity(0.6), in: RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).stroke(ZiranColor.seal.opacity(0.45), lineWidth: 1))
    }

    // MARK: - History Rows & Viewport Lazy Loading

    @ViewBuilder
    private func messageRow(at index: Int) -> some View {
        if let item = record.itemsByIndex[index] {
            if item.stub == true || item.content == nil {
                stubRow(index: index, preview: item.preview)
                    .onAppear {
                        requestViewportAround(index)
                    }
            } else {
                renderedItem(item)
                    .onAppear {
                        appState.reportReadingPosition(sessionID: sessionID, messageIndex: index)
                    }
            }
        } else {
            stubRow(index: index, preview: nil)
                .onAppear {
                    requestViewportAround(index)
                }
        }
    }

    private func stubRow(index: Int, preview: String?) -> some View {
        HStack(spacing: 10) {
            Text("\(index + 1)·")
                .font(ZiranFont.mono(11))
                .foregroundStyle(ZiranColor.ink3)
            Text(preview ?? "loading message…")
                .font(ZiranFont.serif(14.5, italic: true))
                .foregroundStyle(ZiranColor.ink3)
                .lineLimit(1)
            Spacer()
        }
        .padding(.vertical, 4)
    }

    /// Requests a bounded viewport window around `index` (debounced so rapid scrolling coalesces).
    private func requestViewportAround(_ index: Int) {
        viewportRequestTask?.cancel()
        viewportRequestTask = Task {
            try? await Task.sleep(for: .milliseconds(90))
            guard !Task.isCancelled else { return }
            let start = max(0, index - 8)
            let end = index + 12
            await appState.loadViewport(sessionID: sessionID, startIndex: start, endIndex: end)
        }
    }

    @ViewBuilder
    private func renderedItem(_ item: HistoryItem) -> some View {
        let content = item.content ?? ""
        switch item.role {
        case "user":
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("\(item.index + 1)›")
                    .font(ZiranFont.mono(12))
                    .foregroundStyle(ZiranColor.seal)
                Text(content)
                    .font(ZiranFont.serif(17))
                    .foregroundStyle(ZiranColor.ink)
                    .lineSpacing(4)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            .padding(.top, 4)

        case "tool":
            let entry: ToolCallEntry = {
                if let callID = item.toolCallID, let cached = record.toolsByCallID[callID] {
                    return cached
                }
                let name = item.toolName ?? "tool"
                let parsed = ToolParser.parse(name: name, input: content, output: content)
                return ToolCallEntry(
                    id: item.toolCallID ?? "hist-\(item.index)",
                    name: name,
                    summary: parsed.summary,
                    input: "",
                    output: content,
                    meta: parsed.meta,
                    isDone: true,
                    presentation: parsed.presentation
                )
            }()
            VStack(alignment: .leading, spacing: 6) {
                if let reasoning = record.reasoningByIndex[item.index] {
                    CompletedReasoningDisclosure(reasoning: reasoning)
                }
                ToolCallRowView(entry: entry)
            }

        default:
            VStack(alignment: .leading, spacing: 6) {
                if let reasoning = record.reasoningByIndex[item.index] {
                    CompletedReasoningDisclosure(reasoning: reasoning)
                }
                WuMarkdownView(text: content)
            }
        }
    }

    // MARK: - Live Streaming Turn

    @ViewBuilder
    private var liveTurnSection: some View {
        if !record.liveReasoningText.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Button {
                    withAnimation(ZiranMotion.ease(ZiranMotion.foldDuration, reducedMotion: reduceMotion)) {
                        showReasoning.toggle()
                    }
                } label: {
                    HStack(spacing: 6) {
                        Circle()
                            .trim(from: 0.08, to: 0.92)
                            .stroke(ZiranColor.ink3, lineWidth: 1.4)
                            .frame(width: 11, height: 11)
                        Text(record.activeTurnID != nil ? "thinking…" : "thought")
                            .font(ZiranFont.serif(14, italic: true))
                            .foregroundStyle(ZiranColor.ink3)
                        Text("›")
                            .font(ZiranFont.mono(12))
                            .foregroundStyle(ZiranColor.ink3)
                            .rotationEffect(.degrees(showReasoning ? 90 : 0))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if showReasoning {
                    Text(record.liveReasoningText)
                        .font(ZiranFont.serif(14.5, italic: true))
                        .foregroundStyle(ZiranColor.ink3)
                        .textSelection(.enabled)
                        .padding(.leading, 14)
                        .padding(.vertical, 4)
                        .overlay(alignment: .leading) {
                            Rectangle().fill(ZiranColor.ink3.opacity(0.4)).frame(width: 1.5)
                        }
                        .transition(.opacity)
                }
            }
        }

        ForEach(record.liveTools) { tool in
            ToolCallRowView(entry: tool)
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(x: -4)))
        }

        if !record.liveAssistantText.isEmpty {
            WuMarkdownView(text: record.liveAssistantText)
        } else if record.activeTurnID != nil && record.liveTools.isEmpty {
            HStack(spacing: 8) {
                BrailleSpinnerView(color: ZiranColor.blue, size: 13)
                Text("working…")
                    .font(ZiranFont.serif(15, italic: true))
                    .foregroundStyle(ZiranColor.ink3)
            }
            .transition(.opacity)
        }
    }

    // MARK: - Composer

    private var composerArea: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .bottom, spacing: 10) {
                TextField("write to \(agentKind.rawValue)…", text: draftBinding, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(ZiranFont.serif(17))
                    .foregroundStyle(ZiranColor.ink)
                    .focused($composerFocused)
                    .lineLimit(1...6)
                    .padding(.vertical, 8)
                    .overlay(alignment: .bottom) {
                        Rectangle()
                            .fill(composerFocused ? ZiranColor.seal : ZiranColor.ink3.opacity(0.45))
                            .frame(height: composerFocused ? 1.5 : 1)
                            .animation(ZiranMotion.ease(ZiranMotion.hoverDuration, reducedMotion: reduceMotion), value: composerFocused)
                    }
                    .onSubmit {
                        triggerSend()
                    }

                if record.activeTurnID != nil && caps.cancel {
                    Button {
                        Task { await appState.stopTurn(sessionID: sessionID) }
                    } label: {
                        HStack(spacing: 6) {
                            Text("stop")
                                .font(ZiranFont.serif(14.5))
                            Text("⌘.")
                                .font(ZiranFont.mono(10))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .overlay(RoundedRectangle(cornerRadius: 4).stroke(ZiranColor.line, lineWidth: 1))
                        }
                        .foregroundStyle(ZiranColor.ink2)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(ZiranColor.paper2.opacity(0.75), in: RoundedRectangle(cornerRadius: 7))
                        .overlay(RoundedRectangle(cornerRadius: 7).stroke(ZiranColor.line, lineWidth: 1))
                    }
                    .buttonStyle(WuPressButtonStyle())
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.96)))
                }

                sendStampButton
            }

            HStack {
                Text("\(appState.serverName) · \(record.session.workingDir ?? "~")")
                    .font(ZiranFont.mono(10.5))
                    .foregroundStyle(ZiranColor.ink3)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                Text(composerHint)
                    .font(ZiranFont.mono(10.5))
                    .foregroundStyle(ZiranColor.ink3)
                    .lineLimit(1)
            }
        }
    }

    private var composerHint: String {
        if record.activeTurnID != nil {
            return caps.steering ? "↩ steer while it works" : "↩ send (backend waits for current turn)"
        }
        return "↩ send"
    }

    private var sendStampButton: some View {
        let isEmpty = draftBinding.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return Button {
            triggerSend()
        } label: {
            SendArrowShape()
                .stroke(ZiranColor.onSeal, style: StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round))
                .frame(width: 22, height: 22)
                .frame(width: 36, height: 36)
                .background(RoughSealShape().fill(ZiranColor.seal.opacity(isEmpty ? 0.5 : 1.0)))
                .clipShape(RoundedRectangle(cornerRadius: 5))
                .scaleEffect(sendPulse && !reduceMotion ? 0.91 : 1.0)
                .rotationEffect(.degrees(sendPulse && !reduceMotion ? -4 : 0))
                .animation(ZiranMotion.ease(ZiranMotion.sendStampDuration, reducedMotion: reduceMotion), value: sendPulse)
        }
        .buttonStyle(.plain)
        .disabled(isEmpty)
        .help("Send (↩)")
    }

    private func triggerSend() {
        let text = draftBinding.wrappedValue
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        if !reduceMotion {
            sendPulse = true
            Task {
                try? await Task.sleep(for: .milliseconds(110))
                sendPulse = false
            }
        }
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        Task {
            await appState.sendPrompt(sessionID: sessionID, rawText: text)
        }
    }
}

/// Calm foldable reasoning block preserved after turn_done ("thought for 4s ›").
private struct CompletedReasoningDisclosure: View {
    let reasoning: CompletedReasoning
    @State private var isExpanded: Bool = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button {
                withAnimation(ZiranMotion.ease(ZiranMotion.foldDuration, reducedMotion: reduceMotion)) {
                    isExpanded.toggle()
                }
            } label: {
                HStack(spacing: 6) {
                    Circle()
                        .trim(from: 0.08, to: 0.92)
                        .stroke(ZiranColor.ink3, lineWidth: 1.4)
                        .frame(width: 11, height: 11)
                    Text("thought for \(reasoning.durationSeconds)s")
                        .font(ZiranFont.serif(14, italic: true))
                        .foregroundStyle(ZiranColor.ink3)
                    Text("›")
                        .font(ZiranFont.mono(12))
                        .foregroundStyle(ZiranColor.ink3)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                Text(reasoning.text)
                    .font(ZiranFont.serif(14.5, italic: true))
                    .foregroundStyle(ZiranColor.ink3)
                    .textSelection(.enabled)
                    .padding(.leading, 14)
                    .padding(.vertical, 4)
                    .overlay(alignment: .leading) {
                        Rectangle().fill(ZiranColor.ink3.opacity(0.4)).frame(width: 1.5)
                    }
                    .transition(.opacity)
            }
        }
    }
}

// MARK: - Tool Call & Diff Card

private struct ToolCallRowView: View {
    let entry: ToolCallEntry
    @State private var expanded: Bool = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(ZiranMotion.ease(ZiranMotion.foldDuration, reducedMotion: reduceMotion)) {
                    expanded.toggle()
                }
            } label: {
                HStack(spacing: 10) {
                    if entry.isDone {
                        Circle()
                            .stroke(ZiranColor.seal, lineWidth: 1.5)
                            .frame(width: 13, height: 13)
                            .transition(.opacity)
                    } else {
                        BrailleSpinnerView(color: ZiranColor.blue, size: 12)
                            .frame(width: 13)
                            .transition(.opacity)
                    }

                    Text(entry.name)
                        .font(ZiranFont.mono(11.5))
                        .foregroundStyle(ZiranColor.ink)
                        .frame(minWidth: 52, alignment: .leading)

                    Text(entry.summary)
                        .font(ZiranFont.serif(15.5, italic: !entry.isDone))
                        .foregroundStyle(ZiranColor.ink2)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .help(entry.summary)

                    Spacer()

                    if !entry.isDone {
                        Text(entry.startedAt, style: .timer)
                            .font(ZiranFont.mono(11))
                            .foregroundStyle(ZiranColor.blue)
                            .contentTransition(.numericText())
                    } else if !entry.meta.isEmpty {
                        toolMetaView(entry.meta)
                    }
                }
                .padding(.horizontal, 4)
                .padding(.vertical, 3)
                .wuHoverSurface(cornerRadius: 6)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if !entry.isDone {
                InkFlowLine()
                    .padding(.leading, 23)
                    .transition(.opacity)
            }

            switch entry.presentation {
            case .diff(let diff):
                DiffCardView(diff: diff)
                    .padding(.leading, 23)

            case .searchResults(_, let hits) where expanded:
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(hits, id: \.self) { hit in
                        Text(hit)
                            .font(ZiranFont.mono(11))
                            .foregroundStyle(ZiranColor.ink2)
                            .lineLimit(2)
                    }
                }
                .padding(10)
                .padding(.leading, 23)

            case .webFetch(let url, let preview) where expanded:
                VStack(alignment: .leading, spacing: 4) {
                    Text(url)
                        .font(ZiranFont.mono(11))
                        .foregroundStyle(ZiranColor.seal)
                    if !preview.isEmpty {
                        Text(preview)
                            .font(ZiranFont.serif(14))
                            .foregroundStyle(ZiranColor.ink2)
                    }
                }
                .padding(10)
                .background(ZiranColor.paper2.opacity(0.65), in: RoundedRectangle(cornerRadius: 7))
                .padding(.leading, 23)

            case .browserAction(let url, let actions) where expanded:
                VStack(alignment: .leading, spacing: 4) {
                    if !url.isEmpty {
                        Text(url).font(ZiranFont.mono(11)).foregroundStyle(ZiranColor.seal)
                    }
                    ForEach(actions, id: \.self) { act in
                        Text("· \(act)").font(ZiranFont.mono(11)).foregroundStyle(ZiranColor.ink2)
                    }
                }
                .padding(10)
                .background(ZiranColor.paper2.opacity(0.65), in: RoundedRectangle(cornerRadius: 7))
                .padding(.leading, 23)

            default:
                if expanded && !entry.output.isEmpty {
                    ScrollView(.horizontal) {
                        Text(entry.output.prefix(2500))
                            .font(ZiranFont.mono(11))
                            .foregroundStyle(ZiranColor.ink2)
                            .textSelection(.enabled)
                    }
                    .padding(10)
                    .background(ZiranColor.paper2.opacity(0.75), in: RoundedRectangle(cornerRadius: 7))
                    .overlay(RoundedRectangle(cornerRadius: 7).stroke(ZiranColor.line, lineWidth: 1))
                    .padding(.leading, 23)
                }
            }
        }
    }

    /// Renders `+N -M` tool stats with green additions and indigo-seal deletions, falling back to muted ink3.
    @ViewBuilder
    private func toolMetaView(_ meta: String) -> some View {
        let parts = meta.split(separator: " ")
        if parts.contains(where: { $0.hasPrefix("+") || $0.hasPrefix("-") }) {
            HStack(spacing: 5) {
                ForEach(Array(parts.enumerated()), id: \.offset) { _, part in
                    let str = String(part)
                    Text(str)
                        .foregroundStyle(str.hasPrefix("+") ? ZiranColor.green : (str.hasPrefix("-") ? ZiranColor.seal : ZiranColor.ink3))
                }
            }
            .font(ZiranFont.mono(11))
        } else {
            Text(meta)
                .font(ZiranFont.mono(11))
                .foregroundStyle(ZiranColor.ink3)
        }
    }
}

private struct DiffCardView: View {
    let diff: DiffBlock

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(diff.path)
                    .font(ZiranFont.mono(11.5))
                    .foregroundStyle(ZiranColor.ink3)
                    .lineLimit(1)
                    .truncationMode(.head)
                    .help(diff.path)
                Spacer()
                HStack(spacing: 5) {
                    if diff.additions > 0 {
                        Text("+\(diff.additions)").foregroundStyle(ZiranColor.green)
                    }
                    if diff.deletions > 0 {
                        Text("-\(diff.deletions)").foregroundStyle(ZiranColor.seal)
                    }
                }
                .font(ZiranFont.mono(11))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .overlay(alignment: .bottom) {
                Rectangle().fill(ZiranColor.line).frame(height: 1)
            }

            ScrollView(.horizontal, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(diff.lines) { line in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text(line.lineNumber.map(String.init) ?? "")
                                .font(ZiranFont.mono(10.5))
                                .foregroundStyle(ZiranColor.ink3.opacity(0.8))
                                .frame(width: 28, alignment: .trailing)

                            Text(prefix(for: line.kind) + line.text)
                                .font(ZiranFont.mono(11.5))
                                .foregroundStyle(color(for: line.kind))
                                .strikethrough(line.kind == .deletion, color: ZiranColor.seal)
                                .fixedSize(horizontal: true, vertical: false)
                                .textSelection(.enabled)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 2)
                    }
                }
                .padding(.vertical, 4)
            }
        }
        .background(ZiranColor.paper2, in: RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).stroke(ZiranColor.line, lineWidth: 1))
    }

    private func prefix(for kind: DiffLine.Kind) -> String {
        switch kind {
        case .context: return "  "
        case .deletion: return "- "
        case .addition: return "+ "
        }
    }

    private func color(for kind: DiffLine.Kind) -> Color {
        switch kind {
        case .context: return ZiranColor.ink2
        case .deletion: return ZiranColor.seal
        case .addition: return ZiranColor.green
        }
    }
}

// MARK: - Pending Send & Permission Cards

private struct PendingSendRow: View {
    let pending: PendingMessage
    let onRetry: () -> Void
    let onEdit: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("›")
                    .font(ZiranFont.mono(12))
                    .foregroundStyle(ZiranColor.seal)
                Text(pending.text)
                    .font(ZiranFont.serif(16.5))
                    .foregroundStyle(ZiranColor.ink)
            }
            HStack(spacing: 10) {
                Text(pending.state.label)
                    .font(ZiranFont.mono(10.5))
                    .foregroundStyle(pending.state.isUnconfirmed ? ZiranColor.seal : ZiranColor.ink3)

                if pending.state.isUnconfirmed {
                    Button("Retry", action: onRetry)
                        .buttonStyle(.plain)
                        .font(ZiranFont.mono(10.5))
                        .foregroundStyle(ZiranColor.seal)
                        .underline()
                    Button("Edit", action: onEdit)
                        .buttonStyle(.plain)
                        .font(ZiranFont.mono(10.5))
                        .foregroundStyle(ZiranColor.ink2)
                        .underline()
                }
            }
            .padding(.leading, 18)
        }
        .padding(.vertical, 4)
    }
}

private struct PermissionPromptCard: View {
    let prompt: PermissionPrompt
    let allowShortcuts: Bool
    let onAllowOnce: () -> Void
    let onAllowSession: () -> Void
    let onDeny: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Circle().fill(ZiranColor.seal).frame(width: 8, height: 8)
                Text("asks to run \(prompt.toolName)")
                    .font(ZiranFont.serif(15, italic: true))
                    .foregroundStyle(ZiranColor.ink)
            }

            Text(prompt.description)
                .font(ZiranFont.mono(12))
                .foregroundStyle(ZiranColor.ink2)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)

            HStack(spacing: 8) {
                allowOnceButton
                Button(action: onAllowSession) {
                    Text("Always in thread")
                        .font(ZiranFont.serif(14))
                        .foregroundStyle(ZiranColor.ink2)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(ZiranColor.paper, in: RoundedRectangle(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(ZiranColor.line, lineWidth: 1))
                }
                .buttonStyle(WuPressButtonStyle())
                .disabled(prompt.isSubmitting)

                Spacer()
                denyButton
            }
        }
        .padding(14)
        .background(ZiranColor.paper2, in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(ZiranColor.seal.opacity(0.45), lineWidth: 1))
    }

    @ViewBuilder
    private var allowOnceButton: some View {
        let btn = Button(action: onAllowOnce) {
            Text(allowShortcuts ? "Allow once ↩" : "Allow once")
                .font(ZiranFont.serif(14.5, weight: .medium))
                .foregroundStyle(ZiranColor.onSeal)
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(ZiranColor.seal, in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(WuPressButtonStyle())
        .disabled(prompt.isSubmitting)

        if allowShortcuts {
            btn.keyboardShortcut(.defaultAction)
        } else {
            btn
        }
    }

    @ViewBuilder
    private var denyButton: some View {
        let btn = Button(action: onDeny) {
            Text(allowShortcuts ? "Deny esc" : "Deny")
                .font(ZiranFont.serif(14.5))
                .foregroundStyle(ZiranColor.ink3)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .wuHoverSurface(cornerRadius: 6)
        }
        .buttonStyle(WuPressButtonStyle())
        .disabled(prompt.isSubmitting)

        if allowShortcuts {
            btn.keyboardShortcut(.cancelAction)
        } else {
            btn
        }
    }
}

// MARK: - Lightweight Markdown View (EB Garamond prose + JetBrains Mono code blocks)

private struct WuMarkdownView: View {
    let text: String

    private enum Segment: Identifiable {
        case prose(id: Int, text: String)
        case code(id: Int, lang: String, code: String)

        var id: Int {
            switch self {
            case .prose(let id, _): return id
            case .code(let id, _, _): return id
            }
        }
    }

    private var segments: [Segment] {
        var result: [Segment] = []
        var buffer: [String] = []
        var codeBuffer: [String] = []
        var inCode = false
        var codeLang = ""
        var nextID = 0

        for line in text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) {
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                if inCode {
                    result.append(.code(id: nextID, lang: codeLang, code: codeBuffer.joined(separator: "\n")))
                    nextID += 1
                    codeBuffer.removeAll()
                    codeLang = ""
                    inCode = false
                } else {
                    if !buffer.isEmpty {
                        result.append(.prose(id: nextID, text: buffer.joined(separator: "\n")))
                        nextID += 1
                        buffer.removeAll()
                    }
                    codeLang = String(line.trimmingCharacters(in: .whitespaces).dropFirst(3))
                    inCode = true
                }
            } else if inCode {
                codeBuffer.append(line)
            } else {
                buffer.append(line)
            }
        }
        if inCode && !codeBuffer.isEmpty {
            result.append(.code(id: nextID, lang: codeLang, code: codeBuffer.joined(separator: "\n")))
        } else if !buffer.isEmpty {
            result.append(.prose(id: nextID, text: buffer.joined(separator: "\n")))
        }
        return result
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(segments) { seg in
                switch seg {
                case .prose(_, let block):
                    if let attr = try? AttributedString(
                        markdown: block,
                        options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
                    ) {
                        Text(attr)
                            .font(ZiranFont.serif(16.5))
                            .foregroundStyle(ZiranColor.ink)
                            .lineSpacing(5)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    } else {
                        Text(block)
                            .font(ZiranFont.serif(16.5))
                            .foregroundStyle(ZiranColor.ink)
                            .lineSpacing(5)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }

                case .code(_, let lang, let code):
                    CodeBlockCard(lang: lang, code: code)
                }
            }
        }
    }
}

/// Code block card with horizontal scrolling and brief "copied" feedback.
private struct CodeBlockCard: View {
    let lang: String
    let code: String
    @State private var copied: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(lang.isEmpty ? "code" : lang)
                    .font(ZiranFont.mono(10.5))
                    .foregroundStyle(ZiranColor.ink3)
                Spacer()
                Button(copied ? "copied" : "copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(code, forType: .string)
                    copied = true
                    Task {
                        try? await Task.sleep(for: .milliseconds(1400))
                        copied = false
                    }
                }
                .buttonStyle(WuPressButtonStyle())
                .font(ZiranFont.mono(10.5))
                .foregroundStyle(copied ? ZiranColor.green : ZiranColor.seal)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .overlay(alignment: .bottom) { Rectangle().fill(ZiranColor.line).frame(height: 1) }

            ScrollView(.horizontal) {
                Text(code)
                    .font(ZiranFont.mono(12))
                    .foregroundStyle(ZiranColor.ink)
                    .fixedSize(horizontal: true, vertical: false)
                    .textSelection(.enabled)
                    .padding(12)
            }
        }
        .background(ZiranColor.paper2, in: RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).stroke(ZiranColor.line, lineWidth: 1))
    }
}

// MARK: - AppKit Two-Finger Swipe Bridge

private struct SwipeThreadBridge: NSViewRepresentable {
    let onSwipe: (Int) -> Void

    func makeNSView(context: Context) -> SwipeCaptureView {
        let v = SwipeCaptureView()
        v.onSwipe = onSwipe
        return v
    }

    func updateNSView(_ nsView: SwipeCaptureView, context: Context) {
        nsView.onSwipe = onSwipe
    }
}

private final class SwipeCaptureView: NSView {
    var onSwipe: ((Int) -> Void)?

    override var acceptsFirstResponder: Bool { false }

    override func wantsScrollEventsForSwipeTracking(on axis: NSEvent.GestureAxis) -> Bool {
        axis == .horizontal
    }

    override func scrollWheel(with event: NSEvent) {
        if NSEvent.isSwipeTrackingFromScrollEventsEnabled && abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) && abs(event.scrollingDeltaX) > 2 {
            event.trackSwipeEvent(options: [.lockDirection], dampenAmountThresholdMin: -1, max: 1) { gestureAmount, phase, _, _ in
                if phase == .ended {
                    if gestureAmount <= -0.45 {
                        self.onSwipe?(1)
                    } else if gestureAmount >= 0.45 {
                        self.onSwipe?(-1)
                    }
                }
            }
        }
        super.scrollWheel(with: event)
    }
}
