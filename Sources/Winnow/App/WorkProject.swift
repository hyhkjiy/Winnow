import Foundation

struct WorkProjectRef: Hashable, Sendable {
  let id: String
  let name: String
  let canonicalPath: String?
}

struct WorkProjectSummary: Identifiable, Equatable, Sendable {
  let id: String
  let name: String
  let canonicalPath: String?
  var attentionCount: Int = 0
  var blockedCount: Int = 0
  var runningCount: Int = 0
  var stalledCount: Int = 0
  var totalCount: Int = 0
  var latestUpdated: Date = .distantPast
}

enum WorkProjectResolver {
  struct Index {
    let summaries: [WorkProjectSummary]
    let itemProjectIDs: [String: Set<String>]

    func matches(_ item: WorkItem, projectID: String) -> Bool {
      itemProjectIDs[item.key]?.contains(projectID) ?? false
    }
  }

  static func projectRefs(for item: WorkItem) -> [WorkProjectRef] {
    if item.source == .antigravity {
      var refs: [WorkProjectRef] = []
      var seen = Set<String>()
      for raw in item.workspaces {
        guard let root = WorkAssociationWorkspace.repositoryRoot(for: raw) else { continue }
        let id = "path:\(root.path)"
        guard seen.insert(id).inserted else { continue }
        let name = root.lastPathComponent.isEmpty ? "Antigravity" : root.lastPathComponent
        refs.append(WorkProjectRef(id: id, name: name, canonicalPath: root.path))
      }
      if !refs.isEmpty { return refs }
    } else {
      var roots: [URL] = []
      var seen = Set<String>()
      for raw in item.workspaces {
        guard let root = WorkAssociationWorkspace.repositoryRoot(for: raw),
          seen.insert(root.path).inserted
        else { continue }
        roots.append(root)
      }
      if !roots.isEmpty {
        let trimmedProject = item.project.trimmingCharacters(in: .whitespacesAndNewlines)
        let preferred =
          roots.first {
            !trimmedProject.isEmpty
              && $0.lastPathComponent.caseInsensitiveCompare(trimmedProject) == .orderedSame
          } ?? roots.last!
        let name =
          trimmedProject.isEmpty
          ? (preferred.lastPathComponent.isEmpty ? "未归类项目" : preferred.lastPathComponent)
          : trimmedProject
        return [
          WorkProjectRef(
            id: "path:\(preferred.path)", name: name, canonicalPath: preferred.path)
        ]
      }
    }

    let trimmed = item.project.trimmingCharacters(in: .whitespacesAndNewlines)
    let fallbackName = trimmed.isEmpty ? "未归类项目" : trimmed
    return [WorkProjectRef(id: "name:\(fallbackName.lowercased())", name: fallbackName, canonicalPath: nil)]
  }

  static func isNoiseProject(_ ref: WorkProjectRef) -> Bool {
    if isNoisePathComponent(ref.name) {
      return true
    }
    if let path = ref.canonicalPath, isNoisePath(path) {
      return true
    }
    return false
  }

  static func isNoisePath(_ raw: String) -> Bool {
    let path: String
    if let url = URL(string: raw), url.isFileURL {
      path = url.path
    } else {
      path = raw
    }
    let loweredPath = path.lowercased()
    if loweredPath.contains("/bosun/chat/harness/")
      || loweredPath.hasSuffix("/bosun/chat/harness")
    {
      return true
    }
    return path.split(separator: "/").contains(where: { isNoisePathComponent(String($0)) })
  }

  private static func isNoisePathComponent(_ component: String) -> Bool {
    let lowered = component.lowercased()
    return lowered.hasPrefix("bosun-agy-") || lowered.hasPrefix("bosun-opencode-test-")
  }

