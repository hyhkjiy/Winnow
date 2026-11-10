import Combine
import Foundation

enum WindowSearchPhase: Equatable {
  case idle
  case loading
  case loaded
  case accessibilityPermissionRequired
  case failed
}

enum WindowSearchContentState: Equatable {
  case idle
  case loading
  case results
  case emptyWindows
  case noMatches
  case accessibilityPermissionRequired
  case failed
}

enum WindowSearchNodeID: Hashable {
  case application(String)
  case window(UUID)
  case browserWindow(String)
  case tab(String)
}

final class WindowSearchNode: NSObject {
  enum Kind {
    case application
    case window
    case tab
  }

  let id: WindowSearchNodeID
  let kind: Kind
  let displayTitle: String
  let window: WindowItem?
  let tab: BrowserTab?
  let breadcrumb: String?
  let children: [WindowSearchNode]

  init(
    id: WindowSearchNodeID,
    kind: Kind,
    displayTitle: String,
    window: WindowItem? = nil,
    tab: BrowserTab? = nil,
    breadcrumb: String? = nil,
    children: [WindowSearchNode] = []
  ) {
    self.id = id
    self.kind = kind
    self.displayTitle = displayTitle
    self.window = window
    self.tab = tab
    self.breadcrumb = breadcrumb
    self.children = children
  }

  var isApplication: Bool {
    kind == .application
  }

  var isExpandable: Bool { !children.isEmpty }

  var descendants: [WindowSearchNode] {
    children.flatMap { [$0] + $0.descendants }
  }

  var activationWindow: WindowItem? {
    guard kind != .tab else { return nil }
    return window ?? children.compactMap(\.activationWindow).first
  }
}

struct WindowSearchTransliteration {
  let joined: String
  let initials: String
}

final class WindowSearchTransliterationCache {
  let capacity: Int
  private(set) var computationCount = 0
  private var values: [String: WindowSearchTransliteration] = [:]
  private var insertionOrder: [String?]
  private var nextInsertionIndex = 0

  init(capacity: Int) {
    precondition(capacity > 0)
    self.capacity = capacity
    insertionOrder = Array(repeating: nil, count: capacity)
  }

  var count: Int {
    values.count
  }

  func transliteration(for value: String) -> WindowSearchTransliteration {
    if let cached = values[value] {
      return cached
    }

    let latin = NSMutableString(string: value)
    CFStringTransform(latin, nil, kCFStringTransformToLatin, false)
    CFStringTransform(latin, nil, kCFStringTransformStripCombiningMarks, false)
    let components = String(latin)
      .lowercased()
      .split { !$0.isLetter && !$0.isNumber }
    let result = WindowSearchTransliteration(
      joined: components.joined(),
      initials: components.compactMap(\.first).map(String.init).joined()
    )

    if let evicted = insertionOrder[nextInsertionIndex] {
      values.removeValue(forKey: evicted)
    }
    insertionOrder[nextInsertionIndex] = value
    nextInsertionIndex = (nextInsertionIndex + 1) % capacity
    values[value] = result
    computationCount += 1
    return result
  }
}

@MainActor
final class SearchSession: ObservableObject {
  @Published private(set) var query = ""
  @Published private(set) var allWindows: [WindowItem] = []
  @Published private(set) var allTabs: [BrowserTab] = []
  @Published private(set) var unavailableBrowsers: [String] = []
  @Published private(set) var unavailableApplicationCount = 0
  @Published private(set) var phase: WindowSearchPhase = .idle
  @Published private(set) var entries: [WindowSearchNode] = []
  @Published private(set) var selectedNodeID: WindowSearchNodeID?
  @Published private(set) var collapsedApplicationIDs: Set<WindowSearchNodeID> = []
  let transliterationCache: WindowSearchTransliterationCache

  init(transliterationCacheCapacity: Int = 4_096) {
    transliterationCache = WindowSearchTransliterationCache(
      capacity: transliterationCacheCapacity
    )
  }

  var filteredWindows: [WindowItem] {
    WindowFilter.filter(
      allWindows,
      query: query,
      transliterationCache: transliterationCache
    )
  }

  var visibleNodes: [WindowSearchNode] {
    func flatten(_ node: WindowSearchNode) -> [WindowSearchNode] {
      [node] + (isExpanded(node) ? node.children.flatMap(flatten) : [])
    }
    return entries.flatMap(flatten)
  }

  var visibleWindows: [WindowItem] {
    allNodes.compactMap(\.window)
  }

  var selectedNode: WindowSearchNode? {
    guard let selectedNodeID else {
      return nil
    }
    return allNodes.first { $0.id == selectedNodeID }
  }

  var selectedWindowID: UUID? {
    selectedWindow?.id
  }

  var selectedWindow: WindowItem? {
    selectedNode?.activationWindow
  }

