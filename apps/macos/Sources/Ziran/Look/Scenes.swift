// WHY: Locates bundled fonts/paintings/washes/grain and draws the paper texture, slow painting drift, and macOS 14 window drag bridge.
// WHAT: AssetLocator, SceneKind catalog, cached NSImage loader, tiled paper grain overlay, and WindowDragArea.
// WHERE: Look/Scenes.swift — used by Sidebar, Main window, and Settings Scene tab.
// INVARIANTS: Works both inside Ziran.app and via `swift run`/`swift test`; pauses animation when inactive or reduced motion; never stretches paintings full-screen.

import AppKit
import SwiftUI

/// Resolves bundled Resources/Fonts and Resources/Scenes for both Ziran.app and unbundled SwiftPM runs.
public enum AssetLocator {
    /// Finds the base Resources directory containing Fonts and Scenes.
    public static func resourcesRoot() -> URL? {
        let fm = FileManager.default
        if let bundleRes = Bundle.main.resourceURL {
            let scenes = bundleRes.appendingPathComponent("Scenes", isDirectory: true)
            if fm.fileExists(atPath: scenes.path) {
                return bundleRes
            }
        }
        let cwdRes = URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent("Resources", isDirectory: true)
        if fm.fileExists(atPath: cwdRes.appendingPathComponent("Scenes").path) {
            return cwdRes
        }
        // Fallback relative to this source file when invoked from repo root or Xcode tests.
        let sourceURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // Look
            .deletingLastPathComponent() // Ziran
            .deletingLastPathComponent() // Sources
            .deletingLastPathComponent() // macos
            .appendingPathComponent("Resources", isDirectory: true)
        if fm.fileExists(atPath: sourceURL.appendingPathComponent("Scenes").path) {
            return sourceURL
        }
        return nil
    }

    public static func fontsDirectory() -> URL? {
        resourcesRoot()?.appendingPathComponent("Fonts", isDirectory: true)
    }

    public static func scenesDirectory() -> URL? {
        resourcesRoot()?.appendingPathComponent("Scenes", isDirectory: true)
    }
}

/// Public-domain ink painting scenes shown in the sidebar header and thread wash.
public enum SceneKind: String, CaseIterable, Codable, Identifiable, Sendable {
    case peaks
    case jadePeaks = "jade_peaks"
    case pavilion
    case riverValley = "river_valley"
    case blueHills = "blue_hills"
    case riders
    case mistyPeaks = "misty_peaks"
    case loneBoat = "lone_boat"
    case sageUnderPine = "sage_under_pine"
    case greenWoods = "green_woods"
    case quietRiver = "quiet_river"
    case butterflyDream = "butterfly"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .peaks: return "peaks"
        case .jadePeaks: return "jade peaks"
        case .pavilion: return "pavilion"
        case .riverValley: return "river valley"
        case .blueHills: return "blue hills"
        case .riders: return "riders"
        case .mistyPeaks: return "misty peaks"
        case .loneBoat: return "lone boat"
        case .sageUnderPine: return "sage under pine"
        case .greenWoods: return "green woods"
        case .quietRiver: return "quiet river"
        case .butterflyDream: return "butterfly dream"
        }
    }

    public var paintingFilename: String {
        switch self {
        case .peaks: return "painting-peaks.jpg"
        case .jadePeaks: return "painting-jade-peaks.jpg"
        case .pavilion: return "painting-pavilion.jpg"
        case .riverValley: return "painting-river-valley.jpg"
        case .blueHills: return "painting-blue-hills.jpg"
        case .riders: return "painting-riders.jpg"
        case .mistyPeaks: return "painting-misty-peaks.jpg"
        case .loneBoat: return "painting-lone-boat.jpg"
        case .sageUnderPine: return "painting-sage-under-pine.jpg"
        case .greenWoods: return "painting-green-woods.jpg"
        case .quietRiver: return "painting-quiet-river.jpg"
        case .butterflyDream: return "painting-butterfly.jpg"
        }
    }

    /// Pre-blurred wash filename where available; falls back to painting when no separate wash exists.
    public var washFilename: String {
        switch self {
        case .peaks: return "wash-peaks.jpg"
        case .jadePeaks: return "wash-jade-peaks.jpg"
        case .blueHills: return "wash-blue-hills.jpg"
        case .riders: return "wash-riders.jpg"
        case .loneBoat: return "wash-lone-boat.jpg"
        case .quietRiver: return "wash-quiet-river.jpg"
        default: return paintingFilename
        }
    }

    /// Deterministically assigns a scene to a session when the user has not chosen one.
    public static func defaultForSession(_ sessionID: String) -> SceneKind {
        let primary: [SceneKind] = [.peaks, .jadePeaks, .blueHills, .riders, .quietRiver, .loneBoat]
        var hash: UInt64 = 14695981039346656037
        for b in sessionID.utf8 {
            hash ^= UInt64(b)
            hash &*= 1099511628211
        }
        return primary[Int(hash % UInt64(primary.count))]
    }
}

