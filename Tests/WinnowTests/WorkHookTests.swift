import Foundation
import XCTest

@testable import Winnow

@MainActor
final class WorkHookTests: XCTestCase {
  private final class Clock {
    var date = Date()
  }

  private final class MockSource: @unchecked Sendable {
    private let lock = NSLock()
    private var itemsBySource: [WorkSource: [WorkItem]] = [:]
    private(set) var loadedSources: [WorkSource] = []

    func set(_ items: [WorkItem], for source: WorkSource) {
      lock.lock()
      defer { lock.unlock() }
      itemsBySource[source] = items
    }

    func load(_ source: WorkSource) -> [WorkItem] {
      lock.lock()
      defer { lock.unlock() }
      loadedSources.append(source)
      return itemsBySource[source] ?? []
    }
  }

  private func eventually(_ condition: () -> Bool) async throws {
    for _ in 0..<200 {
      if condition() { return }
      try await Task.sleep(for: .milliseconds(10))
    }
    XCTFail("等待异步条件超时")
  }

  private func jsonData(_ dict: [String: Any]) throws -> Data {
    try JSONSerialization.data(withJSONObject: dict)
  }

  func testNormalizeOpenCodeEventsAndSanitization() throws {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let hint = WorkHookTerminalHint(tty: "/dev/ttys001", tmuxPane: "%3", termProgram: "ghostty")

    let perm = try WorkHookIngest.normalize(
      sourceName: "opencode",
      rawEvent: "permission.asked",
      payload: jsonData(["sessionID": "ses_1", "id": "per_1", "permission": "bash"]),
      now: now,
      terminal: hint)
    XCTAssertEqual(perm?.source, .openCode)
    XCTAssertEqual(perm?.sessionID, "ses_1")
    XCTAssertEqual(perm?.kind, .waitingPermission)
    XCTAssertEqual(perm?.requestID, "per_1")
    XCTAssertEqual(perm?.reason, "请求权限：bash")
    XCTAssertEqual(perm?.terminal, hint)

    let replied = try WorkHookIngest.normalize(
      sourceName: "opencode",
      rawEvent: "permission.replied",
      payload: jsonData(["sessionID": "ses_1", "requestID": "per_1"]),
      now: now,
      terminal: nil)
    XCTAssertEqual(replied?.kind, .cleared)
    XCTAssertEqual(replied?.requestID, "per_1")

    let longHeader = "  选择\n   一个\t\t" + String(repeating: "a", count: 150)
    let question = try WorkHookIngest.normalize(
      sourceName: "opencode",
      rawEvent: "question.asked",
      payload: jsonData(["sessionID": "ses_1", "id": "q_1", "header": longHeader]),
      now: now,
      terminal: nil)
    XCTAssertEqual(question?.kind, .waitingInput)
    XCTAssertEqual(question?.requestID, "q_1")
    XCTAssertTrue(question?.reason?.hasPrefix("需要回答：选择 一个 ") == true)
    XCTAssertLessThanOrEqual(question?.reason?.count ?? 999, 125)  // "需要回答：" (5) + <=120

    let qReplied = try WorkHookIngest.normalize(
      sourceName: "opencode",
      rawEvent: "question.replied",
      payload: jsonData(["sessionID": "ses_1", "requestID": "q_1"]),
      now: now,
      terminal: nil)
    XCTAssertEqual(qReplied?.kind, .cleared)

    let qRejected = try WorkHookIngest.normalize(
      sourceName: "opencode",
      rawEvent: "question.rejected",
      payload: jsonData(["sessionID": "ses_1", "requestID": "q_1"]),
      now: now,
      terminal: nil)
    XCTAssertEqual(qRejected?.kind, .cleared)

    let statusBusy = try WorkHookIngest.normalize(
      sourceName: "opencode",
      rawEvent: "session.status",
      payload: jsonData(["sessionID": "ses_1", "statusType": "busy"]),
      now: now,
      terminal: nil)
    XCTAssertEqual(statusBusy?.kind, .running)

    let statusIdle = try WorkHookIngest.normalize(
      sourceName: "opencode",
      rawEvent: "session.status",
      payload: jsonData(["sessionID": "ses_1", "statusType": "idle"]),
      now: now,
      terminal: nil)
    XCTAssertNil(statusIdle)

    let idle = try WorkHookIngest.normalize(
      sourceName: "opencode",
      rawEvent: "session.idle",
      payload: jsonData(["sessionID": "ses_1"]),
      now: now,
      terminal: nil)
    XCTAssertEqual(idle?.kind, .turnEnded)

    let errorEvent = try WorkHookIngest.normalize(
      sourceName: "opencode",
      rawEvent: "session.error",
      payload: jsonData(["sessionID": "ses_1", "errorName": "ApiError"]),
      now: now,
      terminal: nil)
    XCTAssertEqual(errorEvent?.kind, .blocked)
    XCTAssertEqual(errorEvent?.reason, "会话报错：ApiError")

    let chatMsg = try WorkHookIngest.normalize(
      sourceName: "opencode",
      rawEvent: "chat.message",
      payload: jsonData(["sessionID": "ses_1"]),
      now: now,
      terminal: nil)
    XCTAssertEqual(chatMsg?.kind, .running)

    // Unknown source / event / missing sessionID
    XCTAssertNil(
      try WorkHookIngest.normalize(
        sourceName: "unknown", rawEvent: "permission.asked",
        payload: jsonData(["sessionID": "ses_1"]), now: now, terminal: nil))
    XCTAssertNil(
      try WorkHookIngest.normalize(
        sourceName: "opencode", rawEvent: "unknown.event",
        payload: jsonData(["sessionID": "ses_1"]), now: now, terminal: nil))
    XCTAssertNil(
      try WorkHookIngest.normalize(
        sourceName: "opencode", rawEvent: "permission.asked",
        payload: jsonData(["sessionID": "   "]), now: now, terminal: nil))
    XCTAssertNil(
      WorkHookIngest.normalize(
        sourceName: "opencode", rawEvent: "permission.asked",
        payload: Data("not-json".utf8), now: now, terminal: nil))
  }

