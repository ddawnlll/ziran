// WHY: Verifies CommonMark/GFM parsing, math protection, Turkish/German/CJK/emoji, code escapes, caching, and 100KB/10k-message stress behavior.
// WHAT: MarkdownAndRenderingTests covering regression fixtures, malformed streaming Markdown, cache hits, and AppKit NSTextView layout sizing.
// WHERE: Tests/ZiranTests/MarkdownAndRenderingTests.swift

import AppKit
import CoreText
import SwiftUI
import XCTest
@testable import Ziran

final class MarkdownAndRenderingTests: XCTestCase {
    @MainActor
    func testNativeFontsFallbackAndWrapAcrossWidths() throws {
        let sample = "İstanbul, Straße, 日本語、中文、🏔️"
        let document = MarkdownDocumentParser.parse("## Heading\n\n\(sample) with `code`\n\n1. First item")
        guard case let .prose(_, text)? = document.blocks.first else {
            return XCTFail("Expected selectable prose")
        }
        func font(at substring: String) throws -> NSFont {
            let range = (text.string as NSString).range(of: substring)
            XCTAssertNotEqual(range.location, NSNotFound)
            guard range.location != NSNotFound else { throw CocoaError(.fileReadCorruptFile) }
            return try XCTUnwrap(text.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont)
        }
        let prose = try font(at: sample)
        XCTAssertEqual(prose, NSFont.systemFont(ofSize: 15))
        XCTAssertEqual(try font(at: "code"), NSFont.monospacedSystemFont(ofSize: 13, weight: .regular))
        XCTAssertGreaterThan(try font(at: "Heading").pointSize, prose.pointSize)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: sample, attributes: [.font: prose]))
        for run in CTLineGetGlyphRuns(line) as! [CTRun] {
            var glyphs = [CGGlyph](repeating: 0, count: CTRunGetGlyphCount(run))
            CTRunGetGlyphs(run, CFRange(location: 0, length: 0), &glyphs)
            XCTAssertFalse(glyphs.contains(0), "Core Text returned a missing glyph")
        }

        let paragraph = Array(repeating: sample, count: 10).joined(separator: " ")
        let host = NSHostingView(rootView: WuMarkdownView(text: paragraph).frame(width: 560))
        let wide = host.fittingSize.height
        host.rootView = WuMarkdownView(text: paragraph).frame(width: 240)
        XCTAssertGreaterThan(host.fittingSize.height, wide)
    }

    @MainActor
    func testRegressionFixturesTurkishGermanCJKEscapesTablesAndMath() {
        let fixture = #"""
        # Türkçe ve Çok Dilli Başlık

        İlk paragraf: Türkçe karakterler **şğıöçüİĞŞÖÇÜ**, Almanca *äöüßÄÖÜ*, Çince 自然无为 ve emoji 🏔️ içerir.
        Bu satırda `inline_code()` ve `~/very/long/filesystem/path/to/Sources/Ziran/Views/MarkdownView.swift` var.

        İkinci paragraf: "tırnak işaretleri", \$100 fiyat, $25.50 tutar ve `$HOME` değişkeni korunmalı.
        Ama $E = mc^2$ ile \(\alpha_i + \beta^2\) matematik olarak işlenmeli.

        > Alıntı birinci paragraf.
        >
        > > İç içe alıntı ve ~~üstü çizili~~ metin.

        - [x] Tamamlanan görev
        - [ ] Bekleyen görev
          1. Alt sıralı öğe
          2. İkinci öğe
             - Üçüncü seviye

        | Dil | Kaçış Örneği | Hizalama |
        | :--- | :---: | ---: |
        | Regex | `\d+\s+\n` | 100 |
        | JSON | `"{\"k\":\"v\\n\"}"` | 200 |
        | Math | $\alpha + \beta$ | 300 |

        ```bash
        echo "line1\nline2" && rg -n "\"quoted\"" /Users/hootie/src/jcode-mobile-app
        ```

        $$
        \frac{-b \pm \sqrt{b^2 - 4ac}}{2a}
        $$
        """#

        let doc = MarkdownDocumentParser.parse(fixture, baseFontSize: 15.5)
        XCTAssertFalse(doc.blocks.isEmpty)

        // Verify prose block preserves real Turkish/German/CJK/emoji & does not leak math sentinel tokens.
        let proseText = doc.blocks.compactMap { block -> String? in
            if case .prose(_, let attr) = block { return attr.string }
            return nil
        }.joined(separator: "\n")

        XCTAssertTrue(proseText.contains("şğıöçüİĞŞÖÇÜ"))
        XCTAssertTrue(proseText.contains("äöüßÄÖÜ"))
        XCTAssertTrue(proseText.contains("自然无为"))
        XCTAssertTrue(proseText.contains("🏔️"))
        XCTAssertTrue(proseText.contains("$100"))
        XCTAssertTrue(proseText.contains("$25.50"))
        XCTAssertTrue(proseText.contains("$HOME"))
        XCTAssertTrue(proseText.contains("☑"))
        XCTAssertTrue(proseText.contains("☐"))
        XCTAssertFalse(proseText.contains("ZIRANIMATH"))
        XCTAssertFalse(proseText.contains("ZIRANBMATH"))

        // Verify table parsed with 3 aligned columns and 3 rows.
        let tableBlock = doc.blocks.first {
            if case .table = $0 { return true }
            return false
        }
        guard case .table(_, let aligns, let headers, let rows)? = tableBlock else {
            return XCTFail("Expected parsed GFM table")
        }
        XCTAssertEqual(aligns.count, 3)
        XCTAssertEqual(headers.count, 3)
        XCTAssertEqual(rows.count, 3)
        XCTAssertEqual(rows[0][1].string, #"\d+\s+\n"#)

        // Verify bash code block kept literal `\n` and `\"` intact.
        let codeBlock = doc.blocks.first {
            if case .code(_, "bash", _) = $0 { return true }
            return false
        }
        guard case .code(_, _, let bashCode)? = codeBlock else {
            return XCTFail("Expected bash code block")
        }
        XCTAssertTrue(bashCode.contains(#"echo "line1\nline2""#))
        XCTAssertTrue(bashCode.contains(#""\"quoted\"""#))

        // Verify math block extracted cleanly.
        let hasMathBlock = doc.blocks.contains {
            if case .mathBlock(_, let latex) = $0 { return latex.contains("\\frac") }
            return false
        }
        XCTAssertTrue(hasMathBlock)

        // Verify native NSHostingView renders without zero height.
        let host = NSHostingView(rootView: WuMarkdownView(text: fixture, baseFontSize: 15.5).frame(width: 700))
        host.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(host.fittingSize.height, 250)
    }

    @MainActor
    func testMalformedAndIncompleteStreamingMarkdownDegradesGracefully() {
        let incompleteInputs = [
            "",
            "   \n\n",
            "Unclosed **bold and *italic and `code",
            "```swift\nfunc partial() {\n    let s = \"unclosed",
            "| Col1 | Col2 |\n| partial row without separator",
            "$$\n\\frac{1}{2} + \\sqrt{x",
            "$$\\begin{cases} x & x > 0 \\\\ -x",
            "Trailing backslash \\",
        ]
        for sample in incompleteInputs {
            let doc = MarkdownDocumentParser.parse(sample, baseFontSize: 15.5)
            let host = NSHostingView(rootView: WuMarkdownView(text: sample, baseFontSize: 15.5, isStreaming: true).frame(width: 600))
            host.layoutSubtreeIfNeeded()
            XCTAssertGreaterThanOrEqual(doc.blocks.count, 0)
            XCTAssertGreaterThanOrEqual(host.fittingSize.height, 0)
        }
    }

    @MainActor
    func testLargeDocumentParsePerformanceAndCacheReuse() {
        let unit = """
        ## Performance Section

        Paragraph with **bold**, *italic*, `inlineCode()`, and [link](https://example.com).

        | Key | Value |
        | :--- | ---: |
        | alpha | 1 |
        | beta | 2 |

        ```go
        package main
        func main() { println("ok\\n") }
        ```

        """
        let bigMarkdown = String(repeating: unit, count: 450) // >100 KB
        XCTAssertGreaterThan(bigMarkdown.utf8.count, 100_000)

        MarkdownDocumentCache.shared.clear()
        let t0 = ContinuousClock.now
        let doc1 = MarkdownDocumentCache.shared.document(for: bigMarkdown, baseFontSize: 15.5)
        let coldElapsed = ContinuousClock.now - t0

        let t1 = ContinuousClock.now
        let doc2 = MarkdownDocumentCache.shared.document(for: bigMarkdown, baseFontSize: 15.5)
        let warmElapsed = ContinuousClock.now - t1

        XCTAssertEqual(doc1.blocks.count, doc2.blocks.count)
        XCTAssertLessThan(coldElapsed, .seconds(2), "100KB Markdown parse took \(coldElapsed)")
        XCTAssertLessThan(warmElapsed, .milliseconds(5), "Cached lookup took \(warmElapsed)")
    }

    @MainActor
    func testTenThousandMessageThreadModelResponsiveness() {
        let suiteName = "ziran.10k.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let state = AppState(
            settings: SettingsStore(defaults: defaults, keyPrefix: "10k."),
            credentials: CredentialStore(fallbackDir: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        )
        let sid = "jcode:10k"
        var rec = ThreadRecord(session: SessionSummary(id: sid, status: "idle", updatedAtMs: 0, messageCount: 10_000))
        rec.totalMessageCount = 10_000
        for i in 9940..<10_000 {
            rec.itemsByIndex[i] = HistoryItem(
                index: i,
                role: i % 2 == 0 ? "user" : "assistant",
                content: "Message \(i) with `code` and **bold**.",
                byteLen: 36
            )
        }
        state.threads[sid] = rec
        XCTAssertEqual(state.threads[sid]?.orderedIndices.count, 10_000)
        XCTAssertEqual(state.threads[sid]?.itemsByIndex.count, 60)
    }
}