/// Decodes and caches scene images once in memory so cross-fades never re-decode on the main thread.
@MainActor
public final class SceneImageCache {
    public static let shared = SceneImageCache()
    private var cache: [String: NSImage] = [:]

    private init() {}

    /// Loads and caches an image from Resources/Scenes by filename.
    public func image(named filename: String) -> NSImage? {
        if let hit = cache[filename] {
            return hit
        }
        guard let url = AssetLocator.scenesDirectory()?.appendingPathComponent(filename),
              let img = NSImage(contentsOf: url) else {
            return nil
        }
        cache[filename] = img
        return img
    }
}

/// Subtle tiled paper grain overlay matching the day/night board texture.
public struct PaperGrainOverlay: View {
    @Environment(\.colorScheme) private var colorScheme

    public init() {}

    public var body: some View {
        let filename = colorScheme == .dark ? "grain-night.png" : "grain-day.png"
        if let nsImage = SceneImageCache.shared.image(named: filename) {
            Image(nsImage: nsImage)
                .resizable(resizingMode: .tile)
                .opacity(colorScheme == .dark ? 0.35 : 0.45)
                .blendMode(colorScheme == .dark ? .screen : .multiply)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

/// Sidebar painting header with a calm 34-second breathing drift that pauses when hidden, inactive, or reduced-motion.
public struct SidebarPaintingHeader: View {
    public let scene: SceneKind
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.controlActiveState) private var controlActiveState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isWindowVisible) private var isWindowVisible

    public init(scene: SceneKind) {
        self.scene = scene
    }

    public var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .bottom) {
                paintingLayer(size: geo.size)
                LinearGradient(
                    colors: [Color.clear, ZiranColor.side.opacity(0.65), ZiranColor.side],
                    startPoint: UnitPoint(x: 0.5, y: 0.42),
                    endPoint: UnitPoint(x: 0.5, y: 0.98)
                )
            }
        }
        .frame(height: 178)
        .clipped()
    }

    /// Renders the painting with a true opacity cross-fade on scene switch and paused drift when hidden/inactive.
    @ViewBuilder
    private func paintingLayer(size: CGSize) -> some View {
        let animate = !reduceMotion && isWindowVisible && controlActiveState != .inactive
        ZStack {
            if let img = SceneImageCache.shared.image(named: scene.paintingFilename) {
                Group {
                    if animate {
                        TimelineView(.animation(minimumInterval: 1.0 / 24.0)) { context in
                            let t = context.date.timeIntervalSinceReferenceDate
                            let phase = (sin(t * (2.0 * .pi / 34.0)) + 1.0) * 0.5
                            let scale = 1.03 + 0.07 * phase
                            let dx = -12.0 * phase
                            let dy = -6.0 * phase
                            styledPainting(img, size: size)
                                .scaleEffect(scale, anchor: UnitPoint(x: 0.6, y: 0.4))
                                .offset(x: dx, y: dy)
                        }
                    } else {
                        styledPainting(img, size: size)
                            .scaleEffect(1.03)
                    }
                }
                .id(scene)
                .transition(.opacity)
            } else {
                ZiranColor.side
            }
        }
        .animation(ZiranMotion.ease(ZiranMotion.sceneCrossFadeDuration, reducedMotion: reduceMotion), value: scene)
    }

    /// Renders the painting with Night brightness/saturation adjustment when in dark mode.
    private func styledPainting(_ img: NSImage, size: CGSize) -> some View {
        Color.clear
            .frame(width: size.width, height: size.height)
            .overlay {
                Image(nsImage: img)
                    .resizable()
                    .scaledToFill()
            }
            .clipped()
            .brightness(colorScheme == .dark ? -0.18 : 0.0)
            .saturation(colorScheme == .dark ? 0.85 : 1.0)
            .opacity(colorScheme == .dark ? 0.68 : 1.0)
    }
}

