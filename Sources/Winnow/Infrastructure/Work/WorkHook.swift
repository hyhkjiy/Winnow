import Darwin
import Foundation

enum WorkHookEventKind: String, Codable, Sendable {
  case waitingPermission = "waiting_permission"
  case waitingInput = "waiting_input"
  case blocked = "blocked"
  case running = "running"
  case turnEnded = "turn_ended"
  case cleared = "cleared"
  case sessionEnded = "session_ended"
}

struct WorkHookTerminalHint: Codable, Equatable, Sendable {
  let tty: String?
  let tmuxPane: String?
  let termProgram: String?
  let itermSessionID: String?
  let termSessionID: String?

  init(
    tty: String?,
    tmuxPane: String?,
    termProgram: String?,
    itermSessionID: String? = nil,
    termSessionID: String? = nil
  ) {
    self.tty = tty
    self.tmuxPane = tmuxPane
    self.termProgram = termProgram
    self.itermSessionID = itermSessionID
    self.termSessionID = termSessionID
  }

  static func current(
    environment: [String: String] = ProcessInfo.processInfo.environment
  ) -> WorkHookTerminalHint? {
    let tmuxPane = normalizedEnv(environment["TMUX_PANE"])
    let termProgram = normalizedEnv(environment["TERM_PROGRAM"])
    let itermSessionID = normalizedEnv(environment["ITERM_SESSION_ID"])
    let termSessionID = normalizedEnv(environment["TERM_SESSION_ID"])
    let tty =
      detectTTY(STDIN_FILENO)
      ?? detectTTY(STDERR_FILENO)
      ?? detectTTY(STDOUT_FILENO)
      ?? normalizedTTY(environment["TTY"])
      ?? detectControllingTTY()
      ?? detectAncestorTTY()
    if tty == nil && tmuxPane == nil && termProgram == nil
      && itermSessionID == nil && termSessionID == nil
    {
      return nil
    }
    return WorkHookTerminalHint(
      tty: tty,
      tmuxPane: tmuxPane,
      termProgram: termProgram,
      itermSessionID: itermSessionID,
      termSessionID: termSessionID)
  }

  private static func normalizedEnv(_ value: String?) -> String? {
    guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
      !trimmed.isEmpty
    else { return nil }
    return String(trimmed.prefix(128))
  }

  static func normalizedTTY(_ raw: String?) -> String? {
    guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
      !trimmed.isEmpty,
      trimmed != "?",
      !trimmed.lowercased().contains("not a tty")
    else { return nil }
    let path = trimmed.hasPrefix("/dev/") ? trimmed : "/dev/\(trimmed)"
    guard path.count <= 128 else { return nil }
    return path
  }

  private static func detectTTY(_ fd: Int32) -> String? {
    guard isatty(fd) == 1, let cString = ttyname(fd) else { return nil }
    return normalizedTTY(String(cString: cString))
  }

  private static func detectControllingTTY() -> String? {
    let fd = Darwin.open("/dev/tty", O_RDONLY | O_NONBLOCK)
    guard fd >= 0 else { return nil }
    defer { Darwin.close(fd) }
    guard let cString = ttyname(fd) else { return nil }
    return normalizedTTY(String(cString: cString))
  }

  private static func detectAncestorTTY() -> String? {
    var pid = getpid()
    for _ in 0..<16 {
      var kp = kinfo_proc()
      var size = MemoryLayout<kinfo_proc>.stride
      var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
      guard Darwin.sysctl(&mib, u_int(mib.count), &kp, &size, nil, 0) == 0,
        size >= MemoryLayout<kinfo_proc>.stride
      else { return nil }
      let tdev = kp.kp_eproc.e_tdev
      if tdev != -1 && tdev != 0 {
        var buf = [CChar](repeating: 0, count: 128)
        if Darwin.devname_r(tdev, S_IFCHR, &buf, Int32(buf.count)) != nil,
          let path = normalizedTTY(String(cString: buf))
        {
          return path
        }
      }
      let ppid = kp.kp_eproc.e_ppid
      if ppid <= 1 || ppid == pid { break }
      pid = ppid
    }
    return nil
  }
}

