import Foundation

struct WorkHistoryQuery: Equatable, Sendable {
  let term: String
  let projectOnly: Bool

  init?(_ query: String, scope: SearchScope) {
    let work = WorkQuery(query)
    let token = query.prefix { !$0.isWhitespace }.lowercased()
    if work.isScoped {
      guard ["wk", "s", "t", "p"].contains(token) else { return nil }
    } else {
      guard [.all, .sessions, .tasks].contains(scope),
        !(query.contains(where: \.isWhitespace) && ["a", "w", "tb", "bm"].contains(token)),
        !query.hasPrefix("@")
      else { return nil }
    }
    guard !work.term.isEmpty else { return nil }
    term = work.term
    projectOnly = token == "p" && work.isScoped
  }

  func sources(scope: SearchScope, query: String) -> [WorkSource] {
    let work = WorkQuery(query)
    let scope = work.isScoped ? (work.scope ?? .all) : scope
    if scope == .tasks { return [.bosun] }
    if scope == .sessions { return WorkSource.allCases.filter { $0 != .bosun } }
    return WorkSource.allCases
  }

  // Column expressions come only from the source adapters; all user text is bound.
  func predicate(id: String, title: String, workspace: String) -> (sql: String, bindings: [String])
  {
    let columns = projectOnly ? [workspace] : [id, title, workspace]
    let tokens = term.split(whereSeparator: \.isWhitespace).map(String.init)
    let clause = columns.map { "instr(lower(coalesce(\($0), '')), lower(?)) > 0" }
      .joined(separator: " OR ")
    let keywords = tokens.map { _ in "(\(clause))" }.joined(separator: " AND ")
    let bindings = tokens.flatMap { Array(repeating: $0, count: columns.count) }
    return projectOnly ? (keywords, bindings) : ("(\(id) = ? OR (\(keywords)))", [term] + bindings)
  }

  func rows(
    in database: WorkDatabase, select: String, id: String, title: String,
    workspace: String, order: String
  ) throws -> [[String: String]] {
    if !projectOnly {
      let exact = try database.rows(select + " AND \(id) = ? LIMIT 201", bindings: [term])
      if !exact.isEmpty { return exact }
    }
    let filter = predicate(id: id, title: title, workspace: workspace)
    return try database.rows(
      select + " AND " + filter.sql + " ORDER BY " + order + " LIMIT 201",
      bindings: filter.bindings)
  }

  func matches(_ item: WorkItem) -> Bool {
    if !projectOnly && (item.id == term || item.nativeID == term) { return true }
    let project = ([item.project] + item.workspaces).joined(separator: " ")
    let text = projectOnly ? project : "\(project) \(item.title) \(item.id) \(item.source.rawValue)"
    return term.split(whereSeparator: \.isWhitespace).allSatisfy {
      text.localizedCaseInsensitiveContains(String($0))
    }
  }
}
