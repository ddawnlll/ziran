// WHY: Renders CommonMark + GFM Markdown and LaTeX math natively using Apple's swift-markdown (cmark-gfm), HighlightSwift, and AppKit NSTextView (TextKit 2).
// WHAT: MathPrepass, MarkdownDocumentParser, MarkdownDocumentCache, WuProseTextView, CodeBlockCard, MarkdownTableCard, MathBlockCard, and WuMarkdownView.
// WHERE: Views/MarkdownView.swift — used by ThreadView for assistant and user messages.
// INVARIANTS: Completed documents are cached and never reparsed on unrelated state changes; streaming updates are coalesced; zero red/orange tokens; zero WebView.

import AppKit
import HighlightSwift
import Markdown
import SwiftUI

// MARK: - Math Prepass (protects LaTeX from cmark-gfm emphasis & backslash unescaping)

public enum MathPrepass {
    public struct Result {
        public let masked: String
        public let blockMath: [String]
        public let inlineMath: [String]
    }

    private static let blockPrefix = "ZIRANBMATH"
    private static let inlinePrefix = "ZIRANIMATH"
    private static let suffix = "ZEND"

    public static func blockToken(_ index: Int) -> String { "\(blockPrefix)\(index)\(suffix)" }
    public static func inlineToken(_ index: Int) -> String { "\(inlinePrefix)\(index)\(suffix)" }

    /// Extracts `$$...$$`, `\[...\]`, `$...$`, and `\(...\)` outside code fences and inline code spans.
    public static func extractAndMask(_ input: String) -> Result {
        let normalized = input.replacingOccurrences(of: "\r\n", with: "\n")
        let chars = Array(normalized)
        var out = ""
        out.reserveCapacity(chars.count)
        var blockMath: [String] = []
        var inlineMath: [String] = []

        var i = 0
        var atLineStart = true
        var activeFenceChar: Character?
        var activeFenceLen = 0

        while i < chars.count {
            let ch = chars[i]

            // Track fenced code blocks (``` or ~~~) at start of line (up to 3 leading spaces).
            if atLineStart {
                var spaces = 0
                while i + spaces < chars.count && chars[i + spaces] == " " && spaces < 4 {
                    spaces += 1
                }
                if spaces < 4, i + spaces < chars.count {
                    let fc = chars[i + spaces]
                    if fc == "`" || fc == "~" {
                        var run = 0
                        while i + spaces + run < chars.count && chars[i + spaces + run] == fc {
                            run += 1
                        }
                        if run >= 3 {
                            if activeFenceChar == nil {
                                activeFenceChar = fc
                                activeFenceLen = run
                            } else if activeFenceChar == fc && run >= activeFenceLen {
                                // Closing fence only if rest of line is whitespace.
                                var k = i + spaces + run
                                var onlyWS = true
                                while k < chars.count && chars[k] != "\n" {
                                    if !chars[k].isWhitespace { onlyWS = false; break }
                                    k += 1
                                }
                                if onlyWS {
                                    activeFenceChar = nil
                                    activeFenceLen = 0
                                }
                            }
                        }
                    }
                }
            }

            if activeFenceChar != nil {
                out.append(ch)
                atLineStart = (ch == "\n")
                i += 1
                continue
            }

            // Inline code spans: preserve verbatim.
            if ch == "`" {
                var tickCount = 0
                while i + tickCount < chars.count && chars[i + tickCount] == "`" {
                    tickCount += 1
                }
                if let closeIdx = findClosingBackticks(chars, from: i + tickCount, count: tickCount) {
                    out.append(contentsOf: chars[i..<(closeIdx + tickCount)])
                    atLineStart = false
                    i = closeIdx + tickCount
                    continue
                }
                out.append(contentsOf: chars[i..<(i + tickCount)])
                atLineStart = false
                i += tickCount
                continue
            }

            // Escaped dollar `\$` stays escaped for cmark-gfm to unescape to `$`.
            if ch == "\\" && i + 1 < chars.count && chars[i + 1] == "$" {
                out.append("\\$")
                atLineStart = false
                i += 2
                continue
            }

            // Display math: `$$ ... $$`
            if ch == "$" && i + 1 < chars.count && chars[i + 1] == "$" {
                let searchStart = i + 2
                if let closeIdx = findClosingPair(chars, from: searchStart, a: "$", b: "$") {
                    let latex = String(chars[searchStart..<closeIdx]).trimmingCharacters(in: .whitespacesAndNewlines)
                    let idx = blockMath.count
                    blockMath.append(latex)
                    out.append("\n\n\(blockToken(idx))\n\n")
                    atLineStart = true
                    i = closeIdx + 2
                    continue
                } else if atLineStart {
                    // Unclosed display math during streaming: treat rest of input as math block.
                    let latex = String(chars[searchStart..<chars.count]).trimmingCharacters(in: .whitespacesAndNewlines)
                    let idx = blockMath.count
                    blockMath.append(latex)
                    out.append("\n\n\(blockToken(idx))\n\n")
                    break
                }
            }

            // Display math: `\[ ... \]`
            if ch == "\\" && i + 1 < chars.count && chars[i + 1] == "[" {
                let searchStart = i + 2
                if let closeIdx = findClosingPair(chars, from: searchStart, a: "\\", b: "]") {
                    let latex = String(chars[searchStart..<closeIdx]).trimmingCharacters(in: .whitespacesAndNewlines)
                    let idx = blockMath.count
                    blockMath.append(latex)
                    out.append("\n\n\(blockToken(idx))\n\n")
                    atLineStart = true
                    i = closeIdx + 2
                    continue
                } else if atLineStart {
                    let latex = String(chars[searchStart..<chars.count]).trimmingCharacters(in: .whitespacesAndNewlines)
                    let idx = blockMath.count
                    blockMath.append(latex)
                    out.append("\n\n\(blockToken(idx))\n\n")
                    break
                }
            }

            // Inline math: `\( ... \)`
            if ch == "\\" && i + 1 < chars.count && chars[i + 1] == "(" {
                if let closeIdx = findClosingPairSameParagraph(chars, from: i + 2, a: "\\", b: ")") {
                    let latex = String(chars[(i + 2)..<closeIdx]).trimmingCharacters(in: .whitespaces)
                    if !latex.isEmpty {
                        let idx = inlineMath.count
                        inlineMath.append(latex)
                        out.append(inlineToken(idx))
                        atLineStart = false
                        i = closeIdx + 2
                        continue
                    }
                }
            }

            // Inline math: `$ ... $` (respecting currency like `$100` or `$25.50`)
            if ch == "$" && !(i + 1 < chars.count && chars[i + 1] == "$") {
                if let closeIdx = findClosingInlineDollar(chars, from: i + 1) {
                    let latex = String(chars[(i + 1)..<closeIdx]).trimmingCharacters(in: .whitespaces)
                    if !latex.isEmpty && !looksLikeCurrency(latex) {
                        let idx = inlineMath.count
                        inlineMath.append(latex)
                        out.append(inlineToken(idx))
                        atLineStart = false
                        i = closeIdx + 1
                        continue
                    }
                }
            }

            out.append(ch)
            atLineStart = (ch == "\n")
            i += 1
        }

        return Result(masked: out, blockMath: blockMath, inlineMath: inlineMath)
    }

