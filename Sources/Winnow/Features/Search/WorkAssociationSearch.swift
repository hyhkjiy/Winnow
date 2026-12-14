import Foundation

struct WorkAssociation: Identifiable, Sendable {
  let reference: WorkSessionReference
  let target: WorkItem?
  let limitation: String
  var id: String { reference.id }
}

struct WorkAssociationResult: Sendable {
  var associations: [WorkAssociation] = []
  var warnings: [String] = []
}

enum WorkAssociationSearch {
  static func load(
    task: WorkItem, home: URL, disabled: [WorkSource],
    search: (WorkSource, WorkHistoryQuery, URL) throws -> WorkHistoryResult = {
      try WorkHistorySource.search($0, query: $1, home: $2)
    }
  ) -> WorkAssociationResult {
    guard task.source == .bosun else { return WorkAssociationResult() }
    guard !disabled.contains(.bosun) else {
      return WorkAssociationResult(warnings: ["Bosun 来源已关闭，未读取关联线索。"])
    }
    let snapshot = BosunSessionReferences.load(task: task, home: home)
    var result = WorkAssociationResult(warnings: snapshot.warnings)
    for reference in snapshot.references {
      guard !Task.isCancelled else { break }
      let target: WorkItem?
      let limitation: String
      if let source = reference.source {
        if disabled.contains(source) {
          target = nil
          limitation = "\(source.rawValue) 来源已关闭，尚未核实目标。"
        } else if let query = WorkHistoryQuery("s " + reference.nativeID, scope: .sessions) {
          do {
            let history = try search(source, query, home)
            let exact = history.items.filter {
              $0.source == source && $0.nativeID == reference.nativeID
            }
            if exact.count == 1, let item = exact.first {
              if WorkAssociationWorkspace.matches(task: task, session: item) {
                var metadata = item
                metadata.reply = nil
                target = metadata
                limitation =
                  item.url == nil
                  ? "仅可打开来源应用，需按原生 ID 手动查找。"
                  : "可通过来源链接进入，实际定位由来源应用处理。"
              } else {
                target = nil
                limitation = "目标项目归属不符或无法确认，未自动关联。"
              }
            } else {
              target = nil
              limitation =
                exact.isEmpty
                ? "未在可读历史范围内找到该原生 ID；目标可能失效或不在索引范围。\n\(history.coverage)"
                : "原生身份冲突，未自动关联。"
            }
          } catch {
            target = nil
            limitation = "\(source.rawValue) 历史索引暂不可用，尚未核实目标。"
          }
        } else {
          target = nil
          limitation = "原生会话 ID 无法查询，未自动关联。"
        }
      } else {
        target = nil
        limitation = "会话提供方未知或尚未接入，未自动关联。"
      }
      result.associations.append(
        WorkAssociation(reference: reference, target: target, limitation: limitation))
    }
    return result
  }
}
