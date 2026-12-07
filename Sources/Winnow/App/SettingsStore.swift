import Foundation
import Observation

@Observable
final class SettingsStore {
  static let shared = SettingsStore()

  @ObservationIgnored private let defaults: UserDefaults
  @ObservationIgnored private let searchHintPresentationLimit: Int

  var requiresCloseConfirmation: Bool {
    didSet {
      defaults.set(requiresCloseConfirmation, forKey: Keys.requiresCloseConfirmation)
    }
  }

  var siteCatalogURL: URL {
    didSet {
      defaults.set(siteCatalogURL.path, forKey: Keys.siteCatalogPath)
    }
  }

  var chromeBookmarkDirectoryURL: URL? {
    didSet {
      if let chromeBookmarkDirectoryURL {
        defaults.set(chromeBookmarkDirectoryURL.path, forKey: Keys.chromeBookmarkDirectoryPath)
      } else {
        defaults.removeObject(forKey: Keys.chromeBookmarkDirectoryPath)
      }
    }
  }

  private(set) var searchHintPresentationCount: Int {
    didSet {
      defaults.set(searchHintPresentationCount, forKey: Keys.searchHintPresentationCount)
    }
  }

  init(defaults: UserDefaults = .standard, searchHintPresentationLimit: Int = 3) {
    self.defaults = defaults
    self.searchHintPresentationLimit = searchHintPresentationLimit

    requiresCloseConfirmation =
      defaults.object(forKey: Keys.requiresCloseConfirmation) == nil
      ? true
      : defaults.bool(forKey: Keys.requiresCloseConfirmation)

    if let path = defaults.string(forKey: Keys.siteCatalogPath), !path.isEmpty {
      siteCatalogURL = URL(fileURLWithPath: path)
    } else {
      siteCatalogURL = SiteStoragePaths.defaultCatalogURL
    }

    if let path = defaults.string(forKey: Keys.chromeBookmarkDirectoryPath), !path.isEmpty {
      chromeBookmarkDirectoryURL = URL(fileURLWithPath: path, isDirectory: true)
    } else {
      chromeBookmarkDirectoryURL = nil
    }

    searchHintPresentationCount = defaults.integer(forKey: Keys.searchHintPresentationCount)
  }

  func recordSearchHintPresentation() -> Bool {
    guard searchHintPresentationCount < searchHintPresentationLimit else {
      return false
    }
    searchHintPresentationCount += 1
    return true
  }

  private enum Keys {
    static let requiresCloseConfirmation = "requiresCloseConfirmation"
    static let siteCatalogPath = "siteCatalogPath"
    static let chromeBookmarkDirectoryPath = "chromeBookmarkDirectoryPath"
    static let searchHintPresentationCount = "searchHintPresentationCount"
  }
}