    private static func findClosingBackticks(_ chars: [Character], from start: Int, count: Int) -> Int? {
        var j = start
        while j < chars.count {
            if chars[j] == "`" {
                var run = 0
                while j + run < chars.count && chars[j + run] == "`" { run += 1 }
                if run == count { return j }
                j += run
                continue
            }
            j += 1
        }
        return nil
    }

    private static func findClosingPair(_ chars: [Character], from start: Int, a: Character, b: Character) -> Int? {
        var j = start
        while j + 1 < chars.count {
            if chars[j] == "\\" && a != "\\" {
                j += 2
                continue
            }
            if chars[j] == a && chars[j + 1] == b { return j }
            j += 1
        }
        return nil
    }

    private static func findClosingPairSameParagraph(_ chars: [Character], from start: Int, a: Character, b: Character) -> Int? {
        var j = start
        while j + 1 < chars.count {
            if chars[j] == "\n" { return nil }
            if chars[j] == a && chars[j + 1] == b { return j }
            j += 1
        }
        return nil
    }

    private static func findClosingInlineDollar(_ chars: [Character], from start: Int) -> Int? {
        guard start < chars.count, !chars[start].isWhitespace else { return nil }
        var j = start
        while j < chars.count {
            if chars[j] == "\n" || chars[j] == "`" { return nil }
            if chars[j] == "\\" { j += 2; continue }
            if chars[j] == "$" {
                if j > start && !chars[j - 1].isWhitespace {
                    if j + 1 < chars.count && chars[j + 1].isNumber { return nil }
                    return j
                }
                return nil
            }
            j += 1
        }
        return nil
    }

    private static func looksLikeCurrency(_ content: String) -> Bool {
        content.allSatisfy { $0.isNumber || $0 == "." || $0 == "," }
    }

    static func parseBlockIndex(_ trimmed: String) -> Int? {
        guard trimmed.hasPrefix(blockPrefix), trimmed.hasSuffix(suffix) else { return nil }
        let start = trimmed.index(trimmed.startIndex, offsetBy: blockPrefix.count)
        let end = trimmed.index(trimmed.endIndex, offsetBy: -suffix.count)
        guard start < end else { return nil }
        return Int(trimmed[start..<end])
    }

    /// Splits a string on `ZIRANIMATH<n>ZEND` tokens.
    static func splitInlineTokens(_ text: String) -> [(isMath: Bool, value: String, mathIndex: Int)] {
        guard text.contains(inlinePrefix) else {
            return [(false, text, -1)]
        }
        var result: [(Bool, String, Int)] = []
        var searchStart = text.startIndex
        while searchStart < text.endIndex {
            guard let pRange = text.range(of: inlinePrefix, range: searchStart..<text.endIndex),
                  let sRange = text.range(of: suffix, range: pRange.upperBound..<text.endIndex),
                  let idx = Int(text[pRange.upperBound..<sRange.lowerBound]) else {
                let tail = String(text[searchStart..<text.endIndex])
                if !tail.isEmpty { result.append((false, tail, -1)) }
                break
            }
            if searchStart < pRange.lowerBound {
                result.append((false, String(text[searchStart..<pRange.lowerBound]), -1))
            }
            result.append((true, "", idx))
            searchStart = sRange.upperBound
        }
        return result
    }
}

// MARK: - Semantic Document Model & swift-markdown Builder

public enum SemanticBlock: Identifiable {
    case prose(id: Int, attributed: NSAttributedString)
    case code(id: Int, lang: String, code: String)
    case mathBlock(id: Int, latex: String)
    case table(id: Int, alignments: [Markdown.Table.ColumnAlignment?], headers: [NSAttributedString], rows: [[NSAttributedString]])
    case rule(id: Int)

    public var id: Int {
        switch self {
        case .prose(let id, _),
             .code(let id, _, _),
             .mathBlock(let id, _),
             .table(let id, _, _, _),
             .rule(let id):
            return id
        }
    }
}

public struct ParsedMarkdownDocument {
    public let blocks: [SemanticBlock]
}

private let quoteDepthKey = NSAttributedString.Key("ZiranQuoteDepth")

public enum MarkdownDocumentParser {
    public static func parse(_ source: String, baseFontSize: CGFloat = ZiranFont.conversationSize) -> ParsedMarkdownDocument {
        guard !source.isEmpty else {
            return ParsedMarkdownDocument(blocks: [])
        }
        let prepass = MathPrepass.extractAndMask(source)
        let doc = Document(parsing: prepass.masked)
        var builder = DocumentBuilder(
            baseFontSize: baseFontSize,
            blockMath: prepass.blockMath,
            inlineMath: prepass.inlineMath
        )
        builder.visit(doc)
        return ParsedMarkdownDocument(blocks: builder.finish())
    }
}

private struct DocumentBuilder {
    let baseFontSize: CGFloat
    let blockMath: [String]
    let inlineMath: [String]

    private var blocks: [SemanticBlock] = []
    private var proseBuffer = NSMutableAttributedString()
    private var nextID = 0
    private var quoteDepth = 0
    private var listStack: [(ordered: Bool, nextOrdinal: Int)] = []

    init(baseFontSize: CGFloat, blockMath: [String], inlineMath: [String]) {
        self.baseFontSize = baseFontSize
        self.blockMath = blockMath
        self.inlineMath = inlineMath
    }

    mutating func finish() -> [SemanticBlock] {
        flushProse()
        return blocks
    }

    private mutating func flushProse() {
        guard proseBuffer.length > 0 else { return }
        // Trim trailing newline separator before emitting the prose block.
        while proseBuffer.length > 0 && proseBuffer.string.hasSuffix("\n") {
            proseBuffer.deleteCharacters(in: NSRange(location: proseBuffer.length - 1, length: 1))
        }
        if proseBuffer.length > 0 {
            blocks.append(.prose(id: nextID, attributed: proseBuffer))
            nextID += 1
        }
        proseBuffer = NSMutableAttributedString()
    }

