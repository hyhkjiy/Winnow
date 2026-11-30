import AppKit

final class SearchPanel: NSPanel {
  var onCloseShortcut: ((NSEvent) -> Bool)?
  var onScopeShortcut: ((NSEvent) -> Bool)?
  var onBacktab: ((NSEvent) -> Bool)?

  override func sendEvent(_ event: NSEvent) {
    if event.type == .keyDown, onCloseShortcut?(event) == true { return }
    if event.type == .keyDown, onScopeShortcut?(event) == true { return }
    if event.type == .keyDown, onBacktab?(event) == true { return }
    super.sendEvent(event)
  }

  override var canBecomeKey: Bool {
    true
  }

  override var canBecomeMain: Bool {
    false
  }
}
