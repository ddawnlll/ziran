// WHY: Centralizes every colour, spacing, hover/press/focus style, and motion token from design/wu-wei.
// WHAT: Dynamic day/night NSColor-backed SwiftUI Colors, cubic-bezier(.22, 1, .36, 1) animations, window-visibility key, and Wu hover/press/focus modifiers.
// WHERE: Look/Tokens.swift — imported by every View and AppKit bridge.
// INVARIANTS: Zero red or orange anywhere; errors use ink + indigo seal accent; no bounce; reduced motion collapses animations to short fades.

import AppKit
import SwiftUI

/// Dynamic colour tokens matching design/ziran-macos/README.md for Day and Night.
public enum ZiranColor {
    public static let paper = dynamic(light: 0xE5EBE0, dark: 0x0E1613)
    public static let paper2 = dynamic(light: 0xD6E0D3, dark: 0x17221D)
    public static let side = dynamic(light: 0xE0E7DC, dark: 0x111A16)
    public static let panel = dynamic(light: 0xEEF2EA, dark: 0x18241E)

    public static let ink = dynamic(light: 0x16231D, dark: 0xDCE8DE)
    public static let ink2 = dynamic(light: 0x2D3C34, dark: 0xBCCFC1)
    public static let ink3 = dynamic(light: 0x56685D, dark: 0x86998C)
    public static let line = dynamic(light: 0xBCCBBE, dark: 0x24342C)

    public static let seal = dynamic(light: 0x2E4374, dark: 0x93A6D9)
    public static let onSeal = dynamic(light: 0xF1F4EC, dark: 0x10140F)
    public static let blue = dynamic(light: 0x34677A, dark: 0x7FAFBD)
    public static let green = dynamic(light: 0x2F6B4E, dark: 0x6FA88A)

    public static let selection = dynamicAlpha(light: 0x16231D, lightAlpha: 0.075, dark: 0xDCE8DE, darkAlpha: 0.08)
    public static let hover = dynamicAlpha(light: 0x16231D, lightAlpha: 0.045, dark: 0xDCE8DE, darkAlpha: 0.045)
    public static let shadow = dynamicAlpha(light: 0x16231D, lightAlpha: 0.16, dark: 0x000000, darkAlpha: 0.50)

    // Dynamic AppKit NSColors for NSAttributedString / NSTextView rendering (auto-adapt to Day/Night).
    public static let nsPaper = dynamicNS(light: 0xE5EBE0, dark: 0x0E1613)
    public static let nsPaper2 = dynamicNS(light: 0xD6E0D3, dark: 0x17221D)
    public static let nsInk = dynamicNS(light: 0x16231D, dark: 0xDCE8DE)
    public static let nsInk2 = dynamicNS(light: 0x2D3C34, dark: 0xBCCFC1)
    public static let nsInk3 = dynamicNS(light: 0x56685D, dark: 0x86998C)
    public static let nsLine = dynamicNS(light: 0xBCCBBE, dark: 0x24342C)
    public static let nsSeal = dynamicNS(light: 0x2E4374, dark: 0x93A6D9)
    public static let nsBlue = dynamicNS(light: 0x34677A, dark: 0x7FAFBD)
    public static let nsGreen = dynamicNS(light: 0x2F6B4E, dark: 0x6FA88A)

    /// Creates a dynamic SwiftUI Color backed by NSColor so macOS appearance switches automatically.
    private static func dynamic(light: UInt32, dark: UInt32) -> Color {
        dynamicAlpha(light: light, lightAlpha: 1.0, dark: dark, darkAlpha: 1.0)
    }