struct WorkHookEvent: Codable, Equatable, Sendable {
  let version: Int
  let source: WorkSource
  let sessionID: String
  let kind: WorkHookEventKind
  let requestID: String?
  let reason: String?
  let workspace: String?
  let occurredAt: Date
  let terminal: WorkHookTerminalHint?
}

struct WorkHookSignal: Equatable, Sendable {
  let kind: WorkHookEventKind
  let requestID: String?
  let reason: String?
  let occurredAt: Date

  var ttl: TimeInterval {
    switch kind {
    case .waitingPermission: 2 * 3600
    case .waitingInput, .blocked: 24 * 3600
    case .running: 60
    case .turnEnded, .cleared, .sessionEnded: 0
    }
  }

  var expiresAt: Date { occurredAt.addingTimeInterval(ttl) }

  func isExpired(at now: Date) -> Bool { now >= expiresAt }

  var requestIdentityToken: String {
    if let requestID, !requestID.isEmpty {
      return "hook:\(requestID)"
    }
    return "hook:\(kind.rawValue):\(Int64(occurredAt.timeIntervalSince1970 * 1000))"
  }
}

enum WorkHookSpool {
  static func defaultDirectory(
    home: URL = FileManager.default.homeDirectoryForCurrentUser
  ) -> URL {
    home.appendingPathComponent("Library/Application Support/Winnow/events", isDirectory: true)
  }

  static func write(_ event: WorkHookEvent, to directory: URL) throws {
    let fm = FileManager.default
    try fm.createDirectory(
      at: directory, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)

    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .secondsSince1970
    let data = try encoder.encode(event)

    let pid = ProcessInfo.processInfo.processIdentifier
    let tmpURL = directory.appendingPathComponent(".tmp.\(pid).\(UUID().uuidString)")
    let millis = Int64((event.occurredAt.timeIntervalSince1970 * 1000).rounded())
    let finalURL = directory.appendingPathComponent("\(millis)-\(UUID().uuidString).json")

    try data.write(to: tmpURL)
    try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tmpURL.path)
    if Darwin.rename(tmpURL.path, finalURL.path) != 0 {
      let err = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
      try? fm.removeItem(at: tmpURL)
      throw err
    }
  }

  static func drain(
    from directory: URL, now: Date = Date(), maxAge: TimeInterval = 24 * 3600
  ) -> [WorkHookEvent] {
    let fm = FileManager.default
    guard
      let entries = try? fm.contentsOfDirectory(
        at: directory,
        includingPropertiesForKeys: [.contentModificationDateKey],
        options: [])
    else { return [] }

    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .secondsSince1970

    var jsonFiles: [URL] = []
    for entry in entries {
      let name = entry.lastPathComponent
      if name.hasPrefix(".tmp.") {
        if let attrs = try? entry.resourceValues(forKeys: [.contentModificationDateKey]),
          let modified = attrs.contentModificationDate,
          now.timeIntervalSince(modified) > 3600
        {
          try? fm.removeItem(at: entry)
        }
        continue
      }
      if name.hasPrefix(".") || entry.pathExtension != "json" { continue }
      jsonFiles.append(entry)
    }

    jsonFiles.sort { $0.lastPathComponent < $1.lastPathComponent }

    var events: [WorkHookEvent] = []
    for fileURL in jsonFiles {
      let data = try? Data(contentsOf: fileURL)
      try? fm.removeItem(at: fileURL)
      guard let data,
        let event = try? decoder.decode(WorkHookEvent.self, from: data),
        event.version == 1,
        !event.sessionID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
        now.timeIntervalSince(event.occurredAt) <= maxAge,
        event.occurredAt.timeIntervalSince(now) <= 300
      else { continue }
      events.append(event)
    }
    return events
  }
}

struct WorkHookSourceStatus: Codable, Equatable, Sendable {
  var lastReceivedAt: Date
  var lastKind: WorkHookEventKind
  var receivedCount: Int
}

