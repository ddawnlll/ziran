// WHY: Registers bundled OFL fonts (EB Garamond & JetBrains Mono) and exposes Dynamic-Type-aware helpers.
// WHAT: Font registration for both bundled Ziran.app and unbundled `swift run`, plus serif/mono Font styles.
// WHERE: Look/Typography.swift — called once at app startup and used by every text view.
// INVARIANTS: Uses `.font(.custom(..., size:, relativeTo:))` so Dynamic Type scales cleanly; falls back to Georgia / Menlo if fonts are absent.

import AppKit
import CoreText
import SwiftUI

/// Registers and exposes EB Garamond (prose) and JetBrains Mono (machine text).
public enum ZiranFont {
    private static var didRegister = false

    /// Registers bundled `.ttf` fonts via CoreText when running unbundled (`swift run` / `swift test`).
    public static func registerBundledFonts() {
        guard !didRegister else { return }
        didRegister = true
        guard let fontsDir = AssetLocator.fontsDirectory() else { return }
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: fontsDir,
            includingPropertiesForKeys: nil
        ) else { return }
        for url in files where url.pathExtension.lowercased() == "ttf" {
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
    }

    /// Returns whether EB Garamond is registered in the current process.
    public static var hasGaramond: Bool {
        registerBundledFonts()
        return NSFont(name: "EBGaramond-Regular", size: 16) != nil
    }

    /// Returns whether JetBrains Mono is registered in the current process.
    public static var hasJetBrainsMono: Bool {
        registerBundledFonts()
        return NSFont(name: "JetBrainsMono-Regular", size: 12) != nil
    }

    /// Returns whether EB Garamond Medium is registered in the current process.
    public static var hasGaramondMedium: Bool {
        registerBundledFonts()
        return NSFont(name: "EBGaramond-Medium", size: 16) != nil
    }

    /// Returns whether JetBrains Mono Medium is registered in the current process.
    public static var hasJetBrainsMonoMedium: Bool {
        registerBundledFonts()
        return NSFont(name: "JetBrainsMono-Medium", size: 12) != nil
    }

    /// Prose serif font scaled relative to a SwiftUI text style, selecting bundled Medium/Italic faces directly.
    public static func serif(_ size: CGFloat, weight: Font.Weight = .regular, italic: Bool = false, relativeTo style: Font.TextStyle = .body) -> Font {
        registerBundledFonts()
        let wantsMedium = !italic && (weight == .medium || weight == .semibold || weight == .bold)
        let name: String
        if hasGaramond {
            if italic {
                name = "EBGaramond-Italic"
            } else if wantsMedium && hasGaramondMedium {
                name = "EBGaramond-Medium"
            } else {
                name = "EBGaramond-Regular"
            }
        } else {
            name = italic ? "Georgia-Italic" : "Georgia"
        }
        var font = Font.custom(name, size: size, relativeTo: style)
        if !italic && weight != .regular && name != "EBGaramond-Medium" {
            font = font.weight(weight)
        }
        return font
    }

    /// Machine monospace font for tool names, paths, commands, timestamps, and model IDs.
    public static func mono(_ size: CGFloat, weight: Font.Weight = .regular, relativeTo style: Font.TextStyle = .caption) -> Font {
        registerBundledFonts()
        let wantsMedium = (weight == .medium || weight == .semibold || weight == .bold)
        let name: String
        if hasJetBrainsMono {
            name = (wantsMedium && hasJetBrainsMonoMedium) ? "JetBrainsMono-Medium" : "JetBrainsMono-Regular"
        } else {
            name = "Menlo"
        }
        var font = Font.custom(name, size: size, relativeTo: style)
        if weight != .regular && name != "JetBrainsMono-Medium" {
            font = font.weight(weight)
        }
        return font
    }

    // MARK: - Information-First Semantic Roles

    /// Application UI controls, sidebar items, and inspector rows (SF Pro 13 pt default).
    public static func ui(_ size: CGFloat = 13, weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight)
    }

    /// Conversation prose (SF Pro 15–16 pt default, configurable).
    public static func prose(_ size: CGFloat = 15.5, weight: Font.Weight = .regular, italic: Bool = false) -> Font {
        let f = Font.system(size: size, weight: weight)
        return italic ? f.italic() : f
    }

    /// Editorial and thread titles (EB Garamond 22–26 pt).
    public static func editorial(_ size: CGFloat = 24, weight: Font.Weight = .medium, italic: Bool = false) -> Font {
        serif(size, weight: weight, italic: italic, relativeTo: .title)
    }

    /// Metadata, timestamps, and secondary captions (SF Pro 11–12 pt).
    public static func meta(_ size: CGFloat = 11.5, weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight)
    }

    // MARK: - AppKit NSFont Helpers (for NSTextView / NSAttributedString)

    public static func nsProse(_ size: CGFloat, weight: NSFont.Weight = .regular, italic: Bool = false) -> NSFont {
        let base = NSFont.systemFont(ofSize: size, weight: weight)
        if italic {
            return NSFontManager.shared.convert(base, toHaveTrait: .italicFontMask)
        }
        return base
    }

    public static func nsMono(_ size: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
        registerBundledFonts()
        let wantsMedium = (weight == .medium || weight == .semibold || weight == .bold)
        if hasJetBrainsMono {
            let name = (wantsMedium && hasJetBrainsMonoMedium) ? "JetBrainsMono-Medium" : "JetBrainsMono-Regular"
            if let f = NSFont(name: name, size: size) { return f }
        }
        return NSFont(name: "Menlo", size: size) ?? NSFont.monospacedSystemFont(ofSize: size, weight: weight)
    }

    public static func nsEditorial(_ size: CGFloat, weight: NSFont.Weight = .medium, italic: Bool = false) -> NSFont {
        registerBundledFonts()
        let wantsMedium = !italic && (weight == .medium || weight == .semibold || weight == .bold)
        let name: String
        if hasGaramond {
            if italic { name = "EBGaramond-Italic" }
            else if wantsMedium && hasGaramondMedium { name = "EBGaramond-Medium" }
            else { name = "EBGaramond-Regular" }
        } else {
            name = italic ? "Georgia-Italic" : "Georgia"
        }
        return NSFont(name: name, size: size) ?? NSFont.systemFont(ofSize: size, weight: weight)
    }
}
