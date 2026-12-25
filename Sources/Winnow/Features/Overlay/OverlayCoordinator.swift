import AppKit

@MainActor
final class OverlayCoordinator {
  private struct PanelEntry {
    let panel: SearchPanel
    let controller: SearchPanelViewController
  }

  private let session: SearchSession
  var onOpenWork: ((WorkItem) -> Void)?
  var onShowWork: (() -> Void)?
  private let onDiscoverWindows: () async throws -> WindowDiscoveryReport
  private let onActivateWindow: (WindowItem) async -> Void
  private let onDiscoverTabs: () async -> BrowserTabDiscoveryReport
  private let onActivateTab: (BrowserTab) async throws -> Void
  private let onReloadSites: () -> Void
  private let onOpenSite: (SiteItem) -> Void
  private let onOpenLink: (URL) -> Void
  private let onSearchWeb: (String) -> Void
  private let onRequestAccessibility: () -> Void
  private let closeCommandController: CloseCommandController
  private let settings: SettingsStore
  private var panels: [CGDirectDisplayID: PanelEntry] = [:]
  private var primaryDisplayID: CGDirectDisplayID?
  private var screenObserver: NSObjectProtocol?
  private var discoveryTask: Task<Void, Never>?
  private var tabDiscoveryTask: Task<Void, Never>?
  private var tabRefreshPending = false
  private var presentationGeneration = UUID()
  private var refreshDebounceTask: Task<Void, Never>?
  private var refreshPending = false
  private(set) var cachedWindows: [WindowItem] = []
  private var cacheUpdatedAt: Date?
  private var cachedUnavailableApplicationCount = 0
  private var lastDiscoveryStartedAt: TimeInterval?
  private let hiddenRefreshMinimumInterval: TimeInterval
  private let cachedWindowsMaximumAge: TimeInterval
  private let visibleRefreshDebounceInterval: TimeInterval
  private let uptime: () -> TimeInterval
  private var closingPanels: [SearchPanel] = []
  private(set) var isVisible = false
  var visiblePanels: [SearchPanel] { Array(panels.values.map(\.panel)) }

  static func panelFrame(
    in visibleFrame: NSRect,
    preferredHeight: CGFloat = 500
  ) -> NSRect {
    let horizontalMargin: CGFloat = 40
    let verticalMargin: CGFloat = 60
    let topInset: CGFloat = 72
    let availableHeight = max(0, visibleFrame.height - verticalMargin * 2)
    let size = NSSize(
      width: min(640, max(320, visibleFrame.width - horizontalMargin * 2)),
      height: min(500, max(180, preferredHeight), availableHeight)
    )
    let origin = NSPoint(
      x: visibleFrame.midX - size.width / 2,
      y: visibleFrame.maxY - topInset - size.height
    )
    return NSRect(origin: origin, size: size)
  }

  init(
    session: SearchSession,
    onDiscoverWindows: @escaping () async throws -> WindowDiscoveryReport,
    onActivateWindow: @escaping (WindowItem) async -> Void,
    onRequestAccessibility: @escaping () -> Void,
    closeCommandController: CloseCommandController? = nil,
    onDiscoverTabs: @escaping () async -> BrowserTabDiscoveryReport = {
      BrowserTabDiscoveryReport(tabs: [], unavailableBrowsers: [])
    },
    onActivateTab: @escaping (BrowserTab) async throws -> Void = { _ in },
    onReloadSites: @escaping () -> Void = {},
    onOpenSite: @escaping (SiteItem) -> Void = { _ in },
    onOpenLink: @escaping (URL) -> Void = { _ in },
    onSearchWeb: @escaping (String) -> Void = { _ in },
    settings: SettingsStore = .shared,
    hiddenRefreshMinimumInterval: TimeInterval = 2,
    // 后台每 15 秒（容差 3 秒）对账一次，缓存年龄常在 10–18 秒之间；
    // 阈值需覆盖一个完整对账周期，才能保证唤出时先显示缓存、再后台刷新。
    cachedWindowsMaximumAge: TimeInterval = 30,
    visibleRefreshDebounceInterval: TimeInterval = 0.15,
    uptime: @escaping () -> TimeInterval = {
      ProcessInfo.processInfo.systemUptime
    }
  ) {
    self.session = session
    self.onDiscoverWindows = onDiscoverWindows
    self.onActivateWindow = onActivateWindow
    self.onDiscoverTabs = onDiscoverTabs
    self.onActivateTab = onActivateTab
    self.onReloadSites = onReloadSites
    self.onOpenSite = onOpenSite
    self.onOpenLink = onOpenLink
    self.onSearchWeb = onSearchWeb
    self.onRequestAccessibility = onRequestAccessibility
    self.settings = settings
    self.closeCommandController = closeCommandController ?? .live(settings: settings)
    self.hiddenRefreshMinimumInterval = hiddenRefreshMinimumInterval
    self.cachedWindowsMaximumAge = cachedWindowsMaximumAge
    self.visibleRefreshDebounceInterval = visibleRefreshDebounceInterval
    self.uptime = uptime
    screenObserver = NotificationCenter.default.addObserver(
      forName: NSApplication.didChangeScreenParametersNotification,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      Task { @MainActor in
        guard self?.isVisible == true else {
          return
        }
        self?.show()
      }
    }
  }

