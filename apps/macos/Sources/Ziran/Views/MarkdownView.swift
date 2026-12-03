// WHY: Renders full Markdown (headings, lists, blockquotes, tables, rules, code blocks, inline formatting) and LaTeX math ($...$, $$...$$, \(...\), \[...\]).
// WHAT: WuMarkdownParser (block & inline tokenizer), WuMarkdownView, WuInlineText, MathBlockCard, and CodeBlockCard.
// WHERE: Views/MarkdownView.swift — used by ThreadView for assistant/user message rendering.
// INVARIANTS: Zero third-party dependencies; currency ($100) stays currency; streaming partial fences/math never crash; zero red/orange tokens.

import AppKit
import SwiftUI

// MARK: - Block & Inline AST

public enum MarkdownBlock: Equatable, Identifiable {
    case heading(id: Int, level: Int, text: String)
    case paragraph(id: Int, text: String)
    case blockquote(id: Int, text: String)
    case listItem(id: Int, ordered: Bool, marker: String, indent: Int, text: String)
    case code(id: Int, lang: String, code: String)
    case mathBlock(id: Int, latex: String)
    case table(id: Int, headers: [String], rows: [[String]])
    case rule(id: Int)

    public var id: Int {
        switch self {
        case .heading(let id, _, _),
             .paragraph(let id, _),
             .blockquote(let id, _),
             .listItem(let id, _, _, _, _),
             .code(let id, _, _),
             .mathBlock(let id, _),
             .table(let id, _, _),
             .rule(let id):
            return id
        }
    }
}

public enum InlineSpan: Equatable {
    case text(String)
    case math(String)
}

public enum WuMarkdownParser {
    /// Parses Markdown + LaTeX display math (`$$...$$`, `\[...\]`) into blocks.
    public static func parseBlocks(_ input: String) -> [MarkdownBlock] {
        let lines = input.replacingOccurrences(of: "\r\n", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map(String.init)
        var blocks: [MarkdownBlock] = []
        var nextID = 0
        var i = 0

        func emit(_ block: MarkdownBlock) {
            blocks.append(block)
            nextID += 1
        }

        while i < lines.count {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.isEmpty {
                i += 1
                continue
            }

            // 1. Fenced code block (``` or ~~~)
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                let fence = trimmed.hasPrefix("```") ? "```" : "~~~"
                let lang = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                var codeLines: [String] = []
                i += 1
                while i < lines.count {
                    if lines[i].trimmingCharacters(in: .whitespaces).hasPrefix(fence) {
                        i += 1
                        break
                    }
                    codeLines.append(lines[i])
                    i += 1
                }
                emit(.code(id: nextID, lang: lang, code: codeLines.joined(separator: "\n")))
                continue
            }

            // 2. Display math block: $$...$$ or \[...\]
            if trimmed.hasPrefix("$$") {
                if let single = extractSingleLineDelimited(trimmed, open: "$$", close: "$$") {
                    emit(.mathBlock(id: nextID, latex: single))
                    i += 1
                    continue
                }
                var mathLines: [String] = []
                let afterOpen = String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                if !afterOpen.isEmpty { mathLines.append(afterOpen) }
                i += 1
                while i < lines.count {
                    let cur = lines[i]
                    let curTrim = cur.trimmingCharacters(in: .whitespaces)
                    if let closeRange = curTrim.range(of: "$$", options: .backwards), curTrim.hasSuffix("$$") {
                        let before = String(curTrim[..<closeRange.lowerBound]).trimmingCharacters(in: .whitespaces)
                        if !before.isEmpty { mathLines.append(before) }
                        i += 1
                        break
                    }
                    mathLines.append(cur)
                    i += 1
                }
                emit(.mathBlock(id: nextID, latex: mathLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)))
                continue
            }

            if trimmed.hasPrefix("\\[") {
                if let single = extractSingleLineDelimited(trimmed, open: "\\[", close: "\\]") {
                    emit(.mathBlock(id: nextID, latex: single))
                    i += 1
                    continue
                }
                var mathLines: [String] = []
                let afterOpen = String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                if !afterOpen.isEmpty { mathLines.append(afterOpen) }
                i += 1
                while i < lines.count {
                    let cur = lines[i]
                    let curTrim = cur.trimmingCharacters(in: .whitespaces)
                    if curTrim.hasSuffix("\\]") {
                        let before = String(curTrim.dropLast(2)).trimmingCharacters(in: .whitespaces)
                        if !before.isEmpty { mathLines.append(before) }
                        i += 1
                        break
                    }
                    mathLines.append(cur)
                    i += 1
                }
                emit(.mathBlock(id: nextID, latex: mathLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)))
                continue
            }

