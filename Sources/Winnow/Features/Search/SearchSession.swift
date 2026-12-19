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
  case site(String)
  case link(String)
  case work(String)
  case modeSwitch(LauncherMode)
  case section(String)
}

enum LauncherMode: String, CaseIterable, Equatable, Sendable {
  case switcher
  case workCenter

  var label: String {
    switch self {
    case .switcher: "切换"
    case .workCenter: "工作"
    }
  }
}

final class WindowSearchNode: NSObject {
  enum Kind {
    case application
    case window
    case tab
    case site
    case link
    case work
    case modeSwitch
    case section
  }

  let id: WindowSearchNodeID
  let kind: Kind
  let displayTitle: String
  let window: WindowItem?
  let tab: BrowserTab?
  let site: SiteItem?
  let linkURL: URL?
  let work: WorkItem?
  let targetMode: LauncherMode?
  let breadcrumb: String?
  let children: [WindowSearchNode]

  init(
    id: WindowSearchNodeID,
    kind: Kind,
    displayTitle: String,
    window: WindowItem? = nil,
    tab: BrowserTab? = nil,
    site: SiteItem? = nil,
    linkURL: URL? = nil,
    work: WorkItem? = nil,
    targetMode: LauncherMode? = nil,
    breadcrumb: String? = nil,
    children: [WindowSearchNode] = []
  ) {
    self.id = id
    self.kind = kind
    self.displayTitle = displayTitle
    self.window = window
    self.tab = tab
    self.site = site
    self.linkURL = linkURL
    self.work = work
    self.targetMode = targetMode
    self.breadcrumb = breadcrumb
    self.children = children
  }

  var isApplication: Bool {
    kind == .application
  }

  var isSection: Bool {
    kind == .section
  }

  var isSelectable: Bool {
    !isSection
  }

  var isExpandable: Bool { !children.isEmpty }

  var descendants: [WindowSearchNode] {
    children.flatMap { [$0] + $0.descendants }
  }

  var activationWindow: WindowItem? {
    guard kind != .tab, kind != .site, kind != .link, kind != .section, kind != .modeSwitch else {
      return nil
    }
    return window ?? children.compactMap(\.activationWindow).first
  }

  /// 内容级比较（含子树）。节点每次重建都是新对象，NSObject 的引用比较永远不等；
  /// 渲染层用它判断结果是否真的变化，避免无意义的整表 reload。
  /// `WindowItem ==` 不比较 AX 引用，这里额外比较引用的身份令牌，保证激活目标一致。
  func hasSameContent(as other: WindowSearchNode) -> Bool {
    guard id == other.id, kind == other.kind, displayTitle == other.displayTitle,
      window == other.window,
      window?.accessibilityReference?.identityToken
        == other.window?.accessibilityReference?.identityToken,
      tab == other.tab, site == other.site, linkURL == other.linkURL, work == other.work,
      targetMode == other.targetMode, breadcrumb == other.breadcrumb,
      children.count == other.children.count
    else { return false }
    return zip(children, other.children).allSatisfy { $0.hasSameContent(as: $1) }
  }

  static func haveSameContent(_ lhs: [WindowSearchNode], _ rhs: [WindowSearchNode]) -> Bool {
    lhs.count == rhs.count && zip(lhs, rhs).allSatisfy { $0.hasSameContent(as: $1) }
  }
}

enum SearchScope: String, CaseIterable {
  case all
  case windows
  case tabs
  case sites
  case sessions
  case tasks

  static let topLevelScopes: [SearchScope] = [.all, .windows, .tabs, .sites]

  var label: String {
    switch self {
    case .all: "全部"
    case .windows: "窗口"
    case .tabs: "标签页"
    case .sites: "网站"
    case .sessions: "会话"
    case .tasks: "任务"
    }
  }
}

enum WorkScopeFilter: String, CaseIterable, Equatable {
  case all
  case next
  case waiting
  case review
  case sessions
  case tasks

  var label: String {
    switch self {
    case .all: "全部动态"
    case .next: "待处理"
    case .waiting: "等待回复"
    case .review: "待验收"
    case .sessions: "仅会话"
    case .tasks: "仅任务"
    }
  }
}

