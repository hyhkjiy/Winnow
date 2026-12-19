import Foundation
import Observation

@MainActor
@Observable
final class HotKeyCoordinator {
  let settings: SettingsStore
  @ObservationIgnored private let registerers: [HotKeyAction: any GlobalHotKeyRegistering]
  @ObservationIgnored private let systemChecker: any SystemHotKeyChecking
  @ObservationIgnored var onTrigger: ((HotKeyAction) -> Void)?

  private(set) var states: [HotKeyAction: ShortcutRegistrationState]
  private(set) var isRecording = false

  init(
    settings: SettingsStore,
    makeRegisterer: (HotKeyAction) -> any GlobalHotKeyRegistering = { action in
      GlobalHotKeyManager(identifier: action.carbonID)
    },
    systemChecker: any SystemHotKeyChecking = LiveSystemHotKeyChecker()
  ) {
    self.settings = settings
    self.systemChecker = systemChecker

    var map: [HotKeyAction: any GlobalHotKeyRegistering] = [:]
    for action in HotKeyAction.allCases where action.isGlobal {
      map[action] = makeRegisterer(action)
    }
    self.registerers = map

    var initialStates: [HotKeyAction: ShortcutRegistrationState] = [:]
    for action in HotKeyAction.allCases {
      initialStates[action] = settings.shortcut(for: action) == nil ? .disabled : .active
    }
    self.states = initialStates

    for (action, registerer) in map {
      registerer.onPressed = { [weak self] in
        guard let self, !self.isRecording else { return }
        self.onTrigger?(action)
      }
    }
  }

  func state(for action: HotKeyAction) -> ShortcutRegistrationState {
    states[action] ?? .disabled
  }

  func applyAll() {
    for action in HotKeyAction.allCases {
      applyConfiguredShortcut(for: action)
    }
  }

  func unregisterAll() {
    for registerer in registerers.values {
      registerer.unregister()
    }
  }

  func setRecording(_ recording: Bool) {
    guard isRecording != recording else { return }
    isRecording = recording
    if recording {
      unregisterAll()
    } else {
      applyAll()
    }
  }

  @discardableResult
  func update(_ action: HotKeyAction, to shortcut: KeyShortcut?) -> ShortcutRegistrationState {
    let validation = ShortcutValidator.validate(
      shortcut,
      for: action,
      existing: settings.allShortcuts,
      systemChecker: systemChecker
    )

    if case .invalid(let reason) = validation {
      return .failed(reason)
    }

    guard let shortcut else {
      registerers[action]?.unregister()
      settings.setShortcut(nil, for: action)
      states[action] = .disabled
      return .disabled
    }

    if action.isGlobal, let registerer = registerers[action] {
      let result = registerer.register(
        keyCode: shortcut.keyCode,
        modifiers: shortcut.carbonModifiers
      )
      if case .failure(let status) = result {
        if isRecording {
          registerer.unregister()
        } else {
          restoreGlobalRegistration(for: action)
        }
        return .failed(GlobalHotKeyManager.describe(status: status))
      }
    }

    settings.setShortcut(shortcut, for: action)
    let nextState: ShortcutRegistrationState =
      if case .warning(let warning) = validation {
        .activeWithWarning(warning)
      } else {
        .active
      }
    states[action] = nextState
    return nextState
  }

  @discardableResult
  func reset(_ action: HotKeyAction) -> ShortcutRegistrationState {
    update(action, to: action.defaultShortcut)
  }

  func resetAll() {
    for action in HotKeyAction.allCases {
      registerers[action]?.unregister()
    }
    for action in HotKeyAction.allCases {
      settings.setShortcut(action.defaultShortcut, for: action)
    }
    if !isRecording {
      applyAll()
    } else {
      for action in HotKeyAction.allCases {
        states[action] = evaluationStateForSavedShortcut(action)
      }
    }
  }

  private func applyConfiguredShortcut(for action: HotKeyAction) {
    guard let shortcut = settings.shortcut(for: action) else {
      registerers[action]?.unregister()
      states[action] = .disabled
      return
    }

    guard action.isGlobal, let registerer = registerers[action] else {
      states[action] = .active
      return
    }

    guard !isRecording else {
      states[action] = evaluationStateForSavedShortcut(action)
      return
    }

    let result = registerer.register(
      keyCode: shortcut.keyCode,
      modifiers: shortcut.carbonModifiers
    )
    switch result {
    case .success:
      states[action] = evaluationStateForSavedShortcut(action)
    case .failure(let status):
      states[action] = .failed(GlobalHotKeyManager.describe(status: status))
    }
  }

  private func restoreGlobalRegistration(for action: HotKeyAction) {
    guard let registerer = registerers[action] else { return }
    guard let previous = settings.shortcut(for: action) else {
      registerer.unregister()
      return
    }
    _ = registerer.register(keyCode: previous.keyCode, modifiers: previous.carbonModifiers)
  }

  private func evaluationStateForSavedShortcut(_ action: HotKeyAction) -> ShortcutRegistrationState {
    guard let shortcut = settings.shortcut(for: action) else {
      return .disabled
    }
    if action.isGlobal && systemChecker.hasConflict(with: shortcut) {
      return .activeWithWarning(ShortcutValidator.systemConflictWarning)
    }
    return .active
  }
}
