import Foundation

struct WorkHistoryResult: Sendable {
  var items: [WorkItem]
  var coverage: String
}

enum WorkHistorySource {
  static func search(_ source: WorkSource, query: WorkHistoryQuery, home: URL) throws
    -> WorkHistoryResult
  {
    let items: [WorkItem]
    var coverage: String
    switch source {
    case .codex:
      items = try CodexWorkSource.load(home: home, includeReplies: false, history: query)
      coverage = "Codex：仅本机桌面端顶层、非归档会话"
    case .openCode:
      items = try OpenCodeWorkSource.load(home: home, includeReplies: false, history: query)
      coverage = "OpenCode：仅本机顶层、非归档会话"
    case .antigravity:
      items = try AntigravityWorkSource.load(home: home, includeReplies: false, history: query)
      coverage = "Antigravity：仅本机会话摘要索引"
    case .bosun:
      let snapshot = try BosunWorkSource.snapshot(home: home, history: query)
      items = snapshot.items
      coverage = "Bosun：仅本机可读台账中按负责人规则归属本人的非删除任务"
      if !snapshot.warnings.isEmpty { coverage += "；" + snapshot.warnings.joined(separator: "；") }
      let legacyCount = items.filter(\.assigneeLegacyFallback).count
      if legacyCount > 0 { coverage += "；\(legacyCount) 项按旧任务规则兼容归属" }
    }
    let relativePath: String =
      switch source {
      case .codex: ".codex/state_5.sqlite"
      case .openCode: ".local/share/opencode/opencode.db"
      case .antigravity: ".gemini/antigravity/conversation_summaries.db"
      case .bosun: "Library/Application Support/Bosun/state.json"
      }
    if try !WorkDatabase.exists(at: home.appendingPathComponent(relativePath)) {
      coverage += "；未发现本机索引"
    }
    return WorkHistoryResult(
      items: Array(items.prefix(200)),
      coverage: coverage + (items.count > 200 ? "；匹配超过 200 条，请缩小关键词或使用原生 ID" : ""))
  }
}
