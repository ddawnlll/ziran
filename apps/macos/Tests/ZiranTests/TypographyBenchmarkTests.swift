import AppKit
import SwiftUI
import XCTest
@testable import Ziran

final class TypographyBenchmarkTests: XCTestCase {
    @MainActor
    func testNativeLayoutAndDrawingWhenRequested() throws {
        guard ProcessInfo.processInfo.environment["ZIRAN_TYPOGRAPHY_BENCH"] == "1" else {
            throw XCTSkip("Set ZIRAN_TYPOGRAPHY_BENCH=1")
        }
        let paragraph = "Türkçe şğıöçü, Deutsch Straße, 日本語、中文、🏔️. Native text wraps with **emphasis** and `inlineCode()` across the reading column."
        let text = (1...24).map { "## Section \($0)\n\n\(paragraph)\n\n1. First item\n2. Second item" }.joined(separator: "\n\n")
        let viewport = CGSize(width: 700, height: 640)
        func content(_ width: CGFloat) -> some View {
            ScrollView { WuMarkdownView(text: text, baseFontSize: 15).padding(20) }
                .frame(width: width, height: viewport.height)
                .background(ZiranColor.paper)
        }
        let host = NSHostingView(rootView: content(viewport.width))
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: viewport), styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.15))
        let clock = ContinuousClock()
        var layout: [Duration] = []
        var drawing: [Duration] = []
        for iteration in 0..<36 {
            let width: CGFloat = iteration.isMultiple(of: 2) ? 520 : 700
            let elapsed = clock.measure {
                window.setContentSize(CGSize(width: width, height: viewport.height))
                host.rootView = content(width)
                host.layoutSubtreeIfNeeded()
            }
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            let draw = clock.measure { host.cacheDisplay(in: host.bounds, to: bitmap) }
            if iteration >= 6 {
                layout.append(elapsed)
                drawing.append(draw)
            }
        }
        func summarize(_ values: [Duration]) -> String {
            let sorted = values.sorted()
            func ms(_ value: Duration) -> Double {
                let parts = value.components
                return Double(parts.seconds) * 1000 + Double(parts.attoseconds) / 1e15
            }
            return String(format: "p50 %.3f ms, p90 %.3f ms", ms(sorted[sorted.count / 2]), ms(sorted[sorted.count * 9 / 10]))
        }
        print("Typography benchmark backing scale \(window.backingScaleFactor): layout \(summarize(layout)); bitmap draw \(summarize(drawing))")
        XCTAssertEqual(layout.count, 30)
        XCTAssertGreaterThan(host.fittingSize.height, 0)
    }
}