  deinit {
    discoveryTask?.cancel()
    tabDiscoveryTask?.cancel()
    refreshDebounceTask?.cancel()
    if let screenObserver {
      NotificationCenter.default.removeObserver(screenObserver)
    }
  }

  func toggle() {
    toggle(mode: .switcher)
  }

  func toggle(mode: LauncherMode) {
    guard !closeCommandController.isHandlingClose else { return }
    if !isVisible {
      show(mode: mode)
    } else if session.activeMode == mode {
      hide()
    } else {
      session.setMode(mode, preserveQuery: true)
      if let displayID = primaryDisplayID ?? panels.keys.first {
        promotePrimary(displayID: displayID)
      }
    }
  }

  func show() {
    show(mode: isVisible ? nil : .switcher)
  }

  func show(mode: LauncherMode) {
    show(mode: Optional(mode))
  }

  private func show(mode targetMode: LauncherMode?) {
    let shouldDiscoverWindows = !isVisible
    if shouldDiscoverWindows {
      if let targetMode {
        session.setMode(targetMode, preserveQuery: false)
      }
      onReloadSites()
      onShowWork?()
    } else if let targetMode, session.activeMode != targetMode {
      session.setMode(targetMode, preserveQuery: true)
    }
    if shouldDiscoverWindows {
      presentationGeneration = UUID()
      refreshDebounceTask?.cancel()
      refreshDebounceTask = nil
    }
    hidePanels(resetSession: false)
    isVisible = true

    let screens = NSScreen.screens
    guard !screens.isEmpty else {
      return
    }

    let primaryScreen = screenContainingMouse(in: screens) ?? screens[0]
    let shouldAnimateEntrance = shouldDiscoverWindows && !WinnowMotion.reduceMotion
    for screen in screens {
      let entry = makePanel(for: screen)
      panels[screen.displayID] = entry
      if shouldAnimateEntrance {
        entry.panel.alphaValue = 0
        if let layer = entry.controller.view.layer {
          let bounds = layer.bounds
          var transform = CATransform3DIdentity
          transform = CATransform3DTranslate(transform, bounds.midX, bounds.midY + 6, 0)
          transform = CATransform3DScale(transform, 0.985, 0.985, 1)
          transform = CATransform3DTranslate(transform, -bounds.midX, -bounds.midY, 0)
          layer.transform = transform
        }
      }
      entry.panel.orderFrontRegardless()
      if shouldAnimateEntrance {
        let panel = entry.panel
        let layer = entry.controller.view.layer
        NSAnimationContext.runAnimationGroup { context in
          context.duration = WinnowMotion.appKitPanelEnter
          context.timingFunction = WinnowMotion.easeOut
          panel.animator().alphaValue = 1
          if let layer {
            let animation = CABasicAnimation(keyPath: "transform")
            animation.fromValue = layer.transform
            animation.toValue = CATransform3DIdentity
            animation.duration = WinnowMotion.appKitPanelEnter
            animation.timingFunction = WinnowMotion.easeOut
            layer.add(animation, forKey: "winnow.enter")
            layer.transform = CATransform3DIdentity
          }
        }
      }
    }

    promotePrimary(displayID: primaryScreen.displayID)
    if shouldDiscoverWindows {
      if let cacheUpdatedAt, Date().timeIntervalSince(cacheUpdatedAt) < cachedWindowsMaximumAge {
        session.replaceWindows(
          with: cachedWindows, unavailableApplicationCount: cachedUnavailableApplicationCount)
      }
      refreshWindows()
    }
  }

  func hide() {
    presentationGeneration = UUID()
    tabRefreshPending = false
    refreshDebounceTask?.cancel()
    refreshDebounceTask = nil
    hidePanels(resetSession: true)
  }

  /// Events are hints. Coalesce bursts, then reconcile the window snapshot.
  func requestRefresh() {
    guard discoveryTask == nil else {
      refreshPending = true
      return
    }
    guard refreshDebounceTask == nil else { return }
    let delay = refreshDelay()
    refreshDebounceTask = Task { [weak self] in
      if delay > 0 {
        do {
          try await Task.sleep(
            nanoseconds: UInt64(delay * 1_000_000_000)
          )
        } catch {
          return
        }
      }
      guard !Task.isCancelled, let self else { return }
      self.refreshDebounceTask = nil
      self.refreshWindows()
    }
  }

