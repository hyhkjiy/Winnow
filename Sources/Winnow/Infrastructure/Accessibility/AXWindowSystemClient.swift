import AppKit
import ApplicationServices
import Foundation

struct RunningApplicationSnapshot: Equatable, Sendable {
  let processIdentifier: pid_t
  let bundleIdentifier: String?
  let bundleURL: URL?
  let localizedName: String
  let isRegularApplication: Bool
  let isAccessoryApplication: Bool
  let isTerminated: Bool
}

struct AXWindowSnapshot: Sendable {
  let reference: AXWindowReference
  let windowServerIdentifier: CGWindowID?
  let role: String?
  let subrole: String?
  let title: String?
  let accessibilityIdentifier: String?
  let supportsRaiseAction: Bool
  let hasWindowControls: Bool
  let isMinimized: Bool
  let frame: CGRect?

  init(
    reference: AXWindowReference,
    windowServerIdentifier: CGWindowID? = nil,
    role: String?,
    subrole: String?,
    title: String?,
    accessibilityIdentifier: String?,
    supportsRaiseAction: Bool = true,
    hasWindowControls: Bool = true,
    isMinimized: Bool,
    frame: CGRect? = nil
  ) {
    self.reference = reference
    self.windowServerIdentifier = windowServerIdentifier
    self.role = role
    self.subrole = subrole
    self.title = title
    self.accessibilityIdentifier = accessibilityIdentifier
    self.supportsRaiseAction = supportsRaiseAction
    self.hasWindowControls = hasWindowControls
    self.isMinimized = isMinimized
    self.frame = frame
  }
}

enum AXWindowSystemError: Error, Equatable {
  case accessibility(AXError)
  case invalidAttributeValue(String)
  case deadlineExceeded
}

protocol AXWindowSystemClient: Sendable {
  var isProcessTrusted: Bool { get }

  func runningApplications() -> [RunningApplicationSnapshot]
  func windows(for processIdentifier: pid_t) throws -> [AXWindowSnapshot]
  func selectWindowFromMenu(processIdentifier: pid_t, title: String) throws -> Bool
  func unhideApplication(processIdentifier: pid_t) -> Bool
  func activateApplication(processIdentifier: pid_t) -> Bool
  func setWindowMinimized(_ reference: AXWindowReference, minimized: Bool) throws
  func raiseWindow(_ reference: AXWindowReference) throws
  func setWindowMain(_ reference: AXWindowReference) throws
  func setWindowFocused(_ reference: AXWindowReference) throws
}

final class LiveAXWindowSystemClient: AXWindowSystemClient, @unchecked Sendable {
  typealias AttributeValueCopier = @Sendable (
    AXUIElement,
    CFString,
    UnsafeMutablePointer<CFTypeRef?>
  ) -> AXError

  typealias MultipleAttributeValuesCopier = @Sendable (
    AXUIElement,
    CFArray,
    UnsafeMutablePointer<CFArray?>
  ) -> AXError

  private static let batchedWindowAttributes: CFArray = [
    kAXRoleAttribute as CFString,
    kAXSubroleAttribute as CFString,
    kAXTitleAttribute as CFString,
    kAXIdentifierAttribute as CFString,
    kAXMinimizedAttribute as CFString,
    kAXPositionAttribute as CFString,
    kAXSizeAttribute as CFString,
  ] as CFArray

  private let identityBridge: WindowIdentityBridge
  private let messagingTimeout: Float
  private let processScanBudget: TimeInterval
  private let menuSearchBudget: TimeInterval
  private let copyAttributeValue: AttributeValueCopier
  private let copyMultipleAttributeValues: MultipleAttributeValuesCopier?