  var contentState: WindowSearchContentState {
    switch phase {
    case .idle:
      return .idle
    case .loading:
      return .loading
    case .accessibilityPermissionRequired:
      return .accessibilityPermissionRequired
    case .failed:
      return .failed
    case .loaded:
      if allWindows.isEmpty && allTabs.isEmpty {
        if unavailableApplicationCount > 0 { return .failed }
        return .emptyWindows
      }
      return entries.isEmpty ? .noMatches : .results
    }
  }

  func beginLoading(preservingResults: Bool = false) {
    if preservingResults, phase == .loaded, !entries.isEmpty {
      return
    }
    phase = .loading
    allWindows = []
    entries = []
    selectedNodeID = nil
    collapsedApplicationIDs = []
  }

  func replaceWindows(with windows: [WindowItem], unavailableApplicationCount: Int = 0) {
    let previousVisibleNodes = visibleNodes
    self.unavailableApplicationCount = unavailableApplicationCount
    allWindows = windows
    phase = .loaded
    rebuildEntries(previousVisibleNodes: previousVisibleNodes)
  }

  func replaceTabs(with tabs: [BrowserTab], unavailableBrowsers: [String] = []) {
    let previousVisibleNodes = visibleNodes
    allTabs = tabs
    self.unavailableBrowsers = unavailableBrowsers
    rebuildEntries(previousVisibleNodes: previousVisibleNodes)
  }

  func requireAccessibilityPermission() {
    unavailableApplicationCount = 0
    phase = .accessibilityPermissionRequired
    allWindows = []
    allTabs = []
    unavailableBrowsers = []
    entries = []
    selectedNodeID = nil
    collapsedApplicationIDs = []
  }

  func failDiscovery() {
    unavailableApplicationCount = 0
    phase = .failed
    allWindows = []
    allTabs = []
    unavailableBrowsers = []
    entries = []
    selectedNodeID = nil
    collapsedApplicationIDs = []
  }

  func updateQuery(_ query: String) {
    guard self.query != query else {
      return
    }
    self.query = query
    rebuildEntries()
  }

  func selectNode(id: WindowSearchNodeID?) {
    guard selectedNodeID != id else {
      return
    }
    guard let id else {
      selectedNodeID = nil
      return
    }
    guard visibleNodes.contains(where: { $0.id == id }) else {
      return
    }
    selectedNodeID = id
  }

  func selectWindow(id: UUID?) {
    guard let id else {
      selectedNodeID = nil
      return
    }
    guard
      let node = visibleNodes.first(where: { $0.window?.id == id })
    else {
      return
    }
    selectedNodeID = node.id
  }

  func moveSelection(by offset: Int) {
    let nodes = visibleNodes
    guard !nodes.isEmpty, offset != 0 else {
      selectedNodeID = nil
      return
    }

    guard
      let selectedNodeID,
      let currentIndex = nodes.firstIndex(
        where: { $0.id == selectedNodeID }
      )
    else {
      self.selectedNodeID =
        offset > 0 ? nodes.first?.id : nodes.last?.id
      return
    }

    let nextIndex =
      (currentIndex + offset % nodes.count + nodes.count)
      % nodes.count
    self.selectedNodeID = nodes[nextIndex].id
  }

  func isExpanded(_ node: WindowSearchNode) -> Bool {
    node.isExpandable && !collapsedApplicationIDs.contains(node.id)
  }

  func navigateHierarchy(direction: Int) {
    guard direction != 0, let selectedNode else { return }
    if direction > 0, selectedNode.isExpandable {
      setExpanded(nodeID: selectedNode.id, expanded: true)
    } else if direction < 0 {
      if isExpanded(selectedNode) {
        setExpanded(nodeID: selectedNode.id, expanded: false)
      } else if let parent = parentNode(of: selectedNode.id) {
        setExpanded(nodeID: parent.id, expanded: false)
      }
    }
  }

  // Retained for existing callers; expansion now applies to every hierarchy level.
  func setApplicationExpanded(nodeID: WindowSearchNodeID, expanded: Bool) {
    setExpanded(nodeID: nodeID, expanded: expanded)
  }

  func setExpanded(nodeID: WindowSearchNodeID, expanded: Bool) {
    guard let node = allNodes.first(where: { $0.id == nodeID }), node.isExpandable else { return }
    if expanded {
      guard collapsedApplicationIDs.contains(nodeID) else { return }
      collapsedApplicationIDs = collapsedApplicationIDs.subtracting([nodeID])
    } else {
      guard !collapsedApplicationIDs.contains(nodeID) else { return }
      collapsedApplicationIDs = collapsedApplicationIDs.union([nodeID])
      if node.descendants.contains(where: { $0.id == selectedNodeID }) {
        selectedNodeID = node.id
      }
    }
  }

