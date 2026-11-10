import AppKit
import ApplicationServices
import Foundation

enum AXWindowClosingError: Error, LocalizedError, Equatable {
  case permissionRequired
  case unavailableWindow
  case applicationChanged
  case closeUnavailable
  case accessibility(Int32)
  case quitRejected

  var errorDescription: String? {
    switch self {
    case .permissionRequired:
      return "Accessibility permission is required to close this window."
    case .unavailableWindow:
      return
        "This window can no longer be identified safely. Refresh the window list and try again."
    case .applicationChanged:
      return "The application has changed or quit. Refresh the window list and try again."
    case .closeUnavailable:
      return "This window does not provide an enabled Close button."
    case .accessibility:
      return "The application could not process the close request. Try again after it responds."
    case .quitRejected:
      return "The application did not accept the quit request. It may require your attention."
    }
  }
}

struct WindowClosingApplication: Equatable, Sendable {
  let processIdentifier: pid_t
  let bundleIdentifier: String?
  let launchDate: Date?
}

protocol AXWindowClosingClient: Sendable {
  var isProcessTrusted: Bool { get }
  func application(for processIdentifier: pid_t) -> WindowClosingApplication?
  func owner(of reference: AXWindowReference) throws -> pid_t
  func pressCloseButton(of reference: AXWindowReference) throws
  func terminate(_ application: WindowClosingApplication) -> Bool
}

final class AXWindowCloser: @unchecked Sendable {
  private let client: any AXWindowClosingClient
  private let queue: DispatchQueue

  init(
    client: any AXWindowClosingClient = LiveAXWindowClosingClient(),
    queue: DispatchQueue = DispatchQueue(
      label: "app.winnow.accessibility.closing", qos: .userInitiated)
  ) {
    self.client = client
    self.queue = queue
  }

  func closeWindow(_ window: WindowItem) async throws {
    try await perform { [client] in
      guard client.isProcessTrusted else { throw AXWindowClosingError.permissionRequired }
      guard let reference = window.accessibilityReference else {
        throw AXWindowClosingError.unavailableWindow
      }
      let application = try Self.resolve(window, client: client)
      try Self.validateReference(window, client: client)
      guard client.application(for: application.processIdentifier) == application else {
        throw AXWindowClosingError.applicationChanged
      }
      try client.pressCloseButton(of: reference)
    }
  }

  func quitApplication(windows: [WindowItem]) async throws {
    try await perform { [client] in
      guard !windows.isEmpty else { throw AXWindowClosingError.applicationChanged }
      guard client.isProcessTrusted else { throw AXWindowClosingError.permissionRequired }
      var applications: [WindowClosingApplication] = []
      var verifiedProcesses: Set<pid_t> = []
      // Validate every represented process before sending any quit request.
      for window in windows {
        let application = try Self.resolve(window, client: client)
        if window.accessibilityReference != nil {
          try Self.validateReference(window, client: client)
          verifiedProcesses.insert(window.processIdentifier)
        }
        if !applications.contains(application) { applications.append(application) }
      }
      guard applications.allSatisfy({ verifiedProcesses.contains($0.processIdentifier) }) else {
        throw AXWindowClosingError.unavailableWindow
      }
      guard applications.allSatisfy({ client.application(for: $0.processIdentifier) == $0 }) else {
        throw AXWindowClosingError.applicationChanged
      }
      for application in applications {
        guard client.terminate(application) else { throw AXWindowClosingError.quitRejected }
      }
    }
  }

  private static func resolve(
    _ window: WindowItem, client: any AXWindowClosingClient
  ) throws -> WindowClosingApplication {
    guard window.processIdentifier > 0,
      let application = client.application(for: window.processIdentifier),
      application.processIdentifier == window.processIdentifier,
      application.launchDate != nil
    else { throw AXWindowClosingError.applicationChanged }
    if let expectedBundle = window.applicationBundleIdentifier,
      application.bundleIdentifier != expectedBundle
    {
      throw AXWindowClosingError.applicationChanged
    }
    return application
  }