  func testSpoolWriteDrainPermissionsOrderingAndCleanup() throws {
    let tempRoot = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    defer {
      if FileManager.default.fileExists(atPath: tempRoot.path) {
        try? FileManager.default.removeItem(at: tempRoot)
      }
    }
    let spool = tempRoot.appendingPathComponent("events", isDirectory: true)
    let now = Date()

    let first = WorkHookEvent(
      version: 1, source: .openCode, sessionID: "ses_1", kind: .running,
      requestID: nil, reason: nil, workspace: nil, occurredAt: now.addingTimeInterval(-10),
      terminal: nil)
    let second = WorkHookEvent(
      version: 1, source: .openCode, sessionID: "ses_1", kind: .waitingPermission,
      requestID: "per_2", reason: "请求权限：bash", workspace: nil, occurredAt: now, terminal: nil)
    let stale = WorkHookEvent(
      version: 1, source: .openCode, sessionID: "ses_old", kind: .waitingInput,
      requestID: "q_old", reason: "旧事件", workspace: nil,
      occurredAt: now.addingTimeInterval(-25 * 3600), terminal: nil)

    try WorkHookSpool.write(second, to: spool)
    try WorkHookSpool.write(first, to: spool)
    try WorkHookSpool.write(stale, to: spool)

    let dirAttrs = try FileManager.default.attributesOfItem(atPath: spool.path)
    XCTAssertEqual((dirAttrs[.posixPermissions] as? NSNumber)?.intValue, 0o700)

    let files = try FileManager.default.contentsOfDirectory(at: spool, includingPropertiesForKeys: nil)
    XCTAssertEqual(files.count, 3)
    for file in files {
      let attrs = try FileManager.default.attributesOfItem(atPath: file.path)
      XCTAssertEqual((attrs[.posixPermissions] as? NSNumber)?.intValue, 0o600)
    }

    // Add a corrupt .json file and a .tmp file (which should be ignored)
    let corruptURL = spool.appendingPathComponent("9999999999999-corrupt.json")
    try Data("{bad".utf8).write(to: corruptURL)
    let tmpURL = spool.appendingPathComponent(".tmp.123.abc")
    try Data("partial".utf8).write(to: tmpURL)

    let drained = WorkHookSpool.drain(from: spool, now: now)
    XCTAssertEqual(drained.map(\.kind), [.running, .waitingPermission])

    // Corrupt and valid JSON files are removed; fresh .tmp file remains untouched
    let remaining = try FileManager.default.contentsOfDirectory(
      at: spool, includingPropertiesForKeys: nil)
    XCTAssertEqual(remaining.map(\.lastPathComponent), [".tmp.123.abc"])
  }

