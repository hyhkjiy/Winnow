import Foundation

struct WorkSessionReference: Equatable, Sendable, Identifiable {
  let provider: String
  let nativeID: String
  var origins: [String]
  var eventCount: Int
  var lastSeen: String?

  var id: String { "\(provider)/\(nativeID)" }
  var source: WorkSource? {
    WorkSource.allCases.first { $0 != .bosun && $0.rawValue.lowercased() == provider }
  }
  var evidence: String {
    let basis = eventCount == 0 ? "仅最近操作者会话线索" : "任务操作记录（\(eventCount) 次）"
    return basis + " · " + origins.joined(separator: "、")
  }
}

struct BosunSessionReferences: Sendable {
  var references: [WorkSessionReference] = []
  var warnings: [String] = []

  static func load(task: WorkItem, home: URL) -> Self {
    guard task.source == .bosun else { return Self() }
    guard let workspace = task.workspaceKey, !workspace.isEmpty,
      task.workspaces.count == 1,
      let repository = WorkAssociationWorkspace.localURL(task.workspaces[0]),
      validComponent(task.nativeID),
      task.id == "bosun:\(BosunWorkSource.checkoutName(repository)):\(task.nativeID)"
    else { return Self(warnings: ["无法核实任务工作区与原生身份，未关联会话。"]) }
    let ledger = home.appendingPathComponent("Library/Application Support/Bosun/ledger")
      .appendingPathComponent(BosunWorkSource.checkoutName(repository))
      .appendingPathComponent(".taskboard")
    let file = ledger.appendingPathComponent("tasks/\(task.nativeID).yaml")
    guard regularFile(file), let text = try? String(contentsOf: file, encoding: .utf8),
      !text.components(separatedBy: .newlines).contains(where: {
        $0.hasPrefix("<<<<<<< ") || $0 == "=======" || $0.hasPrefix(">>>>>>> ")
      }),
      let fields = BosunWorkSource.fields(text),
      BosunWorkSource.scalar(fields["schema_version"]) == "1",
      BosunWorkSource.scalar(fields["id"]) == task.nativeID,
      BosunWorkSource.scalar(fields["workspace_key"]) == workspace,
      let version = BosunWorkSource.scalar(fields["version"]).flatMap(Int.init), version > 0,
      let transaction = BosunWorkSource.scalar(fields["last_transaction_id"])
    else { return Self(warnings: ["任务快照不可用或工作区身份冲突，未关联会话。"]) }

    var result = Self()
    let directory = ledger.appendingPathComponent("events/\(task.nativeID)")
    let files = try? FileManager.default.contentsOfDirectory(
      at: directory, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey])
    var events: [Event] = []
    var complete = files != nil
    for file in files ?? [] where file.pathExtension == "json" {
      guard regularFile(file), let data = try? Data(contentsOf: file),
        let event = try? JSONDecoder().decode(Event.self, from: data)
      else {
        complete = false
        continue
      }
      events.append(event)
    }
    events.sort { $0.afterVersion < $1.afterVersion }
    var transactions = Set<String>()
    complete = complete && events.count == version
    for (index, event) in events.enumerated() {
      complete =
        complete && event.schemaVersion == 1 && event.taskID == task.nativeID
        && event.afterVersion == index + 1
        && event.beforeVersion == (index == 0 ? nil : index)
        && !event.transactionID.isEmpty && transactions.insert(event.transactionID).inserted
    }
    complete = complete && events.last?.transactionID == transaction
    if complete {
      for event in events {
        result.append(event.actor?.clientSession, occurred: event.occurredAt, fromEvent: true)
      }
    } else {
      result.warnings.append("任务操作记录缺失或不完整，仅检查最近操作者线索；未核实全部历史关联。")
    }
    if let actor = fields["last_actor"].flatMap(BosunWorkSource.children),
      let session = actor["client_session"].flatMap(BosunWorkSource.children)
    {
      result.append(
        Session(
          provider: BosunWorkSource.scalar(session["provider"]),
          id: BosunWorkSource.scalar(session["id"]),
          source: BosunWorkSource.scalar(session["source"])),
        occurred: BosunWorkSource.scalar(fields["updated_at"]), fromEvent: false)
    }
    result.references.sort { $0.id < $1.id }
    result.warnings = Array(Set(result.warnings)).sorted()
    return result
  }

  private mutating func append(_ session: Session?, occurred: String?, fromEvent: Bool) {
    guard let session else { return }
    guard let nativeID = session.id?.trimmingCharacters(in: .whitespacesAndNewlines),
      !nativeID.isEmpty, nativeID.utf8.count <= 128,
      !nativeID.contains(".."),
      nativeID.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "-_.:".contains($0)) })
    else {
      warnings.append("存在缺失或无效原生会话 ID 的线索，未自动关联。")
      return
    }
    let provider =
      session.provider?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
    let origin = session.source.flatMap { $0.isEmpty ? nil : $0 } ?? "来源未注明"
    if let index = references.firstIndex(where: {
      $0.provider == provider && $0.nativeID == nativeID
    }) {
      if fromEvent { references[index].eventCount += 1 }
      if !references[index].origins.contains(origin) { references[index].origins.append(origin) }
      if let occurred { references[index].lastSeen = occurred }
    } else {
      references.append(
        WorkSessionReference(
          provider: provider, nativeID: nativeID,
          origins: [origin], eventCount: fromEvent ? 1 : 0, lastSeen: occurred))
    }
  }

  private static func validComponent(_ value: String) -> Bool {
    !value.isEmpty && value.utf8.count <= 128 && value != "." && value != ".."
      && value.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "-_".contains($0)) }
  }

  private static func regularFile(_ url: URL) -> Bool {
    guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
    else {
      return false
    }
    return values.isRegularFile == true && values.isSymbolicLink != true
  }

  private struct Session: Decodable {
    let provider: String?
    let id: String?
    let source: String?
  }

  private struct Actor: Decodable {
    let clientSession: Session?
    enum CodingKeys: String, CodingKey { case clientSession = "client_session" }
  }
  private struct Event: Decodable {
    let schemaVersion: Int
    let transactionID: String
    let taskID: String
    let beforeVersion: Int?
    let afterVersion: Int
    let occurredAt: String
    let actor: Actor?
    enum CodingKeys: String, CodingKey {
      case schemaVersion = "schema_version"
      case transactionID = "transaction_id"
      case taskID = "task_id"
      case beforeVersion = "before_version"
      case afterVersion = "after_version"
      case occurredAt = "occurred_at"
      case actor
    }
  }
}