    mutating func visit(_ markup: Markup) {
        switch markup {
        case let doc as Document:
            for child in doc.children { visit(child) }

        case let heading as Heading:
            appendProseSeparatorIfNeeded()
            let size = headingSize(for: heading.level)
            let pStyle = makeParagraphStyle(
                spacingBefore: heading.level <= 2 ? 8 : 4,
                spacingAfter: 4,
                lineSpacing: 3
            )
            let attr = renderInlines(
                heading.inlineChildren,
                fontSize: size,
                weight: .semibold,
                italic: false,
                color: ZiranColor.nsInk,
                paragraphStyle: pStyle
            )
            proseBuffer.append(attr)

        case let para as Paragraph:
            let plainTrimmed = para.plainText.trimmingCharacters(in: .whitespacesAndNewlines)
            if let mathIdx = MathPrepass.parseBlockIndex(plainTrimmed),
               blockMath.indices.contains(mathIdx),
               listStack.isEmpty && quoteDepth == 0 {
                flushProse()
                blocks.append(.mathBlock(id: nextID, latex: blockMath[mathIdx]))
                nextID += 1
                return
            }
            appendProseSeparatorIfNeeded()
            let pStyle = makeParagraphStyle(spacingAfter: 8)
            let attr = renderInlines(
                para.inlineChildren,
                fontSize: quoteDepth > 0 ? max(13, baseFontSize - 0.5) : baseFontSize,
                weight: .regular,
                italic: false,
                color: quoteDepth > 0 ? ZiranColor.nsInk2 : ZiranColor.nsInk,
                paragraphStyle: pStyle
            )
            proseBuffer.append(attr)

        case let quote as BlockQuote:
            quoteDepth += 1
            for child in quote.children { visit(child) }
            quoteDepth = max(0, quoteDepth - 1)

        case let list as UnorderedList:
            listStack.append((ordered: false, nextOrdinal: 1))
            for child in list.children { visit(child) }
            _ = listStack.popLast()

        case let list as OrderedList:
            listStack.append((ordered: true, nextOrdinal: Int(list.startIndex)))
            for child in list.children { visit(child) }
            _ = listStack.popLast()

        case let item as ListItem:
            let depth = max(0, listStack.count - 1)
            let marker: String
            let markerColor: NSColor
            let isOrdered: Bool
            if let checkbox = item.checkbox {
                isOrdered = false
                marker = checkbox == .checked ? "☑" : "☐"
                markerColor = checkbox == .checked ? ZiranColor.nsSeal : ZiranColor.nsInk3
            } else if let top = listStack.last, top.ordered {
                isOrdered = true
                marker = "\(top.nextOrdinal)."
                markerColor = ZiranColor.nsInk3
                listStack[listStack.count - 1].nextOrdinal += 1
            } else {
                isOrdered = false
                marker = depth == 0 ? "•" : (depth == 1 ? "◦" : "▪")
                markerColor = ZiranColor.nsInk3
            }
            renderListItem(item, depth: depth, marker: marker, markerColor: markerColor, isOrdered: isOrdered)

        case let code as CodeBlock:
            flushProse()
            var body = code.code
            if body.hasSuffix("\n") { body.removeLast() }
            blocks.append(.code(id: nextID, lang: code.language ?? "", code: body))
            nextID += 1

        case let table as Markdown.Table:
            flushProse()
            let alignments = table.columnAlignments
            let headers = Array(table.head.cells).map { cell in
                renderInlines(
                    cell.inlineChildren,
                    fontSize: max(12.5, baseFontSize - 1.0),
                    weight: .semibold,
                    italic: false,
                    color: ZiranColor.nsInk,
                    paragraphStyle: nil
                )
            }
            let rows = Array(table.body.rows).map { row in
                Array(row.cells).map { cell in
                    renderInlines(
                        cell.inlineChildren,
                        fontSize: max(12.5, baseFontSize - 1.0),
                        weight: .regular,
                        italic: false,
                        color: ZiranColor.nsInk2,
                        paragraphStyle: nil
                    )
                }
            }
            blocks.append(.table(id: nextID, alignments: alignments, headers: headers, rows: rows))
            nextID += 1

        case is ThematicBreak:
            flushProse()
            blocks.append(.rule(id: nextID))
            nextID += 1

        case let html as HTMLBlock:
            appendProseSeparatorIfNeeded()
            let pStyle = makeParagraphStyle(spacingAfter: 6, lineSpacing: 4)
            let attr = NSAttributedString(string: html.rawHTML.trimmingCharacters(in: .whitespacesAndNewlines), attributes: [
                .font: ZiranFont.nsCode(max(11.5, baseFontSize * 0.82)),
                .foregroundColor: ZiranColor.nsInk3,
                .paragraphStyle: pStyle
            ])
            proseBuffer.append(attr)

        default:
            for child in markup.children { visit(child) }
        }
    }

    private mutating func renderListItem(
        _ item: ListItem,
        depth: Int,
        marker: String,
        markerColor: NSColor,
        isOrdered: Bool
    ) {
        let baseIndent = CGFloat(quoteDepth) * 14.0 + CGFloat(depth) * 18.0
        let markerWidth: CGFloat = isOrdered ? max(22, CGFloat(marker.count) * 8 + 8) : 16
        let textIndent = baseIndent + markerWidth

        var isFirstChild = true
        for child in item.children {
            if let para = child as? Paragraph {
                appendProseSeparatorIfNeeded()
                let pStyle = makeParagraphStyle(
                    spacingAfter: 4,
                    lineSpacing: 4,
                    firstLineIndent: isFirstChild ? baseIndent : textIndent,
                    headIndent: textIndent,
                    tabLocation: textIndent
                )
                if isFirstChild {
                    let markerFont = isOrdered
                        ? ZiranFont.nsProse(baseFontSize)
                        : ZiranFont.nsProse(baseFontSize, weight: .medium)
                    var prefixAttrs: [NSAttributedString.Key: Any] = [
                        .font: markerFont,
                        .foregroundColor: markerColor,
                        .paragraphStyle: pStyle
                    ]
                    if quoteDepth > 0 { prefixAttrs[quoteDepthKey] = quoteDepth }
                    proseBuffer.append(NSAttributedString(string: "\(marker)\t", attributes: prefixAttrs))
                    isFirstChild = false
                }
                let bodyAttr = renderInlines(
                    para.inlineChildren,
                    fontSize: baseFontSize,
                    weight: .regular,
                    italic: false,
                    color: quoteDepth > 0 ? ZiranColor.nsInk2 : ZiranColor.nsInk,
                    paragraphStyle: pStyle
                )
                proseBuffer.append(bodyAttr)
            } else {
                visit(child)
            }
        }
    }

    private mutating func appendProseSeparatorIfNeeded() {
        if proseBuffer.length > 0 && !proseBuffer.string.hasSuffix("\n") {
            let attributes = proseBuffer.attributes(at: proseBuffer.length - 1, effectiveRange: nil)
            proseBuffer.append(NSAttributedString(string: "\n", attributes: attributes))
        }
    }

    private func headingSize(for level: Int) -> CGFloat {
        switch level {
        case 1: return baseFontSize + 6.5
        case 2: return baseFontSize + 3.5
        case 3: return baseFontSize + 1.5
        default: return baseFontSize
        }
    }

    private func makeParagraphStyle(
        spacingBefore: CGFloat = 0,
        spacingAfter: CGFloat = 6,
        lineSpacing: CGFloat? = nil,
        firstLineIndent: CGFloat? = nil,
        headIndent: CGFloat? = nil,
        tabLocation: CGFloat? = nil
    ) -> NSParagraphStyle {
        let p = NSMutableParagraphStyle()
        p.paragraphSpacingBefore = spacingBefore
        p.paragraphSpacing = spacingAfter
        p.lineSpacing = lineSpacing ?? baseFontSize * 0.27
        let qIndent = CGFloat(quoteDepth) * 14.0
        p.firstLineHeadIndent = firstLineIndent ?? qIndent
        p.headIndent = headIndent ?? qIndent
        if let tabLocation {
            p.tabStops = [NSTextTab(textAlignment: .left, location: tabLocation)]
        }
        return p
    }

    private func renderInlines<S: Sequence>(
        _ children: S,
        fontSize: CGFloat,
        weight: NSFont.Weight,
        italic: Bool,
        color: NSColor,
        paragraphStyle: NSParagraphStyle?
    ) -> NSAttributedString where S.Element == InlineMarkup {
        let out = NSMutableAttributedString()
        for child in children {
            appendInline(
                child,
                into: out,
                fontSize: fontSize,
                weight: weight,
                italic: italic,
                strike: false,
                color: color,
                link: nil,
                paragraphStyle: paragraphStyle
            )
        }
        return out
    }