  init(
    identityBridge: WindowIdentityBridge = WindowIdentityBridge(),
    messagingTimeout: Float = 0.15,
    processScanBudget: TimeInterval = 0.4,
    menuSearchBudget: TimeInterval = 0.5,
    copyAttributeValue: AttributeValueCopier? = nil,
    copyMultipleAttributeValues: MultipleAttributeValuesCopier? = nil
  ) {
    self.identityBridge = identityBridge
    self.messagingTimeout = messagingTimeout
    self.processScanBudget = processScanBudget
    self.menuSearchBudget = menuSearchBudget
    if let copyAttributeValue {
      self.copyAttributeValue = copyAttributeValue
      self.copyMultipleAttributeValues = copyMultipleAttributeValues
    } else {
      self.copyAttributeValue = {
        AXUIElementCopyAttributeValue($0, $1, $2)
      }
      self.copyMultipleAttributeValues =
        copyMultipleAttributeValues ?? {
          AXUIElementCopyMultipleAttributeValues($0, $1, [], $2)
        }
    }
  }

  var isProcessTrusted: Bool {
    AXIsProcessTrusted()
  }

  func runningApplications() -> [RunningApplicationSnapshot] {
    NSWorkspace.shared.runningApplications.map { application in
      RunningApplicationSnapshot(
        processIdentifier: application.processIdentifier,
        bundleIdentifier: application.bundleIdentifier,
        bundleURL: application.bundleURL,
        localizedName: application.localizedName ?? "",
        isRegularApplication: application.activationPolicy == .regular,
        isAccessoryApplication: application.activationPolicy == .accessory,
        isTerminated: application.isTerminated
      )
    }
  }

  func windows(for processIdentifier: pid_t) throws -> [AXWindowSnapshot] {
    let deadline = ProcessInfo.processInfo.systemUptime + processScanBudget
    let application = AXUIElementCreateApplication(processIdentifier)
    let timeoutError = AXUIElementSetMessagingTimeout(application, messagingTimeout)
    if timeoutError == .apiDisabled {
      throw AXWindowSystemError.accessibility(timeoutError)
    }

    try ensureWithinDeadline(deadline)
    let windowElements =
      try copyBestEffortAttribute(
        application,
        attribute: kAXWindowsAttribute,
        as: [AXUIElement].self,
        deadline: deadline
      ) ?? []
    let childElements =
      try copyBestEffortAttribute(
        application,
        attribute: kAXChildrenAttribute,
        as: [AXUIElement].self,
        deadline: deadline
      ) ?? []
    let focusedWindow = try copyBestEffortAttribute(
      application,
      attribute: kAXFocusedWindowAttribute,
      as: AXUIElement.self,
      deadline: deadline
    )
    let mainWindow = try copyBestEffortAttribute(
      application,
      attribute: kAXMainWindowAttribute,
      as: AXUIElement.self,
      deadline: deadline
    )
    var elements: [AXUIElement] = []
    var seenByHash: [CFHashCode: [AXUIElement]] = [:]
    for element in windowElements + childElements + [focusedWindow, mainWindow].compactMap({ $0 }) {
      let hash = CFHash(element)
      if let bucket = seenByHash[hash], bucket.contains(where: { CFEqual($0, element) }) {
        continue
      }
      seenByHash[hash, default: []].append(element)
      elements.append(element)
    }

    var snapshots: [AXWindowSnapshot] = []
    for element in elements {
      try ensureWithinDeadline(deadline)
      do {
        let timeoutError = AXUIElementSetMessagingTimeout(element, messagingTimeout)
        if timeoutError == .apiDisabled {
          throw AXWindowSystemError.accessibility(timeoutError)
        }

        if let snapshot = try readWindowSnapshot(element, deadline: deadline) {
          snapshots.append(snapshot)
        }
      } catch AXWindowSystemError.accessibility(.apiDisabled) {
        throw AXWindowSystemError.accessibility(.apiDisabled)
      } catch AXWindowSystemError.deadlineExceeded {
        throw AXWindowSystemError.deadlineExceeded
      } catch {
        if !isProcessTrusted {
          throw AXWindowSystemError.accessibility(.apiDisabled)
        }
        // 扫描期间窗口恰好关闭（invalidUIElement）或个别属性类型异常，只影响这一个元素，
        // 跳过它即可，不应让整个进程的扫描失败。应用无响应等其他错误仍向上传播。
        if Self.isElementLocalFailure(error) {
          continue
        }
        throw error
      }
    }
    return snapshots
  }