  func parentNode(of nodeID: WindowSearchNodeID) -> WindowSearchNode? {
    allNodes.first { $0.children.contains(where: { $0.id == nodeID }) }
  }

  func parentApplication(of nodeID: WindowSearchNodeID) -> WindowSearchNode? {
    var node = parentNode(of: nodeID)
    while let current = node {
      if current.isApplication { return current }
      node = parentNode(of: current.id)
    }
    return nil
  }

  func reset() {
    unavailableApplicationCount = 0
    query = ""
    phase = .idle
    allWindows = []
    allTabs = []
    unavailableBrowsers = []
    entries = []
    selectedNodeID = nil
    collapsedApplicationIDs = []
  }

  private func rebuildEntries(previousVisibleNodes: [WindowSearchNode]? = nil) {
    let previousSelection = selectedNode
    entries = makeEntries()

    let applicationIdentifiers = Set(
      allNodes.filter(\.isExpandable).map(\.id)
    )
    let retainedCollapsedApplicationIDs =
      collapsedApplicationIDs.intersection(applicationIdentifiers)
    if retainedCollapsedApplicationIDs != collapsedApplicationIDs {
      collapsedApplicationIDs = retainedCollapsedApplicationIDs
    }

    let visibleIdentifiers = Set(visibleNodes.map(\.id))
    if let selectedNodeID,
      visibleIdentifiers.contains(selectedNodeID)
    {
      return
    }
    if let previousVisibleNodes, let previousSelection,
      let selectedIndex = previousVisibleNodes.firstIndex(where: { $0.id == previousSelection.id })
    {
      let candidates =
        previousSelection.descendants
        + Array(previousVisibleNodes.dropFirst(selectedIndex + 1))
        + Array(previousVisibleNodes.prefix(selectedIndex).reversed())
      if let survivor = candidates.first(where: { visibleIdentifiers.contains($0.id) }) {
        selectedNodeID = survivor.id
        return
      }
    }
    selectedNodeID = visibleNodes.first?.id
  }

  private var allNodes: [WindowSearchNode] {
    entries.flatMap { [$0] + $0.descendants }
  }

  private func makeEntries() -> [WindowSearchNode] {
    let normalizedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
    let isSearching = !normalizedQuery.isEmpty
    let tabsByBrowser = Dictionary(grouping: allTabs, by: \.browserBundleIdentifier)
    var consumedBrowsers = Set<String>()
    var nodes = WindowMenuGrouping.groups(for: filteredWindows).map { group in
      let browserID = group.windows.first?.applicationBundleIdentifier
      if !isSearching, let browserID, let tabs = tabsByBrowser[browserID] {
        consumedBrowsers.insert(browserID)
        return browserApplicationNode(
          browserID: browserID, name: group.applicationName,
          windows: group.windows, tabs: tabs)
      }
      if group.windows.count == 1, let window = group.windows.first {
        let title =
          window.applicationName.localizedCaseInsensitiveCompare(window.title) == .orderedSame
          ? window.applicationName : "\(window.applicationName) — \(window.title)"
        return WindowSearchNode(
          id: .window(window.id), kind: .window, displayTitle: title, window: window)
      }
      return WindowSearchNode(
        id: .application(Self.applicationIdentifier(for: group)), kind: .application,
        displayTitle: "\(group.applicationName) (\(group.windows.count))",
        children: group.windows.map { windowNode($0) })
    }
    if isSearching {
      nodes += allTabs.filter { tab in
        WindowFilter.matches(
          tab.title, query: normalizedQuery, lowercaseQuery: normalizedQuery.lowercased(),
          transliterationCache: transliterationCache)
          || tab.url.localizedCaseInsensitiveContains(
            normalizedQuery)
      }.map { tabNode($0, showsBreadcrumb: true) }
    } else {
      for browserID in tabsByBrowser.keys.sorted() where !consumedBrowsers.contains(browserID) {
        guard let tabs = tabsByBrowser[browserID], let first = tabs.first else { continue }
        nodes.append(
          browserApplicationNode(
            browserID: browserID, name: first.browserName,
            windows: [], tabs: tabs))
      }
    }
    return nodes
  }

  private func windowNode(_ window: WindowItem, tabs: [BrowserTab] = []) -> WindowSearchNode {
    WindowSearchNode(
      id: .window(window.id), kind: .window, displayTitle: window.title,
      window: window, children: tabs.sorted { $0.index < $1.index }.map { tabNode($0) })
  }

  private func tabNode(_ tab: BrowserTab, showsBreadcrumb: Bool = false) -> WindowSearchNode {
    WindowSearchNode(
      id: .tab(tab.id), kind: .tab,
      displayTitle: tab.title.isEmpty ? tab.url : tab.title, tab: tab,
      breadcrumb: showsBreadcrumb ? "\(tab.browserName) › \(tab.windowTitle)" : nil)
  }

