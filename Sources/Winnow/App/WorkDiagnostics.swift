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
}