  func testIngestRunIsFailOpen() throws {
    let tempRoot = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    defer {
      if FileManager.default.fileExists(atPath: tempRoot.path) {
        try? FileManager.default.removeItem(at: tempRoot)
      }
    }
    let spool = tempRoot.appendingPathComponent("events", isDirectory: true)

    // Missing flags / malformed JSON / unwritable spool path all exit silently without throwing
    WorkHookIngest.run(arguments: ["--ingest-hook"], stdin: Data())
    WorkHookIngest.run(
      arguments: ["--ingest-hook", "--source", "opencode", "--event", "permission.asked",
                  "--spool-dir", spool.path],
      stdin: Data("not-json".utf8))
    XCTAssertFalse(FileManager.default.fileExists(atPath: spool.path))

    let badSpoolFile = tempRoot.appendingPathComponent("not-a-directory")
    try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    try Data("file".utf8).write(to: badSpoolFile)
    let validPayload = try jsonData(["sessionID": "ses_1", "id": "per_1", "permission": "bash"])
    WorkHookIngest.run(
      arguments: ["--ingest-hook", "--source", "opencode", "--event", "permission.asked",
                  "--spool-dir", badSpoolFile.path],
      stdin: validPayload)

    // Valid call writes one file
    WorkHookIngest.run(
      arguments: ["--ingest-hook", "--source", "opencode", "--event", "permission.asked",
                  "--spool-dir", spool.path],
      stdin: validPayload)
    let drained = WorkHookSpool.drain(from: spool)
    XCTAssertEqual(drained.count, 1)
    XCTAssertEqual(drained.first?.kind, .waitingPermission)
  }