    private func appendInline(
        _ node: Markup,
        into out: NSMutableAttributedString,
        fontSize: CGFloat,
        weight: NSFont.Weight,
        italic: Bool,
        strike: Bool,
        color: NSColor,
        link: URL?,
        paragraphStyle: NSParagraphStyle?
    ) {
        switch node {
        case let text as Markdown.Text:
            let segments = MathPrepass.splitInlineTokens(text.string)
            for seg in segments {
                if seg.isMath, inlineMath.indices.contains(seg.mathIndex) {
                    let mathAttr = WuMathFormatter.nsAttributed(inlineMath[seg.mathIndex], fontSize: fontSize, color: color, paragraphStyle: paragraphStyle)
                    out.append(mathAttr)
                } else if !seg.value.isEmpty {
                    var attrs: [NSAttributedString.Key: Any] = [
                        .font: ZiranFont.nsProse(fontSize, weight: weight, italic: italic),
                        .foregroundColor: link != nil ? ZiranColor.nsSeal : color
                    ]
                    if strike {
                        attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
                    }
                    if let link {
                        attrs[.link] = link
                        attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue
                    }
                    if let paragraphStyle { attrs[.paragraphStyle] = paragraphStyle }
                    if quoteDepth > 0 { attrs[quoteDepthKey] = quoteDepth }
                    out.append(NSAttributedString(string: seg.value, attributes: attrs))
                }
            }

        case let code as InlineCode:
            let codeSize = ZiranFont.codeSize(for: baseFontSize)
            var attrs: [NSAttributedString.Key: Any] = [
                .font: ZiranFont.nsCode(codeSize, weight: weight == .semibold ? .medium : .regular),
                .foregroundColor: link != nil ? ZiranColor.nsSeal : color,
                .backgroundColor: ZiranColor.nsPaper2
            ]
            if let link { attrs[.link] = link }
            if let paragraphStyle { attrs[.paragraphStyle] = paragraphStyle }
            if quoteDepth > 0 { attrs[quoteDepthKey] = quoteDepth }
            out.append(NSAttributedString(string: code.code, attributes: attrs))

        case is SoftBreak:
            var attrs: [NSAttributedString.Key: Any] = [
                .font: ZiranFont.nsProse(fontSize, weight: weight, italic: italic)
            ]
            if let paragraphStyle { attrs[.paragraphStyle] = paragraphStyle }
            out.append(NSAttributedString(string: " ", attributes: attrs))

        case is LineBreak:
            var attrs: [NSAttributedString.Key: Any] = [
                .font: ZiranFont.nsProse(fontSize, weight: weight, italic: italic)
            ]
            if let paragraphStyle { attrs[.paragraphStyle] = paragraphStyle }
            out.append(NSAttributedString(string: "\n", attributes: attrs))

        case let strong as Strong:
            for c in strong.inlineChildren {
                appendInline(c, into: out, fontSize: fontSize, weight: .semibold, italic: italic, strike: strike, color: color, link: link, paragraphStyle: paragraphStyle)
            }

        case let emp as Emphasis:
            for c in emp.inlineChildren {
                appendInline(c, into: out, fontSize: fontSize, weight: weight, italic: true, strike: strike, color: color, link: link, paragraphStyle: paragraphStyle)
            }

        case let st as Strikethrough:
            for c in st.inlineChildren {
                appendInline(c, into: out, fontSize: fontSize, weight: weight, italic: italic, strike: true, color: color, link: link, paragraphStyle: paragraphStyle)
            }

        case let lnk as Markdown.Link:
            let url = lnk.destination.flatMap { URL(string: $0) }
            for c in lnk.inlineChildren {
                appendInline(c, into: out, fontSize: fontSize, weight: weight, italic: italic, strike: strike, color: color, link: url, paragraphStyle: paragraphStyle)
            }

        case let img as Markdown.Image:
            let alt = img.plainText
            let label = alt.isEmpty ? (img.source ?? "image") : alt
            var attrs: [NSAttributedString.Key: Any] = [
                .font: ZiranFont.nsProse(fontSize, weight: weight, italic: true),
                .foregroundColor: ZiranColor.nsInk3
            ]
            if let src = img.source, let url = URL(string: src) {
                attrs[.link] = url
                attrs[.foregroundColor] = ZiranColor.nsSeal
            }
            if let paragraphStyle { attrs[.paragraphStyle] = paragraphStyle }
            out.append(NSAttributedString(string: "[\(label)]", attributes: attrs))

        case let html as InlineHTML:
            var attrs: [NSAttributedString.Key: Any] = [
                .font: ZiranFont.nsCode(max(11.5, fontSize * 0.82)),
                .foregroundColor: ZiranColor.nsInk3
            ]
            if let paragraphStyle { attrs[.paragraphStyle] = paragraphStyle }
            out.append(NSAttributedString(string: html.rawHTML, attributes: attrs))

        default:
            for c in node.children {
                appendInline(c, into: out, fontSize: fontSize, weight: weight, italic: italic, strike: strike, color: color, link: link, paragraphStyle: paragraphStyle)
            }
        }
    }
}

// MARK: - Document Parse Cache (completed messages are never reparsed unnecessarily)

@MainActor
public final class MarkdownDocumentCache {
    public static let shared = MarkdownDocumentCache()

    private struct Key: Hashable {
        let text: String
        let fontSize: Int // stored in 0.5pt steps (Int(fontSize * 2))
    }

    private var entries: [Key: ParsedMarkdownDocument] = [:]
    private var order: [Key] = []
    private let maxEntries = 256

    public func document(for text: String, baseFontSize: CGFloat) -> ParsedMarkdownDocument {
        let key = Key(text: text, fontSize: Int((baseFontSize * 2).rounded()))
        if let hit = entries[key] {
            return hit
        }
        let parsed = MarkdownDocumentParser.parse(text, baseFontSize: baseFontSize)
        entries[key] = parsed
        order.append(key)
        if order.count > maxEntries {
            let evict = order.removeFirst()
            entries.removeValue(forKey: evict)
        }
        return parsed
    }

    public func clear() {
        entries.removeAll()
        order.removeAll()
    }
}

// MARK: - HighlightSwift Theme Cache (Wu Wei Day/Night, zero red/orange)

private enum WuHighlightTheme {
    static let day = HighlightColors.custom(
        css: """
        .hljs { color: #16231D; }
        .hljs-comment, .hljs-quote { color: #56685D; font-style: italic; }
        .hljs-keyword, .hljs-selector-tag, .hljs-subst, .hljs-type, .hljs-built_in { color: #2E4374; font-weight: 500; }
        .hljs-string, .hljs-doctag, .hljs-regexp, .hljs-addition { color: #2F6B4E; }
        .hljs-number, .hljs-literal, .hljs-variable, .hljs-template-variable, .hljs-attr { color: #34677A; }
        .hljs-title, .hljs-section, .hljs-name, .hljs-selector-id, .hljs-selector-class { color: #2E4374; }
        .hljs-deletion { color: #2E4374; text-decoration: line-through; }
        """
    )

    static let night = HighlightColors.custom(
        css: """
        .hljs { color: #DCE8DE; }
        .hljs-comment, .hljs-quote { color: #86998C; font-style: italic; }
        .hljs-keyword, .hljs-selector-tag, .hljs-subst, .hljs-type, .hljs-built_in { color: #93A6D9; font-weight: 500; }
        .hljs-string, .hljs-doctag, .hljs-regexp, .hljs-addition { color: #6FA88A; }
        .hljs-number, .hljs-literal, .hljs-variable, .hljs-template-variable, .hljs-attr { color: #7FAFBD; }
        .hljs-title, .hljs-section, .hljs-name, .hljs-selector-id, .hljs-selector-class { color: #93A6D9; }
        .hljs-deletion { color: #93A6D9; text-decoration: line-through; }
        """
    )
}