struct WorkHookStatus: Codable, Equatable, Sendable {
  var version: Int = 1
  var sources: [String: WorkHookSourceStatus] = [:]
}

enum WorkHookStatusStore {
  static func fileURL(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
    home.appendingPathComponent("Library/Application Support/Winnow/work-hook-status.json")
  }

  static func load(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> WorkHookStatus {
    let url = fileURL(home: home)
    guard let data = try? Data(contentsOf: url) else { return WorkHookStatus() }
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .secondsSince1970
    guard let status = try? decoder.decode(WorkHookStatus.self, from: data), status.version == 1
    else { return WorkHookStatus() }
    return status
  }

  static func record(
    _ events: [WorkHookEvent],
    home: URL = FileManager.default.homeDirectoryForCurrentUser
  ) {
    guard !events.isEmpty else { return }
    var status = load(home: home)
    for event in events {
      let key = event.source.rawValue
      var entry =
        status.sources[key]
        ?? WorkHookSourceStatus(
          lastReceivedAt: event.occurredAt, lastKind: event.kind, receivedCount: 0)
      if event.occurredAt >= entry.lastReceivedAt {
        entry.lastReceivedAt = event.occurredAt
        entry.lastKind = event.kind
      }
      entry.receivedCount += 1
      status.sources[key] = entry
    }

    let url = fileURL(home: home)
    let fm = FileManager.default
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .secondsSince1970
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    guard let data = try? encoder.encode(status) else { return }
    try? fm.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    try? data.write(to: url, options: .atomic)
    try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
  }
}

struct WorkHookTerminalHintEntry: Codable, Equatable, Sendable {
  var hint: WorkHookTerminalHint
  var updatedAt: Date
}

struct WorkHookTerminalHintSnapshot: Codable, Equatable, Sendable {
  var version: Int = 1
  var entries: [String: WorkHookTerminalHintEntry] = [:]
}

enum WorkHookTerminalHintStore {
  static let maxAge: TimeInterval = 7 * 86400
  static let maxEntries = 200

  static func fileURL(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
    home.appendingPathComponent("Library/Application Support/Winnow/work-terminal-hints.json")
  }

  static func load(
    home: URL = FileManager.default.homeDirectoryForCurrentUser,
    now: Date = Date()
  ) -> [String: WorkHookTerminalHintEntry] {
    let url = fileURL(home: home)
    guard let data = try? Data(contentsOf: url) else { return [:] }
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .secondsSince1970
    guard let snapshot = try? decoder.decode(WorkHookTerminalHintSnapshot.self, from: data),
      snapshot.version == 1
    else { return [:] }
    return prune(snapshot.entries, now: now)
  }

  static func save(
    _ entries: [String: WorkHookTerminalHintEntry],
    home: URL = FileManager.default.homeDirectoryForCurrentUser,
    now: Date = Date()
  ) {
    let pruned = prune(entries, now: now)
    let snapshot = WorkHookTerminalHintSnapshot(version: 1, entries: pruned)
    let url = fileURL(home: home)
    let fm = FileManager.default
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .secondsSince1970
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    guard let data = try? encoder.encode(snapshot) else { return }
    try? fm.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    try? data.write(to: url, options: .atomic)
    try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
  }

  static func prune(
    _ entries: [String: WorkHookTerminalHintEntry],
    now: Date = Date()
  ) -> [String: WorkHookTerminalHintEntry] {
    let valid = entries.filter { _, entry in
      now.timeIntervalSince(entry.updatedAt) < maxAge
        && entry.updatedAt.timeIntervalSince(now) <= 300
    }
    if valid.count <= maxEntries { return valid }
    let top = valid.sorted {
      if $0.value.updatedAt != $1.value.updatedAt {
        return $0.value.updatedAt > $1.value.updatedAt
      }
      return $0.key < $1.key
    }.prefix(maxEntries)
    return Dictionary(uniqueKeysWithValues: top.map { ($0.key, $0.value) })
  }
}

enum WorkHookIngest {
  private static let maxStdinBytes = 65_536

