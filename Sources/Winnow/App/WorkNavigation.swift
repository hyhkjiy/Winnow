import AppKit
import Combine

@MainActor
final class WorkNavigation: NSObject {
  let menu = NSMenu(title: "工作动态")
  var onSummary: ((WorkMenuSummary) -> Void)?
  private var sectionItems: [WorkCenterSection: NSMenuItem] = [:]
  private let coverageItem = NSMenuItem()
  private var replyClassificationItem: NSMenuItem?
  private var nextShortcutItem: NSMenuItem?
  private var replyClassificationObserver: NSObjectProtocol?
  private var shortcutsObserver: NSObjectProtocol?
  private let environment: AppEnvironment
  private let index: WorkIndex
  private var center: WorkCenterWindowController?
  private var windowsObserver: AnyCancellable?
  private var timer: Timer?
  private var hookWatcher: WorkHookWatcher?
  private var fileWatcher: WorkFileWatcher?
  private let notice = WorkNavigationNoticeController()
  private var externalOrigin: WorkNavigationOrigin?
  private lazy var flow = WorkNavigationFlow(
    captureOrigin: { [weak self] in
      self?.rememberExternalOrigin()
      return self?.externalOrigin
    },
    restoreOrigin: { [environment] in
      await WorkWindowReturn.live(environment: environment).restore($0)
    },
    openItem: { await WorkItemOpener.live.open($0) },
    canNavigateDirectly: { [environment] item in
      item.canNavigateDirectly(
        antigravityMode: environment.settingsStore.antigravityNavigationMode)
    },
    showCenter: { [weak self] section, key in self?.showCenter(section, selecting: key) },
    hide: { [weak self] in
      guard let self else { return }
      if overlay.isVisible { overlay.hide() }
      notice.close()
    },
    present: { [weak self] in self?.present($0) })
  private var session: SearchSession { environment.searchSession }
  private var overlay: OverlayCoordinator { environment.overlayCoordinator }

  init(environment: AppEnvironment) {
    self.environment = environment
    index = WorkIndex(session: environment.searchSession)
  }

