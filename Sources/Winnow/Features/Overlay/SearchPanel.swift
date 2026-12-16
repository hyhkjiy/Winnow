import AppKit

final class SearchPanel: NSPanel {
  static let overlayStyleMask: NSWindow.StyleMask = [
    .borderless, .fullSizeContentView, .nonactivatingPanel,
  ]

  var onCloseShortcut: ((NSEvent) -> Bool)?
  var onScopeShortcut: ((NSEvent) -> Bool)?
  var onBacktab: ((NSEvent) -> Bool)?
  var onDidBecomeKey: (() -> Void)?

  override func sendEvent(_ event: NSEvent) {
    if event.type == .keyDown, onCloseShortcut?(event) == true { return }
    if event.type == .keyDown, onScopeShortcut?(event) == true { return }
    if event.type == .keyDown, onBacktab?(event) == true { return }
    super.sendEvent(event)
  }

  override func becomeKey() {
    super.becomeKey()
    onDidBecomeKey?()
  }

  override var canBecomeKey: Bool {
    true
  }

  override var canBecomeMain: Bool {
    false
  }
}