  static func normalize(
    sourceName: String,
    rawEvent: String,
    payload: Data,
    now: Date = Date(),
    terminal: WorkHookTerminalHint? = WorkHookTerminalHint.current()
  ) -> WorkHookEvent? {
    guard let source = parseSource(sourceName) else { return nil }
    guard !payload.isEmpty,
      let object = try? JSONSerialization.jsonObject(with: payload) as? [String: Any]
    else { return nil }

    let rawSessionID = stringValue(
      object, keys: ["sessionID", "session_id", "sessionId", "thread_id", "thread-id"])
    guard let sessionID = sanitizeIdentifier(rawSessionID, maxLength: 256) else { return nil }
    let workspace = sanitizeReason(stringValue(object, keys: ["workspace", "cwd"]), maxLength: 512)
    let explicitEvent = rawEvent.trimmingCharacters(in: .whitespacesAndNewlines)
    let normalizedEvent =
      explicitEvent.isEmpty
      ? (stringValue(object, keys: ["hook_event_name", "hookEventName", "event"])?
        .trimmingCharacters(in: .whitespacesAndNewlines) ?? "")
      : explicitEvent

    let mapped: (kind: WorkHookEventKind, requestID: String?, reason: String?)? =
      switch source {
      case .openCode: mapOpenCode(event: normalizedEvent, object: object)
      case .codex: mapCodex(event: normalizedEvent, object: object)
      case .claudeCode: mapClaudeCode(event: normalizedEvent, object: object)
      case .geminiCLI: mapGeminiCLI(event: normalizedEvent, object: object)
      case .antigravity, .bosun: nil
      }

    if let mapped {
      return WorkHookEvent(
        version: 1,
        source: source,
        sessionID: sessionID,
        kind: mapped.kind,
        requestID: mapped.requestID,
        reason: mapped.reason,
        workspace: workspace,
        occurredAt: now,
        terminal: terminal)
    }

    if let genericKind = WorkHookEventKind(rawValue: normalizedEvent) {
      let requestID = sanitizeIdentifier(
        stringValue(object, keys: ["requestID", "request_id", "id"]), maxLength: 256)
      let reason = sanitizeReason(
        stringValue(object, keys: ["reason", "permission", "header", "errorName"]))
      return WorkHookEvent(
        version: 1,
        source: source,
        sessionID: sessionID,
        kind: genericKind,
        requestID: requestID,
        reason: reason,
        workspace: workspace,
        occurredAt: now,
        terminal: terminal)
    }

    return nil
  }

  static func run(
    arguments: [String],
    stdin: Data? = nil,
    home: URL = FileManager.default.homeDirectoryForCurrentUser,
    now: Date = Date(),
    onStdout: ((Data) -> Void)? = nil
  ) {
    let parsed = parseArguments(arguments)
    let rawSource = parsed?.source ?? argumentValue(after: "--source", in: arguments)
    let isGemini = rawSource.flatMap(parseSource) == .geminiCLI
    let shouldEmitEmptyJSON = (parsed?.emitEmptyJSON == true) || isGemini
    defer {
      if shouldEmitEmptyJSON {
        let ack = Data("{}\n".utf8)
        if let onStdout {
          onStdout(ack)
        } else {
          FileHandle.standardOutput.write(ack)
        }
      }
    }

    guard let parsed,
      let sourceName = parsed.source
    else { return }
    let rawEvent = parsed.event ?? ""

    let payload: Data
    if let stdin {
      payload = Data(stdin.prefix(maxStdinBytes))
    } else if isatty(STDIN_FILENO) == 0 {
      payload = readLimitedStdin(limit: maxStdinBytes)
    } else {
      return
    }

    guard
      let event = normalize(
        sourceName: sourceName,
        rawEvent: rawEvent,
        payload: payload,
        now: now)
    else { return }

    let spoolDir = parsed.spoolDir.map { URL(fileURLWithPath: $0, isDirectory: true) }
      ?? WorkHookSpool.defaultDirectory(home: home)
    try? WorkHookSpool.write(event, to: spoolDir)
  }

