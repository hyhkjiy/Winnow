import AppKit
import SwiftUI

@MainActor
final class SettingsWindowController: NSWindowController {
  private let model: SettingsViewModel

  init(
    permissionStatus: PermissionStatusMonitor,
    settings: SettingsStore,
    siteLibrary: SiteLibrary
  ) {
    let model = SettingsViewModel(
      settings: settings,
      siteLibrary: siteLibrary,
      permissions: permissionStatus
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
}
