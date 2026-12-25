import AppKit
import ApplicationServices
import Carbon
import Foundation

enum AntigravityNavigationResult: Equatable, Sendable {
  case windowRaised
  case sidebarSelected
  case searchSelected
  case searchNeedsConfirmation(query: String, matchCount: Int)
  case fallback(reason: String?)
}

struct AntigravitySearchRow: Equatable, Sendable {
  let title: String
  let subtitles: [String]
  let fullText: String
}

enum AntigravitySearchMatchDecision: Equatable, Sendable {
  case unique(index: Int)
  case ambiguous(count: Int)
  case none
}

struct RelativeAgeRange: Equatable, Sendable {
  let lower: TimeInterval
  let upper: TimeInterval
  let margin: TimeInterval

  func containsStrict(_ age: TimeInterval) -> Bool {
    if lower == upper { return age == lower }
    return age >= lower && age < upper
  }

  func containsTolerant(_ age: TimeInterval) -> Bool {
    age >= lower - margin && age <= upper + margin
  }

  func distance(to age: TimeInterval) -> TimeInterval {
    if containsStrict(age) { return 0 }
    return min(abs(age - lower), abs(age - upper))
  }
}

enum AntigravityNavigator {
  // MARK: - Pure Testable Helpers

  static func parseCascadeIDs(from urlString: String) -> [String] {
    guard let url = URL(string: urlString),
      let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
      let host = url.host?.lowercased(), host == "127.0.0.1" || host == "localhost",
      url.path.hasPrefix("/c/")
    else { return [] }
    let suffix = String(url.path.dropFirst(3))
    guard !suffix.isEmpty else { return [] }
    return suffix.split(separator: "+").map {
      $0.trimmingCharacters(in: .whitespacesAndNewlines)
    }.filter { !$0.isEmpty }
  }

  static func searchQuery(for item: WorkItem) -> String? {
    let trimmed = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, trimmed != "Antigravity 会话" else { return nil }
    return trimmed
  }

  static func parseRelativeAgeRange(_ raw: String) -> RelativeAgeRange? {
    let text = normalized(raw)
    guard !text.isEmpty else { return nil }
    switch text {
    case "now", "just now", "<1m", "刚刚":
      return RelativeAgeRange(lower: 0, upper: 60, margin: 35)
    case "yesterday", "昨天":
      return RelativeAgeRange(lower: 86_400, upper: 172_800, margin: 43_200)
    default:
      break
    }

    guard let regex = try? NSRegularExpression(pattern: #"^(\d+)\s*([a-z\p{Han}]+)$"#) else {
      return nil
    }
    let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)
    guard let match = regex.firstMatch(in: text, range: nsRange),
      let numberRange = Range(match.range(at: 1), in: text),
      let unitRange = Range(match.range(at: 2), in: text),
      let value = UInt64(text[numberRange])
    else {
      return nil
    }