  private func browserApplicationNode(
    browserID: String, name: String,
    windows: [WindowItem], tabs: [BrowserTab]
  ) -> WindowSearchNode {
    let groups = Dictionary(grouping: tabs, by: \.windowIdentifier)
    var assigned: [UUID: [BrowserTab]] = [:]
    var unmatched: [WindowSearchNode] = []
    for identifier in groups.keys.sorted() {
      guard let group = groups[identifier], let first = group.first else { continue }
      // Scripting IDs and WindowServer IDs belong to different identity domains. Only a
      // unique title-and-frame match can attach tabs to an independently discovered window.
      let candidates = windows.filter { window in
        Self.browserWindowMatches(window, tab: first)
      }
      if candidates.count == 1, let candidate = candidates.first,
        assigned[candidate.id] == nil
      {
        // Every scripting window matching the AX candidate must be considered: two
        // frames can each be close to the candidate without being close to each other.
        let competingGroups = groups.values.filter { other in
          guard let other = other.first else { return false }
          return Self.browserWindowMatches(candidate, tab: other)
        }
        if competingGroups.count == 1 {
          assigned[candidate.id] = group
          continue
        }
      }
      unmatched.append(
        WindowSearchNode(
          id: .browserWindow("\(browserID):\(identifier)"),
          kind: .window,
          displayTitle: first.windowTitle.isEmpty ? "Browser window" : first.windowTitle,
          children: group.sorted { $0.index < $1.index }.map { tabNode($0) }))
    }
    return WindowSearchNode(
      id: .application("bundle:\(browserID)|name:\(name)"),
      kind: .application, displayTitle: name,
      children: windows.map { windowNode($0, tabs: assigned[$0.id] ?? []) } + unmatched)
  }

  private static func browserWindowMatches(_ window: WindowItem, tab: BrowserTab) -> Bool {
    guard window.applicationBundleIdentifier == tab.browserBundleIdentifier,
      tab.processIdentifier == nil || tab.processIdentifier == window.processIdentifier,
      framesMatch(window.frame, tab.windowFrame)
    else { return false }
    if window.title == tab.windowTitle { return true }
    // Chrome's AX title includes the browser/profile decoration, while its scripting
    // window name is the page title. Preserve the full page title: it may itself
    // contain " - Google Chrome". Never apply this normalization to other browsers.
    guard tab.browserBundleIdentifier == "com.google.Chrome", !tab.windowTitle.isEmpty else {
      return false
    }
    let decoratedTitle = tab.windowTitle + " - Google Chrome"
    return window.title == decoratedTitle || window.title.hasPrefix(decoratedTitle + " - ")
  }

  private static func framesMatch(_ lhs: CGRect?, _ rhs: CGRect?) -> Bool {
    guard let lhs, let rhs else { return false }
    return abs(lhs.minX - rhs.minX) <= 4 && abs(lhs.minY - rhs.minY) <= 4
      && abs(lhs.width - rhs.width) <= 4 && abs(lhs.height - rhs.height) <= 4
  }

  private static func applicationIdentifier(
    for group: WindowApplicationGroup
  ) -> String {
    guard let firstWindow = group.windows.first else {
      return "name:\(group.applicationName)"
    }
    if let bundleIdentifier = firstWindow.applicationBundleIdentifier {
      return "bundle:\(bundleIdentifier)|name:\(group.applicationName)"
    }
    return
      "pid:\(firstWindow.processIdentifier)|name:\(group.applicationName)"
  }
}

enum WindowFilter {
  static func filter(_ windows: [WindowItem], query: String) -> [WindowItem] {
    filter(
      windows,
      query: query,
      transliterationCache: WindowSearchTransliterationCache(
        capacity: max(1, windows.count * 2)
      )
    )
  }

  static func filter(
    _ windows: [WindowItem],
    query: String,
    transliterationCache: WindowSearchTransliterationCache
  ) -> [WindowItem] {
    let normalizedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !normalizedQuery.isEmpty else {
      return windows
    }
    let lowercaseQuery = normalizedQuery.lowercased()

    return windows.filter { window in
      matches(
        window.applicationName,
        query: normalizedQuery,
        lowercaseQuery: lowercaseQuery,
        transliterationCache: transliterationCache
      )
        || matches(
          window.title,
          query: normalizedQuery,
          lowercaseQuery: lowercaseQuery,
          transliterationCache: transliterationCache
        )
    }
  }

  static func matches(
    _ value: String,
    query: String,
    lowercaseQuery: String,
    transliterationCache: WindowSearchTransliterationCache
  ) -> Bool {
    if value.localizedCaseInsensitiveContains(query) {
      return true
    }

    let transliteration = transliterationCache.transliteration(for: value)
    return transliteration.joined.contains(lowercaseQuery)
      || transliteration.initials.contains(lowercaseQuery)
  }
}
