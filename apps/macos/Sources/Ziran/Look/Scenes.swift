// WHY: Locates bundled fonts/paintings/washes/grain and draws paper texture, GPU painting drift, and window drag/visibility hooks.
// WHAT: AssetLocator, SceneKind catalog, cached NSImage loader, tiled grain, CALayer CABasicAnimation drift, and WindowObserverNSView.
// WHERE: Look/Scenes.swift — used by Sidebar, Main window, Start, and Settings Scene tab.
// INVARIANTS: Works inside Ziran.app and `swift test`; painting drift runs on WindowServer GPU (~0% CPU) and halts when hidden, inactive, or reduced-motion.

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

/// Sidebar painting header with a calm 34-second CoreAnimation GPU drift that uses ~0% CPU and halts when hidden/inactive.
public struct SidebarPaintingHeader: View {
    public let scene: SceneKind
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.controlActiveState) private var controlActiveState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isWindowVisible) private var isWindowVisible

    public init(scene: SceneKind) {
        self.scene = scene
    }

    private var shouldDrift: Bool {
        !reduceMotion && isWindowVisible && controlActiveState != .inactive
    }

    public var body: some View {
        ZStack(alignment: .bottom) {
            ZStack {
                if let img = SceneImageCache.shared.image(named: scene.paintingFilename) {
                    DriftingPaintingBridge(
                        image: img,
                        isDark: colorScheme == .dark,
                        shouldDrift: shouldDrift
                    )
                    .id(scene)
                    .transition(.opacity)
                } else {
                    ZiranColor.side
                }
            }
            .animation(ZiranMotion.ease(ZiranMotion.sceneCrossFadeDuration, reducedMotion: reduceMotion), value: scene)

            LinearGradient(
                colors: [Color.clear, ZiranColor.side.opacity(0.65), ZiranColor.side],
                startPoint: UnitPoint(x: 0.5, y: 0.42),
                endPoint: UnitPoint(x: 0.5, y: 0.98)
            )
            .allowsHitTesting(false)
        }
        .frame(height: 132)
        .clipped()
    }
}

/// Rung-2 AppKit bridge running the 34s Ken Burns drift on WindowServer GPU (`CABasicAnimation`) with zero SwiftUI ticks.
private struct DriftingPaintingBridge: NSViewRepresentable {
    let image: NSImage
    let isDark: Bool
    let shouldDrift: Bool

    func makeNSView(context: Context) -> DriftingPaintingNSView {
        let view = DriftingPaintingNSView()
        view.configure(image: image, isDark: isDark, shouldDrift: shouldDrift)
        return view
    }

    func updateNSView(_ nsView: DriftingPaintingNSView, context: Context) {
        nsView.configure(image: image, isDark: isDark, shouldDrift: shouldDrift)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: DriftingPaintingNSView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions(by: CGSize(width: 260, height: 178))
    }
}

private final class DriftingPaintingNSView: NSView {
    private let imageLayer = CALayer()
    private let shadeLayer = CALayer()
    private var currentDrift = false
    private weak var lastImage: NSImage?
    private var lastDark: Bool?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = true
        imageLayer.contentsGravity = .resizeAspectFill
        imageLayer.anchorPoint = CGPoint(x: 0.6, y: 0.4)
        shadeLayer.backgroundColor = NSColor(srgbRed: 0.055, green: 0.086, blue: 0.075, alpha: 0.42).cgColor
        layer?.addSublayer(imageLayer)
        layer?.addSublayer(shadeLayer)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not implemented") }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageLayer.bounds = bounds
        imageLayer.position = CGPoint(x: bounds.width * 0.6, y: bounds.height * 0.4)
        shadeLayer.frame = bounds
        CATransaction.commit()
    }

    func configure(image: NSImage, isDark: Bool, shouldDrift: Bool) {
        if lastImage !== image {
            lastImage = image
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            imageLayer.contents = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
            CATransaction.commit()
        }
        if lastDark != isDark {
            lastDark = isDark
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            shadeLayer.isHidden = !isDark
            CATransaction.commit()
        }
        if currentDrift != shouldDrift {
            currentDrift = shouldDrift
            if shouldDrift {
                let fromT = CATransform3DMakeScale(1.03, 1.03, 1.0)
                var toT = CATransform3DMakeTranslation(-10, -5, 0)
                toT = CATransform3DScale(toT, 1.09, 1.09, 1.0)
                let anim = CABasicAnimation(keyPath: "transform")
                anim.fromValue = NSValue(caTransform3D: fromT)
                anim.toValue = NSValue(caTransform3D: toT)
                anim.duration = 17.0
                anim.autoreverses = true
                anim.repeatCount = .infinity
                anim.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                imageLayer.transform = fromT
                imageLayer.add(anim, forKey: "drift")
            } else {
                imageLayer.removeAnimation(forKey: "drift")
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                imageLayer.transform = CATransform3DMakeScale(1.03, 1.03, 1.0)
                CATransaction.commit()
            }
        }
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

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: WindowObserverNSView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions(by: .zero)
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
        guard observedWindow !== win else { return }
        win.isMovableByWindowBackground = true
        win.backgroundColor = NSColor(ZiranColor.paper)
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