  func refreshWindows() {
    refreshTabs()
    guard discoveryTask == nil else {
      refreshPending = true
      return
    }
    lastDiscoveryStartedAt = uptime()
    if isVisible {
      session.beginLoading(preservingResults: true)
    }

    discoveryTask = Task { [weak self] in
      guard let self else {
        return
      }
      defer {
        discoveryTask = nil
        if refreshPending {
          refreshPending = false
          requestRefresh()
        }
      }

      do {
        let report = try await onDiscoverWindows()
        let windows = report.windows
        cachedUnavailableApplicationCount = report.unavailableApplicationCount
        guard !Task.isCancelled else { return }
        cachedWindows = windows
        cacheUpdatedAt = Date()
        if isVisible {
          session.replaceWindows(
            with: windows, unavailableApplicationCount: report.unavailableApplicationCount)
        }
      } catch {
        guard !Task.isCancelled else { return }
        cachedWindows = []
        cachedUnavailableApplicationCount = 0
        cacheUpdatedAt = nil
        guard isVisible else { return }

        if case WindowServiceError.accessibilityPermissionRequired = error {
          session.requireAccessibilityPermission()
        } else {
          session.failDiscovery()
        }
      }
    }
  }

  /// Browser automation is requested only while the user is viewing search.
  /// Window discovery publishes independently, even if a browser is slow or denied.
  func refreshTabs() {
    guard isVisible else { return }
    guard tabDiscoveryTask == nil else {
      tabRefreshPending = true
      return
    }
    let generation = presentationGeneration
    tabDiscoveryTask = Task { [weak self] in
      guard let self else { return }
      let report = await onDiscoverTabs()
      tabDiscoveryTask = nil
      if !Task.isCancelled, isVisible, generation == presentationGeneration {
        session.replaceTabs(with: report.tabs, unavailableBrowsers: report.unavailableBrowsers)
      }
      if tabRefreshPending {
        tabRefreshPending = false
        refreshTabs()
      }
    }
  }

  private func refreshDelay() -> TimeInterval {
    if isVisible {
      return visibleRefreshDebounceInterval
    }
    guard let lastDiscoveryStartedAt else {
      return 0
    }
    return max(
      0,
      hiddenRefreshMinimumInterval - (uptime() - lastDiscoveryStartedAt)
    )
  }

  private func cancelClosingPanels() {
    let stale = closingPanels
    closingPanels.removeAll()
    for panel in stale {
      panel.orderOut(nil)
      panel.close()
    }
  }

  private func hidePanels(resetSession: Bool) {
    cancelClosingPanels()
    let departing = Array(panels.values)
    panels.removeAll()
    primaryDisplayID = nil
    isVisible = false

    if resetSession {
      session.reset()
    }

    if !resetSession || WinnowMotion.reduceMotion || departing.isEmpty {
      for entry in departing {
        entry.panel.orderOut(nil)
        entry.panel.close()
      }
      return
    }

    let departingPanels = departing.map(\.panel)
    closingPanels.append(contentsOf: departingPanels)
    for entry in departing {
      let panel = entry.panel
      let layer = entry.controller.view.layer
      NSAnimationContext.runAnimationGroup { context in
        context.duration = WinnowMotion.appKitPanelExit
        context.timingFunction = WinnowMotion.easeOut
        panel.animator().alphaValue = 0
        if let layer {
          let bounds = layer.bounds
          var target = CATransform3DIdentity
          target = CATransform3DTranslate(target, bounds.midX, bounds.midY + 4, 0)
          target = CATransform3DScale(target, 0.99, 0.99, 1)
          target = CATransform3DTranslate(target, -bounds.midX, -bounds.midY, 0)
          let animation = CABasicAnimation(keyPath: "transform")
          animation.fromValue = layer.presentation()?.transform ?? layer.transform
          animation.toValue = target
          animation.duration = WinnowMotion.appKitPanelExit
          animation.timingFunction = WinnowMotion.easeOut
          layer.add(animation, forKey: "winnow.exit")
          layer.transform = target
        }
      } completionHandler: { [weak self, weak panel] in
        Task { @MainActor in
          guard let panel else { return }
          panel.orderOut(nil)
          panel.close()
          self?.closingPanels.removeAll { $0 === panel }
        }
      }
    }
  }

