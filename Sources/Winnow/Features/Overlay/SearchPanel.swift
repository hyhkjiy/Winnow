import AppKit

final class SearchPanel: NSPanel {
  var onCloseShortcut: ((NSEvent) -> Bool)?

  override func sendEvent(_ event: NSEvent) {
    if event.type == .keyDown, onCloseShortcut?(event) == true { return }
    super.sendEvent(event)
  }

  override var canBecomeKey: Bool {
    true
  }

  override var canBecomeMain: Bool {
    false
  }
}
