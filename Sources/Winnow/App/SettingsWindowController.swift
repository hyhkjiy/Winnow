import AppKit
import SwiftUI

@MainActor
final class SettingsWindowController: NSWindowController {
  private let model: SettingsViewModel
  private var windowCloseObserver: NSObjectProtocol?

  init(
    permissionStatus: PermissionStatusMonitor,
    settings: SettingsStore,
    siteLibrary: SiteLibrary,
    hotKeyCoordinator: HotKeyCoordinator? = nil
  ) {
    let model = SettingsViewModel(
      settings: settings,
      siteLibrary: siteLibrary,
      permissions: permissionStatus,
      hotKeyCoordinator: hotKeyCoordinator
    )
    self.model = model

    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 640, height: 560),
      styleMask: [.titled, .closable],
      backing: .buffered,
      defer: false
    )
    window.title = "Winnow 设置"
    window.isReleasedWhenClosed = false
    window.contentMinSize = NSSize(width: 640, height: 560)

    super.init(window: window)
    window.contentViewController = NSHostingController(
      rootView: SettingsView(settings: settings, model: model)
    )
    windowCloseObserver = NotificationCenter.default.addObserver(
      forName: NSWindow.willCloseNotification,
      object: window,
      queue: .main
    ) { [weak self] _ in
      Task { @MainActor in
        self?.model.cancelShortcutRecording()
      }
    }
  }

  deinit {
    if let windowCloseObserver {
      NotificationCenter.default.removeObserver(windowCloseObserver)
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  func show() {
    refreshDynamicState()
    window?.center()
    showWindow(nil)
    NSApplication.shared.activate(ignoringOtherApps: true)
    window?.makeKeyAndOrderFront(nil)
  }

  func refreshDynamicState() {
    model.refresh()
  }

  func refreshDynamicStateIfVisible() {
    guard window?.isVisible == true else { return }
    model.refreshIfStale()
  }
}
