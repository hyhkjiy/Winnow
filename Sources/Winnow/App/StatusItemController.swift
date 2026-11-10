import AppKit
import ServiceManagement

@MainActor
final class StatusItemController: NSObject, NSMenuDelegate {
  private let statusItem: NSStatusItem
  private let statusMenu = NSMenu()
  private let closeConfirmationItem = NSMenuItem(
    title: "Confirm Before Closing with Ctrl+Q",
    action: #selector(toggleCloseConfirmation),
    keyEquivalent: ""
  )
  private let launchAtLoginItem = NSMenuItem(
    title: "Launch at Login",
    action: #selector(toggleLaunchAtLogin),
    keyEquivalent: ""
  )
  private let approveLaunchAtLoginItem = NSMenuItem(
    title: "Approve Launch at Login…",
    action: #selector(openLoginItemsSettings),
    keyEquivalent: ""
  )
  private let onToggleOverlay: () -> Void
  private let onOpenSettings: () -> Void
  private let onRequestAccessibility: () -> Void
  private let onRequestScreenCapture: () -> Void
  private let onDiscoverWindows: () async throws -> [WindowItem]
  private let onActivateWindow: (WindowItem) async -> Void
  private let debugWindowsMenu = NSMenu(title: "Debug Windows")
  private var debugWindows: [UUID: WindowItem] = [:]
  private var discoveryTask: Task<Void, Never>?

  init(
    onToggleOverlay: @escaping () -> Void,
    onOpenSettings: @escaping () -> Void,
    onRequestAccessibility: @escaping () -> Void,
    onRequestScreenCapture: @escaping () -> Void,
    onDiscoverWindows: @escaping () async throws -> [WindowItem],
    onActivateWindow: @escaping (WindowItem) async -> Void
  ) {
    self.onToggleOverlay = onToggleOverlay
    self.onOpenSettings = onOpenSettings
    self.onRequestAccessibility = onRequestAccessibility
    self.onRequestScreenCapture = onRequestScreenCapture
    self.onDiscoverWindows = onDiscoverWindows
    self.onActivateWindow = onActivateWindow
    statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    super.init()

    configureButton()
    configureMenu()
    NotificationCenter.default.addObserver(
      self,
      selector: #selector(preferencesDidChange),
      name: UserDefaults.didChangeNotification,
      object: nil
    )
  }

  private func configureButton() {
    guard let button = statusItem.button else {
      return
    }

    let image =
      NSImage(
        systemSymbolName: "rectangle.stack",
        accessibilityDescription: "Winnow"
      )
      ?? NSImage(
        systemSymbolName: "magnifyingglass",
        accessibilityDescription: "Winnow"
      )
    image?.isTemplate = true

    button.image = image
    button.toolTip = "Winnow"
    if image == nil {
      button.title = "W"
    }
    button.target = self
    button.action = #selector(showStatusMenu(_:))
    button.sendAction(on: [.leftMouseUp, .rightMouseUp])
  }

  private func configureMenu() {
    statusMenu.delegate = self
    statusMenu.addItem(
      NSMenuItem(
        title: "Show Winnow",
        action: #selector(toggleOverlay),
        keyEquivalent: ""
      )
    )
    let debugWindowsItem = NSMenuItem(
      title: "Debug Windows",
      action: nil,
      keyEquivalent: ""
    )
    debugWindowsItem.submenu = debugWindowsMenu
    statusMenu.addItem(debugWindowsItem)
    statusMenu.addItem(
      NSMenuItem(
        title: "Accessibility Permission…",
        action: #selector(requestAccessibility),
        keyEquivalent: ""
      )
    )
    statusMenu.addItem(
      NSMenuItem(
        title: "Screen Recording Permission…",
        action: #selector(requestScreenCapture),
        keyEquivalent: ""
      )
    )
    statusMenu.addItem(
      NSMenuItem(
        title: "Settings…",
        action: #selector(openSettings),
        keyEquivalent: ","
      )
    )
    statusMenu.addItem(closeConfirmationItem)
    refreshCloseConfirmation()
    statusMenu.addItem(launchAtLoginItem)
    statusMenu.addItem(approveLaunchAtLoginItem)
    refreshLaunchAtLogin()
    statusMenu.addItem(.separator())
    statusMenu.addItem(
      NSMenuItem(
        title: "Quit Winnow",
        action: #selector(quit),
        keyEquivalent: "q"
      )
    )

    for item in statusMenu.items {
      item.target = self
    }
  }

  nonisolated func menuWillOpen(_ menu: NSMenu) {
    MainActor.assumeIsolated {
      guard menu === statusMenu else {
        return
      }
      refreshLaunchAtLogin()
      refreshCloseConfirmation()
      refreshDebugWindows()
    }
  }

  private func refreshDebugWindows() {
    discoveryTask?.cancel()
    if debugWindowsMenu.items.isEmpty {
      replaceDebugMenu(withPlaceholder: "Loading…")
    }

    discoveryTask = Task { [weak self] in
      guard let self else {
        return
      }

      do {
        let windows = try await onDiscoverWindows()
        guard !Task.isCancelled else {
          return
        }
        replaceDebugMenu(with: windows)
      } catch {
        guard !Task.isCancelled else {
          return
        }

        if case WindowServiceError.accessibilityPermissionRequired = error {
          replaceDebugMenu(
            withPlaceholder: "Accessibility Permission Required"
          )
        } else {
          replaceDebugMenu(withPlaceholder: "Window Discovery Failed")
        }
      }
    }
  }