    /// Creates a dynamic NSColor that resolves against the current macOS appearance.
    private static func dynamicNS(light: UInt32, lightAlpha: CGFloat = 1.0, dark: UInt32, darkAlpha: CGFloat = 1.0) -> NSColor {
        NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return isDark ? nsColor(hex: dark, alpha: darkAlpha) : nsColor(hex: light, alpha: lightAlpha)
        }
    }

    /// Creates a dynamic SwiftUI Color with explicit alpha per appearance.
    private static func dynamicAlpha(light: UInt32, lightAlpha: CGFloat, dark: UInt32, darkAlpha: CGFloat) -> Color {
        Color(nsColor: dynamicNS(light: light, lightAlpha: lightAlpha, dark: dark, darkAlpha: darkAlpha))
    }

    /// Converts a 24-bit RGB hex integer into an sRGB NSColor.
    private static func nsColor(hex: UInt32, alpha: CGFloat) -> NSColor {
        let r = CGFloat((hex >> 16) & 0xFF) / 255.0
        let g = CGFloat((hex >> 8) & 0xFF) / 255.0
        let b = CGFloat(hex & 0xFF) / 255.0
        return NSColor(srgbRed: r, green: g, blue: b, alpha: alpha)
    }
}

/// Calm motion curves and durations matching cubic-bezier(.22, 1, .36, 1) from the boards.
public enum ZiranMotion {
    /// Standard Wu Wei ease-out curve; collapses to a short fade when Reduce Motion is enabled.
    public static func ease(_ duration: Double = 0.24, reducedMotion: Bool = false) -> Animation {
        if reducedMotion {
            return .easeOut(duration: min(duration, 0.14))
        }
        return .timingCurve(0.22, 1.0, 0.36, 1.0, duration: duration)
    }

    public static let hoverDuration: Double = 0.15
    public static let popoverDuration: Double = 0.18
    public static let controlDuration: Double = 0.20
    public static let sendStampDuration: Double = 0.22
    public static let threadSwitchDuration: Double = 0.24
    public static let foldDuration: Double = 0.26
    public static let columnFoldDuration: Double = 0.28
    public static let planStepDuration: Double = 0.30
    public static let sceneCrossFadeDuration: Double = 0.35
}

/// Environment key reporting whether the host NSWindow is visible, un-miniaturized, and un-occluded.
private struct WindowVisibleKey: EnvironmentKey {
    static let defaultValue: Bool = true
}

public extension EnvironmentValues {
    var isWindowVisible: Bool {
        get { self[WindowVisibleKey.self] }
        set { self[WindowVisibleKey.self] = newValue }
    }
}

/// Appearance override persisted in settings; nil follows the Mac.
public enum AppearancePreference: String, CaseIterable, Codable, Identifiable, Sendable {
    case system
    case light
    case dark

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .system: return "Follow the Mac"
        case .light: return "Day"
        case .dark: return "Night"
        }
    }

    public var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

/// Calm non-bouncing press style for Ziran controls (98% scale + slight ink settle, 150ms).
public struct WuPressButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.98 : 1.0)
            .opacity(configuration.isPressed ? 0.86 : 1.0)
            .animation(ZiranMotion.ease(ZiranMotion.hoverDuration, reducedMotion: reduceMotion), value: configuration.isPressed)
    }
}

/// Shared pointer-hover and selection background modifier matching Mac-Main's `.srow`/`.tb` tokens.
public struct WuHoverBackgroundModifier: ViewModifier {
    let isSelected: Bool
    let cornerRadius: CGFloat
    @State private var isHovering: Bool = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: cornerRadius)
                    .fill(isSelected ? ZiranColor.selection : (isHovering ? ZiranColor.hover : Color.clear))
            )
            .animation(ZiranMotion.ease(ZiranMotion.hoverDuration, reducedMotion: reduceMotion), value: isHovering)
            .animation(ZiranMotion.ease(ZiranMotion.hoverDuration, reducedMotion: reduceMotion), value: isSelected)
            .onHover { isHovering = $0 }
    }
}

public extension View {
    /// Applies consistent Wu Wei hover and selected surface tinting.
    func wuHoverSurface(selected: Bool = false, cornerRadius: CGFloat = 8) -> some View {
        modifier(WuHoverBackgroundModifier(isSelected: selected, cornerRadius: cornerRadius))
    }

    /// Draws a calm indigo focus ring when a control or field is keyboard-focused.
    func wuFocusRing(_ focused: Bool, cornerRadius: CGFloat = 7) -> some View {
        overlay(
            RoundedRectangle(cornerRadius: cornerRadius)
                .stroke(focused ? ZiranColor.seal.opacity(0.65) : Color.clear, lineWidth: 1.5)
        )
    }
}