  func start() {
    session.showWorkCenter = { [weak self] in self?.showAll() }
    session.onWorkChanged = { [weak self] in self?.updateCenter() }
    windowsObserver = session.$allWindows.sink { [weak self] windows in
      guard let self else { return }
      guard self.center?.window?.isVisible == true else { return }
      if windows.isEmpty, self.session.phase == .idle { return }
      self.center?.model.replaceWindows(windows)
    }
    overlay.onShowWork = { [weak self] in self?.index.refresh() }
    overlay.onOpenWork = { [weak self] work in self?.open(work) }
    shortcutsObserver = NotificationCenter.default.addObserver(
      forName: SettingsStore.shortcutsDidChangeNotification,
      object: environment.settingsStore,
      queue: .main
    ) { [weak self] _ in
      Task { @MainActor in
        self?.updateNextShortcutMenuItem()
      }
    }
    replyClassificationObserver = NotificationCenter.default.addObserver(
      forName: SettingsStore.replyClassificationDidChangeNotification,
      object: environment.settingsStore,
      queue: .main
    ) { [weak self] _ in
      Task { @MainActor in
        guard let self else { return }
        let enabled = self.environment.settingsStore.isReplyClassificationEnabled
        self.replyClassificationItem?.state = enabled ? .on : .off
        self.index.setReplyClassificationEnabled(enabled)
        self.updateCenter()
        self.flow.resetSkipped()
      }
    }
    configureMenu()
    let home = FileManager.default.homeDirectoryForCurrentUser
    let hookWatcher = WorkHookWatcher(
      directory: WorkHookSpool.defaultDirectory(home: home)
    ) { [weak self] events in
      WorkHookStatusStore.record(events, home: home)
      self?.index.ingestHookEvents(events)
    }
    hookWatcher.start()
    self.hookWatcher = hookWatcher

    let fileWatcher = WorkFileWatcher(
      targets: [
        WorkFileWatcher.Target(
          source: .codex,
          files: [
            home.appendingPathComponent(".codex/state_5.sqlite"),
            home.appendingPathComponent(".codex/state_5.sqlite-wal"),
            home.appendingPathComponent(".codex/thread_history_1.sqlite"),
            home.appendingPathComponent(".codex/thread_history_1.sqlite-wal"),
          ]),
        WorkFileWatcher.Target(
          source: .openCode,
          files: [
            home.appendingPathComponent(".local/share/opencode/opencode.db"),
            home.appendingPathComponent(".local/share/opencode/opencode.db-wal"),
          ]),
        WorkFileWatcher.Target(
          source: .antigravity,
          files: [
            home.appendingPathComponent(".gemini/antigravity/conversation_summaries.db"),
            home.appendingPathComponent(".gemini/antigravity/conversation_summaries.db-wal"),
          ]),
        WorkFileWatcher.Target(
          source: .claudeCode,
          files: [
            home.appendingPathComponent(".claude/history.jsonl"),
          ]),
      ],
      debounceInterval: 1.0
    ) { [weak self] source in
      self?.index.refresh(sources: [source])
    }
    fileWatcher.start()
    self.fileWatcher = fileWatcher

    index.refresh()
    timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
      Task { @MainActor in
        self?.hookWatcher?.drain()
        self?.index.refresh()
      }
    }
    timer?.tolerance = 4
  }

  func stop() {
    timer?.invalidate()
    hookWatcher?.stop()
    hookWatcher = nil
    fileWatcher?.stop()
    fileWatcher = nil
    windowsObserver?.cancel()
    windowsObserver = nil
    if let replyClassificationObserver {
      NotificationCenter.default.removeObserver(replyClassificationObserver)
      self.replyClassificationObserver = nil
    }
    if let shortcutsObserver {
      NotificationCenter.default.removeObserver(shortcutsObserver)
      self.shortcutsObserver = nil
    }
    notice.close()
  }

  private func configureMenu() {
    menu.removeAllItems()
    menu.addItem(withTitle: "打开工作中心", action: #selector(showAll), keyEquivalent: "")
    for section in WorkMenuSummary.sections {
      let item = menu.addItem(
        withTitle: section.rawValue, action: #selector(showSection(_:)), keyEquivalent: "")
      item.representedObject = section
      sectionItems[section] = item
    }
    menu.addItem(coverageItem)
    menu.addItem(.separator())
    menu.addItem(withTitle: "处理下一个", action: #selector(next), keyEquivalent: "")
    menu.addItem(withTitle: "返回原窗口", action: #selector(goBack), keyEquivalent: "")
    let shortcut = menu.addItem(
      withTitle: "启用 \(KeyShortcut.defaultNextWork.displayString) 处理下一个",
      action: #selector(toggleKey),
      keyEquivalent: "")
    nextShortcutItem = shortcut
    updateNextShortcutMenuItem()
    menu.addItem(.separator())
    for source in WorkSource.allCases {
      let item = menu.addItem(
        withTitle: source.rawValue, action: #selector(toggleSource(_:)), keyEquivalent: "")
      item.representedObject = source.rawValue
      item.state = index.enabled(source) ? .on : .off
    }
    menu.addItem(.separator())
    let replyItem = menu.addItem(
      withTitle: "用模型推断是否需要回复", action: #selector(toggleReplyClassification),
      keyEquivalent: "")
    replyItem.toolTip =
      "最近一天的 Codex、OpenCode 助手末条回复末尾最多 1500 字符；可在“设置 → 工作动态”中切换推断方式。"
    replyItem.state = environment.settingsStore.isReplyClassificationEnabled ? .on : .off
    replyClassificationItem = replyItem
    for item in menu.items { item.target = self }
    updateSummary()
  }

  private var actionableItems: [WorkItem] {
    WorkItem.unique(index.availableItems).filter(WorkCenterSection.attention.includes)
  }

  private func updateSummary() {
    let summary = WorkMenuSummary(items: index.availableItems, warning: session.workAlert)
    for (section, item) in sectionItems {
      item.title = "\(section.rawValue)   \(summary.count(section))"
    }
    coverageItem.title =
      summary.warning.isEmpty ? "会话范围 · 每个来源最近 30 条" : "⚠ " + String(summary.warning.prefix(42))
    coverageItem.toolTip = summary.warning.isEmpty ? nil : summary.warning
    onSummary?(summary)
  }

  @objc private func showSection(_ sender: NSMenuItem) {
    guard let section = sender.representedObject as? WorkCenterSection else { return }
    showCenter(section)
  }

  private func rememberExternalOrigin() {
    guard
      NSWorkspace.shared.frontmostApplication?.processIdentifier
        != ProcessInfo.processInfo.processIdentifier
    else { return }
    externalOrigin = WorkNavigationOrigin.capture()
  }

  private func showCenter(_ section: WorkCenterSection, selecting key: String? = nil) {
    rememberExternalOrigin()
    showAll()
    center?.model.focus(section, selecting: key)
  }

  @objc private func toggleKey() {
    if environment.settingsStore.nextWorkShortcut != nil {
      environment.hotKeyCoordinator.update(.nextWork, to: nil)
    } else {
      environment.hotKeyCoordinator.update(.nextWork, to: .defaultNextWork)
    }
    updateNextShortcutMenuItem()
  }

  private func updateNextShortcutMenuItem() {
    guard let item = nextShortcutItem else { return }
    if let shortcut = environment.settingsStore.nextWorkShortcut {
      var title = "已启用 \(shortcut.displayString) 处理下一个"
      if case .failed = environment.hotKeyCoordinator.state(for: .nextWork) {
        title += "（注册失败）"
      }
      item.title = title
      item.state = .on
    } else {
      item.title = "启用 \(KeyShortcut.defaultNextWork.displayString) 处理下一个"
      item.state = .off
    }
  }

  @objc private func toggleReplyClassification() {
    environment.settingsStore.isReplyClassificationEnabled.toggle()
  }

  @objc private func toggleSource(_ sender: NSMenuItem) {
    guard let raw = sender.representedObject as? String,
      let source = WorkSource(rawValue: raw)
    else { return }
    index.toggle(source)
    sender.state = index.enabled(source) ? .on : .off
    updateCenter()
    flow.resetSkipped()
  }

  @objc private func showAll() {
    rememberExternalOrigin()
    if overlay.isVisible { overlay.hide() }
    if center == nil {
      center = WorkCenterWindowController(
        open: { [weak self] item in self?.open(item) },
        activateWindow: { [weak self] window in self?.activateWindow(window) },
        refresh: { [weak self] in self?.refreshAll() })
      center?.onBecomeVisible = { [weak self] in self?.updateCenter(force: true) }
      center?.model.bind(to: index)
    }
    updateCenter(force: true)
    center?.show()
    refreshAll()
  }

  private func refreshAll() {
    index.refresh()
    overlay.requestRefresh()
  }

  private func activateWindow(_ window: WindowItem) {
    Task { [environment] in
      do {
        try await environment.windowActivator.activate(window)
      } catch {
        PrivacyLogger.windowFailure(
          processIdentifier: window.processIdentifier,
          code: -1
        )
      }
    }
  }

  private func updateCenter(force: Bool = false) {
    updateSummary()
    guard force || center?.window?.isVisible == true else { return }
    if !(session.allWindows.isEmpty && session.phase == .idle) {
      center?.model.replaceWindows(session.allWindows)
    }
    center?.model.replace(
      index.allItems, warning: session.workWarning,
      disabled: WorkSource.allCases.filter { !index.enabled($0) })
  }

  @objc func next() {
    flow.next(actionableItems, hasUnread: session.workItems.contains { $0.factStatus == .unread })
  }

  @objc private func goBack() { flow.goBack() }

  private func open(_ item: WorkItem) { flow.open(item) }

  private func present(_ feedback: WorkNavigationFeedback) {
    notice.show(
      feedback,
      retry: { [weak self] in
        if let item = feedback.item { self?.open(item) }
      })
  }
}