  private struct RawWindowAttributes {
    let role: String?
    let subrole: String?
    let title: String?
    let accessibilityIdentifier: String?
    let isMinimized: Bool
    let frame: CGRect?
  }

  private func readWindowSnapshot(
    _ element: AXUIElement,
    deadline: TimeInterval
  ) throws -> AXWindowSnapshot? {
    let attributes: RawWindowAttributes
    if let copyMultipleAttributeValues,
      let batched = try copyBatchedWindowAttributes(
        element,
        deadline: deadline,
        copier: copyMultipleAttributeValues
      )
    {
      guard batched.role == kAXWindowRole as String else {
        return nil
      }
      attributes = batched
    } else {
      // 非批量路径先读 role，尽早跳过菜单栏等非窗口元素，避免为它们申请引用或继续 IPC。
      let role = try copyBestEffortAttribute(
        element,
        attribute: kAXRoleAttribute,
        as: String.self,
        deadline: deadline
      )
      guard role == kAXWindowRole as String else {
        return nil
      }
      let subrole = try copyBestEffortAttribute(
        element,
        attribute: kAXSubroleAttribute,
        as: String.self,
        deadline: deadline
      )
      if let subrole,
        subrole == kAXFloatingWindowSubrole as String
          || subrole == kAXSystemFloatingWindowSubrole as String
      {
        return nil
      }
      let title = try copyBestEffortAttribute(
        element,
        attribute: kAXTitleAttribute,
        as: String.self,
        deadline: deadline
      )
      let accessibilityIdentifier = try copyBestEffortAttribute(
        element,
        attribute: kAXIdentifierAttribute,
        as: String.self,
        deadline: deadline
      )
      let isMinimized =
        try copyBestEffortAttribute(
          element,
          attribute: kAXMinimizedAttribute,
          as: Bool.self,
          deadline: deadline
        ) ?? false
      let frame = try copyBestEffortFrame(element, deadline: deadline)
      attributes = RawWindowAttributes(
        role: role,
        subrole: subrole,
        title: title,
        accessibilityIdentifier: accessibilityIdentifier,
        isMinimized: isMinimized,
        frame: frame
      )
    }

    if let subrole = attributes.subrole,
      subrole == kAXFloatingWindowSubrole as String
        || subrole == kAXSystemFloatingWindowSubrole as String
    {
      return nil
    }

    let supportsRaiseAction: Bool
    let hasWindowControls: Bool
    if let subrole = attributes.subrole,
      subrole == kAXStandardWindowSubrole as String
        || subrole == kAXDialogSubrole as String
    {
      // AXWindowDiscovery.shouldInclude 对标准窗口和对话框直接放行，无需再查询动作与属性名。
      supportsRaiseAction = true
      hasWindowControls = true
    } else {
      let actionNames = try copyBestEffortActionNames(element, deadline: deadline)
      let attributeNames = try copyBestEffortAttributeNames(element, deadline: deadline)
      supportsRaiseAction = actionNames.contains(kAXRaiseAction as String)
      hasWindowControls = Self.hasWindowControls(attributeNames: attributeNames)
    }

    return AXWindowSnapshot(
      reference: AXWindowReference(element: element),
      windowServerIdentifier: identityBridge.windowServerIdentifier(for: element),
      role: attributes.role,
      subrole: attributes.subrole,
      title: attributes.title,
      accessibilityIdentifier: attributes.accessibilityIdentifier,
      supportsRaiseAction: supportsRaiseAction,
      hasWindowControls: hasWindowControls,
      isMinimized: attributes.isMinimized,
      frame: attributes.frame
    )
  }

