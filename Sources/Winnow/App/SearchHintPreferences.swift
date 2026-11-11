import Foundation

final class SearchHintPreferences {
  static let shared = SearchHintPreferences()

  private let defaults: UserDefaults
  private let presentationCountKey = "searchHintPresentationCount"
  private let presentationLimit = 3

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
  }

  /// Returns true when the hint should be shown for this presentation.
  func recordPresentation() -> Bool {
    let count = defaults.integer(forKey: presentationCountKey)
    guard count < presentationLimit else { return false }
    defaults.set(count + 1, forKey: presentationCountKey)
    return true
  }
}
