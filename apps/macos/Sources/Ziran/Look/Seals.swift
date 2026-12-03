// WHY: Renders Ziran's agent trigram seals, send stamp stroke, menu bar trigram template, and calm live status indicators.
// WHAT: AgentKind trigram bits, rough indigo seal, SendArrowShape, BrailleSpinnerView, InkFlowLine, ConnectionStatusDot, and MenuBarTrigramIcon.
// WHERE: Look/Seals.swift — used by sidebar rows, thread headers, plan/swarm rosters, composer, and MenuBarExtra.
// INVARIANTS: Zero Chinese characters; solid=1 and broken=0 read top-to-bottom; uses indigo seal accent only; animations halt when hidden or reduced-motion.

import SwiftUI

/// The seven named agent archetypes and their top-to-bottom trigram bit patterns.
public enum AgentKind: String, CaseIterable, Codable, Sendable {
    case crane
    case fox
    case heron
    case owl
    case moth
    case wren
    case lynx

    /// Solid (1) or broken (0) bars, top to bottom.
    public var trigramBits: [Int] {
        switch self {
        case .crane: return [1, 1, 1]
        case .fox: return [1, 0, 1]
        case .heron: return [0, 1, 0]
        case .owl: return [1, 0, 0]
        case .moth: return [0, 1, 1]
        case .wren: return [1, 1, 0]
        case .lynx: return [0, 0, 1]
        }
    }

    /// Maps an arbitrary agent label or session id deterministically to an AgentKind.
    public static func resolve(label: String?, fallbackID: String) -> AgentKind {
        let lower = (label ?? "").lowercased()
        for kind in Self.allCases where lower.contains(kind.rawValue) {
            return kind
        }
        let all = Self.allCases
        var hash: UInt64 = 5381
        for byte in fallbackID.utf8 {
            hash = ((hash << 5) &+ hash) &+ UInt64(byte)
        }
        return all[Int(hash % UInt64(all.count))]
    }
}

/// Deterministic slightly rough-edged square matching the board `#rough` SVG filter.
public struct RoughSealShape: Shape {
    public init() {}

    public func path(in rect: CGRect) -> Path {
        let w = max(rect.width, 1)
        let h = max(rect.height, 1)
        let amp = min(min(w, h) * 0.018, 1.6)
        let steps = 8

        func jitter(_ idx: Int, _ phase: CGFloat) -> CGFloat {
            (sin(CGFloat(idx) * 2.17 + phase) * 0.65 + sin(CGFloat(idx) * 4.73 + phase * 1.9) * 0.35) * amp
        }

        var p = Path()
        p.move(to: CGPoint(x: rect.minX + amp, y: rect.minY + amp))
        for i in 1...steps {
            let t = CGFloat(i) / CGFloat(steps)
            p.addLine(to: CGPoint(x: rect.minX + amp + (w - 2 * amp) * t, y: rect.minY + amp + jitter(i, 0.3)))
        }
        for i in 1...steps {
            let t = CGFloat(i) / CGFloat(steps)
            p.addLine(to: CGPoint(x: rect.maxX - amp + jitter(i, 1.7), y: rect.minY + amp + (h - 2 * amp) * t))
        }
        for i in 1...steps {
            let t = CGFloat(i) / CGFloat(steps)
            p.addLine(to: CGPoint(x: rect.maxX - amp - (w - 2 * amp) * t, y: rect.maxY - amp + jitter(i, 3.1)))
        }
        for i in 1..<steps {
            let t = CGFloat(i) / CGFloat(steps)
            p.addLine(to: CGPoint(x: rect.minX + amp + jitter(i, 4.9), y: rect.maxY - amp - (h - 2 * amp) * t))
        }
        p.closeSubpath()
        return p
    }
}

/// Indigo stamp displaying an agent's three-stroke trigram seal.
public struct SealView: View {
    public let kind: AgentKind
    public let size: CGFloat

    public init(kind: AgentKind, size: CGFloat = 22) {
        self.kind = kind
        self.size = size
    }