  private func copyBatchedWindowAttributes(
    _ element: AXUIElement,
    deadline: TimeInterval,
    copier: MultipleAttributeValuesCopier
  ) throws -> RawWindowAttributes? {
    try ensureWithinDeadline(deadline)
    var rawValues: CFArray?
    let error = copier(element, Self.batchedWindowAttributes, &rawValues)
    switch error {
    case .success:
      guard let rawValues, CFArrayGetCount(rawValues) == 7 else {
        return nil
      }
      func slotValue<T>(at index: Int, attribute: String, as type: T.Type) throws -> T? {
        guard let rawPointer = CFArrayGetValueAtIndex(rawValues, index) else {
          return nil
        }
        let value = Unmanaged<CFTypeRef>.fromOpaque(rawPointer).takeUnretainedValue()
        if CFGetTypeID(value) == AXValueGetTypeID() {
          let axValue = value as! AXValue
          if AXValueGetType(axValue) == .axError {
            var slotError: AXError = .success
            if AXValueGetValue(axValue, .axError, &slotError) {
              switch slotError {
              case .success, .noValue, .attributeUnsupported, .notImplemented:
                return nil
              case .apiDisabled:
                throw AXWindowSystemError.accessibility(.apiDisabled)
              default:
                throw AXWindowSystemError.accessibility(slotError)
              }
            }
            return nil
          }
        }
        guard let typed = value as? T else {
          throw AXWindowSystemError.invalidAttributeValue(attribute)
        }
        return typed
      }

      let role = try slotValue(at: 0, attribute: kAXRoleAttribute, as: String.self)
      guard role == kAXWindowRole as String else {
        return RawWindowAttributes(
          role: role,
          subrole: nil,
          title: nil,
          accessibilityIdentifier: nil,
          isMinimized: false,
          frame: nil
        )
      }
      let subrole = try slotValue(at: 1, attribute: kAXSubroleAttribute, as: String.self)
      if let subrole,
        subrole == kAXFloatingWindowSubrole as String
          || subrole == kAXSystemFloatingWindowSubrole as String
      {
        return RawWindowAttributes(
          role: role,
          subrole: subrole,
          title: nil,
          accessibilityIdentifier: nil,
          isMinimized: false,
          frame: nil
        )
      }
      let title = try slotValue(at: 2, attribute: kAXTitleAttribute, as: String.self)
      let accessibilityIdentifier = try slotValue(
        at: 3, attribute: kAXIdentifierAttribute, as: String.self)
      let isMinimized =
        try slotValue(at: 4, attribute: kAXMinimizedAttribute, as: Bool.self) ?? false
      let positionValue = try slotValue(at: 5, attribute: kAXPositionAttribute, as: AXValue.self)
      let sizeValue = try slotValue(at: 6, attribute: kAXSizeAttribute, as: AXValue.self)
      var frame: CGRect?
      if let positionValue, let sizeValue {
        var position = CGPoint.zero
        var size = CGSize.zero
        if AXValueGetValue(positionValue, .cgPoint, &position),
          AXValueGetValue(sizeValue, .cgSize, &size)
        {
          frame = CGRect(origin: position, size: size)
        }
      }
      return RawWindowAttributes(
        role: role,
        subrole: subrole,
        title: title,
        accessibilityIdentifier: accessibilityIdentifier,
        isMinimized: isMinimized,
        frame: frame
      )
    case .apiDisabled:
      throw AXWindowSystemError.accessibility(.apiDisabled)
    case .notImplemented:
      return nil
    default:
      guard isProcessTrusted else {
        throw AXWindowSystemError.accessibility(.apiDisabled)
      }
      throw AXWindowSystemError.accessibility(error)
    }
  }

  static func isElementLocalFailure(_ error: Error) -> Bool {
    switch error {
    case AXWindowSystemError.accessibility(.invalidUIElement),
      AXWindowSystemError.invalidAttributeValue:
      true
    default:
      false
    }
  }

  private func copyBestEffortActionNames(
    _ element: AXUIElement,
    deadline: TimeInterval
  ) throws -> [String] {
    try ensureWithinDeadline(deadline)
    var rawNames: CFArray?
    let error = AXUIElementCopyActionNames(element, &rawNames)
    if error == .success {
      return rawNames as? [String] ?? []
    }
    if error == .apiDisabled || !isProcessTrusted {
      throw AXWindowSystemError.accessibility(.apiDisabled)
    }
    if error == .notImplemented {
      return []
    }
    throw AXWindowSystemError.accessibility(error)
  }

