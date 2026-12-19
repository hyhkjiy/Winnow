import Foundation
import XCTest

@testable import Winnow

final class ClaudeAndGeminiWorkSourceTests: XCTestCase {
  func testClaudeWorkSourceFiltersSDKAndSidechainAndExtractsMetadata() throws {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: home) }

    let projectDir = home.appendingPathComponent(".claude/projects/-Users-demo-app", isDirectory: true)
    try FileManager.default.createDirectory(at: projectDir, withIntermediateDirectories: true)
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let iso = ISO8601DateFormatter()

    // 1. Valid ended session
    let endedFile = projectDir.appendingPathComponent("ses-ended.jsonl")
    try """
    {"type":"user","sessionId":"ses-ended","cwd":"/Users/demo/app","gitBranch":"feat/hooks","timestamp":"\(iso.string(from: now.addingTimeInterval(-60)))","message":{"role":"user","content":"修复登录页校验"}}
    {"type":"assistant","sessionId":"ses-ended","timestamp":"\(iso.string(from: now.addingTimeInterval(-10)))","message":{"role":"assistant","stop_reason":"end_turn","content":[{"type":"text","text":"已完成校验修复"}]}}
    """.write(to: endedFile, atomically: true, encoding: .utf8)

    // 2. Valid running session
    let runningFile = projectDir.appendingPathComponent("ses-running.jsonl")
    try """
    {"type":"user","sessionId":"ses-running","cwd":"/Users/demo/app","timestamp":"\(iso.string(from: now.addingTimeInterval(-30)))","message":{"role":"user","content":[{"type":"text","text":"运行集成测试"}]}}
    """.write(to: runningFile, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes(
      [.modificationDate: now], ofItemAtPath: runningFile.path)
    try FileManager.default.setAttributes(
      [.modificationDate: now.addingTimeInterval(-10)], ofItemAtPath: endedFile.path)

    // 3. SDK-automated call (must be excluded)
    let sdkFile = projectDir.appendingPathComponent("ses-sdk.jsonl")
    try """
    {"type":"user","entrypoint":"sdk-cli","sessionId":"ses-sdk","cwd":"/tmp/modlens","timestamp":"\(iso.string(from: now))","message":{"role":"user","content":"Vision parse"}}
    """.write(to: sdkFile, atomically: true, encoding: .utf8)

    // 4. Sidechain subagent (must be excluded)
    let sidechainFile = projectDir.appendingPathComponent("ses-side.jsonl")
    try """
    {"type":"user","isSidechain":true,"sessionId":"ses-side","cwd":"/Users/demo/app","timestamp":"\(iso.string(from: now))","message":{"role":"user","content":"Subagent task"}}
    """.write(to: sidechainFile, atomically: true, encoding: .utf8)

    let items = try ClaudeWorkSource.load(home: home, now: now)
    XCTAssertEqual(items.map(\.id), ["ses-running", "ses-ended"])

    let ended = try XCTUnwrap(items.first { $0.id == "ses-ended" })
    XCTAssertEqual(ended.source, .claudeCode)
    XCTAssertEqual(ended.title, "修复登录页校验")
    XCTAssertEqual(ended.project, "app")
    XCTAssertEqual(ended.gitBranch, "feat/hooks")
    XCTAssertEqual(ended.status, .ended)
    XCTAssertTrue(ended.isCLI)
    XCTAssertEqual(ended.resumeCommand, "claude --resume ses-ended")

    let running = try XCTUnwrap(items.first { $0.id == "ses-running" })
    XCTAssertEqual(running.status, .running)

    let detail = WorkDetailLoader.load(for: ended, home: home)
    XCTAssertEqual(detail.excerpt, "已完成校验修复")

    let query = try XCTUnwrap(WorkHistoryQuery("s 登录", scope: .all))
    let filtered = try ClaudeWorkSource.load(home: home, now: now, history: query)
    XCTAssertEqual(filtered.map(\.id), ["ses-ended"])
  }

  func testGeminiWorkSourceParsesJSONAndJSONLAndSkipsCorruptFiles() throws {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: home) }

    let chatsDir = home.appendingPathComponent(".gemini/tmp/projhash1/chats", isDirectory: true)
    try FileManager.default.createDirectory(at: chatsDir, withIntermediateDirectories: true)
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let iso = ISO8601DateFormatter()

    // 1. Legacy JSON snapshot
    let jsonFile = chatsDir.appendingPathComponent("session-2026-12-18-abc.json")
    try """
    {
      "sessionId": "gem-json-1",
      "cwd": "/Users/demo/web",
      "lastUpdated": "\(iso.string(from: now.addingTimeInterval(-20)))",
      "messages": [
        {"role": "user", "parts": [{"text": "检查页面样式"}]},
        {"role": "model", "parts": [{"text": "已调整间距"}]}
      ]
    }
    """.write(to: jsonFile, atomically: true, encoding: .utf8)

    // 2. Modern JSONL stream
    let jsonlFile = chatsDir.appendingPathComponent("session-2026-12-18-def.jsonl")
    try """
    {"sessionId":"gem-jsonl-2","cwd":"/Users/demo/api","role":"user","content":"排查接口超时","timestamp":"\(iso.string(from: now.addingTimeInterval(-5)))"}
    """.write(to: jsonlFile, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes(
      [.modificationDate: now], ofItemAtPath: jsonlFile.path)
    try FileManager.default.setAttributes(
      [.modificationDate: now.addingTimeInterval(-20)], ofItemAtPath: jsonFile.path)

    // 3. Corrupt file must be skipped silently
    let corruptFile = chatsDir.appendingPathComponent("session-corrupt.json")
    try "{broken".write(to: corruptFile, atomically: true, encoding: .utf8)

    let items = try GeminiWorkSource.load(home: home, now: now)
    XCTAssertEqual(items.map(\.id), ["gem-jsonl-2", "gem-json-1"])

    let first = try XCTUnwrap(items.first { $0.id == "gem-json-1" })
    XCTAssertEqual(first.source, .geminiCLI)
    XCTAssertEqual(first.title, "检查页面样式")
    XCTAssertEqual(first.project, "web")
    XCTAssertEqual(first.status, .ended)
    XCTAssertEqual(first.resumeCommand, "gemini --resume gem-json-1")

    let second = try XCTUnwrap(items.first { $0.id == "gem-jsonl-2" })
    XCTAssertEqual(second.status, .running)

    let detail = WorkDetailLoader.load(for: first, home: home)
    XCTAssertEqual(detail.excerpt, "已调整间距")
  }

  func testClaudeAndGeminiParseCacheReevaluatesStatusAndInvalidatesOnChange() throws {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: home) }

    let claudeDir = home.appendingPathComponent(".claude/projects/-Users-demo-cache", isDirectory: true)
    let geminiDir = home.appendingPathComponent(".gemini/tmp/cacheproj/chats", isDirectory: true)
    try FileManager.default.createDirectory(at: claudeDir, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: geminiDir, withIntermediateDirectories: true)

    let base = Date(timeIntervalSince1970: 1_800_000_000)
    let iso = ISO8601DateFormatter()

    let claudeFile = claudeDir.appendingPathComponent("cache-claude.jsonl")
    try """
    {"type":"user","sessionId":"cache-claude","cwd":"/Users/demo/cache","timestamp":"\(iso.string(from: base))","message":{"role":"user","content":"Initial Claude"}}
    """.write(to: claudeFile, atomically: true, encoding: .utf8)

    let geminiFile = geminiDir.appendingPathComponent("session-cache-gem.json")
    try """
    {"sessionId":"cache-gem","cwd":"/Users/demo/cache","lastUpdated":"\(iso.string(from: base))","messages":[{"role":"user","timestamp":"\(iso.string(from: base))","parts":[{"text":"Initial Gemini"}]}]}
    """.write(to: geminiFile, atomically: true, encoding: .utf8)

    // Within 600s -> running
    let claudeRecent = try ClaudeWorkSource.load(home: home, now: base.addingTimeInterval(60))
    let geminiRecent = try GeminiWorkSource.load(home: home, now: base.addingTimeInterval(60))
    XCTAssertEqual(claudeRecent.first?.status, .running)
    XCTAssertEqual(geminiRecent.first?.status, .running)

    // Past 600s with identical files -> cache hit still re-evaluates time-dependent status
    let claudeAged = try ClaudeWorkSource.load(home: home, now: base.addingTimeInterval(700))
    let geminiAged = try GeminiWorkSource.load(home: home, now: base.addingTimeInterval(700))
    XCTAssertEqual(claudeAged.first?.status, .unknown)
    XCTAssertEqual(geminiAged.first?.status, .unknown)

    // Updating file contents/size invalidates the cache immediately
    try """
    {"type":"user","sessionId":"cache-claude","cwd":"/Users/demo/cache","timestamp":"\(iso.string(from: base))","message":{"role":"user","content":"Initial Claude"}}
    {"type":"assistant","sessionId":"cache-claude","timestamp":"\(iso.string(from: base.addingTimeInterval(10)))","message":{"role":"assistant","stop_reason":"end_turn","content":[{"type":"text","text":"Done"}]}}
    """.write(to: claudeFile, atomically: true, encoding: .utf8)
    try """
    {"sessionId":"cache-gem","cwd":"/Users/demo/cache","lastUpdated":"\(iso.string(from: base.addingTimeInterval(10)))","messages":[{"role":"user","parts":[{"text":"Updated Gemini"}]},{"role":"model","parts":[{"text":"Done"}]}]}
    """.write(to: geminiFile, atomically: true, encoding: .utf8)

    let claudeUpdated = try ClaudeWorkSource.load(home: home, now: base.addingTimeInterval(700))
    let geminiUpdated = try GeminiWorkSource.load(home: home, now: base.addingTimeInterval(700))
    XCTAssertEqual(claudeUpdated.first?.status, .ended)
    XCTAssertEqual(geminiUpdated.first?.status, .ended)
    XCTAssertEqual(geminiUpdated.first?.title, "Updated Gemini")
  }
}
