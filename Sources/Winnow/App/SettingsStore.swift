import Foundation
import Observation

@Observable
final class SettingsStore {
  static let shared = SettingsStore()
  static let workSourceColorsDidChangeNotification = Notification.Name(
    "Winnow.workSourceColorsDidChange")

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

  private(set) var workSourceColorOverrides: [String: String] {
    didSet {
      if workSourceColorOverrides.isEmpty {
        defaults.removeObject(forKey: Keys.workSourceBadgeColors)
      } else {
        defaults.set(workSourceColorOverrides, forKey: Keys.workSourceBadgeColors)
      }
      NotificationCenter.default.post(
        name: Self.workSourceColorsDidChangeNotification, object: self)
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

    if let rawOverrides = defaults.dictionary(forKey: Keys.workSourceBadgeColors)
      as? [String: String]
    {
      var validated: [String: String] = [:]
      for (key, value) in rawOverrides {
        if let source = WorkSource(rawValue: key),
          let normalized = WorkSourceBadgePalette.normalizedHex(value),
          normalized != WorkSourceBadgePalette.defaultHex(for: source)
        {
          validated[key] = normalized
        }
      }
      workSourceColorOverrides = validated
    } else {
      workSourceColorOverrides = [:]
    }
  }

  func sourceBadgeHex(for source: WorkSource) -> String {
    workSourceColorOverrides[source.rawValue] ?? WorkSourceBadgePalette.defaultHex(for: source)
  }

  func isSourceBadgeColorCustomized(for source: WorkSource) -> Bool {
    workSourceColorOverrides[source.rawValue] != nil
  }

  func setSourceBadgeHex(_ hex: String?, for source: WorkSource) {
    let defaultHex = WorkSourceBadgePalette.defaultHex(for: source)
    guard let raw = hex else {
      if workSourceColorOverrides[source.rawValue] != nil {
        workSourceColorOverrides.removeValue(forKey: source.rawValue)
      }
      return
    }
    guard let normalized = WorkSourceBadgePalette.normalizedHex(raw) else { return }
    if normalized == defaultHex {
      if workSourceColorOverrides[source.rawValue] != nil {
        workSourceColorOverrides.removeValue(forKey: source.rawValue)
      }
    } else if workSourceColorOverrides[source.rawValue] != normalized {
      workSourceColorOverrides[source.rawValue] = normalized
    }
  }

  func resetAllSourceBadgeColors() {
    guard !workSourceColorOverrides.isEmpty else { return }
    workSourceColorOverrides = [:]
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
    static let workSourceBadgeColors = "work.sourceBadgeColors"
  }
}