  private func copyBestEffortAttributeNames(
    _ element: AXUIElement,
    deadline: TimeInterval
  ) throws -> [String] {
    try ensureWithinDeadline(deadline)
    var rawNames: CFArray?
    let error = AXUIElementCopyAttributeNames(element, &rawNames)
    if error == .success {
      return rawNames as? [String] ?? []
    }
    if error == .apiDisabled || !isProcessTrusted {
      throw AXWindowSystemError.accessibility(.apiDisabled)
    }
    if error == .notImplemented {
      return []
    }
    throw AXWindowSystemError.accessibility(error)
  }

  private static func hasWindowControls(
    attributeNames: [String]
  ) -> Bool {
    let controlAttributes = [
      kAXCloseButtonAttribute,
      kAXMinimizeButtonAttribute,
      kAXZoomButtonAttribute,
      kAXFullScreenButtonAttribute,
    ]
    return controlAttributes.contains { attribute in
      attributeNames.contains(attribute as String)
    }
  }

  func selectWindowFromMenu(
    processIdentifier: pid_t,
    title: String
  ) throws -> Bool {
    // 目标应用卡死时，默认约 6 秒的消息超时乘以数百个菜单元素会长时间阻塞激活队列；
    // 这里沿用扫描时的短超时，并给整个菜单遍历设置总预算。
    let deadline = ProcessInfo.processInfo.systemUptime + menuSearchBudget
    let application = AXUIElementCreateApplication(processIdentifier)
    let timeoutError = AXUIElementSetMessagingTimeout(application, messagingTimeout)
    if timeoutError == .apiDisabled {
      throw AXWindowSystemError.accessibility(timeoutError)
    }
    guard
      let menuBar = try copyBestEffortAttribute(
        application,
        attribute: kAXMenuBarAttribute,
        as: AXUIElement.self,
        deadline: deadline
      )
    else {
      return false
    }

    var remainingElements = 400
    var visitedElements: Set<CFHashCode> = []
    let matches = try matchingMenuItems(
      in: menuBar,
      title: title,
      depth: 0,
      deadline: deadline,
      remainingElements: &remainingElements,
      visitedElements: &visitedElements
    )
    guard matches.count == 1, let item = matches.first else {
      return false
    }

    let error = AXUIElementPerformAction(
      item,
      kAXPressAction as CFString
    )
    return error == .success
  }

  private func copyBestEffortFrame(
    _ element: AXUIElement,
    deadline: TimeInterval
  ) throws -> CGRect? {
    guard
      let positionValue = try copyBestEffortAttribute(
        element,
        attribute: kAXPositionAttribute,
        as: AXValue.self,
        deadline: deadline
      ),
      let sizeValue = try copyBestEffortAttribute(
        element,
        attribute: kAXSizeAttribute,
        as: AXValue.self,
        deadline: deadline
      )
    else {
      return nil
    }

    var position = CGPoint.zero
    var size = CGSize.zero
    guard
      AXValueGetValue(positionValue, .cgPoint, &position),
      AXValueGetValue(sizeValue, .cgSize, &size)
    else {
      return nil
    }
    return CGRect(origin: position, size: size)
  }

  private func matchingMenuItems(
    in element: AXUIElement,
    title: String,
    depth: Int,
    deadline: TimeInterval,
    remainingElements: inout Int,
    visitedElements: inout Set<CFHashCode>
  ) throws -> [AXUIElement] {
    guard depth <= 5, remainingElements > 0 else {
      return []
    }
    remainingElements -= 1
    AXUIElementSetMessagingTimeout(element, messagingTimeout)

    let elementHash = CFHash(element)
    guard visitedElements.insert(elementHash).inserted else {
      return []
    }

    let role = try copyBestEffortAttribute(
      element,
      attribute: kAXRoleAttribute,
      as: String.self,
      deadline: deadline
    )
    let elementTitle = try copyBestEffortAttribute(
      element,
      attribute: kAXTitleAttribute,
      as: String.self,
      deadline: deadline
    )?.trimmingCharacters(in: .whitespacesAndNewlines)
    var matches: [AXUIElement] = []
    if role == kAXMenuItemRole as String, elementTitle == title {
      matches.append(element)
    }

    let children =
      try copyBestEffortAttribute(
        element,
        attribute: kAXChildrenAttribute,
        as: [AXUIElement].self,
        deadline: deadline
      ) ?? []
    for child in children {
      matches.append(
        contentsOf: try matchingMenuItems(
          in: child,
          title: title,
          depth: depth + 1,
          deadline: deadline,
          remainingElements: &remainingElements,
          visitedElements: &visitedElements
        )
      )
      if matches.count > 1 {
        return matches
      }
    }
    return matches
  }