    let n = Double(value)
    let unit = String(text[unitRange])
    switch unit {
    case "s", "sec", "secs", "second", "seconds", "秒", "秒前":
      return RelativeAgeRange(lower: n, upper: n + 1, margin: 30)
    case "m", "min", "mins", "minute", "minutes", "分", "分前", "分钟", "分钟前":
      return RelativeAgeRange(lower: n * 60, upper: (n + 1) * 60, margin: 65)
    case "h", "hr", "hrs", "hour", "hours", "小时", "小时前":
      return RelativeAgeRange(lower: n * 3_600, upper: (n + 1) * 3_600, margin: 1_800)
    case "d", "day", "days", "天", "天前":
      return RelativeAgeRange(lower: n * 86_400, upper: (n + 1) * 86_400, margin: 43_200)
    case "w", "wk", "wks", "week", "weeks", "周", "周前":
      return RelativeAgeRange(lower: n * 604_800, upper: (n + 1) * 604_800, margin: 259_200)
    case "mo", "mon", "mons", "month", "months", "个月", "个月前":
      return RelativeAgeRange(
        lower: n * 2_592_000, upper: (n + 1) * 2_592_000, margin: 1_296_000)
    case "y", "yr", "yrs", "year", "years", "年", "年前":
      return RelativeAgeRange(
        lower: n * 31_536_000, upper: (n + 1) * 31_536_000, margin: 15_552_000)
    default:
      return nil
    }
  }

  private static func trailingRelativeAgeRange(from subtitles: [String]) -> RelativeAgeRange? {
    for subtitle in subtitles.reversed() {
      if let range = parseRelativeAgeRange(subtitle) {
        return range
      }
    }
    return nil
  }

  private static func exactTitleAndProjectMatches(
    rows: [AntigravitySearchRow], targetTitle: String, targetProject: String
  ) -> [(index: Int, remainingSubtitles: [String])] {
    let normalizedTitle = normalized(targetTitle)
    guard !normalizedTitle.isEmpty else { return [] }

    let exactMatches: [(index: Int, remainingSubtitles: [String])] = rows.indices.compactMap { idx in
      let row = rows[idx]
      let hasSplitBoundary = row.title.last?.isWhitespace == true
      if !hasSplitBoundary, normalized(row.title) == normalizedTitle {
        return (idx, row.subtitles)
      }
      // Chromium/React splits highlighted title matches across multiple AXStaticText children.
      let spans = [row.title] + row.subtitles
      var combined = ""
      for end in 0..<spans.count {
        combined += spans[end]
        let candidate = normalized(combined)
        if candidate == normalizedTitle {
          let nextStartsWithWhitespace =
            end + 1 < spans.count && spans[end + 1].first?.isWhitespace == true
          let currentEndsWithWhitespace = spans[end].last?.isWhitespace == true
          if end == spans.count - 1 || (!currentEndsWithWhitespace && !nextStartsWithWhitespace) {
            return (idx, Array(spans.dropFirst(end + 1)))
          }
        }
        if candidate.count > normalizedTitle.count {
          break
        }
      }
      return nil
    }

    guard exactMatches.count > 1 else { return exactMatches }
    let project = normalized(targetProject)
    if !project.isEmpty, project != "antigravity" {
      let narrowed = exactMatches.filter { match in
        match.remainingSubtitles.contains { normalized($0) == project }
      }
      if !narrowed.isEmpty {
        return narrowed
      }
    }
    return exactMatches
  }

  static func decideSearchMatch(
    rows: [AntigravitySearchRow],
    targetTitle: String,
    targetProject: String,
    targetUpdated: Date? = nil,
    now: Date = Date()
  ) -> AntigravitySearchMatchDecision {
    let pool = exactTitleAndProjectMatches(
      rows: rows, targetTitle: targetTitle, targetProject: targetProject)
    if pool.isEmpty {
      return .none
    }
    if pool.count == 1 {
      return .unique(index: pool[0].index)
    }
    if let targetUpdated {
      let age = max(0, now.timeIntervalSince(targetUpdated))
      let strict = pool.filter { match in
        trailingRelativeAgeRange(from: match.remainingSubtitles)?.containsStrict(age) == true
      }
      if strict.count == 1 {
        return .unique(index: strict[0].index)
      }
      if strict.isEmpty {
        let tolerant = pool.filter { match in
          trailingRelativeAgeRange(from: match.remainingSubtitles)?.containsTolerant(age) == true
        }
        if tolerant.count == 1 {
          return .unique(index: tolerant[0].index)
        }
      }
    }
    return .ambiguous(count: pool.count)
  }

  static func prioritizedSearchCandidates(
    rows: [AntigravitySearchRow],
    targetTitle: String,
    targetProject: String,
    targetUpdated: Date? = nil,
    now: Date = Date(),
    targetSiblingRank: Int? = nil
  ) -> [Int] {
    let pool = exactTitleAndProjectMatches(
      rows: rows, targetTitle: targetTitle, targetProject: targetProject)
    guard pool.count > 1 else { return pool.map(\.index) }

    let age = targetUpdated.map { max(0, now.timeIntervalSince($0)) }
    let scored = pool.enumerated().map { position, match -> (
      timeTier: Int, timeDistance: TimeInterval, rankDistance: Int, index: Int
    ) in
      let timeTier: Int
      let timeDistance: TimeInterval
      if let age {
        if let range = trailingRelativeAgeRange(from: match.remainingSubtitles) {
          if range.containsStrict(age) {
            timeTier = 0
            timeDistance = 0
          } else if range.containsTolerant(age) {
            timeTier = 1
            timeDistance = range.distance(to: age)
          } else {
            timeTier = 2
            timeDistance = range.distance(to: age)
          }
        } else {
          timeTier = 2
          timeDistance = .infinity
        }
      } else {
        timeTier = 0
        timeDistance = 0
      }
      let rankDistance = targetSiblingRank.map { abs(position - $0) } ?? position
      return (timeTier, timeDistance, rankDistance, match.index)
    }

    return scored.sorted { lhs, rhs in
      if lhs.timeTier != rhs.timeTier { return lhs.timeTier < rhs.timeTier }
      if lhs.timeDistance != rhs.timeDistance { return lhs.timeDistance < rhs.timeDistance }
      if lhs.rankDistance != rhs.rankDistance { return lhs.rankDistance < rhs.rankDistance }
      return lhs.index < rhs.index
    }.map(\.index)
  }

  static func lookupSiblingRank(
    for item: WorkItem, home: URL = FileManager.default.homeDirectoryForCurrentUser
  ) -> Int? {
    let targetTitle = normalized(item.title)
    guard !targetTitle.isEmpty else { return nil }
    let dbURL = home.appendingPathComponent(".gemini/antigravity/conversation_summaries.db")
    do {
      guard try WorkDatabase.exists(at: dbURL) else { return nil }
      let database: WorkDatabase
      do {
        database = try WorkDatabase(url: dbURL)
      } catch let failure as WorkDatabase.Failure where failure.canRetryWithSnapshot {
        database = try WorkDatabase(snapshotOf: dbURL)
      }

      let hasParents = try !database.rows(
        "SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'conversation_parents'"
      ).isEmpty
      let parentFilter =
        hasParents
        ? "AND NOT EXISTS (SELECT 1 FROM conversation_parents p WHERE p.conversation_id = s.conversation_id AND COALESCE(p.parent_id, '') != '')"
        : ""
      let sql = """
        SELECT s.conversation_id, s.workspace_uris
        FROM conversation_summaries s
        WHERE COALESCE(s.parent_conversation_id, '') = '' AND s.nesting_depth = 0
          AND TRIM(COALESCE(s.conversation_id, '')) != ''
          AND LOWER(TRIM(COALESCE(s.title, ''))) = ?
          \(parentFilter)
        ORDER BY julianday(s.last_modified_time) DESC, s.conversation_id ASC
        """
      let rows = try database.rows(sql, bindings: [targetTitle])
      let targetProject = normalized(item.project)
      let filterByProject = !targetProject.isEmpty && targetProject != "antigravity"
      let targetArchived = isArchivedConversation(id: item.id, home: home)

      var filteredIDs: [String] = []
      filteredIDs.reserveCapacity(rows.count)
      for row in rows {
        guard let id = row["conversation_id"], !id.isEmpty else { continue }
        if filterByProject, normalized(projectName(from: row["workspace_uris"])) != targetProject {
          continue
        }
        if !targetArchived && isArchivedConversation(id: id, home: home) {
          continue
        }
        filteredIDs.append(id)
      }
      return filteredIDs.firstIndex(of: item.id)
    } catch {
      return nil
    }
  }

  private static func projectName(from value: String?) -> String {
    guard let data = value?.data(using: .utf8),
      let uris = try? JSONDecoder().decode([String].self, from: data)
    else { return "Antigravity" }
    for uri in uris {
      if let url = URL(string: uri), url.isFileURL, !url.lastPathComponent.isEmpty,
        url.path != "/"
      {
        return url.lastPathComponent
      }
    }
    return "Antigravity"
  }

  private static func isArchivedConversation(id: String, home: URL) -> Bool {
    guard !id.isEmpty, !id.contains("/"), !id.contains("\\"), id != ".", id != ".." else {
      return false
    }
    let file =
      home
      .appendingPathComponent(".gemini/antigravity/annotations", isDirectory: true)
      .appendingPathComponent("\(id).pbtxt")
    guard let content = try? String(contentsOf: file, encoding: .utf8) else { return false }
    return content.range(of: #"\barchived:\s*true\b"#, options: .regularExpression) != nil
  }

  static func isSearchConversationsButton(description: String, title: String) -> Bool {
    let labels: Set<String> = ["search conversations", "搜索会话", "搜索对话"]
    return labels.contains(normalized(description)) || labels.contains(normalized(title))
  }

  private static func normalized(_ value: String) -> String {
    value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
  }

  // MARK: - Live Navigation

  static func navigate(to item: WorkItem) async -> AntigravityNavigationResult {
    guard AXIsProcessTrusted() else { return .fallback(reason: "未授予辅助功能权限") }
    let runningApp = await MainActor.run {
      NSRunningApplication.runningApplications(
        withBundleIdentifier: WorkSource.antigravity.bundleID
      ).first
    }
    guard let runningApp else { return .fallback(reason: nil) }
    let pid = runningApp.processIdentifier

    return await Task.detached(priority: .userInitiated) {
      let appEl = AXUIElementCreateApplication(pid)
      AXUIElementSetMessagingTimeout(appEl, 0.6)

      guard let windows = axAttr(appEl, kAXWindowsAttribute) as? [AXUIElement], !windows.isEmpty
      else { return .fallback(reason: nil) }

      var windowInfos: [WindowCandidate] = []
      windowInfos.reserveCapacity(windows.count)
      for window in windows {
        AXUIElementSetMessagingTimeout(window, 0.6)
        if let hub = findHubWebArea(in: window) {
          AXUIElementSetMessagingTimeout(hub.element, 0.6)
          windowInfos.append(
            WindowCandidate(element: window, hubWebArea: hub.element, hubURL: hub.url))
        }
      }
      guard !windowInfos.isEmpty else { return .fallback(reason: nil) }

      // Tier 1: Already-open window matching exact conversation ID
      if let matched = windowInfos.first(where: { parseCascadeIDs(from: $0.hubURL).contains(item.id) })
      {
        await activate(runningApp)
        _ = AXUIElementPerformAction(matched.element, kAXRaiseAction as CFString)
        return .windowRaised
      }

      // Select target window for Tier 2 / Tier 3
      let targetWindow = pickTargetWindow(appEl: appEl, candidates: windowInfos)
      let sidebarCandidates =
        [targetWindow] + windowInfos.filter { !CFEqual($0.element, targetWindow.element) }

      // Tier 2: Visible sidebar AXLink exact-ID AXPress across open windows
      for candidate in sidebarCandidates {
        if let link = findSidebarLink(in: candidate.hubWebArea, targetID: item.id) {
          await activate(runningApp)
          _ = AXUIElementPerformAction(candidate.element, kAXRaiseAction as CFString)
          _ = AXUIElementPerformAction(link, kAXPressAction as CFString)
          if waitForCascadeID(item.id, in: candidate.hubWebArea, timeoutMs: 600) {
            return .sidebarSelected
          }
          _ = AXUIElementPerformAction(link, "AXScrollToVisible" as CFString)
          waitMs(100)
          _ = AXUIElementPerformAction(link, kAXPressAction as CFString)
          if waitForCascadeID(item.id, in: candidate.hubWebArea, timeoutMs: 800) {
            return .sidebarSelected
          }
        }
      }

      guard let query = searchQuery(for: item) else { return .fallback(reason: nil) }

      // Tier 3: Search Conversations modal fallback with relative-time + UUID-verified probing
      await activate(runningApp)
      _ = AXUIElementPerformAction(targetWindow.element, kAXRaiseAction as CFString)
      _ = await waitUntilFrontmost(pid: pid, timeoutMs: 250)

      let siblingRank = lookupSiblingRank(for: item)
      let maxProbes = 5
      var triedIndices: Set<Int> = []
      var lastMatchCount = 0
      var exhausted = false

      for attempt in 0..<maxProbes {
        let session = await openAndPopulateSearch(
          query: query, item: item, siblingRank: siblingRank,
          in: targetWindow.hubWebArea, pid: pid)
        switch session {
        case .failed(let reason):
          if attempt == 0 {
            return .fallback(reason: reason)
          }
          return .fallback(reason: reason)
        case .ready(_, let elements, let candidates):
          lastMatchCount = candidates.count
          if candidates.isEmpty {
            return .searchNeedsConfirmation(query: query, matchCount: 0)
          }
          guard let nextIndex = candidates.first(where: { !triedIndices.contains($0) }) else {
            return .searchNeedsConfirmation(query: query, matchCount: candidates.count)
          }
          triedIndices.insert(nextIndex)
          guard nextIndex < elements.count else {
            return .searchNeedsConfirmation(query: query, matchCount: candidates.count)
          }
          let previousIDs = parseCascadeIDs(from: axURL(targetWindow.hubWebArea))
          _ = AXUIElementPerformAction(elements[nextIndex], kAXPressAction as CFString)
          switch waitForSearchNavigation(
            targetID: item.id, previousIDs: previousIDs,
            in: targetWindow.hubWebArea, timeoutMs: 1200)
          {
          case .matchedTarget:
            return .searchSelected
          case .navigatedToOther:
            let hasMoreUntried = candidates.contains { !triedIndices.contains($0) }
            if hasMoreUntried && attempt + 1 < maxProbes {
              continue
            }
            exhausted = true
          case .timedOut:
            if findSearchDialog(in: targetWindow.hubWebArea) != nil {
              return .searchNeedsConfirmation(query: query, matchCount: lastMatchCount)
            }
            return .fallback(reason: nil)
          }
        }
        if exhausted { break }
      }

      if exhausted {
        _ = await openAndPopulateSearch(
          query: query, item: item, siblingRank: siblingRank,
          in: targetWindow.hubWebArea, pid: pid)
      }
      return .searchNeedsConfirmation(query: query, matchCount: lastMatchCount)
    }.value
  }

  private enum SearchSessionResult {
    case ready(rows: [AntigravitySearchRow], elements: [AXUIElement], candidates: [Int])
    case failed(String)
  }

  private enum SearchNavigationOutcome {
    case matchedTarget
    case navigatedToOther
    case timedOut
  }

  private static func openAndPopulateSearch(
    query: String,
    item: WorkItem,
    siblingRank: Int?,
    in hubWebArea: AXUIElement,
    pid: pid_t
  ) async -> SearchSessionResult {
    guard let dialog = await openSearchDialog(in: hubWebArea, pid: pid) else {
      return .failed("未唤起会话搜索弹窗")
    }
    guard let searchBox = findSearchComboBox(in: dialog) else {
      return .failed("未找到会话搜索输入框")
    }

    let normalizedQuery = normalized(query)
    if normalized(axString(searchBox, kAXValueAttribute)) != normalizedQuery {
      var queryEntered = false
      let directErr = AXUIElementSetAttributeValue(
        searchBox, kAXValueAttribute as CFString, query as CFString)
      if directErr == .success {
        waitMs(40)
        queryEntered = normalized(axString(searchBox, kAXValueAttribute)) == normalizedQuery
      }
      if !queryEntered {
        if await waitUntilFrontmost(pid: pid, timeoutMs: 400) {
          _ = AXUIElementSetAttributeValue(
            searchBox, kAXFocusedAttribute as CFString, kCFBooleanTrue)
          waitMs(30)
          if !axString(searchBox, kAXValueAttribute).isEmpty {
            sendKey(CGKeyCode(kVK_ANSI_A), flags: [.maskCommand], targetPID: pid)
            waitMs(30)
            sendKey(CGKeyCode(kVK_Delete), targetPID: pid)
            waitMs(50)
          }
          sendUnicodeText(query, targetPID: pid)
        } else {
          return .failed("未能将 Antigravity 切到前台以输入搜索词")
        }
      }
    }

    // Wait for Antigravity's 150ms debounce and SearchConversations RPC
    let searchStart = nowMs()
    waitMs(280)

    var finalRows: [AntigravitySearchRow] = []
    var finalElements: [AXUIElement] = []
    var finalCandidates: [Int] = []
    var stabilityChecked = false

    while nowMs() - searchStart < 1500 {
      let elapsed = nowMs() - searchStart
      let boxValue = normalized(axString(searchBox, kAXValueAttribute))
      let queryReady = boxValue.contains(normalizedQuery) || elapsed >= 450

      if queryReady {
        let extracted = extractSearchRows(in: dialog)
        let candidates = prioritizedSearchCandidates(
          rows: extracted.rows,
          targetTitle: item.title,
          targetProject: item.project,
          targetUpdated: item.updated,
          now: Date(),
          targetSiblingRank: siblingRank)
        finalRows = extracted.rows
        finalElements = extracted.elements
        finalCandidates = candidates
        if !candidates.isEmpty {
          if !stabilityChecked && elapsed < 420 {
            // Ensure async RPC finished replacing the initial default list
            stabilityChecked = true
            waitMs(140)
            continue
          }
          break
        }
      }
      waitMs(70)
    }

    return .ready(rows: finalRows, elements: finalElements, candidates: finalCandidates)
  }

  private static func waitForSearchNavigation(
    targetID: String, previousIDs: [String], in hubWebArea: AXUIElement, timeoutMs: Int
  ) -> SearchNavigationOutcome {
    let start = nowMs()
    var dialogClosedAt: Double?
    while nowMs() - start < Double(timeoutMs) {
      let elapsed = nowMs() - start
      let currentIDs = parseCascadeIDs(from: axURL(hubWebArea))
      if currentIDs.contains(targetID) {
        return .matchedTarget
      }
      if !currentIDs.isEmpty && currentIDs != previousIDs {
        return .navigatedToOther
      }
      if elapsed >= 200, findSearchDialog(in: hubWebArea) == nil {
        if let closedAt = dialogClosedAt {
          if elapsed - closedAt >= 380 {
            return .navigatedToOther
          }
        } else {
          dialogClosedAt = elapsed
        }
      }
      waitMs(40)
    }
    return .timedOut
  }

  // MARK: - AX Tree Traversal

  private static func activate(_ app: NSRunningApplication) async {
    await MainActor.run {
      _ = app.activate(options: [.activateAllWindows])
    }
  }

  private static func waitUntilFrontmost(pid: pid_t, timeoutMs: Int) async -> Bool {
    let start = nowMs()
    while nowMs() - start < Double(timeoutMs) {
      let isFront = await MainActor.run {
        NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
      }
      if isFront { return true }
      waitMs(25)
    }
    return await MainActor.run {
      NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
    }
  }

  private static func pickTargetWindow(
    appEl: AXUIElement, candidates: [WindowCandidate]
  ) -> WindowCandidate {
    if let focused = axAttr(appEl, kAXFocusedWindowAttribute),
      CFGetTypeID(focused) == AXUIElementGetTypeID()
    {
      let focusedEl = unsafeBitCast(focused, to: AXUIElement.self)
      if let match = candidates.first(where: { CFEqual($0.element, focusedEl) }) {
        return match
      }
    }
    if let main = candidates.first(where: { axBool($0.element, kAXMainAttribute) }) {
      return main
    }
    return candidates[0]
  }

  private struct WindowCandidate {
    let element: AXUIElement
    let hubWebArea: AXUIElement
    let hubURL: String
  }

  private static func axAttr(_ el: AXUIElement, _ name: String) -> AnyObject? {
    var val: AnyObject?
    if AXUIElementCopyAttributeValue(el, name as CFString, &val) == .success { return val }
    return nil
  }

  private static func axString(_ el: AXUIElement, _ name: String) -> String {
    (axAttr(el, name) as? String) ?? ""
  }

  private static func axBool(_ el: AXUIElement, _ name: String) -> Bool {
    (axAttr(el, name) as? Bool) ?? false
  }

  private static func axURL(_ el: AXUIElement) -> String {
    (axAttr(el, "AXURL") as? URL)?.absoluteString ?? ""
  }

  private static func axChildren(_ el: AXUIElement) -> [AXUIElement] {
    (axAttr(el, kAXChildrenAttribute) as? [AXUIElement]) ?? []
  }

  private static func axActions(_ el: AXUIElement) -> [String] {
    var names: CFArray?
    if AXUIElementCopyActionNames(el, &names) == .success, let arr = names as? [String] {
      return arr
    }
    return []
  }

  private static func findHubWebArea(
    in window: AXUIElement, maxDepth: Int = 14
  ) -> (element: AXUIElement, url: String)? {
    var queue: [(AXUIElement, Int)] = [(window, 0)]
    var idx = 0
    while idx < queue.count && idx < 1200 {
      let (el, depth) = queue[idx]
      idx += 1
      if axString(el, kAXRoleAttribute) == "AXWebArea" {
        let url = axURL(el)
        if let parsed = URL(string: url),
          let host = parsed.host?.lowercased(), host == "127.0.0.1" || host == "localhost"
        {
          return (el, url)
        }
      }
      if depth < maxDepth {
        for child in axChildren(el) {
          queue.append((child, depth + 1))
        }
      }
    }
    return nil
  }

  private static func findSidebarLink(
    in hubWebArea: AXUIElement, targetID: String, maxDepth: Int = 26, maxVisited: Int = 8000
  ) -> AXUIElement? {
    var stack: [(AXUIElement, Int)] = [(hubWebArea, 0)]
    var visited = 0
    var splitMatch: AXUIElement?
    while let (el, depth) = stack.popLast(), visited < maxVisited {
      visited += 1
      if axString(el, kAXRoleAttribute) == "AXLink" {
        let ids = parseCascadeIDs(from: axURL(el))
        if ids == [targetID] {
          return el
        }
        if splitMatch == nil, ids.contains(targetID) {
          splitMatch = el
        }
      }
      if depth < maxDepth {
        let children = axChildren(el)
        for child in children.reversed() {
          stack.append((child, depth + 1))
        }
      }
    }
    return splitMatch
  }

  private static func findSearchButton(
    in hubWebArea: AXUIElement, maxDepth: Int = 20, maxVisited: Int = 4000
  ) -> AXUIElement? {
    var queue: [(AXUIElement, Int)] = [(hubWebArea, 0)]
    var idx = 0
    while idx < queue.count && idx < maxVisited {
      let (el, depth) = queue[idx]
      idx += 1
      if axString(el, kAXRoleAttribute) == "AXButton",
        isSearchConversationsButton(
          description: axString(el, kAXDescriptionAttribute),
          title: axString(el, kAXTitleAttribute))
      {
        return el
      }
      if depth < maxDepth {
        for child in axChildren(el) {
          queue.append((child, depth + 1))
        }
      }
    }
    return nil
  }

  private static func findSearchDialog(
    in hubWebArea: AXUIElement, maxDepth: Int = 18, maxVisited: Int = 5000
  ) -> AXUIElement? {
    var queue: [(AXUIElement, Int)] = [(hubWebArea, 0)]
    var idx = 0
    while idx < queue.count && idx < maxVisited {
      let (el, depth) = queue[idx]
      idx += 1
      if axString(el, kAXRoleAttribute) == "AXGroup",
        axString(el, kAXSubroleAttribute) == "AXApplicationDialog",
        findSearchComboBox(in: el) != nil,
        findFirstElement(in: el, role: "AXList", maxDepth: 6) != nil
      {
        return el
      }
      if depth < maxDepth {
        for child in axChildren(el) {
          queue.append((child, depth + 1))
        }
      }
    }
    return nil
  }

  private static func findFirstElement(
    in root: AXUIElement, role targetRole: String, maxDepth: Int
  ) -> AXUIElement? {
    var queue: [(AXUIElement, Int)] = [(root, 0)]
    var idx = 0
    while idx < queue.count && idx < 600 {
      let (el, depth) = queue[idx]
      idx += 1
      if axString(el, kAXRoleAttribute) == targetRole {
        return el
      }
      if depth < maxDepth {
        for child in axChildren(el) {
          queue.append((child, depth + 1))
        }
      }
    }
    return nil
  }

  private static func findSearchComboBox(in dialog: AXUIElement) -> AXUIElement? {
    var comboBoxes: [AXUIElement] = []
    var queue: [(AXUIElement, Int)] = [(dialog, 0)]
    var idx = 0
    while idx < queue.count && idx < 400 {
      let (el, depth) = queue[idx]
      idx += 1
      if axString(el, kAXRoleAttribute) == "AXComboBox" {
        if !axString(el, kAXPlaceholderValueAttribute).isEmpty {
          return el
        }
        comboBoxes.append(el)
      }
      if depth < 6 {
        for child in axChildren(el) {
          queue.append((child, depth + 1))
        }
      }
    }
    return comboBoxes.count >= 2 ? comboBoxes[1] : comboBoxes.first
  }

  private static func openSearchDialog(in hubWebArea: AXUIElement, pid: pid_t) async -> AXUIElement? {
    if let button = findSearchButton(in: hubWebArea) {
      _ = AXUIElementPerformAction(button, kAXPressAction as CFString)
      if let dialog = waitForSearchDialog(in: hubWebArea, timeoutMs: 600) {
        return dialog
      }
    }
    _ = await waitUntilFrontmost(pid: pid, timeoutMs: 350)
    sendKey(CGKeyCode(kVK_ANSI_K), flags: [.maskCommand], targetPID: pid)
    return waitForSearchDialog(in: hubWebArea, timeoutMs: 650)
  }

  private static func waitForSearchDialog(
    in hubWebArea: AXUIElement, timeoutMs: Int
  ) -> AXUIElement? {
    let start = nowMs()
    while nowMs() - start < Double(timeoutMs) {
      if let dialog = findSearchDialog(in: hubWebArea) {
        return dialog
      }
      waitMs(40)
    }
    return nil
  }

  private static func extractSearchRows(
    in dialog: AXUIElement
  ) -> (rows: [AntigravitySearchRow], elements: [AXUIElement]) {
    guard let list = findFirstElement(in: dialog, role: "AXList", maxDepth: 6) else {
      return ([], [])
    }
    var candidates: [AXUIElement] = []
    for child in axChildren(list) {
      let role = axString(child, kAXRoleAttribute)
      if role == "AXGroup" {
        candidates.append(contentsOf: axChildren(child))
      } else {
        candidates.append(child)
      }
    }

    var rows: [AntigravitySearchRow] = []
    var elements: [AXUIElement] = []
    for node in candidates {
      guard axString(node, kAXRoleAttribute) == "AXStaticText",
        axActions(node).contains("AXPress")
      else { continue }
      let fullText = axString(node, kAXValueAttribute).trimmingCharacters(in: .whitespacesAndNewlines)
      let childTexts = axChildren(node).compactMap { child -> String? in
        guard axString(child, kAXRoleAttribute) == "AXStaticText" else { return nil }
        let value = axString(child, kAXValueAttribute).trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
      }
      let row: AntigravitySearchRow
      if let first = childTexts.first {
        row = AntigravitySearchRow(
          title: first,
          subtitles: Array(childTexts.dropFirst()),
          fullText: fullText.isEmpty ? childTexts.joined(separator: " ") : fullText)
      } else if !fullText.isEmpty {
        row = AntigravitySearchRow(title: fullText, subtitles: [], fullText: fullText)
      } else {
        continue
      }
      rows.append(row)
      elements.append(node)
    }
    return (rows, elements)
  }

  private static func waitForCascadeID(
    _ targetID: String, in hubWebArea: AXUIElement, timeoutMs: Int
  ) -> Bool {
    let start = nowMs()
    while nowMs() - start < Double(timeoutMs) {
      if parseCascadeIDs(from: axURL(hubWebArea)).contains(targetID) {
        return true
      }
      waitMs(40)
    }
    return false
  }

  // MARK: - Keyboard Injection

  private static func sendKey(
    _ keyCode: CGKeyCode, flags: CGEventFlags = [], targetPID: pid_t
  ) {
    let source = CGEventSource(stateID: .hidSystemState)
    let down = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true)
    let up = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false)
    down?.flags = flags
    up?.flags = flags
    down?.postToPid(targetPID)
    waitMs(15)
    up?.postToPid(targetPID)
  }

  private static func sendUnicodeText(_ text: String, targetPID: pid_t) {
    let source = CGEventSource(stateID: .hidSystemState)
    let units = Array(text.utf16)
    var offset = 0
    while offset < units.count {
      let end = min(offset + 12, units.count)
      var chunk = Array(units[offset..<end])
      let down = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true)
      let up = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false)
      down?.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: &chunk)
      up?.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: &chunk)
      down?.postToPid(targetPID)
      waitMs(12)
      up?.postToPid(targetPID)
      waitMs(12)
      offset = end
    }
  }

  private static func nowMs() -> Double {
    Double(DispatchTime.now().uptimeNanoseconds) / 1_000_000.0
  }

  private static func waitMs(_ ms: Int) {
    Thread.sleep(forTimeInterval: Double(ms) / 1000.0)
  }
}
