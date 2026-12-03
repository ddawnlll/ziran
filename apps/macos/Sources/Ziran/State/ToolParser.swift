// WHY: Leniently parses structured tool payloads (diffs, search hits, fetch, browser, plan/todo, swarm) from Wire v5 events.
// WHAT: ToolParser transforming tool name + input + output strings into ToolPresentation, PlanStepItem, and Swarm updates.
// WHERE: State/ToolParser.swift — called by AppState when loading history or receiving tool_start/tool_done events.
// INVARIANTS: Never crashes or hides output; unstructured tool results always fall back cleanly to `.plain`.

import Foundation

public enum ToolParser {
    /// Parses a tool invocation and output into a summary, short right-hand meta, and rich presentation if recognized.
    public static func parse(name: String, input: String, output: String) -> (summary: String, meta: String, presentation: ToolPresentation, fileTouch: FileTouchSummary?) {
        let lower = name.lowercased()

        if lower == "edit" || lower == "apply_patch" || lower == "write" {
            if let diff = parseDiff(input: input, output: output) {
                let meta = diff.additions > 0 || diff.deletions > 0 ? "+\(diff.additions) -\(diff.deletions)" : ""
                let touch = FileTouchSummary(path: diff.path, additions: diff.additions, deletions: diff.deletions)
                return (diff.path, meta, .diff(diff), touch)
            }
        }

        if lower.contains("search") || lower == "websearch" {
            let lines = output
                .split(separator: "\n", omittingEmptySubsequences: true)
                .map { String($0).trimmingCharacters(in: .whitespaces) }
            if !lines.isEmpty {
                let query = extractField(from: input, keys: ["query", "q"]) ?? "search"
                return (query, "\(lines.count) results", .searchResults(query: query, hits: Array(lines.prefix(8))), nil)
            }
        }

        if lower.contains("fetch") || lower == "webfetch" {
            let url = extractField(from: input, keys: ["url"]) ?? firstURL(in: input) ?? ""
            if !url.isEmpty {
                let preview = String(output.prefix(240)).trimmingCharacters(in: .whitespacesAndNewlines)
                return (url, output.isEmpty ? "" : "\(output.count) B", .webFetch(url: url, preview: preview), nil)
            }
        }

        if lower == "browser" {
            let url = extractField(from: input, keys: ["url"]) ?? ""
            let actions = output.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
            if !url.isEmpty || !actions.isEmpty {
                return (url.isEmpty ? "browser" : url, "\(actions.count) steps", .browserAction(url: url, actions: Array(actions.prefix(6))), nil)
            }
        }

        if lower == "grep" || lower == "agentgrep" {
            let query = extractField(from: input, keys: ["query", "pattern"]) ?? firstLine(of: input)
            let hits = output.split(separator: "\n", omittingEmptySubsequences: true).count
            let meta = hits > 0 ? "\(hits) hits" : ""
            return (query.isEmpty ? name : query, meta, .plain, nil)
        }

        if lower == "read" {
            let path = extractField(from: input, keys: ["file_path", "path"]) ?? firstLine(of: input)
            let lines = output.split(separator: "\n", omittingEmptySubsequences: false).count
            let meta = output.isEmpty ? "" : "\(lines) lines"
            return (path.isEmpty ? name : path, meta, .plain, nil)
        }

        let summary = extractField(from: input, keys: ["intent", "description", "command", "file_path", "path", "query", "pattern", "url"]) ?? firstLine(of: input)
        return (summary.isEmpty ? name : summary, "", .plain, nil)
    }