  private func copyBestEffortAttribute<T>(
    _ element: AXUIElement,
    attribute: String,
    as type: T.Type,
    deadline: TimeInterval? = nil
  ) throws -> T? {
    if let deadline {
      try ensureWithinDeadline(deadline)
    }
    do {
      return try copyOptionalAttribute(
        element,
        attribute: attribute,
        as: type
      )
    } catch AXWindowSystemError.accessibility(.apiDisabled) {
      throw AXWindowSystemError.accessibility(.apiDisabled)
    } catch AXWindowSystemError.accessibility(.notImplemented) {
      return nil
    } catch {
      guard isProcessTrusted else {
        throw AXWindowSystemError.accessibility(.apiDisabled)
      }
      throw error
    }
  }

  private func ensureWithinDeadline(_ deadline: TimeInterval) throws {
    guard ProcessInfo.processInfo.systemUptime < deadline else {
      throw AXWindowSystemError.deadlineExceeded
    }
  }

  func unhideApplication(processIdentifier: pid_t) -> Bool {
    guard let application = NSRunningApplication(processIdentifier: processIdentifier) else {
      return false
    }

    if application.isHidden {
      return application.unhide()
    }

    return true
  }

  func activateApplication(processIdentifier: pid_t) -> Bool {
    guard let application = NSRunningApplication(processIdentifier: processIdentifier) else {
      return false
    }

    return application.activate(options: [])
  }

  func setWindowMinimized(_ reference: AXWindowReference, minimized: Bool) throws {
    try setAttribute(
      reference.element,
      attribute: kAXMinimizedAttribute,
      value: minimized ? kCFBooleanTrue : kCFBooleanFalse
    )
  }

  func raiseWindow(_ reference: AXWindowReference) throws {
    let error = AXUIElementPerformAction(
      reference.element,
      kAXRaiseAction as CFString
    )
    try throwIfNeeded(error)
  }

  func setWindowMain(_ reference: AXWindowReference) throws {
    try setAttribute(
      reference.element,
      attribute: kAXMainAttribute,
      value: kCFBooleanTrue
    )
  }

  func setWindowFocused(_ reference: AXWindowReference) throws {
    try setAttribute(
      reference.element,
      attribute: kAXFocusedAttribute,
      value: kCFBooleanTrue
    )
  }

  private func copyOptionalAttribute<T>(
    _ element: AXUIElement,
    attribute: String,
    as type: T.Type
  ) throws -> T? {
    var value: CFTypeRef?
    let error = copyAttributeValue(
      element,
      attribute as CFString,
      &value
    )

    switch error {
    case .success:
      guard let value else {
        return nil
      }
      guard let typedValue = value as? T else {
        throw AXWindowSystemError.invalidAttributeValue(attribute)
      }
      return typedValue
    case .noValue, .attributeUnsupported:
      return nil
    default:
      throw AXWindowSystemError.accessibility(error)
    }
  }

  private func setAttribute(
    _ element: AXUIElement,
    attribute: String,
    value: CFTypeRef
  ) throws {
    let error = AXUIElementSetAttributeValue(
      element,
      attribute as CFString,
      value
    )
    try throwIfNeeded(error)
  }

  private func throwIfNeeded(_ error: AXError) throws {
    guard error == .success else {
      throw AXWindowSystemError.accessibility(error)
    }
  }
}
