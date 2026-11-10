import AppKit

enum CloseCommandTarget: Equatable {
  case tab(BrowserTab)
  case window(WindowItem)
  case application(name: String, windows: [WindowItem])

  init?(node: WindowSearchNode) {
    if let tab = node.tab {
      self = .tab(tab)
    } else if node.isApplication {
      let windows = node.children.compactMap(\.window)
      guard let first = windows.first else { return nil }
      self = .application(name: first.applicationName, windows: windows)
    } else if let window = node.window {
      self = .window(window)
    } else {
      return nil
    }
  }

  var title: String {
    switch self {
    case .tab(let tab):
      return "Close tab \(tab.title.isEmpty ? tab.url : tab.title)?"
    case .window(let window):
      return "Close \(window.title.isEmpty ? window.applicationName : window.title)?"
    case .application(let name, _):
      return "Quit \(name)?"
    }
  }

  var actionTitle: String {
    switch self {
    case .tab: return "Close Tab"
    case .window: return "Close Window"
    case .application: return "Quit Application"
    }
  }
}

struct CloseConfirmationDecision {
  let confirmed: Bool
  let suppressFutureConfirmation: Bool
}

@MainActor
final class CloseCommandController {
  private let preferences: CloseConfirmationPreferences
  private let confirm: (CloseCommandTarget) -> CloseConfirmationDecision
  private let perform: (CloseCommandTarget) async throws -> Void
  private let reportError: (Error) -> Void
  private(set) var isHandlingClose = false

  init(
    preferences: CloseConfirmationPreferences,
    confirm: @escaping (CloseCommandTarget) -> CloseConfirmationDecision,
    perform: @escaping (CloseCommandTarget) async throws -> Void,
    reportError: @escaping (Error) -> Void
  ) {
    self.preferences = preferences
    self.confirm = confirm
    self.perform = perform
    self.reportError = reportError
  }

  func close(_ target: CloseCommandTarget, beforePerform: () -> Void) async {
    guard !isHandlingClose else { return }
    isHandlingClose = true
    defer { isHandlingClose = false }

    if preferences.requiresConfirmation {
      let decision = confirm(target)
      guard decision.confirmed else { return }
      if decision.suppressFutureConfirmation {
        preferences.requiresConfirmation = false
      }
    }

    beforePerform()
    do {
      try await perform(target)
    } catch {
      reportError(error)
    }
  }

  static func live(
    browserTabs: any BrowserTabClient = AppleScriptBrowserTabClient()
  ) -> CloseCommandController {
    let closer = AXWindowCloser()
    return CloseCommandController(
      preferences: .shared,
      confirm: { target in
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = target.title
        switch target {
        case .tab(let tab):
          alert.informativeText =
            "This closes only the selected tab in \(tab.browserName). "
            + "The browser may ask you to confirm unsaved changes."
        case .window(let window):
          alert.informativeText =
            "This closes the selected window in \(window.applicationName). "
            + "The app may ask you to save changes."
        case .application:
          alert.informativeText =
            "This asks the selected application to quit, including its other windows. "
            + "The app may ask you to save changes."
        }
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: target.actionTitle)
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = "Don't ask again"
        alert.window.level = .modalPanel
        NSApplication.shared.activate(ignoringOtherApps: true)
        let response = alert.runModal()
        return CloseConfirmationDecision(
          confirmed: response == .alertSecondButtonReturn,
          suppressFutureConfirmation: alert.suppressionButton?.state == .on)
      },
      perform: { target in
        switch target {
        case .tab(let tab): try await browserTabs.close(tab)
        case .window(let window): try await closer.closeWindow(window)
        case .application(_, let windows): try await closer.quitApplication(windows: windows)
        }
      },
      reportError: { error in
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Could Not Close Selection"
        alert.informativeText = error.localizedDescription
        alert.addButton(withTitle: "OK")
        NSApplication.shared.activate(ignoringOtherApps: true)
        alert.runModal()
      }
    )
  }
}