  private static func validateReference(
    _ window: WindowItem, client: any AXWindowClosingClient
  ) throws {
    guard let reference = window.accessibilityReference,
      try client.owner(of: reference) == window.processIdentifier
    else { throw AXWindowClosingError.unavailableWindow }
    if case .accessibility(let processIdentifier, let token) = window.identity {
      guard processIdentifier == window.processIdentifier, token == reference.identityToken else {
        throw AXWindowClosingError.unavailableWindow
      }
    }
  }

  private func perform(_ operation: @escaping @Sendable () throws -> Void) async throws {
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
      queue.async {
        do {
          try operation()
          continuation.resume()
        } catch {
          continuation.resume(throwing: error)
        }
      }
    }
  }
}

struct LiveAXWindowClosingClient: AXWindowClosingClient {
  private let messagingTimeout: Float = 0.2

  var isProcessTrusted: Bool { AXIsProcessTrusted() }

  func application(for processIdentifier: pid_t) -> WindowClosingApplication? {
    guard let application = NSRunningApplication(processIdentifier: processIdentifier),
      !application.isTerminated
    else { return nil }
    return WindowClosingApplication(
      processIdentifier: application.processIdentifier,
      bundleIdentifier: application.bundleIdentifier,
      launchDate: application.launchDate)
  }

  func owner(of reference: AXWindowReference) throws -> pid_t {
    try check(AXUIElementSetMessagingTimeout(reference.element, messagingTimeout))
    try requireWindowRole(reference.element)
    var processIdentifier: pid_t = 0
    try check(AXUIElementGetPid(reference.element, &processIdentifier))
    return processIdentifier
  }

  func pressCloseButton(of reference: AXWindowReference) throws {
    let element = reference.element
    try check(AXUIElementSetMessagingTimeout(element, messagingTimeout))
    try requireWindowRole(element)
    var value: CFTypeRef?
    let result = AXUIElementCopyAttributeValue(element, kAXCloseButtonAttribute as CFString, &value)
    if result == .noValue || result == .attributeUnsupported {
      throw AXWindowClosingError.closeUnavailable
    }
    try check(result)
    guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else {
      throw AXWindowClosingError.closeUnavailable
    }
    let button = unsafeBitCast(value, to: AXUIElement.self)
    try check(AXUIElementSetMessagingTimeout(button, messagingTimeout))
    var windowPID: pid_t = 0
    var buttonPID: pid_t = 0
    try check(AXUIElementGetPid(element, &windowPID))
    try check(AXUIElementGetPid(button, &buttonPID))
    guard windowPID == buttonPID else { throw AXWindowClosingError.unavailableWindow }
    var enabled: CFTypeRef?
    try check(AXUIElementCopyAttributeValue(button, kAXEnabledAttribute as CFString, &enabled))
    guard enabled as? Bool == true else { throw AXWindowClosingError.closeUnavailable }
    var actions: CFArray?
    try check(AXUIElementCopyActionNames(button, &actions))
    guard (actions as? [String])?.contains(kAXPressAction as String) == true else {
      throw AXWindowClosingError.closeUnavailable
    }
    try check(AXUIElementPerformAction(button, kAXPressAction as CFString))
  }

  func terminate(_ target: WindowClosingApplication) -> Bool {
    guard let application = NSRunningApplication(processIdentifier: target.processIdentifier),
      !application.isTerminated,
      application.bundleIdentifier == target.bundleIdentifier,
      application.launchDate == target.launchDate
    else { return false }
    return application.terminate()
  }

  private func check(_ error: AXError) throws {
    guard error != .success else { return }
    if error == .apiDisabled { throw AXWindowClosingError.permissionRequired }
    if error == .invalidUIElement { throw AXWindowClosingError.unavailableWindow }
    throw AXWindowClosingError.accessibility(error.rawValue)
  }

  private func requireWindowRole(_ element: AXUIElement) throws {
    var role: CFTypeRef?
    try check(AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role))
    guard role as? String == kAXWindowRole as String else {
      throw AXWindowClosingError.unavailableWindow
    }
  }
}