  func testWorkIndexHookLifecycleAndAntiZombieGuards() async throws {
    let tempRoot = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    defer {
      if FileManager.default.fileExists(atPath: tempRoot.path) {
        try? FileManager.default.removeItem(at: tempRoot)
      }
    }
    let clock = Clock()
    let source = MockSource()
    let session = SearchSession()
    let store = try WorkPersonalStore(fileURL: tempRoot.appendingPathComponent("personal.json"))
    var jevCalls = 0

    let defaultsName = "winnow.hook.test.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: defaultsName)!
    defaults.set(true, forKey: SettingsStore.useReplyClassificationKey)
    defer { defaults.removePersistentDomain(forName: defaultsName) }

    let baseItem = WorkItem(
      source: .openCode,
      id: "ses_1",
      project: "Winnow",
      title: "Implement hooks",
      status: .ended,
      updated: clock.date,
      reply: "Should I continue?",
      requestID: "message:msg_1")
    source.set([baseItem], for: .openCode)

    let index = WorkIndex(
      session: session,
      defaults: defaults,
      load: { kind, _ in source.load(kind) },
      classify: { _ in
        jevCalls += 1
        return true
      },
      personalStore: store,
      now: { clock.date },
      schedulesPersonalRefresh: false)

    // 1. Targeted refresh only loads requested source
    index.refresh(sources: [.openCode])
    try await eventually { index.allItems.count == 1 }
    XCTAssertEqual(source.loadedSources, [.openCode])

    // Snooze the initial message-based item
    let initialItem = try XCTUnwrap(index.allItems.first)
    try index.snooze(initialItem, until: clock.date.addingTimeInterval(3600))
    XCTAssertTrue(index.availableItems.isEmpty)

    // 2. permission.asked overrides to waiting, skips reply classification, sets statusReason & hook requestID, supersedes old snooze
    let jevBeforeHook = jevCalls
    index.ingestHookEvent(
      WorkHookEvent(
        version: 1, source: .openCode, sessionID: "ses_1", kind: .waitingPermission,
        requestID: "per_1", reason: "请求权限：bash", workspace: nil,
        occurredAt: clock.date, terminal: nil))
    let waitingItem = try XCTUnwrap(index.allItems.first)
    XCTAssertEqual(waitingItem.factStatus, .waiting)
    XCTAssertEqual(waitingItem.statusReason, "请求权限：bash")
    XCTAssertEqual(waitingItem.requestID, "hook:per_1")
    XCTAssertEqual(index.availableItems.count, 1)
    XCTAssertEqual(jevCalls, jevBeforeHook)
    XCTAssertEqual(store.records[initialItem.requestIdentity!.key]?.resolution, .superseded)

    // 3. Snooze the hook request; stale cleared for another requestID doesn't clear per_1
    try index.snooze(waitingItem, until: clock.date.addingTimeInterval(1800))
    XCTAssertTrue(index.availableItems.isEmpty)

    index.ingestHookEvent(
      WorkHookEvent(
        version: 1, source: .openCode, sessionID: "ses_1", kind: .cleared,
        requestID: "per_older", reason: nil, workspace: nil,
        occurredAt: clock.date, terminal: nil))
    XCTAssertEqual(index.allItems.first?.factStatus, .waiting)

    // 4. Matching cleared removes overlay and clears the hook snooze (superseded back to message:msg_1)
    index.ingestHookEvent(
      WorkHookEvent(
        version: 1, source: .openCode, sessionID: "ses_1", kind: .cleared,
        requestID: "per_1", reason: nil, workspace: nil,
        occurredAt: clock.date.addingTimeInterval(1), terminal: nil))
    XCTAssertEqual(index.allItems.first?.factStatus, .ended)
    XCTAssertEqual(store.records[waitingItem.requestIdentity!.key]?.resolution, .superseded)

    // 5. turn_ended clears waiting and does NOT mark waiting directly
    index.ingestHookEvent(
      WorkHookEvent(
        version: 1, source: .openCode, sessionID: "ses_1", kind: .waitingInput,
        requestID: "q_1", reason: "需要回答：确认方案", workspace: nil,
        occurredAt: clock.date.addingTimeInterval(2), terminal: nil))
    XCTAssertEqual(index.allItems.first?.factStatus, .waiting)

    index.ingestHookEvent(
      WorkHookEvent(
        version: 1, source: .openCode, sessionID: "ses_1", kind: .turnEnded,
        requestID: nil, reason: nil, workspace: nil,
        occurredAt: clock.date.addingTimeInterval(3), terminal: nil))
    XCTAssertEqual(index.allItems.first?.factStatus, .ended)

    // 6. Snapshot progress (> signal.occurredAt + 2s) automatically discards stale waiting overlay
    let hookAt = clock.date.addingTimeInterval(5)
    index.ingestHookEvent(
      WorkHookEvent(
        version: 1, source: .openCode, sessionID: "ses_1", kind: .waitingPermission,
        requestID: "per_zombie", reason: "请求权限：edit", workspace: nil,
        occurredAt: hookAt, terminal: nil))
    XCTAssertEqual(index.allItems.first?.factStatus, .waiting)

    let progressed = WorkItem(
      source: .openCode,
      id: "ses_1",
      project: "Winnow",
      title: "Implement hooks",
      status: .running,
      updated: hookAt.addingTimeInterval(3.0),
      reply: "Should I continue?",
      requestID: "message:msg_1")
    source.set([progressed], for: .openCode)
    index.refresh(sources: [.openCode])
    try await eventually { index.allItems.first?.factStatus == .running }

    // 7. TTL expiry clears waitingPermission after 2h
    let ttlHookAt = clock.date.addingTimeInterval(10)
    let idleAfter = WorkItem(
      source: .openCode,
      id: "ses_1",
      project: "Winnow",
      title: "Implement hooks",
      status: .ended,
      updated: ttlHookAt,
      reply: "Should I continue?",
      requestID: "message:msg_1")
    source.set([idleAfter], for: .openCode)
    index.refresh(sources: [.openCode])
    try await eventually { index.allItems.first?.factStatus == .ended }

    index.ingestHookEvent(
      WorkHookEvent(
        version: 1, source: .openCode, sessionID: "ses_1", kind: .waitingPermission,
        requestID: "per_ttl", reason: "请求权限：bash", workspace: nil,
        occurredAt: ttlHookAt, terminal: nil))
    XCTAssertEqual(index.allItems.first?.factStatus, .waiting)

    clock.date = ttlHookAt.addingTimeInterval(2 * 3600 + 1)
    index.recheckDeferred()
    XCTAssertEqual(index.allItems.first?.factStatus, .ended)
  }