    /// Parses unified diff lines (`@@`, `+`, `-`) or JSON `{file_path, old_string, new_string}` into a DiffBlock.
    public static func parseDiff(input: String, output: String) -> DiffBlock? {
        let combined = output.contains("@@") || output.contains("\n+") || output.contains("\n-") ? output : input
        if let jsonObj = parseJSONObject(input),
           let path = (jsonObj["file_path"]?.stringValue ?? jsonObj["path"]?.stringValue) {
            if let oldStr = jsonObj["old_string"]?.stringValue, let newStr = jsonObj["new_string"]?.stringValue {
                var lines: [DiffLine] = []
                var idx = 0
                let oldLines = oldStr.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
                let newLines = newStr.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
                for (i, l) in oldLines.enumerated() {
                    lines.append(DiffLine(id: idx, lineNumber: i + 1, kind: .deletion, text: l))
                    idx += 1
                }
                for (i, l) in newLines.enumerated() {
                    lines.append(DiffLine(id: idx, lineNumber: i + 1, kind: .addition, text: l))
                    idx += 1
                }
                return DiffBlock(path: path, additions: newLines.count, deletions: oldLines.count, lines: Array(lines.prefix(28)))
            }
        }

        let rawLines = combined.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var diffLines: [DiffLine] = []
        var additions = 0
        var deletions = 0
        var lineNo = 1
        var filePath = extractField(from: input, keys: ["file_path", "path"]) ?? "file"

        for (idx, line) in rawLines.enumerated() {
            if line.hasPrefix("+++ b/") || line.hasPrefix("--- a/") {
                let candidate = String(line.dropFirst(6)).trimmingCharacters(in: .whitespaces)
                if !candidate.isEmpty && candidate != "/dev/null" {
                    filePath = candidate
                }
                continue
            }
            if line.hasPrefix("@@") {
                if let plusRange = line.range(of: "+"),
                   let commaOrSpace = line[plusRange.upperBound...].firstIndex(where: { $0 == "," || $0 == " " }),
                   let parsed = Int(line[plusRange.upperBound..<commaOrSpace]) {
                    lineNo = parsed
                }
                continue
            }
            if line.hasPrefix("+") && !line.hasPrefix("+++") {
                additions += 1
                diffLines.append(DiffLine(id: idx, lineNumber: lineNo, kind: .addition, text: String(line.dropFirst())))
                lineNo += 1
            } else if line.hasPrefix("-") && !line.hasPrefix("---") {
                deletions += 1
                diffLines.append(DiffLine(id: idx, lineNumber: lineNo, kind: .deletion, text: String(line.dropFirst())))
            } else if line.hasPrefix(" ") {
                diffLines.append(DiffLine(id: idx, lineNumber: lineNo, kind: .context, text: String(line.dropFirst())))
                lineNo += 1
            }
        }
        guard !diffLines.isEmpty else { return nil }
        return DiffBlock(path: filePath, additions: additions, deletions: deletions, lines: Array(diffLines.prefix(28)))
    }

    /// Leniently extracts PlanStepItems from `todo` tool JSON if the backend emits them.
    public static func parsePlanSteps(name: String, input: String, output: String) -> [PlanStepItem]? {
        let lower = name.lowercased()
        guard lower == "todo" || lower == "todowrite" || lower == "plan" else { return nil }
        let source = output.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("[") ? output : input
        let arr: [JSONValue]
        if let data = source.data(using: .utf8),
           let direct = try? JSONDecoder.ziranWire.decode([JSONValue].self, from: data) {
            arr = direct
        } else if let obj = parseJSONObject(source),
                  let nested = obj["todos"]?.arrayValue ?? obj["items"]?.arrayValue {
            arr = nested
        } else {
            return nil
        }
        var steps: [PlanStepItem] = []
        for (idx, item) in arr.enumerated() {
            let title = item["name"]?.stringValue ?? item["content"]?.stringValue ?? item["title"]?.stringValue ?? ""
            guard !title.isEmpty else { continue }
            let rawStatus = (item["status"]?.stringValue ?? "pending").lowercased()
            let status: PlanStepItem.Status
            switch rawStatus {
            case "completed", "done": status = .done
            case "in_progress", "active", "working": status = .active
            default: status = .waiting
            }
            let owner = item["assigned_to"]?.stringValue ?? item["owner"]?.stringValue ?? item["lane"]?.stringValue ?? "agent"
            let detail = item["description"]?.stringValue ?? ""
            steps.append(PlanStepItem(
                id: "\(idx)-\(title)",
                index: idx + 1,
                title: title,
                detail: detail,
                owner: owner,
                touchedFile: "",
                status: status,
                elapsed: status == .done ? "done" : (status == .active ? "working" : "waiting")
            ))
        }
        return steps.isEmpty ? nil : steps
    }

    private static func parseJSONObject(_ text: String) -> [String: JSONValue]? {
        guard let data = text.data(using: .utf8),
              let val = try? JSONDecoder.ziranWire.decode(JSONValue.self, from: data),
              case .object(let map) = val else {
            return nil
        }
        return map
    }

    private static func extractField(from text: String, keys: [String]) -> String? {
        guard let obj = parseJSONObject(text) else { return nil }
        for k in keys {
            if let s = obj[k]?.stringValue, !s.isEmpty { return s }
        }
        return nil
    }

    private static func firstURL(in text: String) -> String? {
        for token in text.split(separator: " ") {
            let s = String(token).trimmingCharacters(in: CharacterSet(charactersIn: "\"'(),"))
            if s.hasPrefix("http://") || s.hasPrefix("https://") {
                return s
            }
        }
        return nil
    }

    private static func firstLine(of text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let nl = trimmed.firstIndex(of: "\n") else { return String(trimmed.prefix(80)) }
        return String(trimmed[..<nl].prefix(80))
    }
}