            // 3. Horizontal rule
            if isHorizontalRule(trimmed) {
                emit(.rule(id: nextID))
                i += 1
                continue
            }

            // 4. ATX Heading (# .. ######)
            if let (level, headingText) = parseHeading(trimmed) {
                emit(.heading(id: nextID, level: level, text: headingText))
                i += 1
                continue
            }

            // 5. GFM Table (header row + |---|---| separator)
            if i + 1 < lines.count,
               trimmed.contains("|"),
               isTableSeparator(lines[i + 1].trimmingCharacters(in: .whitespaces)) {
                let headers = splitTableRow(trimmed)
                i += 2
                var rows: [[String]] = []
                while i < lines.count {
                    let rowTrim = lines[i].trimmingCharacters(in: .whitespaces)
                    if rowTrim.isEmpty || !rowTrim.contains("|") { break }
                    rows.append(splitTableRow(rowTrim))
                    i += 1
                }
                emit(.table(id: nextID, headers: headers, rows: rows))
                continue
            }

            // 6. Blockquote (> ...)
            if trimmed.hasPrefix(">") {
                var quoteLines: [String] = []
                while i < lines.count {
                    let qt = lines[i].trimmingCharacters(in: .whitespaces)
                    if !qt.hasPrefix(">") { break }
                    var body = String(qt.dropFirst())
                    if body.hasPrefix(" ") { body = String(body.dropFirst()) }
                    quoteLines.append(body)
                    i += 1
                }
                emit(.blockquote(id: nextID, text: quoteLines.joined(separator: "\n")))
                continue
            }

            // 7. Unordered or ordered list item
            if let item = parseListItem(line) {
                emit(.listItem(id: nextID, ordered: item.ordered, marker: item.marker, indent: item.indent, text: item.text))
                i += 1
                continue
            }

