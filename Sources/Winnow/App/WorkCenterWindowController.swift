import AppKit
import SwiftUI

@MainActor
final class WorkCenterWindowController: NSWindowController {
  let model = WorkCenterModel()
  var onBecomeVisible: (() -> Void)?

  init(
    open: @escaping (WorkItem) -> Void,
    activateWindow: @escaping (WindowItem) -> Void = { _ in },
    refresh: @escaping () -> Void = {}
  ) {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 1060, height: 640),
      styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false
    )
    window.title = "Winnow 工作中心"
    window.titlebarSeparatorStyle = .none
    window.isReleasedWhenClosed = false
    super.init(window: window)
    let host = NSHostingController(
      rootView: WorkCenterView(
        model: model, open: open, activateWindow: activateWindow, refresh: refresh))
    host.sizingOptions = []
    window.contentViewController = host
    window.contentMinSize = NSSize(width: 460, height: 420)
    window.setContentSize(NSSize(width: 1060, height: 640))
    window.center()
    NotificationCenter.default.addObserver(
      self, selector: #selector(recoverWindow),
      name: NSApplication.didChangeScreenParametersNotification, object: nil)
    NotificationCenter.default.addObserver(
      self, selector: #selector(handleDeminiaturize),
      name: NSWindow.didDeminiaturizeNotification, object: window)
    NotificationCenter.default.addObserver(
      self, selector: #selector(handleHidden),
      name: NSWindow.willCloseNotification, object: window)
    NotificationCenter.default.addObserver(
      self, selector: #selector(handleHidden),
      name: NSWindow.didMiniaturizeNotification, object: window)
  }

  deinit {
    NotificationCenter.default.removeObserver(self)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  @objc private func handleDeminiaturize() {
    model.isWindowVisible = true
    onBecomeVisible?()
  }

  @objc private func handleHidden() {
    model.isWindowVisible = false
  }

  @objc private func recoverWindow() {
    guard let window, let main = NSScreen.main else { return }
    let titleBar = NSRect(
      x: window.frame.midX - 40, y: window.frame.maxY - 24, width: 80, height: 20)
    guard !NSScreen.screens.contains(where: { $0.visibleFrame.contains(titleBar) }) else { return }
    window.setFrame(window.constrainFrameRect(window.frame, to: main), display: true)
    if !main.visibleFrame.intersects(window.frame) { window.center() }
  }

  func show() {
    recoverWindow()
    window?.deminiaturize(nil)
    showWindow(nil)
    model.isWindowVisible = true
    NSApp.activate(ignoringOtherApps: true)
    window?.makeKeyAndOrderFront(nil)
  }
}