struct WindowSearchTransliteration {
  let joined: String
  let initials: String
}

final class WindowSearchTransliterationCache {
  private(set) var capacity: Int
  private(set) var computationCount = 0
  private var values: [String: WindowSearchTransliteration] = [:]
  private var insertionOrder: [String?]
  private var nextInsertionIndex = 0

  init(capacity: Int) {
    precondition(capacity > 0)
    self.capacity = capacity
    insertionOrder = Array(repeating: nil, count: capacity)
  }

  /// 每轮搜索都会按相同顺序扫描整个语料；语料超过容量时，FIFO 淘汰会让命中率降到接近 0。
  /// 数据规模变化时把容量扩到至少能容纳整轮语料，保留已缓存的条目。
  func reserveCapacity(_ minimumCapacity: Int) {
    guard minimumCapacity > capacity else { return }
    let ordered =
      (insertionOrder[nextInsertionIndex...] + insertionOrder[..<nextInsertionIndex])
      .compactMap { $0 }
    insertionOrder = ordered + Array(repeating: nil, count: minimumCapacity - ordered.count)
    nextInsertionIndex = ordered.count % minimumCapacity
    capacity = minimumCapacity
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
  private enum QueryScopePrefix: String {
    case all = "a"
    case windows = "w"
    case tabs = "tb"
    case bookmarks = "bm"
  }

  @Published private(set) var query = ""
  @Published private(set) var allWindows: [WindowItem] = []
  @Published private(set) var allTabs: [BrowserTab] = []
  @Published private(set) var allSites: [SiteItem] = []
  @Published private(set) var siteUsage: [String: SiteUsage] = [:]
  @Published private(set) var scope: SearchScope = .all
  @Published private(set) var mode: LauncherMode = .switcher
  @Published private(set) var workFilter: WorkScopeFilter = .all
  @Published private(set) var unavailableBrowsers: [String] = []
  private var savedSwitcherScope: SearchScope = .all
  private var savedWorkFilter: WorkScopeFilter = .all
  private(set) var workItems: [WorkItem] = []
  private(set) var workWarning = ""
  private(set) var workAlert = ""
  private(set) var historicalWorkItems: [WorkItem] = []
  @Published private(set) var historyWarning = ""
  @Published private(set) var isSearchingHistory = false
  private(set) var historyCoverage = ""
  @Published private(set) var unavailableApplicationCount = 0
  @Published private(set) var phase: WindowSearchPhase = .idle
  @Published private(set) var entries: [WindowSearchNode] = []
  @Published private(set) var displayEntries: [WindowSearchNode] = []
  @Published private(set) var selectedNodeID: WindowSearchNodeID?
  @Published private(set) var collapsedApplicationIDs: Set<WindowSearchNodeID> = []
  private var hasExplicitSelection = false
  let transliterationCache: WindowSearchTransliterationCache
  private let siteKeyCache = SiteSearchKeyCache()

  /// 每次 rebuildEntries 后失效的派生状态。面板一次渲染会多次读取计数和树结构，
  /// 多屏时还会乘以屏幕数；缓存后同一份结果只计算一次。
  private struct DerivedCache {
    var facetCounts: [SearchScope: Int]?
    var workFilterCounts: [WorkScopeFilter: Int]?
    var topLevelWorkCount: Int?
    var allDisplayNodes: [WindowSearchNode]?
    var parentByID: [WindowSearchNodeID: WindowSearchNode]?
    var visibleNodes: (collapsed: Set<WindowSearchNodeID>, nodes: [WindowSearchNode])?
  }
  private var derived = DerivedCache()

  init(transliterationCacheCapacity: Int = 4_096) {
    transliterationCache = WindowSearchTransliterationCache(
      capacity: transliterationCacheCapacity
    )
  }

  var hasQueryScopePrefix: Bool { queryScopePrefix != nil || isWorkQuery }
  var isWorkQuery: Bool { WorkQuery(query).isScoped }
  var isWorkCenterOpen: Bool { mode == .workCenter }

  var activeMode: LauncherMode {
    if queryScopePrefix != nil { return .switcher }
    if isWorkQuery { return .workCenter }
    return mode
  }

  var isInWorkCenterView: Bool { activeMode == .workCenter }

  var activeWorkFilter: WorkScopeFilter {
    if isWorkQuery {
      switch WorkQuery(query).prefixToken {
      case "@next": return .next
      case "@wait": return .waiting
      case "@review": return .review
      case "s": return .sessions
      case "t": return .tasks
      default: return .all
      }
    }
    return workFilter
  }

  var effectiveScope: SearchScope {
    switch queryScopePrefix {
    case .all: return .all
    case .windows: return .windows
    case .tabs: return .tabs
    case .bookmarks: return .sites
    case nil: return WorkQuery(query).scope ?? (isWorkQuery ? .all : scope)
    }
  }

  var scopeLabel: String {
    if queryScopePrefix == .all { return "全部" }
    if queryScopePrefix == .tabs { return "标签页" }
    if queryScopePrefix == .bookmarks { return "书签" }
    return WorkQuery(query).label ?? effectiveScope.label
  }

  var isWorkScope: Bool {
    activeMode == .workCenter || effectiveScope == .sessions || effectiveScope == .tasks
  }

  var needsWindowPermission: Bool {
    phase == .accessibilityPermissionRequired
      && activeMode == .switcher
      && (effectiveScope == .all || effectiveScope == .windows)
  }

  var searchTerm: String {
    if isWorkQuery { return WorkQuery(query).term }
    let prefixLength = queryScopePrefix?.rawValue.count ?? 0
    return query.dropFirst(prefixLength).trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private var queryScopePrefix: QueryScopePrefix? {
    guard let separator = query.firstIndex(where: \.isWhitespace) else { return nil }
    return QueryScopePrefix(rawValue: query[..<separator].lowercased())
  }

  var filteredWindows: [WindowItem] {
    guard queryScopePrefix != .bookmarks, queryScopePrefix != .tabs else { return [] }
    return WindowFilter.filter(
      allWindows,
      query: searchTerm,
      transliterationCache: transliterationCache
    )
  }

  var visibleNodes: [WindowSearchNode] {
    Self.flatten(entries, isExpanded: isExpanded)
  }

  var displayVisibleNodes: [WindowSearchNode] {
    if let cached = derived.visibleNodes, cached.collapsed == collapsedApplicationIDs {
      return cached.nodes
    }
    let nodes = Self.flatten(displayEntries, isExpanded: isExpanded)
    derived.visibleNodes = (collapsedApplicationIDs, nodes)
    return nodes
  }

  private static func flatten(
    _ roots: [WindowSearchNode],
    isExpanded: (WindowSearchNode) -> Bool
  ) -> [WindowSearchNode] {
    func flatten(_ node: WindowSearchNode) -> [WindowSearchNode] {
      [node] + (isExpanded(node) ? node.children.flatMap(flatten) : [])
    }
    return roots.flatMap(flatten)
  }

  var visibleWindows: [WindowItem] {
    allNodes.compactMap(\.window)
  }

  var selectedNode: WindowSearchNode? {
    guard let selectedNodeID else {
      return nil
    }
    return allDisplayNodes.first { $0.id == selectedNodeID }
  }

  var selectedWindowID: UUID? {
    selectedWindow?.id
  }

  var selectedWindow: WindowItem? {
    selectedNode?.activationWindow
  }

  var contentState: WindowSearchContentState {
    let prefix = queryScopePrefix
    let hasSelectableResults = displayVisibleNodes.contains(where: \.isSelectable)
    let resultState: WindowSearchContentState = hasSelectableResults ? .results : .noMatches
    if hasSelectableResults || isWorkScope || effectiveScope == .tabs || effectiveScope == .sites {
      return resultState
    }

    let hasApplicableContent = prefix == nil && !allSites.isEmpty
    switch phase {
    case .idle:
      return hasApplicableContent ? resultState : .idle
    case .loading:
      return hasApplicableContent ? resultState : .loading
    case .accessibilityPermissionRequired:
      return hasApplicableContent ? resultState : .accessibilityPermissionRequired
    case .failed:
      return hasApplicableContent ? resultState : .failed
    case .loaded:
      if effectiveScope == .windows {
        return allWindows.isEmpty && unavailableApplicationCount > 0 ? .failed : resultState
      }
      if allWindows.isEmpty && allTabs.isEmpty && allSites.isEmpty {
        if unavailableApplicationCount > 0 { return .failed }
        return .emptyWindows
      }
      return resultState
    }
  }

  func beginLoading(preservingResults: Bool = false) {
    if preservingResults, phase == .loaded, !entries.isEmpty {
      return
    }
    phase = .loading
    allWindows = []
    rebuildEntries()
  }

  func replaceWindows(with windows: [WindowItem], unavailableApplicationCount: Int = 0) {
    let previousDisplayNodes = displayVisibleNodes
    self.unavailableApplicationCount = unavailableApplicationCount
    allWindows = windows
    phase = .loaded
    reserveTransliterationCapacity()
    rebuildEntries(previousDisplayNodes: previousDisplayNodes)
  }

  func replaceTabs(with tabs: [BrowserTab], unavailableBrowsers: [String] = []) {
    let previousDisplayNodes = displayVisibleNodes
    allTabs = tabs
    self.unavailableBrowsers = unavailableBrowsers
    reserveTransliterationCapacity()
    rebuildEntries(previousDisplayNodes: previousDisplayNodes)
  }

  private func reserveTransliterationCapacity() {
    // 每个窗口约 2 个可转写字段（标题、应用名），标签页和网站同理；预留 1.5 倍余量。
    let corpus = (allWindows.count + allTabs.count + allSites.count) * 2
    transliterationCache.reserveCapacity(corpus + corpus / 2)
  }

  var onWorkChanged: (() -> Void)?
  var showWorkCenter: (() -> Void)?

  func replaceWork(
    _ items: [WorkItem], warning: String = "", information: String = "",
    notifyUnchanged: Bool = false
  ) {
    let message = [warning, information].filter { !$0.isEmpty }.joined(separator: "；")
    guard items != workItems || message != workWarning || warning != workAlert else {
      // The work center also shows deferred records that are absent from search/menu items.
      if notifyUnchanged { onWorkChanged?() }
      return
    }
    let previous = displayVisibleNodes
    workItems = items
    workWarning = message
    workAlert = warning
    onWorkChanged?()
    rebuildEntries(previousDisplayNodes: previous)
  }

  func replaceWorkHistory(_ items: [WorkItem], warning: String = "", coverage: String = "") {
    if isSearchingHistory { isSearchingHistory = false }
    guard historicalWorkItems != items || historyWarning != warning || historyCoverage != coverage
    else { return }
    let previous = displayVisibleNodes
    historicalWorkItems = items
    historyWarning = warning
    historyCoverage = coverage
    rebuildEntries(previousDisplayNodes: previous)
  }

  /// 新一轮历史检索开始：清空上一轮的条目，但保留覆盖说明和警告，避免页脚闪烁。
  func beginWorkHistorySearch() {
    isSearchingHistory = true
    guard !historicalWorkItems.isEmpty else { return }
    let previous = displayVisibleNodes
    historicalWorkItems = []
    rebuildEntries(previousDisplayNodes: previous)
  }

  func finishWorkHistorySearch() {
    if isSearchingHistory { isSearchingHistory = false }
  }

  func replaceSites(with sites: [SiteItem], usage: [String: SiteUsage] = [:]) {
    let previousDisplayNodes = displayVisibleNodes
    allSites = sites
    siteUsage = usage
    siteKeyCache.removeAll()
    reserveTransliterationCapacity()
    rebuildEntries(previousDisplayNodes: previousDisplayNodes)
  }

  func requireAccessibilityPermission() {
    unavailableApplicationCount = 0
    phase = .accessibilityPermissionRequired
    allWindows = []
    allTabs = []
    unavailableBrowsers = []
    rebuildEntries()
  }

  func failDiscovery() {
    unavailableApplicationCount = 0
    phase = .failed
    allWindows = []
    allTabs = []
    unavailableBrowsers = []
    rebuildEntries()
  }

  func updateQuery(_ query: String) {
    guard self.query != query else {
      return
    }
    self.query = query
    rebuildEntries(preferFirstSelection: true)
  }

  func setScope(_ scope: SearchScope) {
    switch scope {
    case .sessions:
      enterWorkCenter(filter: .sessions)
      return
    case .tasks:
      enterWorkCenter(filter: .tasks)
      return
    case .all, .windows, .tabs, .sites:
      if mode == .workCenter {
        savedWorkFilter = workFilter
      }
      savedSwitcherScope = scope
      let changed = mode != .switcher || self.scope != scope
      mode = .switcher
      self.scope = scope
      guard changed, !hasQueryScopePrefix else { return }
      rebuildEntries(preferFirstSelection: true)
    }
  }

  func setMode(_ newMode: LauncherMode, preserveQuery: Bool = true) {
    let currentActiveMode = activeMode
    if mode == .switcher {
      savedSwitcherScope = SearchScope.topLevelScopes.contains(scope) ? scope : .all
    } else {
      savedWorkFilter = workFilter
    }

    var nextQuery = query
    if preserveQuery {
      if newMode == .workCenter, queryScopePrefix != nil {
        nextQuery = searchTerm
      } else if newMode == .switcher, isWorkQuery {
        nextQuery = searchTerm
      }
    } else {
      nextQuery = ""
    }

    let targetScope = newMode == .switcher ? savedSwitcherScope : Self.searchScope(for: savedWorkFilter)
    let targetWorkFilter = savedWorkFilter
    let changed =
      mode != newMode || query != nextQuery || scope != targetScope || workFilter != targetWorkFilter
      || currentActiveMode != newMode

    mode = newMode
    query = nextQuery
    scope = targetScope
    workFilter = targetWorkFilter
    guard changed else { return }
    rebuildEntries(preferFirstSelection: true)
  }

  func toggleMode(preserveQuery: Bool = true) {
    setMode(activeMode == .switcher ? .workCenter : .switcher, preserveQuery: preserveQuery)
  }

  func enterWorkCenter(filter: WorkScopeFilter? = nil) {
    if mode == .switcher {
      savedSwitcherScope = SearchScope.topLevelScopes.contains(scope) ? scope : .all
    }
    let targetFilter = filter ?? savedWorkFilter
    savedWorkFilter = targetFilter
    let targetScope = Self.searchScope(for: targetFilter)
    let nextQuery = queryScopePrefix != nil ? searchTerm : query
    let changed =
      mode != .workCenter || workFilter != targetFilter || scope != targetScope || query != nextQuery
    mode = .workCenter
    workFilter = targetFilter
    scope = targetScope
    query = nextQuery
    guard changed else { return }
    rebuildEntries(preferFirstSelection: true)
  }

  func setWorkFilter(_ filter: WorkScopeFilter) {
    enterWorkCenter(filter: filter)
  }

  func exitWorkCenter(to scope: SearchScope = .all) {
    let targetScope: SearchScope =
      SearchScope.topLevelScopes.contains(scope) ? scope : .all
    savedSwitcherScope = targetScope
    let nextQuery = isWorkQuery ? searchTerm : query
    let changed = mode != .switcher || self.scope != targetScope || query != nextQuery
    mode = .switcher
    self.scope = targetScope
    query = nextQuery
    guard changed else { return }
    rebuildEntries(preferFirstSelection: true)
  }

  private static func searchScope(for filter: WorkScopeFilter) -> SearchScope {
    switch filter {
    case .sessions: .sessions
    case .tasks: .tasks
    default: .all
    }
  }

  func topLevelWorkCount() -> Int {
    guard queryScopePrefix == nil else { return 0 }
    if let cached = derived.topLevelWorkCount { return cached }
    let count = WorkQuery(searchTerm).matchingItems(
      in: combinedWorkItems(), scope: .all, filter: .all, showsAllWhenEmpty: false
    ).count
    derived.topLevelWorkCount = count
    return count
  }

  func topLevelFacetCounts() -> [SearchScope: Int] {
    if let cached = derived.facetCounts { return cached }
    let counts = computeTopLevelFacetCounts()
    derived.facetCounts = counts
    return counts
  }

  private func computeTopLevelFacetCounts() -> [SearchScope: Int] {
    let term = searchTerm
    let lower = term.lowercased()
    let windowCount: Int =
      (queryScopePrefix == .bookmarks || queryScopePrefix == .tabs)
      ? 0
      : WindowFilter.filter(allWindows, query: term, transliterationCache: transliterationCache)
        .count
    let tabCount: Int =
      (queryScopePrefix == .bookmarks || queryScopePrefix == .windows)
      ? 0
      : allTabs.filter { tab in
        term.isEmpty
          || WindowFilter.matches(
            tab.title, query: term, lowercaseQuery: lower,
            transliterationCache: transliterationCache)
          || tab.url.localizedCaseInsensitiveContains(term)
      }.count
    let siteList =
      queryScopePrefix == .bookmarks
      ? allSites.filter { $0.source == .chromeBookmark || $0.source == .chromeBookmarkBackup }
      : allSites
    let siteCount: Int =
      queryScopePrefix == .windows || queryScopePrefix == .tabs
      ? 0
      : SiteSearchIndex.ranked(
        siteList, query: term, usage: siteUsage, transliterationCache: transliterationCache,
        keyCache: siteKeyCache
      ).count
    return [
      .all: windowCount + tabCount + siteCount,
      .windows: windowCount,
      .tabs: tabCount,
      .sites: siteCount,
    ]
  }

  func workFilterCounts() -> [WorkScopeFilter: Int] {
    if let cached = derived.workFilterCounts { return cached }
    let counts = computeWorkFilterCounts()
    derived.workFilterCounts = counts
    return counts
  }

  private func computeWorkFilterCounts() -> [WorkScopeFilter: Int] {
    let term = searchTerm
    let items = combinedWorkItems()
    let queryFilter = WorkQuery(term)
    var counts: [WorkScopeFilter: Int] = [:]
    for filter in WorkScopeFilter.allCases {
      counts[filter] =
        queryFilter.matchingItems(
          in: items, scope: .all, filter: filter, showsAllWhenEmpty: true
        ).count
    }
    return counts
  }

  func selectNode(id: WindowSearchNodeID?) {
    hasExplicitSelection = true
    guard selectedNodeID != id else {
      return
    }
    guard let id else {
      selectedNodeID = nil
      return
    }
    guard displayVisibleNodes.contains(where: { $0.id == id && $0.isSelectable }) else {
      return
    }
    selectedNodeID = id
  }

  func selectWindow(id: UUID?) {
    hasExplicitSelection = true
    guard let id else {
      selectedNodeID = nil
      return
    }
    guard
      let node = displayVisibleNodes.first(where: { $0.window?.id == id })
    else {
      return
    }
    selectedNodeID = node.id
  }

  func moveSelection(by offset: Int, enteringCollapsedNodes: Bool = false) {
    hasExplicitSelection = true
    let nodes = displayVisibleNodes.filter(\.isSelectable)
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

    let selectedNode = nodes[currentIndex]
    if enteringCollapsedNodes, offset > 0, selectedNode.isExpandable,
      !isExpanded(selectedNode),
      let firstChildID = selectedNode.children.first(where: \.isSelectable)?.id
    {
      setExpanded(nodeID: selectedNode.id, expanded: true)
      self.selectedNodeID = firstChildID
      return
    }

    let nextIndex =
      (currentIndex + offset % nodes.count + nodes.count)
      % nodes.count
    self.selectedNodeID = nodes[nextIndex].id
  }

  func isExpanded(_ node: WindowSearchNode) -> Bool {
    if node.isSection { return true }
    return node.isExpandable && !collapsedApplicationIDs.contains(node.id)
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
    guard let node = allDisplayNodes.first(where: { $0.id == nodeID }), node.isExpandable,
      !node.isSection
    else { return }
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
    if let cached = derived.parentByID { return cached[nodeID] }
    var parents: [WindowSearchNodeID: WindowSearchNode] = [:]
    for node in allDisplayNodes {
      for child in node.children where parents[child.id] == nil {
        parents[child.id] = node
      }
    }
    derived.parentByID = parents
    return parents[nodeID]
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
    workFilter = savedWorkFilter
    scope = mode == .switcher ? savedSwitcherScope : Self.searchScope(for: savedWorkFilter)
    historicalWorkItems = []
    historyWarning = ""
    historyCoverage = ""
    isSearchingHistory = false
    hasExplicitSelection = false
    selectedNodeID = nil
    phase = .idle
    allWindows = []
    allTabs = []
    unavailableBrowsers = []
    collapsedApplicationIDs = []
    rebuildEntries()
  }

  private func rebuildEntries(
    previousDisplayNodes: [WindowSearchNode]? = nil,
    preferFirstSelection: Bool = false
  ) {
    let previousSelection = selectedNode
    if preferFirstSelection { hasExplicitSelection = false }
    // 输入已变化，计数类缓存全部作废；makeDisplayEntries 期间可按新输入重新填充。
    derived.facetCounts = nil
    derived.workFilterCounts = nil
    derived.topLevelWorkCount = nil
    entries = makeEntries()
    let nextDisplayEntries = makeDisplayEntries(from: entries)
    derived.allDisplayNodes = nil
    derived.parentByID = nil
    derived.visibleNodes = nil
    displayEntries = nextDisplayEntries

    let applicationIdentifiers = Set(
      allDisplayNodes.filter { $0.isExpandable && !$0.isSection }.map(\.id)
    )
    let retainedCollapsedApplicationIDs =
      collapsedApplicationIDs.intersection(applicationIdentifiers)
    if retainedCollapsedApplicationIDs != collapsedApplicationIDs {
      collapsedApplicationIDs = retainedCollapsedApplicationIDs
    }

    let selectableNodes = displayVisibleNodes.filter(\.isSelectable)
    let visibleIdentifiers = Set(selectableNodes.map(\.id))
    if !preferFirstSelection, let selectedNodeID,
      visibleIdentifiers.contains(selectedNodeID)
    {
      return
    }
    let previousNodes = previousDisplayNodes ?? displayVisibleNodes
    if !preferFirstSelection, let previousSelection,
      let selectedIndex = previousNodes.firstIndex(where: { $0.id == previousSelection.id })
    {
      let candidates =
        previousSelection.descendants
        + Array(previousNodes.dropFirst(selectedIndex + 1))
        + Array(previousNodes.prefix(selectedIndex).reversed())
      if let survivor = candidates.first(where: { visibleIdentifiers.contains($0.id) }) {
        selectedNodeID = survivor.id
        return
      }
    }
    selectedNodeID = selectableNodes.first?.id
  }

  private var allNodes: [WindowSearchNode] {
    entries.flatMap { [$0] + $0.descendants }
  }

  private var allDisplayNodes: [WindowSearchNode] {
    if let cached = derived.allDisplayNodes { return cached }
    var nodes: [WindowSearchNode] = []
    func append(_ node: WindowSearchNode) {
      nodes.append(node)
      node.children.forEach(append)
    }
    displayEntries.forEach(append)
    derived.allDisplayNodes = nodes
    return nodes
  }

  private func makeEntries() -> [WindowSearchNode] {
    guard !isWorkScope, effectiveScope != .sites else { return [] }
    let normalizedQuery = searchTerm
    let isSearching = !normalizedQuery.isEmpty
    let tabs = effectiveScope == .windows ? [] : allTabs
    if effectiveScope == .tabs {
      return tabs.filter { tab in
        !isSearching
          || WindowFilter.matches(
            tab.title, query: normalizedQuery, lowercaseQuery: normalizedQuery.lowercased(),
            transliterationCache: transliterationCache)
          || tab.url.localizedCaseInsensitiveContains(normalizedQuery)
      }.map { tabNode($0, showsBreadcrumb: true) }
    }
    let tabsByBrowser = Dictionary(grouping: tabs, by: \.browserBundleIdentifier)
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
      nodes += tabs.filter { tab in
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

  private func combinedWorkItems() -> [WorkItem] {
    var searchItems = workItems
    if WorkHistoryQuery(query, scope: scope) != nil {
      var seen = Set(workItems.map(\.key))
      searchItems += historicalWorkItems.filter { seen.insert($0.key).inserted }
    }
    return searchItems
  }

  private func makeDisplayEntries(from logicalEntries: [WindowSearchNode]) -> [WindowSearchNode] {
    if isWorkScope {
      // 只有工作视图需要完整的分组节点；其他视图只用到计数，避免每次按键白算一遍。
      let filter = WorkQuery(query)
      let inWorkMode = activeMode == .workCenter
      return filter.sections(
        items: combinedWorkItems(),
        scope: inWorkMode ? effectiveScope : .all,
        filter: inWorkMode && !filter.isScoped ? activeWorkFilter : .all,
        showsAllWhenEmpty: inWorkMode)
    }
    let base = standardEntries(from: logicalEntries)
    guard effectiveScope == .all, queryScopePrefix == nil else { return base }
    let term = searchTerm
    guard !term.isEmpty else {
      return base
    }
    let workCount = topLevelWorkCount()
    guard workCount > 0 else {
      return base
    }
    let jumpNode = WindowSearchNode(
      id: .modeSwitch(.workCenter),
      kind: .modeSwitch,
      displayTitle: "在工作中心查看「\(term)」· \(workCount) 条",
      targetMode: .workCenter
    )
    return base + [jumpNode]
  }

  private func standardEntries(from logicalEntries: [WindowSearchNode]) -> [WindowSearchNode] {
    let prefix = queryScopePrefix
    let normalizedQuery = searchTerm
    let scope = effectiveScope
    if scope == .tabs {
      return logicalEntries
    }
    let linkURL = prefix == nil ? WebURLDetector.url(from: normalizedQuery) : nil
    guard prefix != nil || scope == .sites || !allSites.isEmpty || linkURL != nil else {
      return logicalEntries
    }

    let sites =
      prefix == .bookmarks
      ? allSites.filter { $0.source == .chromeBookmark || $0.source == .chromeBookmarkBackup }
      : allSites
    let rankedSites =
      scope == .windows
      ? []
      : SiteSearchIndex.ranked(
        sites, query: normalizedQuery, usage: siteUsage,
        transliterationCache: transliterationCache, keyCache: siteKeyCache)
    let windowEntries = scope == .sites ? [] : logicalEntries

    if normalizedQuery.isEmpty {
      switch scope {
      case .windows:
        return windowEntries
      case .sites:
        return rankedSites.map { siteNode($0.site) }
      case .tabs, .sessions, .tasks:
        return []
      case .all:
        let knownRecentSites = SiteSearchIndex.recent(allSites, usage: siteUsage, limit: 3)
        let recentSites =
          knownRecentSites.isEmpty ? Array(rankedSites.prefix(3)).map(\.site) : knownRecentSites
        let recentWindows = Array(windowEntries.prefix(3))
        return interleave(
          recentSites.map { siteNode($0) },
          recentWindows
        )
      }
    }

    var sections: [WindowSearchNode] = []
    if let linkURL, scope != .windows {
      let node = WindowSearchNode(
        id: .link(linkURL.absoluteString),
        kind: .link,
        displayTitle: linkURL.absoluteString,
        linkURL: linkURL)
      sections.append(section("link", "打开链接", [node]))
    }

    let bestSite = rankedSites.first?.site
    if let bestSite, scope != .windows {
      sections.append(section("best", "最佳匹配", [siteNode(bestSite)]))
    }

    if !windowEntries.isEmpty {
      sections.append(section("windows", "切换窗口", windowEntries))
    }

    let remainingSites =
      bestSite == nil ? rankedSites.map(\.site) : Array(rankedSites.dropFirst()).map(\.site)
    if !remainingSites.isEmpty {
      sections.append(section("sites", "打开网站", remainingSites.map { siteNode($0) }))
    }
    return sections
  }

  private func section(
    _ identifier: String,
    _ title: String,
    _ children: [WindowSearchNode]
  ) -> WindowSearchNode {
    WindowSearchNode(
      id: .section(identifier),
      kind: .section,
      displayTitle: title,
      children: children)
  }

  private func siteNode(_ site: SiteItem) -> WindowSearchNode {
    WindowSearchNode(
      id: .site(site.id),
      kind: .site,
      displayTitle: site.title.isEmpty ? site.url : site.title,
      site: site)
  }

  private func interleave(
    _ sites: [WindowSearchNode],
    _ windows: [WindowSearchNode]
  ) -> [WindowSearchNode] {
    var result: [WindowSearchNode] = []
    for index in 0..<max(sites.count, windows.count) {
      if sites.indices.contains(index) {
        result.append(sites[index])
      }
      if windows.indices.contains(index) {
        result.append(windows[index])
      }
    }
    return result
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