            // 8. Paragraph (collect contiguous non-block lines)
            var paraLines: [String] = [line]
            i += 1
            while i < lines.count {
                let next = lines[i]
                let nt = next.trimmingCharacters(in: .whitespaces)
                if nt.isEmpty ||
                    nt.hasPrefix("```") || nt.hasPrefix("~~~") ||
                    nt.hasPrefix("$$") || nt.hasPrefix("\\[") ||
                    nt.hasPrefix(">") ||
                    isHorizontalRule(nt) ||
                    parseHeading(nt) != nil ||
                    parseListItem(next) != nil {
                    break
                }
                if i + 1 < lines.count && nt.contains("|") && isTableSeparator(lines[i + 1].trimmingCharacters(in: .whitespaces)) {
                    break
                }
                paraLines.append(next)
                i += 1
            }
            emit(.paragraph(id: nextID, text: paraLines.joined(separator: "\n")))
        }

        return blocks
    }

    /// Splits an inline string into `.text` and `.math` (`$...$` or `\(...\)`) while respecting `` `code` `` spans and currency.
    public static func parseInlineSpans(_ input: String) -> [InlineSpan] {
        var spans: [InlineSpan] = []
        var buffer = ""
        let chars = Array(input)
        var i = 0

        func flushText() {
            if !buffer.isEmpty {
                spans.append(.text(buffer))
                buffer = ""
            }
        }

        while i < chars.count {
            // Preserve inline code spans verbatim so `$HOME` or `$x$` inside backticks stays literal.
            if chars[i] == "`" {
                var j = i + 1
                while j < chars.count && chars[j] != "`" { j += 1 }
                if j < chars.count {
                    buffer.append(contentsOf: chars[i...j])
                    i = j + 1
                    continue
                }
            }

            // Escaped dollar `\$`
            if chars[i] == "\\" && i + 1 < chars.count && chars[i + 1] == "$" {
                buffer.append("\\$")
                i += 2
                continue
            }

            // Inline \( ... \)
            if chars[i] == "\\" && i + 1 < chars.count && chars[i + 1] == "(" {
                if let end = findClosingParenMath(chars, from: i + 2) {
                    let latex = String(chars[(i + 2)..<end]).trimmingCharacters(in: .whitespaces)
                    if !latex.isEmpty {
                        flushText()
                        spans.append(.math(latex))
                        i = end + 2
                        continue
                    }
                }
            }

            // Inline $ ... $ (ignore $$)
            if chars[i] == "$" && !(i + 1 < chars.count && chars[i + 1] == "$") {
                if let end = findClosingDollarMath(chars, from: i + 1) {
                    let latex = String(chars[(i + 1)..<end]).trimmingCharacters(in: .whitespaces)
                    if !latex.isEmpty && !looksLikeCurrency(latex) {
                        flushText()
                        spans.append(.math(latex))
                        i = end + 1
                        continue
                    }
                }
            }

            buffer.append(chars[i])
            i += 1
        }
        flushText()
        return spans
    }

    private static func extractSingleLineDelimited(_ trimmed: String, open: String, close: String) -> String? {
        guard trimmed.hasPrefix(open), trimmed.count > open.count + close.count, trimmed.hasSuffix(close) else {
            return nil
        }
        let start = trimmed.index(trimmed.startIndex, offsetBy: open.count)
        let end = trimmed.index(trimmed.endIndex, offsetBy: -close.count)
        return String(trimmed[start..<end]).trimmingCharacters(in: .whitespaces)
    }

    private static func isHorizontalRule(_ trimmed: String) -> Bool {
        let stripped = trimmed.replacingOccurrences(of: " ", with: "")
        guard stripped.count >= 3 else { return false }
        return stripped.allSatisfy { $0 == "-" } || stripped.allSatisfy { $0 == "*" } || stripped.allSatisfy { $0 == "_" }
    }

    private static func parseHeading(_ trimmed: String) -> (Int, String)? {
        var level = 0
        for ch in trimmed {
            if ch == "#" { level += 1 } else { break }
        }
        guard (1...6).contains(level), trimmed.count > level else { return nil }
        let idx = trimmed.index(trimmed.startIndex, offsetBy: level)
        guard trimmed[idx] == " " else { return nil }
        let title = String(trimmed[trimmed.index(after: idx)...]).trimmingCharacters(in: .whitespaces)
        return title.isEmpty ? nil : (level, title)
    }

    private static func parseListItem(_ line: String) -> (ordered: Bool, marker: String, indent: Int, text: String)? {
        let leadingSpaces = line.prefix { $0 == " " || $0 == "\t" }.count
        let trimmed = String(line.dropFirst(leadingSpaces))
        if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") || trimmed.hasPrefix("+ ") {
            return (false, "·", min(leadingSpaces / 2, 4), String(trimmed.dropFirst(2)))
        }
        var digits = ""
        for ch in trimmed {
            if ch.isNumber { digits.append(ch) } else { break }
        }
        if !digits.isEmpty {
            let rest = trimmed.dropFirst(digits.count)
            if rest.hasPrefix(". ") || rest.hasPrefix(") ") {
                return (true, "\(digits).", min(leadingSpaces / 2, 4), String(rest.dropFirst(2)))
            }
        }
        return nil
    }

    private static func isTableSeparator(_ trimmed: String) -> Bool {
        guard trimmed.contains("|") && trimmed.contains("-") else { return false }
        let cells = splitTableRow(trimmed)
        guard !cells.isEmpty else { return false }
        return cells.allSatisfy { cell in
            let s = cell.trimmingCharacters(in: .whitespaces)
            return !s.isEmpty && s.allSatisfy { $0 == "-" || $0 == ":" }
        }
    }

    private static func splitTableRow(_ trimmed: String) -> [String] {
        var raw = trimmed
        if raw.hasPrefix("|") { raw = String(raw.dropFirst()) }
        if raw.hasSuffix("|") { raw = String(raw.dropLast()) }
        return raw.split(separator: "|", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
    }

    private static func findClosingParenMath(_ chars: [Character], from start: Int) -> Int? {
        var j = start
        while j + 1 < chars.count {
            if chars[j] == "\\" && chars[j + 1] == ")" { return j }
            if chars[j] == "\n" { return nil }
            j += 1
        }
        return nil
    }

    private static func findClosingDollarMath(_ chars: [Character], from start: Int) -> Int? {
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
}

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
            let next = replaceBracedCommand(in: value, command: "\\frac", twoArgs: true) { num, den in
                "(\(num))/(\(den))"
            }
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

    /// Renders an inline math expression as a baseline-offset `Text` run so it wraps seamlessly inside prose.
    public static func inlineTextView(_ latex: String, fontSize: CGFloat = 15.5) -> Text {
        var cleaned = latex.trimmingCharacters(in: .whitespacesAndNewlines)
        for _ in 0..<6 {
            let next = replaceBracedCommand(in: cleaned, command: "\\frac", twoArgs: true) { num, den in
                "(\(num))/(\(den))"
            }
            if next == cleaned { break }
            cleaned = next
        }
        cleaned = replaceBracedCommand(in: cleaned, command: "\\sqrt", twoArgs: false) { inner, _ in "√(\(inner))" }
        for cmd in ["\\text", "\\mathrm", "\\mathbf", "\\mathit", "\\mathbb", "\\operatorname"] {
            cleaned = replaceBracedCommand(in: cleaned, command: cmd, twoArgs: false) { inner, _ in inner }
        }
        cleaned = replaceLaTeXCommands(in: cleaned)
        return scriptedText(cleaned, fontSize: fontSize)
    }

    /// Parses `^{...}`, `^c`, `_{...}`, `_c` into baseline-offset `Text` spans.
    fileprivate static func scriptedText(_ input: String, fontSize: CGFloat) -> Text {
        let chars = Array(input)
        var result = Text("")
        var buf = ""
        var i = 0

        func flushBase() {
            if !buf.isEmpty {
                result = result + Text(buf)
                    .font(ZiranFont.serif(fontSize, italic: true))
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
                    result = result + Text(cleanScript)
                        .font(ZiranFont.serif(max(10, fontSize * 0.72), italic: true))
                        .foregroundColor(ZiranColor.ink)
                        .baselineOffset(isSup ? fontSize * 0.34 : -fontSize * 0.22)
                    i = nextIdx
                    continue
                }
            }
            if ch != "{" && ch != "}" {
                buf.append(ch)
            }
            i += 1
        }
        flushBase()
        return result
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
                    if depth == 0 {
                        return (String(chars[(start + 1)..<j]), j + 1)
                    }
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
            let fullRange = m.range
            let nameRange = m.range(at: 1)
            let name = ns.substring(with: nameRange)
            if let sym = symbols[name], let swiftRange = Range(fullRange, in: out) {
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
                    let innerStart = text.index(after: start)
                    return (String(text[innerStart..<i]), text.index(after: i))
                }
            }
            i = text.index(after: i)
        }
        return nil
    }
}