  private static func mapOpenCode(
    event: String,
    object: [String: Any]
  ) -> (kind: WorkHookEventKind, requestID: String?, reason: String?)? {
    switch event {
    case "permission.asked":
      let requestID = sanitizeIdentifier(stringValue(object, keys: ["id", "requestID"]), maxLength: 256)
      let permission = sanitizeReason(stringValue(object, keys: ["permission"]))
      let reason = permission.map { "请求权限：\($0)" } ?? "请求权限"
      return (.waitingPermission, requestID, reason)
    case "permission.replied":
      let requestID = sanitizeIdentifier(stringValue(object, keys: ["requestID", "id"]), maxLength: 256)
      return (.cleared, requestID, nil)
    case "question.asked":
      let requestID = sanitizeIdentifier(stringValue(object, keys: ["id", "requestID"]), maxLength: 256)
      let header = sanitizeReason(stringValue(object, keys: ["header"]))
      let reason = header.map { "需要回答：\($0)" } ?? "需要回答"
      return (.waitingInput, requestID, reason)
    case "question.replied", "question.rejected":
      let requestID = sanitizeIdentifier(stringValue(object, keys: ["requestID", "id"]), maxLength: 256)
      return (.cleared, requestID, nil)
    case "session.status":
      guard stringValue(object, keys: ["statusType"]) == "busy" else { return nil }
      return (.running, nil, nil)
    case "session.idle":
      return (.turnEnded, nil, nil)
    case "session.error":
      let errorName = sanitizeReason(stringValue(object, keys: ["errorName"]))
      let reason = errorName.map { "会话报错：\($0)" } ?? "会话报错"
      return (.blocked, nil, reason)
    case "chat.message":
      return (.running, nil, nil)
    default:
      return nil
    }
  }

  private static func mapCodex(
    event: String,
    object: [String: Any]
  ) -> (kind: WorkHookEventKind, requestID: String?, reason: String?)? {
    switch event {
    case "PermissionRequest":
      let requestID = sanitizeIdentifier(
        stringValue(object, keys: ["request_id", "requestID", "call_id", "turn_id"]), maxLength: 256)
      let toolName = sanitizeReason(stringValue(object, keys: ["tool_name", "toolName"]))
      let reason = toolName.map { "请求权限：\($0)" } ?? "请求权限"
      return (.waitingPermission, requestID, reason)
    case "UserPromptSubmit", "PostToolUse":
      return (.running, nil, nil)
    case "Stop":
      return (.turnEnded, nil, nil)
    case "Interrupt":
      return (.cleared, nil, nil)
    case "SessionEnd":
      return (.sessionEnded, nil, nil)
    default:
      return nil
    }
  }

  private static func mapClaudeCode(
    event: String,
    object: [String: Any]
  ) -> (kind: WorkHookEventKind, requestID: String?, reason: String?)? {
    let requestID = sanitizeIdentifier(
      stringValue(object, keys: ["request_id", "requestID", "tool_use_id", "id"]), maxLength: 256)
    switch event {
    case "PermissionRequest":
      let toolName = sanitizeReason(stringValue(object, keys: ["tool_name", "toolName"]))
      let reason = toolName.map { "请求权限：\($0)" } ?? "请求权限"
      return (.waitingPermission, requestID, reason)
    case "Notification":
      let notificationType = stringValue(object, keys: ["notification_type", "notificationType"])
      let message = sanitizeReason(stringValue(object, keys: ["message", "title"]))
      switch notificationType {
      case "permission_prompt":
        return (.waitingPermission, nil, message ?? "请求权限")
      case "elicitation_dialog":
        return (.waitingInput, nil, message ?? "需要输入")
      case "idle_prompt":
        return (.turnEnded, nil, nil)
      default:
        return nil
      }
    case "Elicitation":
      let message = sanitizeReason(stringValue(object, keys: ["message", "title"]))
      return (.waitingInput, requestID, message ?? "需要输入")
    case "ElicitationResult":
      return (.cleared, requestID, nil)
    case "UserPromptSubmit", "PostToolUse", "PostToolUseFailure":
      return (.running, nil, nil)
    case "Stop":
      return (.turnEnded, nil, nil)
    case "StopFailure":
      let reason = sanitizeReason(stringValue(object, keys: ["error", "reason", "message"]))
      return (.blocked, nil, reason ?? "会话出错")
    case "SessionEnd":
      return (.sessionEnded, nil, nil)
    default:
      return nil
    }
  }

