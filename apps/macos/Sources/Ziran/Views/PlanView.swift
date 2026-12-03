// WHY: Renders the shared plan screen matching Mac-Plan.dc.html when the thread's backend supports `plan`.
// WHAT: PlanView with segmented progress bar, fixed-order step timeline, and "who is working" summary.
// WHERE: Views/PlanView.swift — shown in MainWindowView when ThreadSubView == .plan and caps.plan == true.
// INVARIANTS: Steps finish in place and never reorder; zero sample data when no plan exists yet.

import SwiftUI

public struct PlanView: View {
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

    private var steps: [PlanStepItem] {
        record.planSteps
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("The plan")
                            .font(ZiranFont.serif(28, weight: .medium, relativeTo: .largeTitle))
                            .foregroundStyle(ZiranColor.ink)
                        Text(record.session.title ?? sessionID)
                            .font(ZiranFont.mono(11.5))
                            .foregroundStyle(ZiranColor.ink3)
                    }
                    Spacer()
                    SealView(kind: AgentKind.resolve(label: record.session.agentLabel, fallbackID: sessionID), size: 32)
                }

                if steps.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("No plan steps recorded in this thread yet.")
                            .font(ZiranFont.serif(16.5))
                            .foregroundStyle(ZiranColor.ink2)
                        Text("When the agent creates or updates a todo plan, steps appear here in place without reordering.")
                            .font(ZiranFont.serif(14, italic: true))
                            .foregroundStyle(ZiranColor.ink3)
                    }
                    .padding(18)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(ZiranColor.paper2.opacity(0.65), in: RoundedRectangle(cornerRadius: 9))
                    .overlay(RoundedRectangle(cornerRadius: 9).stroke(ZiranColor.line, lineWidth: 1))
                } else {
                    progressHeader
                    stepsTable
                }
            }
            .frame(maxWidth: 760, alignment: .leading)
            .padding(.horizontal, 36)
            .padding(.top, 16)
            .padding(.bottom, 32)
            .frame(maxWidth: .infinity)
        }
    }

    private var progressHeader: some View {
        let doneCount = steps.filter { $0.status == .done }.count
        let activeCount = steps.filter { $0.status == .active }.count
        let waitingCount = steps.filter { $0.status == .waiting }.count

        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("\(doneCount) of \(steps.count) done")
                    .font(ZiranFont.mono(11.5))
                    .foregroundStyle(ZiranColor.ink2)
                Spacer()
                Text("\(activeCount) at work · \(waitingCount) waiting")
                    .font(ZiranFont.mono(11.5))
                    .foregroundStyle(ZiranColor.ink3)
            }

            HStack(spacing: 4) {
                ForEach(steps) { step in
                    Capsule()
                        .fill(barColor(for: step.status))
                        .frame(height: 3.5)
                        .animation(ZiranMotion.ease(ZiranMotion.planStepDuration, reducedMotion: reduceMotion), value: step.status)
                }
            }
        }
    }

    private var stepsTable: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("step").frame(maxWidth: .infinity, alignment: .leading)
                Text("who").frame(width: 110, alignment: .leading)
                Text("status").frame(width: 80, alignment: .trailing)
            }
            .font(ZiranFont.mono(10.5))
            .foregroundStyle(ZiranColor.ink3)
            .padding(.bottom, 6)
            .overlay(alignment: .bottom) { Rectangle().fill(ZiranColor.line).frame(height: 1) }

            ForEach(steps) { step in
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 12) {
                        HStack(spacing: 10) {
                            Circle()
                                .fill(step.status == .done ? ZiranColor.seal : Color.clear)
                                .overlay(
                                    Circle().stroke(
                                        step.status == .done ? ZiranColor.seal : (step.status == .active ? ZiranColor.blue : ZiranColor.ink3),
                                        lineWidth: 1.5
                                    )
                                )
                                .frame(width: 10, height: 10)

                            Text(step.title)
                                .font(ZiranFont.serif(16, italic: step.status == .active))
                                .foregroundStyle(step.status == .waiting ? ZiranColor.ink3 : ZiranColor.ink)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)

                        HStack(spacing: 6) {
                            SealView(kind: AgentKind.resolve(label: step.owner, fallbackID: step.owner), size: 18)
                            Text(step.owner)
                                .font(ZiranFont.mono(11))
                                .foregroundStyle(ZiranColor.ink2)
                                .lineLimit(1)
                        }
                        .frame(width: 110, alignment: .leading)

                        Text(step.elapsed)
                            .font(ZiranFont.mono(11))
                            .foregroundStyle(step.status == .active ? ZiranColor.blue : ZiranColor.ink3)
                            .frame(width: 80, alignment: .trailing)
                    }

                    if !step.detail.isEmpty {
                        Text(step.detail)
                            .font(ZiranFont.serif(14, italic: true))
                            .foregroundStyle(ZiranColor.ink3)
                            .padding(.leading, 20)
                    }
                }
                .padding(.vertical, 10)
                .overlay(alignment: .bottom) { Rectangle().fill(ZiranColor.line.opacity(0.6)).frame(height: 1) }
                .animation(ZiranMotion.ease(ZiranMotion.planStepDuration, reducedMotion: reduceMotion), value: step.status)
            }
        }
    }

    private func barColor(for status: PlanStepItem.Status) -> Color {
        switch status {
        case .done: return ZiranColor.seal
        case .active: return ZiranColor.blue
        case .waiting: return ZiranColor.line
        }
    }
}
