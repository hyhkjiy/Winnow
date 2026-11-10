import Foundation

final class CloseConfirmationPreferences {
  static let shared = CloseConfirmationPreferences()

  private let defaults: UserDefaults
  private let key = "requiresCloseConfirmation"

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
  }

  var requiresConfirmation: Bool {
    get {
      defaults.object(forKey: key) == nil ? true : defaults.bool(forKey: key)
    }
    set {
      defaults.set(newValue, forKey: key)
    }
  }
}
