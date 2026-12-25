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

  static func decideSearchMatch(
    rows: [AntigravitySearchRow], targetTitle: String, targetProject: String
  ) -> AntigravitySearchMatchDecision {
    let normalizedTitle = normalized(targetTitle)
    guard !normalizedTitle.isEmpty else { return .none }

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

    if exactMatches.isEmpty {
      return .none
    }
    if exactMatches.count == 1 {
      return .unique(index: exactMatches[0].index)
    }
    let project = normalized(targetProject)
    if !project.isEmpty, project != "antigravity" {
      let narrowed = exactMatches.filter { match in
        match.remainingSubtitles.contains { normalized($0) == project }
      }
      if narrowed.count == 1 {
        return .unique(index: narrowed[0].index)
      }
      if narrowed.count > 1 {
        return .ambiguous(count: narrowed.count)
      }
    }
    return .ambiguous(count: exactMatches.count)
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

      // Tier 3: Search Conversations modal fallback
      await activate(runningApp)
      _ = AXUIElementPerformAction(targetWindow.element, kAXRaiseAction as CFString)
      _ = await waitUntilFrontmost(pid: pid, timeoutMs: 250)

      guard let dialog = await openSearchDialog(in: targetWindow.hubWebArea, pid: pid) else {
        return .fallback(reason: "未唤起会话搜索弹窗")
      }
      guard let searchBox = findSearchComboBox(in: dialog) else {
        return .fallback(reason: "未找到会话搜索输入框")
      }

      let normalizedQuery = normalized(query)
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
          return .fallback(reason: "未能将 Antigravity 切到前台以输入搜索词")
        }
      }

      // Wait for Antigravity's 150ms debounce and SearchConversations RPC
      let searchStart = nowMs()
      waitMs(280)

      var finalDecision: AntigravitySearchMatchDecision = .none
      var finalElements: [AXUIElement] = []
      var stabilityChecked = false

      while nowMs() - searchStart < 1500 {
        let elapsed = nowMs() - searchStart
        let boxValue = normalized(axString(searchBox, kAXValueAttribute))
        let queryReady = boxValue.contains(normalizedQuery) || elapsed >= 450

        if queryReady {
          let extracted = extractSearchRows(in: dialog)
          let decision = decideSearchMatch(
            rows: extracted.rows, targetTitle: item.title, targetProject: item.project)
          finalDecision = decision
          finalElements = extracted.elements
          if decision != .none {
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

      switch finalDecision {
      case .unique(let idx):
        guard idx < finalElements.count else {
          return .searchNeedsConfirmation(query: query, matchCount: 1)
        }
        _ = AXUIElementPerformAction(finalElements[idx], kAXPressAction as CFString)
        if waitForCascadeID(item.id, in: targetWindow.hubWebArea, timeoutMs: 1200) {
          return .searchSelected
        }
        if findSearchDialog(in: targetWindow.hubWebArea) != nil {
          return .searchNeedsConfirmation(query: query, matchCount: 1)
        }
        return .fallback(reason: nil)
      case .ambiguous(let count):
        return .searchNeedsConfirmation(query: query, matchCount: count)
      case .none:
        return .searchNeedsConfirmation(query: query, matchCount: 0)
      }
    }.value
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