/// Top wash under the unified toolbar that cross-fades cleanly into the paper background.
public struct ThreadWashHeader: View {
    public let scene: SceneKind
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(scene: SceneKind) {
        self.scene = scene
    }

    public var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .bottom) {
                ZStack {
                    if let img = SceneImageCache.shared.image(named: scene.washFilename) {
                        Image(nsImage: img)
                            .resizable()
                            .scaledToFill()
                            .frame(width: geo.size.width, height: 150)
                            .blur(radius: scene.washFilename == scene.paintingFilename ? 16 : 2)
                            .opacity(colorScheme == .dark ? 0.24 : 0.48)
                            .clipped()
                            .id(scene)
                            .transition(.opacity)
                    }
                }
                .animation(ZiranMotion.ease(ZiranMotion.sceneCrossFadeDuration, reducedMotion: reduceMotion), value: scene)

                LinearGradient(
                    colors: [Color.clear, ZiranColor.paper.opacity(0.82), ZiranColor.paper],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: 150)
            }
        }
        .frame(height: 150)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// AppKit bridge enabling window drag on the transparent toolbar/painting area and tracking window visibility.
public struct WindowDragBehaviorModifier: ViewModifier {
    @State private var isWindowVisible: Bool = true

    public init() {}

    public func body(content: Content) -> some View {
        content
            .environment(\.isWindowVisible, isWindowVisible)
            .background(MacOSWindowObserverBridge(isVisible: $isWindowVisible))
    }
}

/// Observes NSWindow occlusion, miniaturization, and app hide/unhide so animations halt completely when hidden.
private struct MacOSWindowObserverBridge: NSViewRepresentable {
    @Binding var isVisible: Bool

    func makeNSView(context: Context) -> WindowObserverNSView {
        let view = WindowObserverNSView()
        view.onVisibilityChange = { visible in
            if isVisible != visible {
                isVisible = visible
            }
        }
        return view
    }

    func updateNSView(_ nsView: WindowObserverNSView, context: Context) {
        nsView.onVisibilityChange = { visible in
            if isVisible != visible {
                isVisible = visible
            }
        }
        nsView.refreshWindowSetup()
    }
}

private final class WindowObserverNSView: NSView {
    var onVisibilityChange: ((Bool) -> Void)?
    private var tokens: [NSObjectProtocol] = []
    private weak var observedWindow: NSWindow?

    deinit {
        detachObservers()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        refreshWindowSetup()
    }

    func refreshWindowSetup() {
        guard let win = window else {
            onVisibilityChange?(false)
            return
        }
        win.isMovableByWindowBackground = true
        win.backgroundColor = NSColor(ZiranColor.paper)
        if observedWindow !== win {
            detachObservers()
            observedWindow = win
            let nc = NotificationCenter.default
            let winNotifications: [Notification.Name] = [
                NSWindow.didChangeOcclusionStateNotification,
                NSWindow.didMiniaturizeNotification,
                NSWindow.didDeminiaturizeNotification,
                NSWindow.willCloseNotification,
            ]
            for name in winNotifications {
                tokens.append(nc.addObserver(forName: name, object: win, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.emitVisibility() }
                })
            }
            for name in [NSApplication.didHideNotification, NSApplication.didUnhideNotification] {
                tokens.append(nc.addObserver(forName: name, object: NSApp, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.emitVisibility() }
                })
            }
        }
        emitVisibility()
    }

    private func emitVisibility() {
        guard let win = window else {
            onVisibilityChange?(false)
            return
        }
        let visible = win.isVisible
            && !win.isMiniaturized
            && !NSApp.isHidden
            && win.occlusionState.contains(.visible)
        onVisibilityChange?(visible)
    }

    private func detachObservers() {
        for t in tokens {
            NotificationCenter.default.removeObserver(t)
        }
        tokens.removeAll()
    }
}
