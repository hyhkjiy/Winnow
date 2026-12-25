import XCTest

@testable import Winnow

final class AntigravityNavigatorTests: XCTestCase {
  func testParseCascadeIDsFromLoopbackURLs() {
    XCTAssertEqual(
      AntigravityNavigator.parseCascadeIDs(
        from: "http://127.0.0.1:51439/c/7697f74e-9701-4aeb-b5ca-c64b0e473900?project=abc"),
      ["7697f74e-9701-4aeb-b5ca-c64b0e473900"])
    XCTAssertEqual(
      AntigravityNavigator.parseCascadeIDs(
        from: "http://localhost:4400/c/id-one+id-two?focused=id-two"),
      ["id-one", "id-two"])
    XCTAssertEqual(
      AntigravityNavigator.parseCascadeIDs(
        from: "https://127.0.0.1:8080/c/single-id"),
      ["single-id"])

    // Reject non-loopback hosts and non-conversation paths
    XCTAssertTrue(
      AntigravityNavigator.parseCascadeIDs(
        from: "http://example.com:51439/c/7697f74e-9701-4aeb-b5ca-c64b0e473900").isEmpty)
    XCTAssertTrue(
      AntigravityNavigator.parseCascadeIDs(from: "http://127.0.0.1:51439/settings").isEmpty)
    XCTAssertTrue(
      AntigravityNavigator.parseCascadeIDs(from: "http://127.0.0.1:51439/c/").isEmpty)
    XCTAssertTrue(
      AntigravityNavigator.parseCascadeIDs(from: "not-a-url").isEmpty)
  }

  func testSearchQueryRejectsEmptyAndGenericFallbackTitle() {
    let normal = WorkItem(
      source: .antigravity, id: "a", project: "winnow", title: "  Flipmind Agent Eval  ",
      status: .ended, updated: Date())
    XCTAssertEqual(AntigravityNavigator.searchQuery(for: normal), "Flipmind Agent Eval")

    let empty = WorkItem(
      source: .antigravity, id: "b", project: "winnow", title: "   ",
      status: .ended, updated: Date())
    XCTAssertNil(AntigravityNavigator.searchQuery(for: empty))

    let fallback = WorkItem(
      source: .antigravity, id: "c", project: "winnow", title: "Antigravity 会话",
      status: .ended, updated: Date())
    XCTAssertNil(AntigravityNavigator.searchQuery(for: fallback))
  }

  func testDecideSearchMatchHandlesUniqueProjectNarrowingAmbiguityAndNone() {
    let uniqueRows = [
      AntigravitySearchRow(
        title: "Flipmind Agent Eval Usage Guide",
        subtitles: ["flipmind", "23h"],
        fullText: "Flipmind Agent Eval Usage Guide flipmind 23h"),
      AntigravitySearchRow(
        title: "Other Conversation",
        subtitles: ["winnow", "1h"],
        fullText: "Other Conversation winnow 1h"),
    ]
    XCTAssertEqual(
      AntigravityNavigator.decideSearchMatch(
        rows: uniqueRows,
        targetTitle: "flipmind agent eval usage guide",
        targetProject: "flipmind"),
      .unique(index: 0))

    // Duplicate title narrowed to unique by targetProject
    let diffProjectDupRows = [
      AntigravitySearchRow(
        title: "UI Check Request",
        subtitles: ["skiff", "now"],
        fullText: "UI Check Request skiff now"),
      AntigravitySearchRow(
        title: "UI Check Request",
        subtitles: ["winnow", "2h"],
        fullText: "UI Check Request winnow 2h"),
    ]
    XCTAssertEqual(
      AntigravityNavigator.decideSearchMatch(
        rows: diffProjectDupRows, targetTitle: "UI Check Request", targetProject: "winnow"),
      .unique(index: 1))

    // Generic "Antigravity" project cannot narrow duplicate titles
    XCTAssertEqual(
      AntigravityNavigator.decideSearchMatch(
        rows: diffProjectDupRows, targetTitle: "UI Check Request", targetProject: "Antigravity"),
      .ambiguous(count: 2))

    // Duplicate titles within the same project stay ambiguous
    let sameProjectDupRows = [
      AntigravitySearchRow(
        title: "UI Layout Optimization Suggestions",
        subtitles: ["winnow", "2h"],
        fullText: "UI Layout Optimization Suggestions winnow 2h"),
      AntigravitySearchRow(
        title: "UI Layout Optimization Suggestions",
        subtitles: ["winnow", "1d"],
        fullText: "UI Layout Optimization Suggestions winnow 1d"),
    ]
    XCTAssertEqual(
      AntigravityNavigator.decideSearchMatch(
        rows: sameProjectDupRows,
        targetTitle: "UI Layout Optimization Suggestions",
        targetProject: "winnow"),
      .ambiguous(count: 2))

    // Partial/FTS-only results without exact title match return .none
    let partialRows = [
      AntigravitySearchRow(
        title: "UI Layout Review Notes",
        subtitles: ["winnow", "3d"],
        fullText: "UI Layout Review Notes winnow 3d")
    ]
    XCTAssertEqual(
      AntigravityNavigator.decideSearchMatch(
        rows: partialRows,
        targetTitle: "UI Layout Optimization Suggestions",
        targetProject: "winnow"),
      .none)
  }

  func testDecideSearchMatchHandlesSplitHighlightSpansWithoutPrefixFalsePositive() {
    let splitRows = [
      AntigravitySearchRow(
        title: "Antigravity ",
        subtitles: ["直达", "会话支持情况", "winnow", "now"],
        fullText: "Antigravity 直达会话支持情况 winnow now"),
      AntigravitySearchRow(
        title: "Antigravity ",
        subtitles: ["直达", "会话支持情况", "other", "2h"],
        fullText: "Antigravity 直达会话支持情况 other 2h"),
    ]
    XCTAssertEqual(
      AntigravityNavigator.decideSearchMatch(
        rows: splitRows,
        targetTitle: "Antigravity 直达会话支持情况",
        targetProject: "winnow"),
      .unique(index: 0))
    XCTAssertEqual(
      AntigravityNavigator.decideSearchMatch(
        rows: splitRows,
        targetTitle: "Antigravity 直达会话支持情况",
        targetProject: "Antigravity"),
      .ambiguous(count: 2))
    // Prefix span alone must NOT falsely match the full title
    XCTAssertEqual(
      AntigravityNavigator.decideSearchMatch(
        rows: splitRows,
        targetTitle: "Antigravity",
        targetProject: "winnow"),
      .none)
  }

  func testIsSearchConversationsButtonMatchesEnglishAndChinese() {
    XCTAssertTrue(
      AntigravityNavigator.isSearchConversationsButton(
        description: "Search Conversations", title: ""))
    XCTAssertTrue(
      AntigravityNavigator.isSearchConversationsButton(description: "", title: "  搜索会话  "))
    XCTAssertTrue(
      AntigravityNavigator.isSearchConversationsButton(description: "搜索对话", title: ""))
    XCTAssertFalse(
      AntigravityNavigator.isSearchConversationsButton(description: "New Conversation", title: ""))
  }
}
