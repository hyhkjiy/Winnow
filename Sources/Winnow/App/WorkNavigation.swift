import AppKit

@MainActor
final class WorkNavigation: NSObject {
  let menu = NSMenu(title: "工作动态")
  var onSummary: ((WorkMenuSummary) -> Void)?
  private var sectionItems: [WorkCenterSection: NSMenuItem] = [:]
  private let coverageItem = NSMenuItem()
  private let environment: AppEnvironment
  private let index: WorkIndex
  private let nextKey = GlobalHotKeyManager(identifier: 2)
  private var center: WorkCenterWindowController?
  private var timer: Timer?
  private var visited: [String: Date] = [:]
  private var origin: NSRunningApplication?
  private var originWindow: WindowItem?
  private var opening = false
  private var session: SearchSession { environment.searchSession }
  private var overlay: OverlayCoordinator { environment.overlayCoordinator }

  init(environment: AppEnvironment) {
    self.environment = environment
    index = WorkIndex(session: environment.searchSession)
  }

  func start() {
    session.showWorkCenter = { [weak self] in self?.showAll() }
    session.onWorkChanged = { [weak self] in self?.updateCenter() }
    overlay.onShowWork = { [weak self] in self?.index.refresh() }
    overlay.onOpenWork = { [weak self] work in self?.open(work) }
    nextKey.onPressed = { [weak self] in self?.next() }
    configureMenu()
    index.refresh()
    timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
      Task { @MainActor in self?.index.refresh() }
    }
    timer?.tolerance = 4
  }

  func stop() {
    timer?.invalidate()
    nextKey.unregister()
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
      withTitle: "启用 ⌃⇧空格处理下一个", action: #selector(toggleKey), keyEquivalent: "")
    if UserDefaults.standard.bool(forKey: "work.nextKey") {
      switch nextKey.registerNext() {
      case .success: shortcut.state = .on
      case .failure: shortcut.title += "（注册失败）"
      }
    }
    menu.addItem(.separator())
    for source in WorkSource.allCases {
      let item = menu.addItem(
        withTitle: source.rawValue, action: #selector(toggleSource(_:)), keyEquivalent: "")
      item.representedObject = source.rawValue
      item.state = index.enabled(source) ? .on : .off
    }
    menu.addItem(.separator())
    let jev = menu.addItem(
      withTitle: "用本机 jev 判断是否需要回复", action: #selector(toggleSource(_:)), keyEquivalent: "")
    jev.toolTip = "最近一天的 Codex、OpenCode 助手末条回复末尾最多 1500 字符，仅发送至 127.0.0.1:8000。"
    jev.state = index.usesJev ? .on : .off
    for item in menu.items { item.target = self }
    updateSummary()
  }

  private var actionableItems: [WorkItem] {
    WorkItem.unique(index.availableItems).filter(WorkCenterSection.attention.includes)
  }

  private func updateSummary() {
    let summary = WorkMenuSummary(items: index.availableItems, warning: session.workWarning)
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

  private func showCenter(_ section: WorkCenterSection, selecting key: String? = nil) {
    showAll()
    center?.model.focus(section, selecting: key)
  }

  @objc private func toggleKey() {
    nextKey.unregister()
    let defaults = UserDefaults.standard
    defaults.set(!defaults.bool(forKey: "work.nextKey"), forKey: "work.nextKey")
    configureMenu()
  }

  @objc private func toggleSource(_ sender: NSMenuItem) {
    let source = (sender.representedObject as? String).flatMap(WorkSource.init(rawValue:))
    index.toggle(source)
    sender.state = (source.map(index.enabled) ?? index.usesJev) ? .on : .off
    updateCenter()
    visited.removeAll()
  }

  @objc private func showAll() {
    if overlay.isVisible { overlay.hide() }
    if center == nil {
      center = WorkCenterWindowController { [weak self] item in self?.open(item) }
      center?.model.bind(to: index)
    }
    updateCenter()
    center?.show()
    index.refresh()
  }

  private func updateCenter() {
    updateSummary()
    center?.model.replace(
      index.allItems, warning: session.workWarning,
      disabled: WorkSource.allCases.filter { !index.enabled($0) })
  }

  @objc private func next() {
    guard !opening else { return }
    if origin == nil {
      origin = NSWorkspace.shared.frontmostApplication
      let windows = overlay.cachedWindows.filter {
        $0.processIdentifier == origin?.processIdentifier
      }
      if windows.count == 1 {
        originWindow = windows.first
      } else if let origin, !windows.isEmpty {
        let app = AXUIElementCreateApplication(origin.processIdentifier)
        AXUIElementSetMessagingTimeout(app, 0.08)
        var focused: CFTypeRef?
        if AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &focused)
          == .success,
          let focused
        {
          originWindow = windows.first { window in
            guard let reference = window.accessibilityReference else { return false }
            return CFEqual(reference.element, focused)
          }
        }
      }
    }
    guard
      let item = actionableItems.first(where: {
        visited[$0.key] != $0.updated
      })
    else {
      if visited.isEmpty {
        origin = nil
        originWindow = nil
        if !overlay.isVisible { overlay.show() }
        session.updateQuery("@next")
        return
      }
      goBack()
      return
    }
    if item.url != nil {
      if overlay.isVisible { overlay.hide() }
      open(item)
    } else {
      if !overlay.isVisible { overlay.show() }
      session.updateQuery("@next")
      session.selectNode(id: .work(item.key))
    }
  }

  @objc private func goBack() {
    if overlay.isVisible { overlay.hide() }
    defer {
      visited.removeAll()
      origin = nil
      originWindow = nil
    }
    guard let origin, !origin.isTerminated else { return }
    if let identity = originWindow?.identity,
      let window = overlay.cachedWindows.first(where: { $0.identity == identity })
    {
      Task { [environment] in
        do { try await environment.windowActivator.activate(window) } catch { origin.activate() }
      }
    } else {
      origin.activate()
    }
  }

  private func open(_ item: WorkItem) {
    let workspace = NSWorkspace.shared
    guard let app = workspace.urlForApplication(withBundleIdentifier: item.source.bundleID) else {
      NSSound.beep()
      return
    }
    opening = true
    Task {
      defer { opening = false }
      do {
        if let url = item.url {
          _ = try await workspace.open([url], withApplicationAt: app, configuration: .init())
        } else {
          _ = try await workspace.openApplication(at: app, configuration: .init())
        }
        if origin != nil { visited[item.key] = item.updated }
      } catch {
        NSSound.beep()
      }
    }
  }
}
