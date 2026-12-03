// WHY: Verifies ToolParser extracts unified diffs, search hits, web fetches, browser summaries, and todo plan steps reliably.
// WHAT: Unit tests for ToolParser diff parsing, search, fetch, browser, and todo plan parsing.
// WHERE: Tests/ZiranTests/ToolParserTests.swift
// INVARIANTS: Malformed JSON never crashes ToolParser; plan steps retain deterministic order.

import XCTest
@testable import Ziran

final class ToolParserTests: XCTestCase {
    func testParsesEditDiffWithAdditionsAndDeletions() {
        let input = #"{"file_path":"src/main.swift","old_string":"let x = 1\nlet y = 2","new_string":"let x = 10\nlet y = 2\nlet z = 3"}"#
        let parsed = ToolParser.parse(name: "edit", input: input, output: "ok")
        if case .diff(let block) = parsed.presentation {
            XCTAssertEqual(block.path, "src/main.swift")
            XCTAssertGreaterThan(block.additions, 0)
            XCTAssertGreaterThan(block.deletions, 0)
        } else {
            XCTFail("Expected diff presentation")
        }
    }

    func testParsesTodoPlanStepsDeterministically() {
        let todoInput = #"{"todos":[{"content":"Inspect adapter","status":"completed","owner":"qwen"},{"content":"Build UI","status":"in_progress","owner":"claude"},{"content":"Verify app","status":"pending","owner":"codex"}]}"#
        let steps = ToolParser.parsePlanSteps(name: "todo", input: todoInput, output: "")
        XCTAssertEqual(steps?.count, 3)
        XCTAssertEqual(steps?[0].status, .done)
        XCTAssertEqual(steps?[1].status, .active)
        XCTAssertEqual(steps?[2].status, .waiting)
        XCTAssertEqual(steps?[0].title, "Inspect adapter")
        XCTAssertEqual(steps?[1].owner, "claude")
    }

    func testParsesWebFetchAndSearchGracefully() {
        let fetchInput = #"{"url":"https://example.org/spec"}"#
        let fetchParsed = ToolParser.parse(name: "webfetch", input: fetchInput, output: "Spec content")
        if case .webFetch(let url, let preview) = fetchParsed.presentation {
            XCTAssertEqual(url, "https://example.org/spec")
            XCTAssertEqual(preview, "Spec content")
        } else {
            XCTFail("Expected webFetch presentation")
        }

        let searchInput = #"{"query":"AdapterClient"}"#
        let searchOut = "Sources/Ziran/Wire/AdapterClient.swift:12\nSources/Ziran/State/AppState.swift:44"
        let searchParsed = ToolParser.parse(name: "websearch", input: searchInput, output: searchOut)
        if case .searchResults(let q, let hits) = searchParsed.presentation {
            XCTAssertEqual(q, "AdapterClient")
            XCTAssertEqual(hits.count, 2)
        } else {
            XCTFail("Expected searchResults presentation")
        }

        let grepParsed = ToolParser.parse(name: "grep", input: searchInput, output: searchOut)
        XCTAssertEqual(grepParsed.meta, "2 hits")
    }
}