// MARK: - SwiftUI Markdown & Math Views

/// Renders full Markdown + LaTeX math in EB Garamond & JetBrains Mono with paper-and-ink styling.
public struct WuMarkdownView: View {
    public let text: String
    public var baseFontSize: CGFloat

    public init(text: String, baseFontSize: CGFloat = 16.5) {
        self.text = text
        self.baseFontSize = baseFontSize
    }

    public var body: some View {
        let blocks = WuMarkdownParser.parseBlocks(text)
        VStack(alignment: .leading, spacing: 10) {
            ForEach(blocks) { block in
                switch block {
                case .heading(_, let level, let headingText):
                    WuInlineText(text: headingText, fontSize: headingFontSize(level), weight: .medium)
                        .padding(.top, level <= 2 ? 6 : 3)

                case .paragraph(_, let paraText):
                    WuInlineText(text: paraText, fontSize: baseFontSize)

                case .blockquote(_, let quoteText):
                    HStack(alignment: .top, spacing: 12) {
                        Rectangle()
                            .fill(ZiranColor.seal.opacity(0.45))
                            .frame(width: 2)
                        WuInlineText(text: quoteText, fontSize: baseFontSize - 0.5, italic: true, color: ZiranColor.ink2)
                    }
                    .padding(.vertical, 2)

                case .listItem(_, let ordered, let marker, let indent, let itemText):
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(marker)
                            .font(ordered ? ZiranFont.mono(12) : ZiranFont.serif(baseFontSize, weight: .medium))
                            .foregroundStyle(ZiranColor.ink3)
                            .frame(minWidth: ordered ? 20 : 12, alignment: .trailing)
                        WuInlineText(text: itemText, fontSize: baseFontSize)
                    }
                    .padding(.leading, CGFloat(indent) * 16)

                case .code(_, let lang, let code):
                    CodeBlockCard(lang: lang, code: code)

                case .mathBlock(_, let latex):
                    MathBlockCard(latex: latex)

                case .table(_, let headers, let rows):
                    MarkdownTableCard(headers: headers, rows: rows)

                case .rule:
                    Rectangle()
                        .fill(ZiranColor.line)
                        .frame(height: 1)
                        .padding(.vertical, 4)
                }
            }
        }
    }

    private func headingFontSize(_ level: Int) -> CGFloat {
        switch level {
        case 1: return 23
        case 2: return 19.5
        case 3: return 17.5
        default: return 16
        }
    }
}

/// Renders inline Markdown (`**bold**`, `*italic*`, `` `code` ``, links) mixed with inline LaTeX math (`$...$`, `\(...\)`).
public struct WuInlineText: View {
    public let text: String
    public var fontSize: CGFloat
    public var weight: Font.Weight
    public var italic: Bool
    public var color: Color

