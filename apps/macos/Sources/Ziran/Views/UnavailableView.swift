// WHY: Renders honest placeholder screens for server surfaces not yet exposed by adapter-v5.
// WHAT: UnavailablePlaceView for Background and Memory/tools/accounts with zero fake or sample data.
// WHERE: Views/UnavailableView.swift — shown when user selects Background or Context in the sidebar.
// INVARIANTS: Never fabricates sample tasks, memory entries, MCP servers, usage bars, or hooks.

import SwiftUI

public struct UnavailablePlaceView: View {
    public let place: SidebarPlace

    public init(place: SidebarPlace) {
        self.place = place
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title)
                .font(ZiranFont.serif(28, weight: .medium, relativeTo: .largeTitle))
                .foregroundStyle(ZiranColor.ink)

            Text(subtitle)
                .font(ZiranFont.mono(12))
                .foregroundStyle(ZiranColor.ink3)

            VStack(alignment: .leading, spacing: 10) {
                Text("not available on this server yet")
                    .font(ZiranFont.serif(18, weight: .medium))
                    .foregroundStyle(ZiranColor.ink)

                Text(detail)
                    .font(ZiranFont.serif(15.5))
                    .foregroundStyle(ZiranColor.ink2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(20)
            .frame(maxWidth: 560, alignment: .leading)
            .background(ZiranColor.paper2.opacity(0.65), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(ZiranColor.line, lineWidth: 1))

            Spacer()
        }
        .padding(.horizontal, 36)
        .padding(.top, 26)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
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
        switch place {
        case .background:
            return "Adapter v5 does not expose background tasks, overnight/batch jobs, or Ambient mode yet."
        case .context:
            return "Adapter v5 does not expose memory search, MCP servers, account usage windows, or hooks yet."
        case .swarm:
            return "Select a thread whose backend supports swarm to inspect its swarm activity."
        }
    }
}
