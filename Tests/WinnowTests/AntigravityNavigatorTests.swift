import SQLite3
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

  func testParseRelativeAgeRangeSupportsEnglishChineseAndRejectsNoise() {
    XCTAssertEqual(
      AntigravityNavigator.parseRelativeAgeRange("now"),
      RelativeAgeRange(lower: 0, upper: 60, margin: 35))
    XCTAssertEqual(
      AntigravityNavigator.parseRelativeAgeRange("刚刚"),
      RelativeAgeRange(lower: 0, upper: 60, margin: 35))
    XCTAssertEqual(
      AntigravityNavigator.parseRelativeAgeRange("3m"),
      RelativeAgeRange(lower: 180, upper: 240, margin: 65))
    XCTAssertEqual(
      AntigravityNavigator.parseRelativeAgeRange("6 分钟前"),
      RelativeAgeRange(lower: 360, upper: 420, margin: 65))
    XCTAssertEqual(
      AntigravityNavigator.parseRelativeAgeRange("2h"),
      RelativeAgeRange(lower: 7_200, upper: 10_800, margin: 1_800))
    XCTAssertEqual(
      AntigravityNavigator.parseRelativeAgeRange("3 小时"),
      RelativeAgeRange(lower: 10_800, upper: 14_400, margin: 1_800))
    XCTAssertEqual(
      AntigravityNavigator.parseRelativeAgeRange("yesterday"),
      RelativeAgeRange(lower: 86_400, upper: 172_800, margin: 43_200))
    XCTAssertEqual(
      AntigravityNavigator.parseRelativeAgeRange("昨天"),
      RelativeAgeRange(lower: 86_400, upper: 172_800, margin: 43_200))
    XCTAssertEqual(
      AntigravityNavigator.parseRelativeAgeRange("4d"),
      RelativeAgeRange(lower: 345_600, upper: 432_000, margin: 43_200))
    XCTAssertEqual(
      AntigravityNavigator.parseRelativeAgeRange("2w"),
      RelativeAgeRange(lower: 1_209_600, upper: 1_814_400, margin: 259_200))
    XCTAssertEqual(
      AntigravityNavigator.parseRelativeAgeRange("1mo"),
      RelativeAgeRange(lower: 2_592_000, upper: 5_184_000, margin: 1_296_000))
    XCTAssertEqual(
      AntigravityNavigator.parseRelativeAgeRange("1 年前"),
      RelativeAgeRange(lower: 31_536_000, upper: 63_072_000, margin: 15_552_000))

    XCTAssertNil(AntigravityNavigator.parseRelativeAgeRange("boat"))
    XCTAssertNil(AntigravityNavigator.parseRelativeAgeRange("winnow"))
    XCTAssertNil(AntigravityNavigator.parseRelativeAgeRange("v2"))
    XCTAssertNil(AntigravityNavigator.parseRelativeAgeRange("project-3m"))
    XCTAssertNil(AntigravityNavigator.parseRelativeAgeRange(""))
  }

  func testDecideSearchMatchDisambiguatesForksByRelativeTime() {
    let now = Date(timeIntervalSince1970: 1_798_200_000)
    let forkRows = [
      AntigravitySearchRow(
        title: "知舟 MCP Tools 评估",
        subtitles: ["boat", "3m"],
        fullText: "知舟 MCP Tools 评估 boat 3m"),
      AntigravitySearchRow(
        title: "知舟 MCP Tools 评估",
        subtitles: ["boat", "6m"],
        fullText: "知舟 MCP Tools 评估 boat 6m"),
    ]

    // Strict bucket match in both directions
    XCTAssertEqual(
      AntigravityNavigator.decideSearchMatch(
        rows: forkRows, targetTitle: "知舟 MCP Tools 评估", targetProject: "boat",
        targetUpdated: now.addingTimeInterval(-195), now: now),
      .unique(index: 0))
    XCTAssertEqual(
      AntigravityNavigator.decideSearchMatch(
        rows: forkRows, targetTitle: "知舟 MCP Tools 评估", targetProject: "boat",
        targetUpdated: now.addingTimeInterval(-375), now: now),
      .unique(index: 1))

    // Boundary / jitter tolerance (2m55s matches 3m over 6m)
    XCTAssertEqual(
      AntigravityNavigator.decideSearchMatch(
        rows: forkRows, targetTitle: "知舟 MCP Tools 评估", targetProject: "boat",
        targetUpdated: now.addingTimeInterval(-175), now: now),
      .unique(index: 0))

    // Same relative time bucket stays ambiguous
    let sameBucketRows = [
      AntigravitySearchRow(
        title: "Bosun 任务自主执行优化分析",
        subtitles: ["bosun", "3h"],
        fullText: "Bosun 任务自主执行优化分析 bosun 3h"),
      AntigravitySearchRow(
        title: "Bosun 任务自主执行优化分析",
        subtitles: ["bosun", "3h"],
        fullText: "Bosun 任务自主执行优化分析 bosun 3h"),
    ]
    XCTAssertEqual(
      AntigravityNavigator.decideSearchMatch(
        rows: sameBucketRows, targetTitle: "Bosun 任务自主执行优化分析", targetProject: "bosun",
        targetUpdated: now.addingTimeInterval(-3 * 3_600 - 300), now: now),
      .ambiguous(count: 2))
  }

  func testPrioritizedSearchCandidatesOrdersByTimeAndSiblingRank() {
    let now = Date(timeIntervalSince1970: 1_798_200_000)
    let forkRows = [
      AntigravitySearchRow(
        title: "Bosun 任务自主执行优化分析",
        subtitles: ["bosun", "27m"],
        fullText: "Bosun 任务自主执行优化分析 bosun 27m"),
      AntigravitySearchRow(
        title: "Bosun 任务自主执行优化分析",
        subtitles: ["bosun", "2h"],
        fullText: "Bosun 任务自主执行优化分析 bosun 2h"),
      AntigravitySearchRow(
        title: "Bosun 任务自主执行优化分析",
        subtitles: ["bosun", "3h"],
        fullText: "Bosun 任务自主执行优化分析 bosun 3h"),
      AntigravitySearchRow(
        title: "Bosun 任务自主执行优化分析",
        subtitles: ["bosun", "3h"],
        fullText: "Bosun 任务自主执行优化分析 bosun 3h"),
    ]

    // Targeting rank 3 (oldest 3h fork) puts index 3 first, then index 2, keeping others as backup
    let rank3Order = AntigravityNavigator.prioritizedSearchCandidates(
      rows: forkRows,
      targetTitle: "Bosun 任务自主执行优化分析",
      targetProject: "bosun",
      targetUpdated: now.addingTimeInterval(-3 * 3_600 - 300),
      now: now,
      targetSiblingRank: 3)
    XCTAssertEqual(rank3Order.prefix(2), [3, 2])
    XCTAssertEqual(Set(rank3Order), Set([0, 1, 2, 3]))

    // Targeting rank 2 (newer 3h fork) puts index 2 first, then index 3
    let rank2Order = AntigravityNavigator.prioritizedSearchCandidates(
      rows: forkRows,
      targetTitle: "Bosun 任务自主执行优化分析",
      targetProject: "bosun",
      targetUpdated: now.addingTimeInterval(-3 * 3_600 - 300),
      now: now,
      targetSiblingRank: 2)
    XCTAssertEqual(rank2Order.prefix(2), [2, 3])

    // Targeting 2h fork puts index 1 first while keeping other exact-title rows as backups
    let twoHourOrder = AntigravityNavigator.prioritizedSearchCandidates(
      rows: forkRows,
      targetTitle: "Bosun 任务自主执行优化分析",
      targetProject: "bosun",
      targetUpdated: now.addingTimeInterval(-2 * 3_600 - 120),
      now: now,
      targetSiblingRank: 1)
    XCTAssertEqual(twoHourOrder.first, 1)
    XCTAssertEqual(Set(twoHourOrder), Set([0, 1, 2, 3]))
  }

  func testLookupSiblingRankFiltersArchivedAndDifferentProject() throws {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: home) }
    let agDir = home.appendingPathComponent(".gemini/antigravity", isDirectory: true)
    let annotationsDir = agDir.appendingPathComponent("annotations", isDirectory: true)
    try FileManager.default.createDirectory(at: annotationsDir, withIntermediateDirectories: true)

    let dbURL = agDir.appendingPathComponent("conversation_summaries.db")
    var db: OpaquePointer?
    XCTAssertEqual(sqlite3_open(dbURL.path, &db), SQLITE_OK)
    defer { if let db { sqlite3_close(db) } }

    let setupSQL = """
      CREATE TABLE conversation_summaries (
        conversation_id TEXT PRIMARY KEY,
        title TEXT NOT NULL,
        workspace_uris TEXT NOT NULL,
        last_modified_time datetime NOT NULL,
        parent_conversation_id TEXT NOT NULL DEFAULT '',
        nesting_depth INTEGER NOT NULL DEFAULT 0
      );
      INSERT INTO conversation_summaries VALUES
        ('newest', '知舟 MCP Tools 评估', '["file:///Users/test/boat"]', '2026-12-25 10:40:00+00:00', '', 0),
        ('archived-mid', '知舟 MCP Tools 评估', '["file:///Users/test/boat"]', '2026-12-25 10:38:00+00:00', '', 0),
        ('other-proj', '知舟 MCP Tools 评估', '["file:///Users/test/other"]', '2026-12-25 10:37:00+00:00', '', 0),
        ('older', '知舟 MCP Tools 评估', '["file:///Users/test/boat"]', '2026-12-25 10:35:00+00:00', '', 0),
        ('child-sub', '知舟 MCP Tools 评估', '["file:///Users/test/boat"]', '2026-12-25 10:41:00+00:00', 'newest', 1);
      """
    XCTAssertEqual(sqlite3_exec(db, setupSQL, nil, nil, nil), SQLITE_OK)

    try "title:\"知舟\"  archived:true  plan_execute:true"
      .write(
        to: annotationsDir.appendingPathComponent("archived-mid.pbtxt"),
        atomically: true,
        encoding: .utf8)

    let newestItem = WorkItem(
      source: .antigravity, id: "newest", project: "boat", title: "知舟 MCP Tools 评估",
      status: .ended, updated: Date())
    let olderItem = WorkItem(
      source: .antigravity, id: "older", project: "boat", title: "知舟 MCP Tools 评估",
      status: .ended, updated: Date())
    let archivedItem = WorkItem(
      source: .antigravity, id: "archived-mid", project: "boat", title: "知舟 MCP Tools 评估",
      status: .ended, updated: Date())

    XCTAssertEqual(AntigravityNavigator.lookupSiblingRank(for: newestItem, home: home), 0)
    // archived-mid and other-proj and child-sub are excluded for non-archived target
    XCTAssertEqual(AntigravityNavigator.lookupSiblingRank(for: olderItem, home: home), 1)
    // When target itself is archived, archived siblings remain included
    XCTAssertEqual(AntigravityNavigator.lookupSiblingRank(for: archivedItem, home: home), 1)
  }
}
