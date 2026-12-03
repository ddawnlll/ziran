import AppKit
import SwiftUI

/// Functional typography in points. AppKit and SwiftUI use the same system families.
public enum ZiranFont {
    public static let title: Font = .system(size: 20, weight: .semibold)
    public static let heading: Font = .system(size: 15, weight: .semibold)
    public static let navigation: Font = .system(size: 13, weight: .medium)
    public static let body: Font = .system(size: 13)
    public static let composer: Font = .system(size: 14)
    public static let status: Font = .system(size: 12)
    public static let metadata: Font = .system(size: 11)
    public static let conversationSize: CGFloat = 15
    public static let codeSize: CGFloat = 13

    public static func conversation(_ size: CGFloat = conversationSize) -> Font {
        .system(size: size)
    }

    public static func code(_ size: CGFloat = codeSize) -> Font {
        .system(size: size, design: .monospaced)
    }

    static func codeSize(for conversationSize: CGFloat) -> CGFloat {
        max(11, codeSize + (conversationSize - self.conversationSize) * 0.8)
    }

    static func nsCode(_ size: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
        .monospacedSystemFont(ofSize: size, weight: weight)
    }

    static func nsProse(_ size: CGFloat, weight: NSFont.Weight = .regular, italic: Bool = false) -> NSFont {
        let font = NSFont.systemFont(ofSize: size, weight: weight)
        return italic ? NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) : font
    }
}