    public var body: some View {
        Canvas { ctx, canvasSize in
            let box = min(canvasSize.width, canvasSize.height)
            let icon = box * 0.70
            let ox = (canvasSize.width - icon) / 2.0
            let oy = (canvasSize.height - icon) / 2.0
            let u = icon / 24.0
            let lineWidth = max(1.4, 2.6 * u)
            let ys: [CGFloat] = [7, 12, 17]
            let bits = kind.trigramBits

            for (idx, bit) in bits.enumerated() {
                let y = oy + ys[idx] * u
                var stroke = Path()
                if bit == 1 {
                    stroke.move(to: CGPoint(x: ox + 5 * u, y: y))
                    stroke.addLine(to: CGPoint(x: ox + 19 * u, y: y))
                } else {
                    stroke.move(to: CGPoint(x: ox + 5 * u, y: y))
                    stroke.addLine(to: CGPoint(x: ox + 10.4 * u, y: y))
                    stroke.move(to: CGPoint(x: ox + 13.6 * u, y: y))
                    stroke.addLine(to: CGPoint(x: ox + 19 * u, y: y))
                }
                ctx.stroke(
                    stroke,
                    with: .color(ZiranColor.onSeal),
                    style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round)
                )
            }
        }
        .frame(width: size, height: size)
        .background(RoughSealShape().fill(ZiranColor.seal))
        .clipShape(RoundedRectangle(cornerRadius: 2.5))
        .accessibilityLabel("Agent \(kind.rawValue)")
    }
}

/// Upward brush-stroke arrow drawn inside the composer's indigo send stamp.
public struct SendArrowShape: Shape {
    public init() {}

    public func path(in rect: CGRect) -> Path {
        let box = min(rect.width, rect.height)
        let ox = rect.midX - box / 2.0
        let oy = rect.midY - box / 2.0
        let u = box / 24.0

        var p = Path()
        p.move(to: CGPoint(x: ox + 12 * u, y: oy + 19.5 * u))
        p.addCurve(
            to: CGPoint(x: ox + 12 * u, y: oy + 5.2 * u),
            control1: CGPoint(x: ox + 11.6 * u, y: oy + 15 * u),
            control2: CGPoint(x: ox + 12.2 * u, y: oy + 10 * u)
        )
        p.move(to: CGPoint(x: ox + 6.6 * u, y: oy + 10.4 * u))
        p.addCurve(
            to: CGPoint(x: ox + 12 * u, y: oy + 5 * u),
            control1: CGPoint(x: ox + 8.6 * u, y: oy + 8.6 * u),
            control2: CGPoint(x: ox + 10.4 * u, y: oy + 6.8 * u)
        )
        p.addCurve(
            to: CGPoint(x: ox + 17.4 * u, y: oy + 10.4 * u),
            control1: CGPoint(x: ox + 13.6 * u, y: oy + 6.8 * u),
            control2: CGPoint(x: ox + 15.4 * u, y: oy + 8.6 * u)
        )
        return p
    }
}

/// Minimal braille spinner driven by TimelineView only while visible, active, and not reduced-motion.
public struct BrailleSpinnerView: View {
    private static let frames = ["⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏"]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.controlActiveState) private var controlActiveState
    @Environment(\.isWindowVisible) private var isWindowVisible

    public let color: Color
    public let size: CGFloat

    public init(color: Color = ZiranColor.blue, size: CGFloat = 13) {
        self.color = color
        self.size = size
    }

    public var body: some View {
        if reduceMotion || !isWindowVisible || controlActiveState == .inactive {
            Text("⠋")
                .font(ZiranFont.code(size))
                .foregroundStyle(color)
        } else {
            TimelineView(.periodic(from: .now, by: 0.09)) { context in
                let idx = Int(context.date.timeIntervalSinceReferenceDate / 0.09) % Self.frames.count
                Text(Self.frames[abs(idx)])
                    .font(ZiranFont.code(size))
                    .foregroundStyle(color)
            }
        }
    }
}

/// Subtle hairline ink flow indicator shown beneath a running tool call; GPU-animated and halts when hidden or reduced-motion.
public struct InkFlowLine: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.controlActiveState) private var controlActiveState
    @Environment(\.isWindowVisible) private var isWindowVisible
    @State private var swept: Bool = false

    public init() {}

    private var shouldAnimate: Bool {
        !reduceMotion && isWindowVisible && controlActiveState != .inactive
    }

    public var body: some View {
        GeometryReader { geo in
            let w = max(geo.size.width, 1)
            let barW = max(36, w * 0.28)
            ZStack(alignment: .leading) {
                Capsule().fill(ZiranColor.line.opacity(0.6))
                Capsule()
                    .fill(ZiranColor.blue.opacity(shouldAnimate ? 0.75 : 0.55))
                    .frame(width: shouldAnimate ? barW : w * 0.35)
                    .offset(x: shouldAnimate ? (swept ? w : -barW) : 0)
            }
        }
        .frame(height: 1.5)
        .clipped()
        .accessibilityHidden(true)
        .onAppear { updateSweep() }
        .onChange(of: shouldAnimate) { _, _ in updateSweep() }
    }

    private func updateSweep() {
        if shouldAnimate {
            swept = false
            withAnimation(.linear(duration: 1.8).repeatForever(autoreverses: false)) {
                swept = true
            }
        } else {
            withAnimation(.linear(duration: 0.01)) {
                swept = false
            }
        }
    }
}