private let sharedHighlighter = Highlight()

// MARK: - LaTeX Symbol & Script Formatter

public enum WuMathFormatter {
    private static let symbols: [String: String] = [
        "alpha": "α", "beta": "β", "gamma": "γ", "delta": "δ", "epsilon": "ε", "varepsilon": "ε",
        "zeta": "ζ", "eta": "η", "theta": "θ", "vartheta": "ϑ", "iota": "ι", "kappa": "κ",
        "lambda": "λ", "mu": "μ", "nu": "ν", "xi": "ξ", "pi": "π", "rho": "ρ",
        "sigma": "σ", "tau": "τ", "upsilon": "υ", "phi": "φ", "varphi": "φ", "chi": "χ", "psi": "ψ", "omega": "ω",
        "Gamma": "Γ", "Delta": "Δ", "Theta": "Θ", "Lambda": "Λ", "Xi": "Ξ", "Pi": "Π", "Sigma": "Σ",
        "Phi": "Φ", "Psi": "Ψ", "Omega": "Ω",
        "sum": "∑", "prod": "∏", "int": "∫", "oint": "∮", "infty": "∞", "partial": "∂", "nabla": "∇",
        "cdot": "·", "times": "×", "div": "÷", "pm": "±", "mp": "∓",
        "leq": "≤", "le": "≤", "geq": "≥", "ge": "≥", "neq": "≠", "ne": "≠",
        "approx": "≈", "equiv": "≡", "propto": "∝", "sim": "∼",
        "in": "∈", "notin": "∉", "subset": "⊂", "subseteq": "⊆", "supset": "⊃", "supseteq": "⊇",
        "cup": "∪", "cap": "∩", "emptyset": "∅", "forall": "∀", "exists": "∃",
        "rightarrow": "→", "to": "→", "leftarrow": "←", "leftrightarrow": "↔",
        "Rightarrow": "⇒", "Leftarrow": "⇐", "iff": "⇔", "mapsto": "↦",
        "ldots": "…", "cdots": "⋯", "dots": "…", "quad": " ", "qquad": "  ",
        "deg": "°", "angle": "∠", "perp": "⊥", "parallel": "∥", "hbar": "ℏ", "ell": "ℓ",
        "sin": "sin", "cos": "cos", "tan": "tan", "log": "log", "ln": "ln", "exp": "exp",
        "lim": "lim", "max": "max", "min": "min", "sup": "sup", "inf": "inf", "det": "det", "arg": "arg",
        "left": "", "right": "", "big": "", "Big": "", "bigg": "", "Bigg": "",
    ]

    /// Converts LaTeX commands into readable Unicode math for plain-text copy and accessibility labels.
    public static func toPlainText(_ latex: String) -> String {
        var value = latex.trimmingCharacters(in: .whitespacesAndNewlines)
        for _ in 0..<8 {
            let next = replaceBracedCommand(in: value, command: "\\frac", twoArgs: true) { num, den in "(\(num))/(\(den))" }
            if next == value { break }
            value = next
        }
        value = replaceBracedCommand(in: value, command: "\\sqrt", twoArgs: false) { inner, _ in "√(\(inner))" }
        for cmd in ["\\text", "\\mathrm", "\\mathbf", "\\mathit", "\\mathbb", "\\operatorname"] {
            value = replaceBracedCommand(in: value, command: cmd, twoArgs: false) { inner, _ in inner }
        }
        value = replaceLaTeXCommands(in: value)
        value = value.replacingOccurrences(of: "\\\\", with: " ")
        value = value.replacingOccurrences(of: "&", with: " ")
        value = value.replacingOccurrences(of: "{", with: "").replacingOccurrences(of: "}", with: "")
        return value.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// Formats inline LaTeX into an NSAttributedString for continuous selection inside WuProseTextView.
    public static func nsAttributed(
        _ latex: String,
        fontSize: CGFloat,
        color: NSColor,
        paragraphStyle: NSParagraphStyle?
    ) -> NSAttributedString {
        let cleaned = cleanInlineLatex(latex)
        let chars = Array(cleaned)
        let out = NSMutableAttributedString()
        var buf = ""
        var i = 0

        func flushBase() {
            guard !buf.isEmpty else { return }
            var attrs: [NSAttributedString.Key: Any] = [
                .font: ZiranFont.nsProse(fontSize + 0.5, weight: .regular, italic: true),
                .foregroundColor: color
            ]
            if let paragraphStyle { attrs[.paragraphStyle] = paragraphStyle }
            out.append(NSAttributedString(string: buf, attributes: attrs))
            buf = ""
        }

        while i < chars.count {
            let ch = chars[i]
            if (ch == "^" || ch == "_") && i + 1 < chars.count {
                let isSup = (ch == "^")
                let (script, nextIdx) = readScriptArg(chars, from: i + 1)
                if !script.isEmpty {
                    flushBase()
                    let cleanScript = script.replacingOccurrences(of: "{", with: "").replacingOccurrences(of: "}", with: "")
                    var attrs: [NSAttributedString.Key: Any] = [
                        .font: ZiranFont.nsProse(max(10, fontSize * 0.72), weight: .regular, italic: true),
                        .foregroundColor: color,
                        .baselineOffset: isSup ? fontSize * 0.34 : -fontSize * 0.22
                    ]
                    if let paragraphStyle { attrs[.paragraphStyle] = paragraphStyle }
                    out.append(NSAttributedString(string: cleanScript, attributes: attrs))
                    i = nextIdx
                    continue
                }
            }
            if ch != "{" && ch != "}" { buf.append(ch) }
            i += 1
        }
        flushBase()
        return out
    }

    /// Renders an inline math expression as a SwiftUI `Text` run (used inside display MathBlockCard).
    public static func inlineTextView(_ latex: String, fontSize: CGFloat = 15.5) -> SwiftUI.Text {
        let cleaned = cleanInlineLatex(latex)
        let chars = Array(cleaned)
        var result = SwiftUI.Text("")
        var buf = ""
        var i = 0

        func flushBase() {
            if !buf.isEmpty {
                result = result + SwiftUI.Text(buf)
                    .font(ZiranFont.conversation(fontSize))
                    .foregroundColor(ZiranColor.ink)
                buf = ""
            }
        }

        while i < chars.count {
            let ch = chars[i]
            if (ch == "^" || ch == "_") && i + 1 < chars.count {
                let isSup = (ch == "^")
                let (script, nextIdx) = readScriptArg(chars, from: i + 1)
                if !script.isEmpty {
                    flushBase()
                    let cleanScript = script.replacingOccurrences(of: "{", with: "").replacingOccurrences(of: "}", with: "")
                    result = result + SwiftUI.Text(cleanScript)
                        .font(ZiranFont.conversation(max(10, fontSize * 0.72)))
                        .foregroundColor(ZiranColor.ink)
                        .baselineOffset(isSup ? fontSize * 0.34 : -fontSize * 0.22)
                    i = nextIdx
                    continue
                }
            }
            if ch != "{" && ch != "}" { buf.append(ch) }
            i += 1
        }
        flushBase()
        return result
    }

    private static func cleanInlineLatex(_ latex: String) -> String {
        var cleaned = latex.trimmingCharacters(in: .whitespacesAndNewlines)
        for _ in 0..<6 {
            let next = replaceBracedCommand(in: cleaned, command: "\\frac", twoArgs: true) { num, den in "(\(num))/(\(den))" }
            if next == cleaned { break }
            cleaned = next
        }
        cleaned = replaceBracedCommand(in: cleaned, command: "\\sqrt", twoArgs: false) { inner, _ in "√(\(inner))" }
        for cmd in ["\\text", "\\mathrm", "\\mathbf", "\\mathit", "\\mathbb", "\\operatorname"] {
            cleaned = replaceBracedCommand(in: cleaned, command: cmd, twoArgs: false) { inner, _ in inner }
        }
        return replaceLaTeXCommands(in: cleaned)
    }

    private static func readScriptArg(_ chars: [Character], from start: Int) -> (String, Int) {
        guard start < chars.count else { return ("", start) }
        if chars[start] == "{" {
            var depth = 0
            var j = start
            while j < chars.count {
                if chars[j] == "{" { depth += 1 }
                else if chars[j] == "}" {
                    depth -= 1
                    if depth == 0 { return (String(chars[(start + 1)..<j]), j + 1) }
                }
                j += 1
            }
            return (String(chars[(start + 1)..<chars.count]), chars.count)
        }
        return (String(chars[start]), start + 1)
    }

    fileprivate static func replaceLaTeXCommands(in text: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: #"\\([A-Za-z]+)"#) else { return text }
        let ns = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        var out = text
        for m in matches.reversed() {
            let name = ns.substring(with: m.range(at: 1))
            if let sym = symbols[name], let swiftRange = Range(m.range, in: out) {
                out.replaceSubrange(swiftRange, with: sym)
            }
        }
        return out
    }

    fileprivate static func replaceBracedCommand(
        in text: String,
        command: String,
        twoArgs: Bool,
        transform: (String, String) -> String
    ) -> String {
        guard let range = text.range(of: command) else { return text }
        var idx = range.upperBound
        while idx < text.endIndex && text[idx].isWhitespace { idx = text.index(after: idx) }
        guard let (arg1, after1) = readBracedGroup(in: text, at: idx) else { return text }
        var finalEnd = after1
        var arg2 = ""
        if twoArgs {
            var idx2 = after1
            while idx2 < text.endIndex && text[idx2].isWhitespace { idx2 = text.index(after: idx2) }
            guard let (a2, after2) = readBracedGroup(in: text, at: idx2) else { return text }
            arg2 = a2
            finalEnd = after2
        }
        var copy = text
        copy.replaceSubrange(range.lowerBound..<finalEnd, with: transform(arg1, arg2))
        return copy
    }

    fileprivate static func readBracedGroup(in text: String, at start: String.Index) -> (String, String.Index)? {
        guard start < text.endIndex, text[start] == "{" else { return nil }
        var depth = 0
        var i = start
        while i < text.endIndex {
            let ch = text[i]
            if ch == "{" { depth += 1 }
            else if ch == "}" {
                depth -= 1
                if depth == 0 {
                    return (String(text[text.index(after: start)..<i]), text.index(after: i))
                }
            }
            i = text.index(after: i)
        }
        return nil
    }
}

// MARK: - SwiftUI Document View (Coalesces Streaming, Caches Completed)

/// Renders full Markdown + LaTeX math natively with multi-paragraph selection and cached parsing.
public struct WuMarkdownView: View {
    public let text: String
    public var baseFontSize: CGFloat
    public var isStreaming: Bool