    public init(
        text: String,
        fontSize: CGFloat = 16.5,
        weight: Font.Weight = .regular,
        italic: Bool = false,
        color: Color = ZiranColor.ink
    ) {
        self.text = text
        self.fontSize = fontSize
        self.weight = weight
        self.italic = italic
        self.color = color
    }

    public var body: some View {
        let spans = WuMarkdownParser.parseInlineSpans(text)
        let combined = spans.reduce(Text("")) { acc, span in
            switch span {
            case .text(let chunk):
                return acc + styledMarkdownText(chunk)
            case .math(let latex):
                return acc + WuMathFormatter.inlineTextView(latex, fontSize: fontSize)
            }
        }
        combined
            .lineSpacing(5)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
            .tint(ZiranColor.seal)
    }

    private func styledMarkdownText(_ chunk: String) -> Text {
        if let attr = try? AttributedString(
            markdown: chunk,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        ) {
            return Text(attr)
                .font(ZiranFont.serif(fontSize, weight: weight, italic: italic))
                .foregroundColor(color)
        }
        return Text(chunk)
            .font(ZiranFont.serif(fontSize, weight: weight, italic: italic))
            .foregroundColor(color)
    }
}

/// Code block card with horizontal scrolling and brief "copied" feedback.
public struct CodeBlockCard: View {
    public let lang: String
    public let code: String
    @State private var copied: Bool = false

    public init(lang: String, code: String) {
        self.lang = lang
        self.code = code
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(lang.isEmpty ? "code" : lang)
                    .font(ZiranFont.mono(10.5))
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
                .font(ZiranFont.mono(10.5))
                .foregroundStyle(copied ? ZiranColor.green : ZiranColor.seal)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .overlay(alignment: .bottom) { Rectangle().fill(ZiranColor.line).frame(height: 1) }

            ScrollView(.horizontal) {
                Text(code)
                    .font(ZiranFont.mono(12))
                    .foregroundStyle(ZiranColor.ink)
                    .fixedSize(horizontal: true, vertical: false)
                    .textSelection(.enabled)
                    .padding(12)
            }
        }
        .background(ZiranColor.paper2, in: RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).stroke(ZiranColor.line, lineWidth: 1))
    }
}

/// Display LaTeX math block with stacked fractions, square roots, matrices, and copyable source.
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
                    .font(ZiranFont.mono(10.5))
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
                .font(ZiranFont.mono(10.5))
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
                    WuMathFormatter.inlineTextView(val, fontSize: 17)
                case .frac(_, let num, let den):
                    VStack(spacing: 2) {
                        WuMathFormatter.inlineTextView(num, fontSize: 14.5)
                        Rectangle()
                            .fill(ZiranColor.ink)
                            .frame(height: 1)
                            .frame(minWidth: 18)
                        WuMathFormatter.inlineTextView(den, fontSize: 14.5)
                    }
                    .padding(.horizontal, 3)
                case .sqrt(_, let inner):
                    HStack(alignment: .center, spacing: 1) {
                        Text("√")
                            .font(ZiranFont.serif(17))
                            .foregroundStyle(ZiranColor.ink)
                        WuMathFormatter.inlineTextView(inner, fontSize: 16)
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
                    .font(ZiranFont.serif(CGFloat(max(24, rows.count * 20)), weight: .light))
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
                    .font(ZiranFont.serif(CGFloat(max(24, rows.count * 20)), weight: .light))
                    .foregroundStyle(ZiranColor.ink3)
            }
        }
    }
}

private struct MarkdownTableCard: View {
    let headers: [String]
    let rows: [[String]]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 0) {
                    ForEach(Array(headers.enumerated()), id: \.offset) { idx, header in
                        WuInlineText(text: header, fontSize: 14.5, weight: .medium)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .frame(minWidth: 96, alignment: .leading)
                        if idx + 1 < headers.count {
                            Rectangle().fill(ZiranColor.line).frame(width: 1)
                        }
                    }
                }
                .background(ZiranColor.paper2)

                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    Rectangle().fill(ZiranColor.line).frame(height: 1)
                    HStack(spacing: 0) {
                        ForEach(0..<headers.count, id: \.self) { col in
                            let cell = col < row.count ? row[col] : ""
                            WuInlineText(text: cell, fontSize: 14.5, color: ZiranColor.ink2)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .frame(minWidth: 96, alignment: .leading)
                            if col + 1 < headers.count {
                                Rectangle().fill(ZiranColor.line).frame(width: 1)
                            }
                        }
                    }
                }
            }
            .overlay(RoundedRectangle(cornerRadius: 7).stroke(ZiranColor.line, lineWidth: 1))
            .clipShape(RoundedRectangle(cornerRadius: 7))
        }
    }
}