  func testDiagnosticsHookLinesAndStatusStoreExcludePrivateData() throws {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: home) }
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    XCTAssertEqual(WorkDiagnostics.hookLines(home: home, now: now), ["Hook · 尚无记录"])

    let event = WorkHookEvent(
      version: 1,
      source: .openCode,
      sessionID: "private-ses-123",
      kind: .waitingPermission,
      requestID: "private-req-456",
      reason: "private-reason",
      workspace: "/Users/private/secret-repo",
      occurredAt: now.addingTimeInterval(-30),
      terminal: WorkHookTerminalHint(tty: "/dev/ttys009", tmuxPane: "%9", termProgram: "ghostty"))
    WorkHookStatusStore.record([event], home: home)

    let lines = WorkDiagnostics.hookLines(home: home, now: now)
    XCTAssertEqual(lines, ["Hook · OpenCode 最近收到 waiting_permission（30 秒前） · 累计 1 条"])

    let raw = try String(contentsOf: WorkHookStatusStore.fileURL(home: home), encoding: .utf8)
    XCTAssertFalse(raw.contains("private-ses-123"))
    XCTAssertFalse(raw.contains("private-req-456"))
    XCTAssertFalse(raw.contains("private-reason"))
    XCTAssertFalse(raw.contains("secret-repo"))
  }

  func testNormalizeCodexClaudeAndGeminiEvents() throws {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    // Codex
    let codexPerm = try WorkHookIngest.normalize(
      sourceName: "codex",
      rawEvent: "PermissionRequest",
      payload: jsonData(["session_id": "codex-1", "tool_name": "Bash", "call_id": "c1", "cwd": "/repo/app"]),
      now: now,
      terminal: nil)
    XCTAssertEqual(codexPerm?.source, .codex)
    XCTAssertEqual(codexPerm?.kind, .waitingPermission)
    XCTAssertEqual(codexPerm?.requestID, "c1")
    XCTAssertEqual(codexPerm?.reason, "请求权限：Bash")

    XCTAssertEqual(
      try WorkHookIngest.normalize(
        sourceName: "codex", rawEvent: "UserPromptSubmit",
        payload: jsonData(["session_id": "codex-1"]), now: now, terminal: nil)?.kind,
      .running)
    XCTAssertEqual(
      try WorkHookIngest.normalize(
        sourceName: "codex", rawEvent: "Stop",
        payload: jsonData(["session_id": "codex-1"]), now: now, terminal: nil)?.kind,
      .turnEnded)
    XCTAssertEqual(
      try WorkHookIngest.normalize(
        sourceName: "codex", rawEvent: "Interrupt",
        payload: jsonData(["session_id": "codex-1"]), now: now, terminal: nil)?.kind,
      .cleared)
    XCTAssertEqual(
      try WorkHookIngest.normalize(
        sourceName: "codex", rawEvent: "SessionEnd",
        payload: jsonData(["session_id": "codex-1"]), now: now, terminal: nil)?.kind,
      .sessionEnded)

    // Claude Code
    let claudePerm = try WorkHookIngest.normalize(
      sourceName: "claude",
      rawEvent: "PermissionRequest",
      payload: jsonData(["session_id": "claude-1", "tool_name": "Edit", "tool_use_id": "tu_1"]),
      now: now,
      terminal: nil)
    XCTAssertEqual(claudePerm?.source, .claudeCode)
    XCTAssertEqual(claudePerm?.kind, .waitingPermission)
    XCTAssertEqual(claudePerm?.requestID, "tu_1")
    XCTAssertEqual(claudePerm?.reason, "请求权限：Edit")

    let claudeNotifInput = try WorkHookIngest.normalize(
      sourceName: "claude",
      rawEvent: "Notification",
      payload: jsonData([
        "session_id": "claude-1",
        "notification_type": "elicitation_dialog",
        "message": "请选择分支",
      ]),
      now: now,
      terminal: nil)
    XCTAssertEqual(claudeNotifInput?.kind, .waitingInput)
    XCTAssertEqual(claudeNotifInput?.reason, "请选择分支")

    XCTAssertEqual(
      try WorkHookIngest.normalize(
        sourceName: "claude", rawEvent: "Notification",
        payload: jsonData(["session_id": "claude-1", "notification_type": "idle_prompt"]),
        now: now, terminal: nil)?.kind,
      .turnEnded)
    XCTAssertEqual(
      try WorkHookIngest.normalize(
        sourceName: "claude", rawEvent: "StopFailure",
        payload: jsonData(["session_id": "claude-1", "error": "rate_limit"]),
        now: now, terminal: nil)?.kind,
      .blocked)
    XCTAssertEqual(
      try WorkHookIngest.normalize(
        sourceName: "claude", rawEvent: "SessionEnd",
        payload: jsonData(["session_id": "claude-1"]),
        now: now, terminal: nil)?.kind,
      .sessionEnded)

    // Gemini CLI (also verifying fallback to hook_event_name when rawEvent is empty)
    let geminiPerm = try WorkHookIngest.normalize(
      sourceName: "gemini",
      rawEvent: "",
      payload: jsonData([
        "session_id": "gem-1",
        "hook_event_name": "Notification",
        "notification_type": "ToolPermission",
        "message": "Allow write_file?",
      ]),
      now: now,
      terminal: nil)
    XCTAssertEqual(geminiPerm?.source, .geminiCLI)
    XCTAssertEqual(geminiPerm?.kind, .waitingPermission)
    XCTAssertEqual(geminiPerm?.reason, "Allow write_file?")

    XCTAssertEqual(
      try WorkHookIngest.normalize(
        sourceName: "gemini", rawEvent: "BeforeAgent",
        payload: jsonData(["session_id": "gem-1"]),
        now: now, terminal: nil)?.kind,
      .running)
    XCTAssertEqual(
      try WorkHookIngest.normalize(
        sourceName: "gemini", rawEvent: "AfterAgent",
        payload: jsonData(["session_id": "gem-1"]),
        now: now, terminal: nil)?.kind,
      .turnEnded)
    XCTAssertEqual(
      try WorkHookIngest.normalize(
        sourceName: "gemini", rawEvent: "SessionEnd",
        payload: jsonData(["session_id": "gem-1"]),
        now: now, terminal: nil)?.kind,
      .sessionEnded)
  }

  func testGeminiIngestAlwaysEmitsEmptyJSONOnStdout() throws {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: home) }
    let spool = home.appendingPathComponent("spool")

    var validStdout: [Data] = []
    WorkHookIngest.run(
      arguments: ["--source", "gemini", "--event", "BeforeAgent", "--spool-dir", spool.path],
      stdin: try jsonData(["session_id": "gem-1", "cwd": "/repo/g"]),
      home: home,
      onStdout: { validStdout.append($0) })
    XCTAssertEqual(validStdout, [Data("{}\n".utf8)])
    XCTAssertEqual(WorkHookSpool.drain(from: spool).count, 1)

    // Invalid JSON fail-open path still emits {}
    var invalidStdout: [Data] = []
    WorkHookIngest.run(
      arguments: ["--source", "gemini", "--event", "BeforeAgent", "--spool-dir", spool.path],
      stdin: Data("not-json".utf8),
      home: home,
      onStdout: { invalidStdout.append($0) })
    XCTAssertEqual(invalidStdout, [Data("{}\n".utf8)])

    // Missing --event with dangling flag still emits {}
    var missingStdout: [Data] = []
    WorkHookIngest.run(
      arguments: ["--source", "gemini", "--emit-empty-json", "--event"],
      stdin: Data("{}".utf8),
      home: home,
      onStdout: { missingStdout.append($0) })
    XCTAssertEqual(missingStdout, [Data("{}\n".utf8)])
  }

  func testHookSynthesisLifecycleAndTerminalHintPersistence() async throws {
    let tempRoot = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempRoot) }

    let clock = Clock()
    let source = MockSource()
    let session = SearchSession()
    let store = try WorkPersonalStore(fileURL: tempRoot.appendingPathComponent("personal.json"))
    let hint = WorkHookTerminalHint(
      tty: "/dev/ttys004", tmuxPane: "%2", termProgram: "iTerm.app",
      itermSessionID: "w0t0p0:UUID-1")

    let defaultsName = "winnow.synth.test.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: defaultsName)!
    defer { defaults.removePersistentDomain(forName: defaultsName) }

    let index = WorkIndex(
      session: session,
      defaults: defaults,
      load: { kind, _ in source.load(kind) },
      personalStore: store,
      now: { clock.date },
      schedulesPersonalRefresh: false,
      terminalHintStoreHome: tempRoot)

    // 1. Hook arrives before any local file exists -> synthetic WorkItem appears immediately
    index.ingestHookEvent(
      WorkHookEvent(
        version: 1, source: .claudeCode, sessionID: "cl-1", kind: .waitingPermission,
        requestID: "req-1", reason: "请求权限：Bash", workspace: "/tmp/demo-repo",
        occurredAt: clock.date, terminal: hint))

    let synth = try XCTUnwrap(index.allItems.first { $0.id == "cl-1" })
    XCTAssertEqual(synth.source, .claudeCode)
    XCTAssertEqual(synth.factStatus, .waiting)
    XCTAssertEqual(synth.statusReason, "请求权限：Bash")
    XCTAssertEqual(synth.terminalHint, hint)
    XCTAssertTrue(synth.isCLI)

    // Persisted terminal hint can be reloaded
    let reloadedHints = WorkHookTerminalHintStore.load(home: tempRoot, now: clock.date)
    XCTAssertEqual(reloadedHints[synth.key]?.hint, hint)

    // 2. cleared keeps synthetic item alive as running (only removes waiting overlay)
    index.ingestHookEvent(
      WorkHookEvent(
        version: 1, source: .claudeCode, sessionID: "cl-1", kind: .cleared,
        requestID: "req-1", reason: nil, workspace: nil,
        occurredAt: clock.date.addingTimeInterval(1), terminal: nil))
    XCTAssertEqual(index.allItems.first { $0.id == "cl-1" }?.factStatus, .running)

    // 3. turnEnded marks synthetic item .ended (retained until 24h TTL)
    index.ingestHookEvent(
      WorkHookEvent(
        version: 1, source: .claudeCode, sessionID: "cl-1", kind: .turnEnded,
        requestID: nil, reason: nil, workspace: nil,
        occurredAt: clock.date.addingTimeInterval(2), terminal: nil))
    XCTAssertEqual(index.allItems.first { $0.id == "cl-1" }?.factStatus, .ended)

    // 4. Snapshot arrival takes over seamlessly while preserving terminalHint
    let realItem = WorkItem(
      source: .claudeCode, id: "cl-1", project: "demo-repo", title: "真实会话标题",
      status: .ended, updated: clock.date.addingTimeInterval(5), isCLI: true)
    source.set([realItem], for: .claudeCode)
    index.refresh(sources: [.claudeCode])
    try await eventually { index.allItems.first { $0.id == "cl-1" }?.title == "真实会话标题" }
    XCTAssertEqual(index.allItems.first { $0.id == "cl-1" }?.terminalHint, hint)

    // 5. SessionEnd removes synthetic item (for a second session) & clears its terminal hint
    index.ingestHookEvent(
      WorkHookEvent(
        version: 1, source: .geminiCLI, sessionID: "gem-1", kind: .running,
        requestID: nil, reason: nil, workspace: "/tmp/gem",
        occurredAt: clock.date.addingTimeInterval(6), terminal: hint))
    XCTAssertNotNil(index.allItems.first { $0.id == "gem-1" })

    index.ingestHookEvent(
      WorkHookEvent(
        version: 1, source: .geminiCLI, sessionID: "gem-1", kind: .sessionEnded,
        requestID: nil, reason: nil, workspace: nil,
        occurredAt: clock.date.addingTimeInterval(7), terminal: nil))
    XCTAssertNil(index.allItems.first { $0.id == "gem-1" })
    XCTAssertNil(WorkHookTerminalHintStore.load(home: tempRoot, now: clock.date)["Gemini CLI/gem-1"])
  }

  func testTerminalHintStorePrunesExpiredAndCapsAtMaxEntriesAndDecodesLegacyJSON() throws {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: home) }
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    // Legacy JSON without itermSessionID/termSessionID decodes cleanly
    let legacyJSON = #"{"tty":"/dev/ttys001","tmuxPane":"%1","termProgram":"iTerm.app"}"#
    let decoded = try JSONDecoder().decode(WorkHookTerminalHint.self, from: Data(legacyJSON.utf8))
    XCTAssertEqual(decoded.tty, "/dev/ttys001")
    XCTAssertNil(decoded.itermSessionID)
    XCTAssertNil(decoded.termSessionID)

    var entries: [String: WorkHookTerminalHintEntry] = [:]
    entries["Claude Code/expired"] = WorkHookTerminalHintEntry(
      hint: decoded, updatedAt: now.addingTimeInterval(-8 * 86400))
    for i in 0..<(WorkHookTerminalHintStore.maxEntries + 15) {
      entries["Claude Code/ses_\(i)"] = WorkHookTerminalHintEntry(
        hint: decoded, updatedAt: now.addingTimeInterval(TimeInterval(-i)))
    }
    WorkHookTerminalHintStore.save(entries, home: home, now: now)
    let loaded = WorkHookTerminalHintStore.load(home: home, now: now)
    XCTAssertNil(loaded["Claude Code/expired"])
    XCTAssertEqual(loaded.count, WorkHookTerminalHintStore.maxEntries)
    XCTAssertNotNil(loaded["Claude Code/ses_0"])
    XCTAssertNil(loaded["Claude Code/ses_\(WorkHookTerminalHintStore.maxEntries + 10)"])
  }
}