    @State private var renderedText: String
    @State private var coalesceTask: Task<Void, Never>?

    public init(text: String, baseFontSize: CGFloat = ZiranFont.conversationSize, isStreaming: Bool = false) {
        self.text = text
        self.baseFontSize = baseFontSize
        self.isStreaming = isStreaming
        self._renderedText = State(initialValue: text)
    }

    public var body: some View {
        let activeText = isStreaming ? renderedText : text
        let doc = MarkdownDocumentCache.shared.document(for: activeText, baseFontSize: baseFontSize)
        VStack(alignment: .leading, spacing: 10) {
            ForEach(doc.blocks) { block in
                switch block {
                case .prose(_, let attributed):
                    WuProseTextView(attributedString: attributed)

                case .code(_, let lang, let code):
                    CodeBlockCard(lang: lang, code: code, fontSize: ZiranFont.codeSize(for: baseFontSize))

                case .mathBlock(_, let latex):
                    MathBlockCard(latex: latex)

                case .table(_, let alignments, let headers, let rows):
                    MarkdownTableCard(alignments: alignments, headers: headers, rows: rows)

                case .rule:
                    Rectangle()
                        .fill(ZiranColor.line)
                        .frame(height: 1)
                        .padding(.vertical, 4)
                }
            }
        }
        .onChange(of: text) { _, newValue in
            guard isStreaming else {
                renderedText = newValue
                return
            }
            if coalesceTask == nil {
                coalesceTask = Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(60))
                    coalesceTask = nil
                    renderedText = text
                }
            }
        }
        .onChange(of: isStreaming) { _, streaming in
            if !streaming {
                coalesceTask?.cancel()
                coalesceTask = nil
                renderedText = text
            }
        }
    }
}

// MARK: - AppKit TextKit 2 Native Prose Renderer (multi-paragraph selection, links, blockquotes)

private struct WuProseTextView: NSViewRepresentable {
    let attributedString: NSAttributedString

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> ProseNSTextView {
        let tv = ProseNSTextView(usingTextLayoutManager: true)
        tv.delegate = context.coordinator
        tv.isEditable = false
        tv.isSelectable = true
        tv.drawsBackground = false
        tv.isRichText = true
        tv.importsGraphics = false
        tv.allowsUndo = false
        tv.isAutomaticLinkDetectionEnabled = false
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.textContainerInset = .zero
        tv.textContainer?.lineFragmentPadding = 0
        tv.textContainer?.widthTracksTextView = false
        tv.isVerticallyResizable = false
        tv.isHorizontallyResizable = false
        tv.linkTextAttributes = [
            .foregroundColor: ZiranColor.nsSeal,
            .underlineStyle: NSUnderlineStyle.single.rawValue,
            .cursor: NSCursor.pointingHand
        ]
        tv.textStorage?.setAttributedString(attributedString)
        return tv
    }

    func updateNSView(_ nsView: ProseNSTextView, context: Context) {
        if !nsView.attributedString().isEqual(attributedString) {
            nsView.textStorage?.setAttributedString(attributedString)
            nsView.invalidateIntrinsicContentSize()
            nsView.needsLayout = true
            nsView.updateBlockquoteBars()
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: ProseNSTextView, context: Context) -> CGSize? {
        let width = max(40, proposal.width ?? 680)
        return nsView.measureSize(forWidth: width)
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
            if let url = link as? URL {
                NSWorkspace.shared.open(url)
                return true
            }
            if let str = link as? String, let url = URL(string: str) {
                NSWorkspace.shared.open(url)
                return true
            }
            return false
        }
    }
}

private final class ProseNSTextView: NSTextView {
    private var quoteBarLayers: [CALayer] = []

    override func scrollWheel(with event: NSEvent) {
        nextResponder?.scrollWheel(with: event)
    }