  private static func mapGeminiCLI(
    event: String,
    object: [String: Any]
  ) -> (kind: WorkHookEventKind, requestID: String?, reason: String?)? {
    switch event {
    case "Notification":
      let notificationType = stringValue(object, keys: ["notification_type", "notificationType"])
      let message = sanitizeReason(stringValue(object, keys: ["message", "title"]))
      switch notificationType {
      case "ToolPermission":
        return (.waitingPermission, nil, message ?? "请求权限")
      case "ActionRequired":
        return (.waitingInput, nil, message ?? "需要处理")
      default:
        return nil
      }
    case "BeforeAgent", "BeforeTool", "AfterTool":
      return (.running, nil, nil)
    case "AfterAgent":
      return (.turnEnded, nil, nil)
    case "SessionEnd":
      return (.sessionEnded, nil, nil)
    default:
      return nil
    }
  }

  private static func parseSource(_ raw: String) -> WorkSource? {
    switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
    case "opencode": .openCode
    case "codex": .codex
    case "antigravity": .antigravity
    case "bosun": .bosun
    case "claude", "claudecode", "claude-code", "claude code": .claudeCode
    case "gemini", "geminicli", "gemini-cli", "gemini cli": .geminiCLI
    default: nil
    }
  }

  private static func stringValue(_ object: [String: Any], keys: [String]) -> String? {
    for key in keys {
      if let value = object[key] as? String { return value }
    }
    return nil
  }

  private static func sanitizeIdentifier(_ raw: String?, maxLength: Int) -> String? {
    guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
      !trimmed.isEmpty,
      trimmed.count <= maxLength
    else { return nil }
    return trimmed
  }

  static func sanitizeReason(_ raw: String?, maxLength: Int = 120) -> String? {
    guard let raw else { return nil }
    let collapsed = raw
      .components(separatedBy: .whitespacesAndNewlines)
      .filter { !$0.isEmpty }
      .joined(separator: " ")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    guard !collapsed.isEmpty else { return nil }
    if collapsed.count <= maxLength { return collapsed }
    return String(collapsed.prefix(maxLength))
  }

  private static func parseArguments(
    _ arguments: [String]
  ) -> (source: String?, event: String?, spoolDir: String?, emitEmptyJSON: Bool)? {
    var source: String?
    var event: String?
    var spoolDir: String?
    var emitEmptyJSON = false
    var index = 0
    while index < arguments.count {
      let arg = arguments[index]
      switch arg {
      case "--source":
        guard index + 1 < arguments.count else { return nil }
        source = arguments[index + 1]
        index += 2
      case "--event":
        guard index + 1 < arguments.count else { return nil }
        event = arguments[index + 1]
        index += 2
      case "--spool-dir":
        guard index + 1 < arguments.count else { return nil }
        spoolDir = arguments[index + 1]
        index += 2
      case "--emit-empty-json":
        emitEmptyJSON = true
        index += 1
      default:
        index += 1
      }
    }
    return (source, event, spoolDir, emitEmptyJSON)
  }

  private static func argumentValue(after flag: String, in arguments: [String]) -> String? {
    guard let idx = arguments.firstIndex(of: flag), idx + 1 < arguments.count else { return nil }
    return arguments[idx + 1]
  }

  private static func readLimitedStdin(limit: Int) -> Data {
    var buffer = Data()
    var chunk = [UInt8](repeating: 0, count: 4096)
    while buffer.count < limit {
      let remaining = min(chunk.count, limit - buffer.count)
      let count = Darwin.read(STDIN_FILENO, &chunk, remaining)
      if count <= 0 { break }
      buffer.append(chunk, count: count)
    }
    return buffer
  }
}