/// Calm connection indicator dot that breathes gently only while connecting/reconnecting and window is visible.
public struct ConnectionStatusDot: View {
    public let status: ConnectionStatus
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.controlActiveState) private var controlActiveState
    @Environment(\.isWindowVisible) private var isWindowVisible
    @State private var dimmed: Bool = false

    public init(status: ConnectionStatus) {
        self.status = status
    }

    private var dotColor: Color {
        switch status {
        case .connected: return ZiranColor.green
        case .connecting, .reconnecting: return ZiranColor.blue
        case .error: return ZiranColor.seal
        case .disconnected: return ZiranColor.ink3.opacity(0.55)
        }
    }

    private var shouldPulse: Bool {
        let transitioning: Bool
        switch status {
        case .connecting, .reconnecting: transitioning = true
        default: transitioning = false
        }
        return transitioning && !reduceMotion && isWindowVisible && controlActiveState != .inactive
    }

    public var body: some View {
        Circle()
            .fill(dotColor)
            .opacity(shouldPulse && dimmed ? 0.38 : 1.0)
            .frame(width: 7, height: 7)
            .animation(ZiranMotion.ease(ZiranMotion.controlDuration, reducedMotion: reduceMotion), value: status)
            .onAppear { updatePulse() }
            .onChange(of: shouldPulse) { _, _ in updatePulse() }
    }

    private func updatePulse() {
        if shouldPulse {
            withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) {
                dimmed = true
            }
        } else {
            withAnimation(.linear(duration: 0.01)) {
                dimmed = false
            }
        }
    }
}

/// Renders a crisp template NSImage of the Ziran trigram mark for the macOS menu bar item.
public enum MenuBarTrigramIcon {
    /// Creates an 18x18 template NSImage drawing three calm trigram bars (1-0-1, fox seal).
    @MainActor
    public static func makeTemplateImage() -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let img = NSImage(size: size, flipped: false) { _ in
            NSColor.labelColor.setStroke()
            let path = NSBezierPath()
            path.lineWidth = 1.9
            path.lineCapStyle = .round
            // Top solid bar
            path.move(to: NSPoint(x: 3.0, y: 13.5))
            path.line(to: NSPoint(x: 15.0, y: 13.5))
            // Middle broken bar
            path.move(to: NSPoint(x: 3.0, y: 9.0))
            path.line(to: NSPoint(x: 7.4, y: 9.0))
            path.move(to: NSPoint(x: 10.6, y: 9.0))
            path.line(to: NSPoint(x: 15.0, y: 9.0))
            // Bottom solid bar
            path.move(to: NSPoint(x: 3.0, y: 4.5))
            path.line(to: NSPoint(x: 15.0, y: 4.5))
            path.stroke()
            return true
        }
        img.isTemplate = true
        return img
    }
}

/// Visual state mark shown on the trailing edge of each thread row.
public enum ThreadVisualState: String, Sendable {
    case waitingForYou
    case working
    case finished
    case resting
}

/// Renders the calm state marker for a thread (filled indigo dot, braille spinner, hollow ring, or faint dot).
public struct ThreadStatusMark: View {
    public let state: ThreadVisualState

    public init(state: ThreadVisualState) {
        self.state = state
    }

    public var body: some View {
        Group {
            switch state {
            case .waitingForYou:
                Circle()
                    .fill(ZiranColor.seal)
                    .frame(width: 9, height: 9)
                    .accessibilityLabel("Waiting for you")
            case .working:
                BrailleSpinnerView(color: ZiranColor.blue, size: 13)
                    .accessibilityLabel("Working")
            case .finished:
                Circle()
                    .stroke(ZiranColor.seal, lineWidth: 1.6)
                    .frame(width: 12, height: 12)
                    .accessibilityLabel("Finished")
            case .resting:
                Circle()
                    .fill(ZiranColor.ink3.opacity(0.6))
                    .frame(width: 6, height: 6)
                    .accessibilityLabel("Resting")
            }
        }
        .frame(width: 18, alignment: .center)
    }
}