  static func buildIndex(for items: [WorkItem], at now: Date = Date()) -> Index {
    let activeItems = items.filter { !$0.personalState.defersAction }
    var summariesByID: [String: WorkProjectSummary] = [:]
    var rawRefsByItem: [(item: WorkItem, refs: [WorkProjectRef])] = []
    var pathIDByName: [String: String] = [:]

    for item in activeItems {
      let refs = projectRefs(for: item).filter { !isNoiseProject($0) }
      guard !refs.isEmpty else { continue }
      rawRefsByItem.append((item, refs))
      for ref in refs where ref.canonicalPath != nil {
        if summariesByID[ref.id] == nil {
          summariesByID[ref.id] = WorkProjectSummary(
            id: ref.id, name: ref.name, canonicalPath: ref.canonicalPath)
        }
        if item.updated > (summariesByID[ref.id]?.latestUpdated ?? .distantPast) {
          summariesByID[ref.id]?.latestUpdated = item.updated
        }
      }
    }

    // Merge name-only items into an existing canonical path summary of the same name when present.
    let sortedPathSummaries = summariesByID.values.sorted {
      $0.latestUpdated == $1.latestUpdated ? $0.id < $1.id : $0.latestUpdated > $1.latestUpdated
    }
    for summary in sortedPathSummaries {
      let key = summary.name.lowercased()
      if pathIDByName[key] == nil {
        pathIDByName[key] = summary.id
      }
    }

    var itemProjectIDs: [String: Set<String>] = [:]
    var resolvedSummaries: [String: WorkProjectSummary] = [:]

    for (item, refs) in rawRefsByItem {
      var seenForItem = Set<String>()
      for ref in refs {
        let resolvedID =
          ref.canonicalPath == nil
          ? (pathIDByName[ref.name.lowercased()] ?? ref.id) : ref.id
        guard seenForItem.insert(resolvedID).inserted else { continue }
        itemProjectIDs[item.key, default: []].insert(resolvedID)

        var summary =
          resolvedSummaries[resolvedID]
          ?? summariesByID[resolvedID]
          ?? WorkProjectSummary(id: resolvedID, name: ref.name, canonicalPath: ref.canonicalPath)
        if resolvedSummaries[resolvedID] == nil {
          summary.latestUpdated = .distantPast
        }
        summary.totalCount += 1
        if item.isActionableAttention {
          summary.attentionCount += 1
        }
        if item.factStatus == .blocked || item.factStatus == .waiting {
          summary.blockedCount += 1
        }
        if item.factStatus == .running {
          summary.runningCount += 1
          if item.isStalledRunning(at: now) {
            summary.stalledCount += 1
          }
        }
        if item.updated > summary.latestUpdated {
          summary.latestUpdated = item.updated
        }
        resolvedSummaries[resolvedID] = summary
      }
    }

    let ordered = resolvedSummaries.values.sorted { left, right in
      if (left.blockedCount > 0) != (right.blockedCount > 0) {
        return left.blockedCount > 0
      }
      if (left.attentionCount > 0) != (right.attentionCount > 0) {
        return left.attentionCount > 0
      }
      if (left.runningCount > 0) != (right.runningCount > 0) {
        return left.runningCount > 0
      }
      if left.latestUpdated != right.latestUpdated {
        return left.latestUpdated > right.latestUpdated
      }
      return left.name.localizedCaseInsensitiveCompare(right.name) == .orderedAscending
    }
    return Index(summaries: ordered, itemProjectIDs: itemProjectIDs)
  }

  static func matchingWindows(
    for projectName: String,
    canonicalPath: String?,
    in windows: [WindowItem],
    excludingBundleID: String? = Bundle.main.bundleIdentifier
  ) -> [WindowItem] {
    let trimmedName = projectName.trimmingCharacters(in: .whitespacesAndNewlines)
    let normalizedPath = canonicalPath?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    guard trimmedName.count >= 2 || !normalizedPath.isEmpty else { return [] }

    var seen = Set<UUID>()
    let matched = windows.filter { window in
      guard seen.insert(window.id).inserted else { return false }
      if let excludingBundleID, window.applicationBundleIdentifier == excludingBundleID {
        return false
      }
      let title = window.title.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !title.isEmpty else { return false }
      if !normalizedPath.isEmpty, title.localizedCaseInsensitiveContains(normalizedPath) {
        return true
      }
      if trimmedName.count >= 2, containsWordBoundaryMatch(trimmedName, in: title) {
        return true
      }
      return false
    }
    return matched.sorted { left, right in
      if left.applicationName != right.applicationName {
        return left.applicationName.localizedCaseInsensitiveCompare(right.applicationName)
          == .orderedAscending
      }
      return left.title.localizedCaseInsensitiveCompare(right.title) == .orderedAscending
    }
  }

  private static func containsWordBoundaryMatch(_ needle: String, in haystack: String) -> Bool {
    var searchRange = haystack.startIndex..<haystack.endIndex
    while let range = haystack.range(
      of: needle, options: [.caseInsensitive, .diacriticInsensitive], range: searchRange)
    {
      let beforeOK =
        range.lowerBound == haystack.startIndex
        || !isWordCharacter(haystack[haystack.index(before: range.lowerBound)])
      let afterOK =
        range.upperBound == haystack.endIndex
        || !isWordCharacter(haystack[range.upperBound])
      if beforeOK && afterOK { return true }
      searchRange = range.upperBound..<haystack.endIndex
    }
    return false
  }

  private static func isWordCharacter(_ character: Character) -> Bool {
    character.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) }
  }
}