  private func makePanel(for screen: NSScreen) -> PanelEntry {
    let frame = Self.panelFrame(in: screen.visibleFrame)
    var preferredHeight = frame.height

    let panel = SearchPanel(
      contentRect: frame,
      styleMask: SearchPanel.overlayStyleMask,
      backing: .buffered,
      defer: false,
      screen: screen
    )
    panel.isFloatingPanel = true
    panel.becomesKeyOnlyIfNeeded = false
    panel.level = .floating
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = true
    panel.hidesOnDeactivate = false
    panel.onDidBecomeKey = { [weak self] in
      guard let self, self.isVisible,
        self.session.phase == .accessibilityPermissionRequired
      else { return }
      self.refreshWindows()
    }

    let controller = SearchPanelViewController(
      session: session,
      recordSearchHint: { [settings] in
        settings.recordSearchHintPresentation()
      },
      modeSwitchShortcut: { [settings] in
        settings.modeSwitchShortcut
      },
      sourceBadgeHex: { [settings] source in
        settings.sourceBadgeHex(for: source)
      }
    )
    panel.onCloseShortcut = { [weak controller] event in
      controller?.handleCloseShortcut(event) ?? false
    }
    panel.onScopeShortcut = { [weak controller] event in
      controller?.handleScopeShortcut(event) ?? false
    }
    panel.onBacktab = { [weak controller] event in
      controller?.handleBacktab(event) ?? false
    }
    panel.onFlagsChanged = { [weak controller] event in
      controller?.handleFlagsChanged(event)
    }
    panel.onDidResignKey = { [weak controller] in
      controller?.resetCommandShortcutHints()
    }
    controller.onRequestPrimary = { [weak self] in
      self?.promotePrimary(displayID: screen.displayID)
    }
    controller.onActivateWindow = { [weak self] window in
      self?.activate(window)
    }
    controller.onActivateTab = { [weak self] tab in
      self?.activate(tab)
    }
    controller.onOpenSite = { [weak self] site in
      self?.open(site)
    }
    controller.onOpenWork = { [weak self] work in
      self?.hide()
      self?.onOpenWork?(work)
    }
    controller.onOpenLink = { [weak self] url in
      self?.open(url)
    }
    controller.onSearchWeb = { [weak self] query in
      self?.searchWeb(query)
    }
    controller.onCloseSelection = { [weak self] node in
      Task {
        await self?.closeSelection(node)
      }
    }
    controller.onRetryDiscovery = { [weak self] in
      self?.refreshWindows()
    }
    controller.onRequestAccessibility = { [weak self] in
      self?.onRequestAccessibility()
    }
    controller.onCancel = { [weak self] in
      self?.hide()
    }
    controller.onPreferredHeightChange = { [weak panel] requestedHeight in
      preferredHeight = requestedHeight
      guard let panel else { return }
      let frame = Self.panelFrame(
        in: screen.visibleFrame,
        preferredHeight: requestedHeight
      )
      panel.setFrame(frame, display: true, animate: false)
    }
    controller.view.frame = NSRect(origin: .zero, size: frame.size)
    panel.contentViewController = controller
    // Installing a content view controller can resize an AppKit window to the
    // controller's initial fitting size. Re-apply the intended screen frame so
    // the panel does not keep the old lower-left origin with a compressed size.
    panel.setFrame(
      Self.panelFrame(
        in: screen.visibleFrame,
        preferredHeight: preferredHeight
      ),
      display: false
    )

    return PanelEntry(panel: panel, controller: controller)
  }

  private func activate(_ window: WindowItem) {
    hide()
    Task {
      await onActivateWindow(window)
    }
  }

  private func activate(_ tab: BrowserTab) {
    hide()
    Task {
      do {
        try await onActivateTab(tab)
      } catch {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Could Not Open Tab"
        alert.informativeText = error.localizedDescription
        alert.addButton(withTitle: "OK")
        NSApplication.shared.activate(ignoringOtherApps: true)
        alert.runModal()
      }
    }
  }

  private func open(_ site: SiteItem) {
    hide()
    onOpenSite(site)
  }

  private func open(_ url: URL) {
    hide()
    onOpenLink(url)
  }

  private func searchWeb(_ query: String) {
    hide()
    onSearchWeb(query)
  }

  func closeSelection(_ node: WindowSearchNode) async {
    guard isVisible, let target = CloseCommandTarget(node: node) else { return }
    await closeCommandController.close(target) {
      // Keep the list open, but let the target app bring save prompts in front.
      for entry in self.panels.values {
        entry.panel.level = .normal
      }
    }
    requestRefresh()
  }

  private func promotePrimary(displayID: CGDirectDisplayID) {
    primaryDisplayID = displayID
    for (candidateDisplayID, entry) in panels {
      let isPrimary = candidateDisplayID == displayID
      entry.controller.setPrimary(isPrimary)

      if isPrimary {
        entry.panel.orderFrontRegardless()
        entry.panel.makeKey()
        entry.controller.focusSearchField()
      }
    }
  }

  private func screenContainingMouse(in screens: [NSScreen]) -> NSScreen? {
    let mouseLocation = NSEvent.mouseLocation
    return screens.first { $0.frame.contains(mouseLocation) }
  }
}

extension NSScreen {
  fileprivate var displayID: CGDirectDisplayID {
    (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
  }
}
