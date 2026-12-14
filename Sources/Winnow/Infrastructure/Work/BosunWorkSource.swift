import Foundation

enum BosunWorkSource {
  static func load(home: URL) throws -> [WorkItem] {
    let dataDirectory = home.appendingPathComponent("Library/Application Support/Bosun")
    let registry = dataDirectory.appendingPathComponent("state.json")
    guard FileManager.default.fileExists(atPath: registry.path) else { return [] }
    let state = try JSONDecoder().decode(State.self, from: Data(contentsOf: registry))
    guard state.schemaVersion == 2 else { return [] }
    var seen = Set<String>()
    var items: [WorkItem] = []
    let dates = ISO8601DateFormatter()
    let fractionalDates = ISO8601DateFormatter()
    fractionalDates.formatOptions.insert(.withFractionalSeconds)
    for project in state.projects {
      let name = project.name.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !name.isEmpty, project.path.hasPrefix("/"),
        let email = project.gitUser?.email?.trimmingCharacters(in: .whitespacesAndNewlines),
        !email.isEmpty
      else { continue }
      let path = URL(fileURLWithPath: project.path).standardizedFileURL
      var isDirectory: ObjCBool = false
      guard FileManager.default.fileExists(atPath: path.path, isDirectory: &isDirectory),
        isDirectory.boolValue
      else { continue }
      let root = project.repoRoot.flatMap { $0.isEmpty ? nil : $0 } ?? project.path
      guard root.hasPrefix("/") else { continue }
      let repository = URL(fileURLWithPath: root).standardizedFileURL.resolvingSymlinksInPath()
      guard FileManager.default.fileExists(atPath: repository.path, isDirectory: &isDirectory),
        isDirectory.boolValue, seen.insert(repository.path).inserted
      else { continue }
      let checkout = checkoutName(repository)
      let tasks = dataDirectory.appendingPathComponent("ledger/\(checkout)/.taskboard/tasks")
      guard
        let files = try? FileManager.default.contentsOfDirectory(
          at: tasks, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey])
      else { continue }
      for file in files where file.pathExtension == "yaml" {
        guard
          let attributes = try? file.resourceValues(forKeys: [
            .isRegularFileKey, .isSymbolicLinkKey,
          ]),
          attributes.isRegularFile == true, attributes.isSymbolicLink != true,
          let contents = try? String(contentsOf: file, encoding: .utf8),
          let fields = fields(contents),
          scalar(fields["schema_version"]) == "1",
          let id = scalar(fields["id"]), id == file.deletingPathExtension().lastPathComponent,
          let title = scalar(fields["title"]), !title.isEmpty,
          let assignee = fields["assignee"],
          let owner = scalar(children(assignee)?["email"]),
          owner.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(email)
            == .orderedSame,
          let status = scalar(fields["status"]),
          ["backlog", "todo", "in_progress", "in_review"].contains(status),
          let timestamp = scalar(fields["updated_at"]),
          let updated = fractionalDates.date(from: timestamp) ?? dates.date(from: timestamp)
        else { continue }
        if let workspace = project.workspaceKey,
          scalar(fields["workspace_key"]) != workspace
        {
          continue
        }
        let workBlock = fields["work_block"].flatMap(children)
        let handoff = fields["partial_handoff"].flatMap(children)
        let blocked =
          scalar(workBlock?["reason"]).map { !$0.isEmpty } == true
          || (status == "in_review"
            && (scalar(handoff?["blocked_summary"]).map { !$0.isEmpty } == true
              || scalar(handoff?["unblock_or_handoff"]).map { !$0.isEmpty } == true
              || hasList(handoff?["blocked_items"])
              || hasList(handoff?["missing_capabilities"])
              || blockedAcceptance(fields["acceptance"])))
        guard blocked || status == "in_review" else { continue }
        items.append(
          WorkItem(
            source: .bosun, id: "bosun:\(checkout):\(id)", project: name, title: title,
            status: blocked ? .blocked : .review, updated: updated))
      }
    }
    return items.sorted { $0.updated == $1.updated ? $0.id < $1.id : $0.updated > $1.updated }
  }

  private static func checkoutName(_ repository: URL) -> String {
    var hash: UInt64 = 0xcbf2_9ce4_8422_2325
    for byte in repository.path.utf8 { hash = (hash ^ UInt64(byte)) &* 0x100_0000_01b3 }
    let raw = repository.lastPathComponent.unicodeScalars.map { character -> String in
      let allowed =
        character.isASCII
        && (CharacterSet.alphanumerics.contains(character)
          || "-_.".unicodeScalars.contains(character))
      return allowed ? String(character) : "-"
    }.joined().trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    let slug = raw.isEmpty ? "project" : String(raw.prefix(48))
    return "\(slug)-\(String(format: "%016llx", hash))"
  }

  private static func fields(_ text: String) -> [String: [String]]? {
    var result: [String: [String]] = [:]
    var current: String?
    for line in text.components(separatedBy: .newlines) {
      if line.isEmpty || line.hasPrefix("#") || line == "---" { continue }
      if let first = line.first, first.isASCII, first.isLetter,
        let colon = line.firstIndex(of: ":")
      {
        let key = String(line[..<colon])
        guard key.allSatisfy({ $0.isASCII && ($0.isLetter || $0 == "_") }),
          result[key] == nil
        else { return nil }
        result[key] = [
          String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
        ]
        current = key
      } else if let current {
        result[current, default: []].append(line)
      } else {
        return nil
      }
    }
    return result
  }

  private static func children(_ lines: [String]) -> [String: [String]]? {
    guard lines.first == "" else { return nil }
    return fields(
      lines.dropFirst().map { line in
        line.hasPrefix("  ") ? String(line.dropFirst(2)) : line
      }.joined(separator: "\n"))
  }

  private static func scalar(_ lines: [String]?) -> String? {
    guard let lines, lines.count == 1, let value = lines.first, !value.isEmpty else { return nil }
    if value.hasPrefix("\"") {
      return try? JSONDecoder().decode(String.self, from: Data(value.utf8))
    }
    if value.hasPrefix("'") {
      guard value.hasSuffix("'"), value.count >= 2 else { return nil }
      let inner = String(value.dropFirst().dropLast())
      guard !inner.replacingOccurrences(of: "''", with: "").contains("'") else { return nil }
      return inner.replacingOccurrences(of: "''", with: "'")
    }
    guard !"|>!&*[{#%@`".contains(value.first!),
      !["null", "~"].contains(value), !value.contains(" #"), !value.contains(": ")
    else { return nil }
    return value
  }

  private static func hasList(_ lines: [String]?) -> Bool {
    guard let lines, lines.first == "" else { return false }
    return lines.dropFirst().contains { $0.trimmingCharacters(in: .whitespaces).hasPrefix("- ") }
  }

  private static func blockedAcceptance(_ lines: [String]?) -> Bool {
    guard let lines, lines.first == "" else { return false }
    let entries = lines.dropFirst().joined(separator: "\n").components(separatedBy: "\n- ")
    return entries.contains { entry in
      let entry = entry.hasPrefix("- ") ? String(entry.dropFirst(2)) : entry
      guard
        let fields = children(
          [""]
            + entry.components(separatedBy: "\n").map {
              $0.hasPrefix("  ") ? $0 : "  " + $0
            }), scalar(fields["checked"]) == "false"
      else { return false }
      return scalar(fields["blocked_reason"]).map { !$0.isEmpty } == true
        || scalar(fields["unblock_hint"]).map { !$0.isEmpty } == true
        || hasList(fields["missing_capabilities"])
    }
  }

  private struct State: Decodable {
    let schemaVersion: Int
    let projects: [Project]

    enum CodingKeys: String, CodingKey {
      case schemaVersion = "schema_version"
      case projects
    }
  }

  private struct Project: Decodable {
    let name: String
    let path: String
    let repoRoot: String?
    let workspaceKey: String?
    let gitUser: GitUser?

    enum CodingKeys: String, CodingKey {
      case name, path
      case repoRoot = "repo_root"
      case workspaceKey = "workspace_key"
      case gitUser = "git_user"
    }
  }

  private struct GitUser: Decodable {
    let email: String?
  }
}
