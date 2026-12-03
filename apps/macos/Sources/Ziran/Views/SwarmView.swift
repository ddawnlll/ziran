// WHY: Renders the Swarm view matching Mac-Swarm.dc.html when the thread's backend supports `swarm`.
// WHAT: SwarmView displaying parsed swarm stream messages/notices and honest notice for per-agent controls not yet in adapter-v5.
// WHERE: Views/SwarmView.swift — shown in MainWindowView when ThreadSubView == .swarm and caps.swarm == true.
// INVARIANTS: Never invents sample agents or fake swarm chats; direct per-agent message/stop shows honest unavailability note.

import SwiftUI

public struct SwarmView: View {
    @Bindable var appState: AppState
    public let sessionID: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(appState: AppState, sessionID: String) {
        self.appState = appState
        self.sessionID = sessionID
    }

    private var record: ThreadRecord {
        appState.threads[sessionID] ?? ThreadRecord(session: SessionSummary(id: sessionID, status: "idle", updatedAtMs: 0))
    }

    private var relatedChildSessions: [SessionSummary] {
        appState.sessions.filter { $0.parentSessionID == sessionID }
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Swarm")
                            .font(ZiranFont.serif(28, weight: .medium, relativeTo: .largeTitle))
                            .foregroundStyle(ZiranColor.ink)
                        Text("\(record.session.title ?? sessionID) · \(record.session.resolvedBackendID)")
                            .font(ZiranFont.mono(11.5))
                            .foregroundStyle(ZiranColor.ink3)
                    }
                    Spacer()
                    SealView(kind: AgentKind.resolve(label: record.session.agentLabel, fallbackID: sessionID), size: 32)
                }

                if !relatedChildSessions.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("worker sessions")
                            .font(ZiranFont.serif(13.5, italic: true))
                            .foregroundStyle(ZiranColor.ink3)
                        ForEach(relatedChildSessions) { child in
                            Button {
                                Task { await appState.openSession(child.id) }
                            } label: {
                                HStack(spacing: 10) {
                                    SealView(kind: AgentKind.resolve(label: child.agentLabel, fallbackID: child.id), size: 22)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(child.title ?? child.id)
                                            .font(ZiranFont.serif(15.5))
                                            .foregroundStyle(ZiranColor.ink)
                                        Text(child.status)
                                            .font(ZiranFont.mono(11))
                                            .foregroundStyle(ZiranColor.ink3)
                                    }
                                    Spacer()
                                    ThreadStatusMark(state: appState.visualState(for: child))
                                }
                                .padding(10)
                                .background(ZiranColor.paper2.opacity(0.55), in: RoundedRectangle(cornerRadius: 8))
                                .overlay(RoundedRectangle(cornerRadius: 8).stroke(ZiranColor.line, lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                if record.swarmMessages.isEmpty && relatedChildSessions.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("No swarm activity in this thread yet.")
                            .font(ZiranFont.serif(16.5))
                            .foregroundStyle(ZiranColor.ink2)
                        Text("Direct per-agent swarm messaging and stopping individual workers are not available on this server yet.")
                            .font(ZiranFont.serif(14, italic: true))
                            .foregroundStyle(ZiranColor.ink3)
                    }
                    .padding(18)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(ZiranColor.paper2.opacity(0.65), in: RoundedRectangle(cornerRadius: 9))
                    .overlay(RoundedRectangle(cornerRadius: 9).stroke(ZiranColor.line, lineWidth: 1))
                } else {
                    ForEach(record.swarmMessages) { msg in
                        HStack(alignment: .top, spacing: 10) {
                            SealView(kind: AgentKind.resolve(label: msg.from, fallbackID: msg.from), size: 22)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(msg.from)
                                    .font(ZiranFont.mono(11.5))
                                    .foregroundStyle(ZiranColor.ink3)
                                Text(msg.text)
                                    .font(ZiranFont.serif(15.5))
                                    .foregroundStyle(ZiranColor.ink)
                            }
                            Spacer()
                        }
                        .padding(.vertical, 6)
                        .overlay(alignment: .bottom) { Rectangle().fill(ZiranColor.line.opacity(0.6)).frame(height: 1) }
                    }
                }
            }
            .frame(maxWidth: 760, alignment: .leading)
            .padding(.horizontal, 36)
            .padding(.top, 16)
            .padding(.bottom, 32)
            .frame(maxWidth: .infinity)
            .animation(ZiranMotion.ease(ZiranMotion.controlDuration, reducedMotion: reduceMotion), value: record.swarmMessages.count)
        }
    }
}