  @objc
  private func showStatusMenu(_ button: NSStatusBarButton) {
    statusItem.menu = statusMenu
    button.performClick(nil)
    statusItem.menu = nil
  }

  private func replaceDebugMenu(with windows: [WindowItem]) {
    debugWindowsMenu.removeAllItems()
    debugWindows = Dictionary(
      uniqueKeysWithValues: windows.map { ($0.id, $0) }
    )

    guard !windows.isEmpty else {
      replaceDebugMenu(withPlaceholder: "No Windows Found")
      return
    }

    for entry in WindowMenuGrouping.entries(for: windows) {
      switch entry {
      case .window(let displayTitle, let window):
        debugWindowsMenu.addItem(
          debugWindowMenuItem(
            for: window,
            displayTitle: displayTitle
          )
        )
      case .application(let group):
        let applicationItem = NSMenuItem(
          title: "\(group.applicationName) (\(group.windows.count))",
          action: nil,
          keyEquivalent: ""
        )
        let windowsMenu = NSMenu(title: group.applicationName)

        for window in group.windows {
          let item = debugWindowMenuItem(for: window)
          windowsMenu.addItem(item)
        }

        applicationItem.submenu = windowsMenu
        debugWindowsMenu.addItem(applicationItem)
      }
    }
  }

  private func debugWindowMenuItem(
    for window: WindowItem,
    displayTitle: String? = nil
  ) -> NSMenuItem {
    let confidencePrefix: String
    switch window.discoveryConfidence {
    case .exact:
      confidencePrefix = ""
    case .probable:
      confidencePrefix = "≈ "
    case .inventoryOnly:
      confidencePrefix = "◇ "
    }
    let item = NSMenuItem(
      title: "\(confidencePrefix)\(displayTitle ?? window.title)",
      action: #selector(activateDebugWindow(_:)),
      keyEquivalent: ""
    )
    item.toolTip =
      window.accessibilityReference == nil
      ? "Discovered from the window inventory; exact focus will be recovered on selection."
      : "An Accessibility window reference is available."
    item.target = self
    item.representedObject = window.id.uuidString
    return item
  }

  private func replaceDebugMenu(withPlaceholder title: String) {
    debugWindowsMenu.removeAllItems()
    let item = NSMenuItem(
      title: title,
      action: nil,
      keyEquivalent: ""
    )
    item.isEnabled = false
    debugWindowsMenu.addItem(item)
  }

  @objc
  private func toggleOverlay() {
    onToggleOverlay()
  }

  @objc
  private func openSettings() {
    onOpenSettings()
  }

  private func refreshCloseConfirmation() {
    closeConfirmationItem.state =
      CloseConfirmationPreferences.shared.requiresConfirmation ? .on : .off
  }

  @objc
  private nonisolated func preferencesDidChange() {
    Task { @MainActor [weak self] in
      self?.refreshCloseConfirmation()
    }
  }

  @objc
  private func toggleCloseConfirmation() {
    CloseConfirmationPreferences.shared.requiresConfirmation.toggle()
    refreshCloseConfirmation()
  }

  private func refreshLaunchAtLogin() {
    let status = SMAppService.mainApp.status
    switch status {
    case .enabled:
      launchAtLoginItem.state = .on
    case .requiresApproval:
      launchAtLoginItem.state = .mixed
    default:
      launchAtLoginItem.state = .off
    }
    approveLaunchAtLoginItem.isHidden = status != .requiresApproval
    launchAtLoginItem.toolTip =
      status == .requiresApproval
      ? "Approval is required in System Settings. Click to disable launch at login."
      : nil
  }

  @objc
  private func toggleLaunchAtLogin() {
    let service = SMAppService.mainApp
    do {
      switch service.status {
      case .enabled, .requiresApproval:
        try service.unregister()
      default:
        try service.register()
      }
      refreshLaunchAtLogin()
      if service.status == .requiresApproval {
        showLaunchAtLoginAlert(
          title: "Launch at Login Requires Approval",
          message: "Winnow needs your approval before it can launch at login."
        )
      }
    } catch {
      refreshLaunchAtLogin()
      showLaunchAtLoginAlert(
        title: "Could Not Change Launch at Login",
        message: error.localizedDescription
      )
    }
  }

  private func showLaunchAtLoginAlert(title: String, message: String) {
    let requiresApproval = SMAppService.mainApp.status == .requiresApproval
    let alert = NSAlert()
    alert.messageText = title
    alert.informativeText = message
    if requiresApproval {
      alert.informativeText += "\n\nApprove Winnow in System Settings → General → Login Items."
      alert.addButton(withTitle: "Open System Settings")
      alert.addButton(withTitle: "Cancel")
    } else {
      alert.addButton(withTitle: "OK")
    }
    NSApplication.shared.activate(ignoringOtherApps: true)
    if alert.runModal() == .alertFirstButtonReturn, requiresApproval {
      openLoginItemsSettings()
    }
  }

  @objc
  private func openLoginItemsSettings() {
    SMAppService.openSystemSettingsLoginItems()
  }

  @objc
  private func requestAccessibility() {
    onRequestAccessibility()
  }

  @objc
  private func requestScreenCapture() {
    onRequestScreenCapture()
  }

  @objc
  private func activateDebugWindow(_ sender: NSMenuItem) {
    guard
      let rawIdentifier = sender.representedObject as? String,
      let identifier = UUID(uuidString: rawIdentifier),
      let window = debugWindows[identifier]
    else {
      return
    }

    Task {
      await onActivateWindow(window)
    }
  }

  @objc
  private func quit() {
    NSApplication.shared.terminate(nil)
  }
}