    func measureSize(forWidth width: CGFloat) -> CGSize {
        guard let tc = textContainer else { return CGSize(width: width, height: 1) }
        let size = NSSize(width: width, height: .greatestFiniteMagnitude)
        if tc.size != size { tc.size = size }
        if let tlm = textLayoutManager {
            tlm.ensureLayout(for: tlm.documentRange)
            let bounds = tlm.usageBoundsForTextContainer
            return CGSize(width: width, height: max(1, ceil(bounds.height)))
        }
        if let lm = layoutManager {
            lm.ensureLayout(for: tc)
            let used = lm.usedRect(for: tc)
            return CGSize(width: width, height: max(1, ceil(used.height)))
        }
        return CGSize(width: width, height: 20)
    }

    override func layout() {
        super.layout()
        updateBlockquoteBars()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        let barColor = ZiranColor.nsSeal.withAlphaComponent(0.45).cgColor
        for layer in quoteBarLayers {
            layer.backgroundColor = barColor
        }
    }

    func updateBlockquoteBars() {
        quoteBarLayers.forEach { $0.removeFromSuperlayer() }
        quoteBarLayers.removeAll()

        guard let storage = textStorage, let tlm = textLayoutManager, storage.length > 0 else { return }
        var hasQuotes = false
        storage.enumerateAttribute(quoteDepthKey, in: NSRange(location: 0, length: storage.length)) { val, _, stop in
            if (val as? Int ?? 0) > 0 {
                hasQuotes = true
                stop.pointee = true
            }
        }
        guard hasQuotes else { return }

        wantsLayer = true
        let barColor = ZiranColor.nsSeal.withAlphaComponent(0.55).cgColor
        tlm.ensureLayout(for: tlm.documentRange)
        let docStart = tlm.documentRange.location
        let totalH = max(bounds.height, tlm.usageBoundsForTextContainer.height)
        let flipped = layer?.isGeometryFlipped ?? true
        tlm.enumerateTextLayoutFragments(from: docStart, options: [.ensuresLayout]) { fragment in
            let offset = tlm.offset(from: docStart, to: fragment.rangeInElement.location)
            guard offset >= 0, offset < storage.length,
                  let depth = storage.attribute(quoteDepthKey, at: offset, effectiveRange: nil) as? Int,
                  depth > 0 else {
                return true
            }
            let frame = fragment.layoutFragmentFrame
            let y = flipped ? (frame.minY + 2) : (totalH - frame.maxY + 2)
            for level in 0..<depth {
                let bar = CALayer()
                bar.backgroundColor = barColor
                bar.frame = CGRect(x: CGFloat(level) * 14.0 + 1.0, y: y, width: 2.0, height: max(4, frame.height - 4))
                self.layer?.addSublayer(bar)
                self.quoteBarLayers.append(bar)
            }
            return true
        }
    }
}

// MARK: - Code Block Card (HighlightSwift + Horizontal Scroll + Copy)

public struct CodeBlockCard: View {
    public let lang: String
    public let code: String
    public var fontSize: CGFloat

    @State private var copied: Bool = false
    @State private var highlighted: AttributedString?
    @Environment(\.colorScheme) private var colorScheme

    public init(lang: String, code: String, fontSize: CGFloat = ZiranFont.codeSize) {
        self.lang = lang
        self.code = code
        self.fontSize = fontSize
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(lang.isEmpty ? "code" : lang)
                    .font(ZiranFont.metadata)
                    .foregroundStyle(ZiranColor.ink3)
                Spacer()
                Button(copied ? "copied" : "copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(code, forType: .string)
                    copied = true
                    Task {
                        try? await Task.sleep(for: .milliseconds(1400))
                        copied = false
                    }
                }
                .buttonStyle(WuPressButtonStyle())
                .font(ZiranFont.metadata)
                .foregroundStyle(copied ? ZiranColor.green : ZiranColor.seal)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .overlay(alignment: .bottom) { Rectangle().fill(ZiranColor.line).frame(height: 1) }

            ScrollView(.horizontal, showsIndicators: true) {
                Text(highlighted ?? AttributedString(code))
                    .font(ZiranFont.code(fontSize))
                    .foregroundStyle(ZiranColor.ink)
                    .fixedSize(horizontal: true, vertical: false)
                    .textSelection(.enabled)
                    .padding(12)
            }
        }
        .background(ZiranColor.paper2, in: RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).stroke(ZiranColor.line, lineWidth: 1))
        .task(id: "\(lang):\(colorScheme == .dark ? "d" : "l"):\(code.hashValue)") {
            guard !lang.isEmpty, code.utf8.count <= 64_000 else {
                highlighted = nil
                return
            }
            let colors = colorScheme == .dark ? WuHighlightTheme.night : WuHighlightTheme.day
            if let attr = try? await sharedHighlighter.attributedText(code, language: lang, colors: colors) {
                highlighted = attr
            }
        }
    }
}

// MARK: - GFM Table Card (Shared Column Measurements via SwiftUI Grid)

private struct MarkdownTableCard: View {
    let alignments: [Markdown.Table.ColumnAlignment?]
    let headers: [NSAttributedString]
    let rows: [[NSAttributedString]]

    var body: some View {
        let colCount = max(headers.count, rows.map(\.count).max() ?? 0)
        ScrollView(.horizontal, showsIndicators: true) {
            Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                GridRow {
                    ForEach(0..<colCount, id: \.self) { col in
                        let cellAttr = col < headers.count ? headers[col] : NSAttributedString(string: "")
                        let align = alignment(for: col)
                        Text(AttributedString(cellAttr))
                            .multilineTextAlignment(textAlignment(for: col))
                            .frame(maxWidth: 320, alignment: align)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .textSelection(.enabled)
                            .overlay(alignment: .trailing) {
                                if col + 1 < colCount {
                                    Rectangle().fill(ZiranColor.line).frame(width: 1)
                                }
                            }
                    }
                }
                .background(ZiranColor.paper2)

                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    GridRow {
                        ForEach(0..<colCount, id: \.self) { col in
                            let cellAttr = col < row.count ? row[col] : NSAttributedString(string: "")
                            let align = alignment(for: col)
                            Text(AttributedString(cellAttr))
                                .multilineTextAlignment(textAlignment(for: col))
                                .frame(maxWidth: 320, alignment: align)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .textSelection(.enabled)
                                .overlay(alignment: .top) {
                                    Rectangle().fill(ZiranColor.line).frame(height: 1)
                                }
                                .overlay(alignment: .trailing) {
                                    if col + 1 < colCount {
                                        Rectangle().fill(ZiranColor.line).frame(width: 1)
                                    }
                                }
                        }
                    }
                }
            }
            .overlay(RoundedRectangle(cornerRadius: 7).stroke(ZiranColor.line, lineWidth: 1))
            .clipShape(RoundedRectangle(cornerRadius: 7))
        }
    }

    private func alignment(for col: Int) -> Alignment {
        guard col < alignments.count, let a = alignments[col] else { return .leading }
        switch a {
        case .left: return .leading
        case .center: return .center
        case .right: return .trailing
        }
    }

    private func textAlignment(for col: Int) -> TextAlignment {
        guard col < alignments.count, let a = alignments[col] else { return .leading }
        switch a {
        case .left: return .leading
        case .center: return .center
        case .right: return .trailing
        }
    }
}

// MARK: - Display Math Block Card

public struct MathBlockCard: View {
    public let latex: String
    @State private var copied: Bool = false

