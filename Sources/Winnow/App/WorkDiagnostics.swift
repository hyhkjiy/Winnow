import Foundation

enum WorkDiagnostics {
  struct Report {
    let lines: [String]
    let succeeded: Bool
  }

  static func report(
    home: URL,
    loadSnapshot: (WorkSource, URL) throws -> WorkSourceSnapshot = { source, home in
      try source.loadSnapshot(home: home, includeReplies: false)
    }
  ) -> Report {
    var succeeded = true
    let lines = WorkSource.allCases.flatMap { source -> [String] in
      do {
        let snapshot = try loadSnapshot(source, home)
        let items = snapshot.items
        let counts = Dictionary(grouping: items, by: \.status)
        let summary = WorkStatus.allCases.compactMap { status in
          counts[status].map { "\(status.label) \($0.count)" }
        }
        var lines = [
          "\(source.rawValue) \(items.count) · "
            + (items.isEmpty ? "无记录" : summary.joined(separator: " · "))
        ]
        lines += snapshot.warnings.map { "\(source.rawValue) 来源受限 · \($0)" }
        let legacyCount = items.filter(\.assigneeLegacyFallback).count
        if legacyCount > 0 { lines.append("\(source.rawValue) 旧任务兼容归属 \(legacyCount)") }
        return lines
      } catch {
        succeeded = false
        if let failure = error as? WorkDatabase.Failure {
          let code = failure.sqliteCode.map { " · sqlite=\($0)" } ?? ""
          return [
            "\(source.rawValue) 读取失败 · \(failure.kind.rawValue) · \(failure.operation.rawValue)\(code)"
          ]
        }
        return ["\(source.rawValue) 读取失败"]
      }
    }
    return Report(lines: lines, succeeded: succeeded)
  }

  static func hookLines(home: URL, now: Date = Date()) -> [String] {
    let status = WorkHookStatusStore.load(home: home)
    guard !status.sources.isEmpty else { return ["Hook · 尚无记录"] }
    return status.sources.keys.sorted().compactMap { source in
      guard let entry = status.sources[source] else { return nil }
      let ageLabel = formatAge(max(0, now.timeIntervalSince(entry.lastReceivedAt)))
      return
        "Hook · \(source) 最近收到 \(entry.lastKind.rawValue)（\(ageLabel)） · 累计 \(entry.receivedCount) 条"
    }
  }

  static func formatAge(_ seconds: TimeInterval) -> String {
    if seconds < 5 { return "刚刚" }
    if seconds < 60 { return "\(Int(seconds)) 秒前" }
    if seconds < 3600 { return "\(Int(seconds / 60)) 分钟前" }
    if seconds < 86400 { return "\(Int(seconds / 3600)) 小时前" }
    return "\(Int(seconds / 86400)) 天前"
  }
}
