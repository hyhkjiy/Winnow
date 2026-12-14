import Foundation

enum WorkDiagnostics {
  struct Report {
    let lines: [String]
    let succeeded: Bool
  }

  static func report(
    home: URL,
    load: (WorkSource, URL) throws -> [WorkItem] = { source, home in
      try source.load(home: home, includeReplies: false)
    }
  ) -> Report {
    var succeeded = true
    let lines = WorkSource.allCases.map { source in
      do {
        let items = try load(source, home)
        let counts = Dictionary(grouping: items, by: \.status)
        let summary = WorkStatus.allCases.compactMap { status in
          counts[status].map { "\(status.label) \($0.count)" }
        }
        return "\(source.rawValue) \(items.count) · "
          + (items.isEmpty ? "无记录" : summary.joined(separator: " · "))
      } catch {
        succeeded = false
        if let failure = error as? WorkDatabase.Failure {
          let code = failure.sqliteCode.map { " · sqlite=\($0)" } ?? ""
          return
            "\(source.rawValue) 读取失败 · \(failure.kind.rawValue) · \(failure.operation.rawValue)\(code)"
        }
        return "\(source.rawValue) 读取失败"
      }
    }
    return Report(lines: lines, succeeded: succeeded)
  }
}