    public init(latex: String) {
        self.latex = latex
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("math")
                    .font(ZiranFont.metadata)
                    .foregroundStyle(ZiranColor.ink3)
                Spacer()
                Button(copied ? "copied" : "copy LaTeX") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(latex, forType: .string)
                    copied = true
                    Task {
                        try? await Task.sleep(for: .milliseconds(1400))
                        copied = false
                    }
                }
                .buttonStyle(WuPressButtonStyle())
                .font(ZiranFont.metadata)
                .foregroundStyle(copied ? ZiranColor.green : ZiranColor.seal)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .overlay(alignment: .bottom) { Rectangle().fill(ZiranColor.line).frame(height: 1) }

            ScrollView(.horizontal, showsIndicators: false) {
                typesetBody
                    .padding(14)
            }
        }
        .background(ZiranColor.paper2, in: RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).stroke(ZiranColor.line, lineWidth: 1))
        .accessibilityLabel("Equation: \(WuMathFormatter.toPlainText(latex))")
    }

    @ViewBuilder
    private var typesetBody: some View {
        if let env = parseEnvironment(latex) {
            let rows = splitTop(env.body, separator: "\\\\")
                .map { splitTop($0, separator: "&").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) } }
                .filter { $0.contains(where: { !$0.isEmpty }) }
            MatrixMathView(name: env.name, rows: rows)
        } else {
            let lines = splitTop(latex, separator: "\\\\")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    MathLineView(latex: line)
                }
            }
        }
    }

    private func parseEnvironment(_ raw: String) -> (name: String, body: String)? {
        guard let startRange = raw.range(of: "\\begin{"),
              let nameClose = raw[startRange.upperBound...].firstIndex(of: "}") else { return nil }
        let name = String(raw[startRange.upperBound..<nameClose])
        let endTag = "\\end{\(name)}"
        guard let endRange = raw.range(of: endTag, options: .backwards),
              endRange.lowerBound > nameClose else { return nil }
        let bodyStart = raw.index(after: nameClose)
        return (name, String(raw[bodyStart..<endRange.lowerBound]))
    }

    private func splitTop(_ value: String, separator: String) -> [String] {
        var parts: [String] = []
        var depth = 0
        var current = ""
        var idx = value.startIndex
        while idx < value.endIndex {
            let ch = value[idx]
            if ch == "{" { depth += 1 }
            else if ch == "}" { depth = max(0, depth - 1) }
            if depth == 0 && value[idx...].hasPrefix(separator) {
                parts.append(current)
                current = ""
                idx = value.index(idx, offsetBy: separator.count)
                continue
            }
            current.append(ch)
            idx = value.index(after: idx)
        }
        parts.append(current)
        return parts
    }
}

private struct MathLineView: View {
    let latex: String

    private enum Piece: Identifiable {
        case text(id: Int, value: String)
        case frac(id: Int, num: String, den: String)
        case sqrt(id: Int, inner: String)

        var id: Int {
            switch self {
            case .text(let id, _), .frac(let id, _, _), .sqrt(let id, _): return id
            }
        }
    }

    private var pieces: [Piece] {
        var result: [Piece] = []
        var rest = latex
        var nextID = 0
        for _ in 0..<24 {
            let fracIdx = rest.range(of: "\\frac")?.lowerBound
            let sqrtIdx = rest.range(of: "\\sqrt")?.lowerBound
            let nextRange: (isFrac: Bool, range: Range<String.Index>)? = {
                switch (fracIdx, sqrtIdx) {
                case (let f?, let s?):
                    return f <= s ? (true, rest.range(of: "\\frac")!) : (false, rest.range(of: "\\sqrt")!)
                case (.some, nil):
                    return (true, rest.range(of: "\\frac")!)
                case (nil, .some):
                    return (false, rest.range(of: "\\sqrt")!)
                case (nil, nil):
                    return nil
                }
            }()
            guard let target = nextRange else { break }
            let prefix = String(rest[..<target.range.lowerBound])
            var scan = target.range.upperBound
            while scan < rest.endIndex && rest[scan].isWhitespace { scan = rest.index(after: scan) }
            if target.isFrac,
               let (num, afterNum) = WuMathFormatter.readBracedGroup(in: rest, at: scan) {
                var scan2 = afterNum
                while scan2 < rest.endIndex && rest[scan2].isWhitespace { scan2 = rest.index(after: scan2) }
                if let (den, afterDen) = WuMathFormatter.readBracedGroup(in: rest, at: scan2) {
                    if !prefix.isEmpty { result.append(.text(id: nextID, value: prefix)); nextID += 1 }
                    result.append(.frac(id: nextID, num: num, den: den)); nextID += 1
                    rest = String(rest[afterDen...])
                    continue
                }
            } else if !target.isFrac,
                      let (inner, afterInner) = WuMathFormatter.readBracedGroup(in: rest, at: scan) {
                if !prefix.isEmpty { result.append(.text(id: nextID, value: prefix)); nextID += 1 }
                result.append(.sqrt(id: nextID, inner: inner)); nextID += 1
                rest = String(rest[afterInner...])
                continue
            }
            break
        }
        if !rest.isEmpty {
            result.append(.text(id: nextID, value: rest))
        }
        return result
    }

    var body: some View {
        HStack(alignment: .center, spacing: 4) {
            ForEach(pieces) { piece in
                switch piece {
                case .text(_, let val):
                    WuMathFormatter.inlineTextView(val, fontSize: 16.5)
                case .frac(_, let num, let den):
                    VStack(spacing: 2) {
                        WuMathFormatter.inlineTextView(num, fontSize: 14)
                        Rectangle()
                            .fill(ZiranColor.ink)
                            .frame(height: 1)
                            .frame(minWidth: 18)
                        WuMathFormatter.inlineTextView(den, fontSize: 14)
                    }
                    .padding(.horizontal, 3)
                case .sqrt(_, let inner):
                    HStack(alignment: .center, spacing: 1) {
                        Text("√")
                            .font(ZiranFont.conversation(16.5))
                            .foregroundStyle(ZiranColor.ink)
                        WuMathFormatter.inlineTextView(inner, fontSize: 15.5)
                            .padding(.top, 2)
                            .overlay(alignment: .top) {
                                Rectangle().fill(ZiranColor.ink).frame(height: 1)
                            }
                    }
                }
            }
        }
    }
}

private struct MatrixMathView: View {
    let name: String
    let rows: [[String]]

    var body: some View {
        let isCases = name == "cases"
        let brackets = name.contains("bmatrix") ? ("[", "]") : ("(", ")")
        HStack(alignment: .center, spacing: 6) {
            if !isCases && !name.contains("aligned") {
                Text(brackets.0)
                    .font(ZiranFont.conversation(CGFloat(max(24, rows.count * 20))))
                    .foregroundStyle(ZiranColor.ink3)
            }
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    GridRow {
                        ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                            MathLineView(latex: cell)
                        }
                    }
                }
            }
            .padding(.leading, isCases ? 10 : 0)
            .overlay(alignment: .leading) {
                if isCases {
                    Rectangle().fill(ZiranColor.ink2).frame(width: 1.5)
                }
            }
            if !isCases && !name.contains("aligned") {
                Text(brackets.1)
                    .font(ZiranFont.conversation(CGFloat(max(24, rows.count * 20))))
                    .foregroundStyle(ZiranColor.ink3)
            }
        }
    }
}
