import Foundation

struct WorkHistoryResult: Sendable {
  var items: [WorkItem]
  var coverage: String
  var warnings: [String] = []
}

enum WorkHistorySource {
  static func search(_ source: WorkSource, query: WorkHistoryQuery, home: URL) throws
    -> WorkHistoryResult
  {
    let items: [WorkItem]
    var coverage: String
    var warnings: [String] = []
    switch source {
    case .codex:
      items = try CodexWorkSource.load(home: home, includeReplies: false, history: query)
      coverage = "Codex：仅本机桌面端与交互式 CLI 顶层、非归档会话"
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
      if !snapshot.warnings.isEmpty {
        let joined = snapshot.warnings.joined(separator: "；")
        coverage += "；" + joined
        warnings.append("Bosun：\(joined)")
      }
      let legacyCount = items.filter(\.assigneeLegacyFallback).count
      if legacyCount > 0 { coverage += "；\(legacyCount) 项按旧任务规则兼容归属" }
    case .claudeCode:
      items = try ClaudeWorkSource.load(home: home, history: query)
      coverage = "Claude Code：仅本机非 SDK 顶层会话（~/.claude/projects）"
    case .geminiCLI:
      items = try GeminiWorkSource.load(home: home, history: query)
      coverage = "Gemini CLI：仅本机会话文件（~/.gemini/tmp）"
    }
    let relativePath: String =
      switch source {
      case .codex: ".codex/state_5.sqlite"
      case .openCode: ".local/share/opencode/opencode.db"
      case .antigravity: ".gemini/antigravity/conversation_summaries.db"
      case .bosun: "Library/Application Support/Bosun/state.json"
      case .claudeCode: ".claude/projects"
      case .geminiCLI: ".gemini/tmp"
      }
    let indexURL = home.appendingPathComponent(relativePath)
    if source == .claudeCode || source == .geminiCLI {
      if !FileManager.default.fileExists(atPath: indexURL.path) {
        coverage += "；未发现本机索引"
      }
    } else if try !WorkDatabase.exists(at: indexURL) {
      coverage += "；未发现本机索引"
    }
    if items.count > 200 {
      coverage += "；匹配超过 200 条，请缩小关键词或使用原生 ID"
      warnings.append("\(source.rawValue)：匹配超过 200 条，请缩小关键词或使用原生 ID")
    }
    return WorkHistoryResult(
      items: Array(items.prefix(200)),
      coverage: coverage,
      warnings: warnings)
  }
}
