import Foundation

enum WorkSource: String, CaseIterable, Codable, Sendable {
  case codex = "Codex"
  case openCode = "OpenCode"
  case antigravity = "Antigravity"
  case bosun = "Bosun"
  case claudeCode = "Claude Code"
  case geminiCLI = "Gemini CLI"

  var bundleID: String {
    switch self {
    case .codex: "com.openai.codex"
    case .openCode: "ai.opencode.desktop"
    case .antigravity: "com.google.antigravity"
    case .bosun: "dev.bosun.desktop"
    case .claudeCode, .geminiCLI: ""
    }
  }

  func loadSnapshot(home: URL, includeReplies: Bool) throws -> WorkSourceSnapshot {
    if self == .bosun { return try BosunWorkSource.snapshot(home: home) }
    return WorkSourceSnapshot(items: try load(home: home, includeReplies: includeReplies))
  }

  func load(home: URL, includeReplies: Bool) throws -> [WorkItem] {
    switch self {
    case .codex: try CodexWorkSource.load(home: home, includeReplies: includeReplies)
    case .openCode: try OpenCodeWorkSource.load(home: home, includeReplies: includeReplies)
    case .antigravity: try AntigravityWorkSource.load(home: home, includeReplies: includeReplies)
    case .bosun: try BosunWorkSource.load(home: home)
    case .claudeCode: try ClaudeWorkSource.load(home: home)
    case .geminiCLI: try GeminiWorkSource.load(home: home)
    }
  }
}

enum WorkStatus: Int, CaseIterable, Sendable {
  case waiting, blocked, possible, unread, review, running, ended, unknown

  var label: String {
    switch self {
    case .waiting: "等你回答"
    case .blocked: "需干预"
    case .possible: "可能需回复"
    case .unread: "未读"
    case .review: "待验收"
    case .running: "运行中"
    case .ended: "已结束"
    case .unknown: "状态未知"
    }
  }

  var needsAttention: Bool {
    self == .waiting || self == .blocked || self == .possible || self == .review
  }
}

struct WorkItem: Equatable, Sendable {
  let source: WorkSource
  let id: String
  let project: String
  let title: String
  var status: WorkStatus
  let updated: Date
  var reply: String? = nil
  var url: URL? = nil
  var assigneeLegacyFallback = false
  var workspaceKey: String? = nil

  var hasUnreadResult = false
  var requestID: String? = nil
  var personalState: WorkPersonalState = .none
  var hasReplyAssessment = false

  var requestIdentity: WorkRequestIdentity? {
    guard let requestID, !requestID.isEmpty else { return nil }
    return WorkRequestIdentity(
      source: source, resourceID: id, workspaceKey: workspaceKey, requestID: requestID)
  }
  var requestKey: String? { requestIdentity?.key }
  var needsPersonalAttention: Bool {
    status.needsAttention || factStatus == .unread || hasUnreadResult
  }

  var observedStatus: WorkStatus? = nil
  var factStatus: WorkStatus { observedStatus ?? status }

  var workspaces: [String] = []
  var statusReason: String? = nil
  var gitBranch: String? = nil
  var isCLI: Bool = false
  var terminalHint: WorkHookTerminalHint? = nil

  var canNavigateDirectly: Bool { url != nil || terminalHint != nil }

  func canNavigateDirectly(antigravityMode: AntigravityNavigationMode) -> Bool {
    canNavigateDirectly || (source == .antigravity && antigravityMode.enablesDirectNavigation)
  }

  var resumeCommand: String? {
    guard isCLI else { return nil }
    let trimmed = nativeID.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, trimmed.count <= 256,
      trimmed.utf8.allSatisfy({ byte in
        (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte)
          || byte == 0x2D || byte == 0x2E || byte == 0x3A || byte == 0x5F
      })
    else { return nil }
    switch source {
    case .codex: return "codex resume \(trimmed)"
    case .claudeCode: return "claude --resume \(trimmed)"
    case .geminiCLI: return "gemini --resume \(trimmed)"
    case .openCode, .antigravity, .bosun: return nil
    }
  }

  var isActionableAttention: Bool {
    factStatus == .waiting || factStatus == .blocked || status == .possible
      || factStatus == .review || factStatus == .unread || hasUnreadResult
  }

  func isStalledRunning(at now: Date = Date(), threshold: TimeInterval = 300) -> Bool {
    factStatus == .running && now.timeIntervalSince(updated) >= threshold
  }

  var nativeID: String {
    source == .bosun ? String(id.split(separator: ":").last ?? Substring(id)) : id
  }

  var key: String { "\(source.rawValue)/\(id)" }
}

struct WorkSourceSnapshot: Sendable {
  var items: [WorkItem]
  var warnings: [String] = []
}
