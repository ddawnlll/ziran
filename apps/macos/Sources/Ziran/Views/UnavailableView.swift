// WHY: Renders honest placeholder screens for server surfaces not yet exposed by adapter-v5 without trapping unpaired users.
// WHAT: UnavailablePlaceView for Swarm, Background, and Memory/tools/accounts with scroll-safe layout, back toggle, and pairing actions.
// WHERE: Views/UnavailableView.swift — shown when user selects a sidebar place without an active capability-backed view.
// INVARIANTS: Never fabricates sample tasks/memory/MCP/hooks; never uses unconstrained fixedSize inside NavigationSplitView; always provides an exit path.

import SwiftUI

public struct UnavailablePlaceView: View {
    @Bindable var appState: AppState
    public let place: SidebarPlace
    @State private var isPairingLocal: Bool = false
    @State private var localPairError: String?

    public init(appState: AppState, place: SidebarPlace) {
        self.appState = appState
        self.place = place
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Button {
                    appState.selectedPlace = nil
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 11, weight: .regular))
                        Text(appState.selectedSessionID != nil ? "back to thread" : "back")
                            .font(ZiranFont.mono(11.5))
                    }
                    .foregroundStyle(ZiranColor.ink3)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .wuHoverSurface(cornerRadius: 6)
                }
                .buttonStyle(WuPressButtonStyle())

                Text(title)
                    .font(ZiranFont.serif(28, weight: .medium, relativeTo: .largeTitle))
                    .foregroundStyle(ZiranColor.ink)

                Text(subtitle)
                    .font(ZiranFont.mono(12))
                    .foregroundStyle(ZiranColor.ink3)

                VStack(alignment: .leading, spacing: 10) {
                    Text(cardHeading)
                        .font(ZiranFont.serif(18, weight: .medium))
                        .foregroundStyle(ZiranColor.ink)

                    Text(detail)
                        .font(ZiranFont.serif(15.5))
                        .foregroundStyle(ZiranColor.ink2)

                    if !appState.connectionStatus.isConnected {
                        HStack(spacing: 10) {
                            Button(localButtonLabel) {
                                Task { await useLocalFromPlace() }
                            }
                            .buttonStyle(WuPressButtonStyle())
                            .font(ZiranFont.serif(15, weight: .medium))
                            .foregroundStyle(ZiranColor.onSeal)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 8)
                            .background(ZiranColor.seal, in: RoundedRectangle(cornerRadius: 7))
                            .disabled(isPairingLocal)

                            Button("Pair with server…") {
                                appState.showStartSheet = true
                            }
                            .buttonStyle(WuPressButtonStyle())
                            .font(ZiranFont.serif(15))
                            .foregroundStyle(ZiranColor.ink2)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 8)
                            .background(ZiranColor.panel, in: RoundedRectangle(cornerRadius: 7))
                            .overlay(RoundedRectangle(cornerRadius: 7).stroke(ZiranColor.line, lineWidth: 1))
                        }
                        .padding(.top, 4)

                        if let localPairError {
                            Text(localPairError)
                                .font(ZiranFont.serif(14, italic: true))
                                .foregroundStyle(ZiranColor.seal)
                        }
                    }
                }
                .padding(20)
                .frame(maxWidth: 560, alignment: .leading)
                .background(ZiranColor.paper2.opacity(0.65), in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(ZiranColor.line, lineWidth: 1))
            }
            .padding(.horizontal, 36)
            .padding(.top, 26)
            .padding(.bottom, 36)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// Label reflecting live local-adapter launch or pairing progress.
    private var localButtonLabel: String {
        if let status = appState.localLaunchStatus, !status.isEmpty {
            return status
        }
        return isPairingLocal ? "Starting & pairing locally…" : "Use local"
    }

    private var cardHeading: String {
        appState.connectionStatus.isConnected ? "not available on this server yet" : "connect to a server first"
    }

    private var title: String {
        switch place {
        case .background: return "Background"
        case .context: return "Memory, tools, accounts"
        case .swarm: return "Swarm"
        }
    }

    private var subtitle: String {
        switch place {
        case .background: return "background tasks · scheduled · ambient"
        case .context: return "memory · mcp · accounts · hooks"
        case .swarm: return "multi-agent overview"
        }
    }

    private var detail: String {
        if !appState.connectionStatus.isConnected {
            return "Pair with your local or remote Ziran adapter to inspect threads and available server surfaces."
        }
        switch place {
        case .background:
            return "Adapter v5 does not expose background tasks, overnight/batch jobs, or Ambient mode yet."
        case .context:
            return "Adapter v5 does not expose memory search, MCP servers, account usage windows, or hooks yet."
        case .swarm:
            return "Select a thread whose backend supports swarm to inspect its swarm activity."
        }
    }

    /// Starts (if needed) and connects the local adapter, clearing the placeholder place on success.
    private func useLocalFromPlace() async {
        isPairingLocal = true
        localPairError = nil
        defer { isPairingLocal = false }
        do {
            try await appState.connectLocalAdapter()
            appState.selectedPlace = nil
        } catch {
            localPairError = error.localizedDescription
        }
    }
}
