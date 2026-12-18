import Foundation
import Observation

@Observable
final class SettingsStore {
  static let shared = SettingsStore()
  static let useReplyClassificationKey = "work.useReplyClassification"
  static let replyClassifierBackendKey = "work.replyClassifierBackend"
  static let replyClassifierOpenAIBaseURLKey = "work.replyClassifier.openAIBaseURL"
  static let replyClassifierOpenAIModelKey = "work.replyClassifier.openAIModel"
  static let replyClassifierDownloadSourceKey = "work.replyClassifier.downloadSource"
  static let replyClassifierLocalModelPathKey = "work.replyClassifier.localModelPath"
  static let defaultOpenAIBaseURL = "http://127.0.0.1:11434/v1"
  static let workSourceColorsDidChangeNotification = Notification.Name(
    "Winnow.workSourceColorsDidChange")
  static let replyClassificationDidChangeNotification = Notification.Name(
    "Winnow.replyClassificationDidChange")

  @ObservationIgnored private let defaults: UserDefaults
  @ObservationIgnored private let searchHintPresentationLimit: Int

  var requiresCloseConfirmation: Bool {
    didSet {
      defaults.set(requiresCloseConfirmation, forKey: Keys.requiresCloseConfirmation)
    }
  }

  var isReplyClassificationEnabled: Bool {
    didSet {
      guard oldValue != isReplyClassificationEnabled else { return }
      defaults.set(isReplyClassificationEnabled, forKey: Keys.useReplyClassification)
      notifyReplyClassificationChanged()
    }
  }

  var replyClassifierBackend: ReplyClassifierBackend {
    didSet {
      guard oldValue != replyClassifierBackend else { return }
      defaults.set(replyClassifierBackend.rawValue, forKey: Keys.replyClassifierBackend)
      notifyReplyClassificationChanged()
    }
  }

  var replyClassifierOpenAIBaseURL: String {
    didSet {
      guard oldValue != replyClassifierOpenAIBaseURL else { return }
      defaults.set(replyClassifierOpenAIBaseURL, forKey: Keys.replyClassifierOpenAIBaseURL)
      notifyReplyClassificationChanged()
    }
  }

  var replyClassifierOpenAIModel: String {
    didSet {
      guard oldValue != replyClassifierOpenAIModel else { return }
      defaults.set(replyClassifierOpenAIModel, forKey: Keys.replyClassifierOpenAIModel)
      notifyReplyClassificationChanged()
    }
  }

  var replyClassifierDownloadSource: LocalModelDownloadSource {
    didSet {
      guard oldValue != replyClassifierDownloadSource else { return }
      defaults.set(replyClassifierDownloadSource.rawValue, forKey: Keys.replyClassifierDownloadSource)
      notifyReplyClassificationChanged()
    }
  }

  var replyClassifierLocalModelPath: String {
    didSet {
      guard oldValue != replyClassifierLocalModelPath else { return }
      defaults.set(replyClassifierLocalModelPath, forKey: Keys.replyClassifierLocalModelPath)
      notifyReplyClassificationChanged()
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
    isReplyClassificationEnabled = defaults.bool(forKey: Keys.useReplyClassification)
    replyClassifierBackend =
      defaults.string(forKey: Keys.replyClassifierBackend)
      .flatMap(ReplyClassifierBackend.init(rawValue:)) ?? .foundationModels
    replyClassifierOpenAIBaseURL =
      defaults.string(forKey: Keys.replyClassifierOpenAIBaseURL) ?? Self.defaultOpenAIBaseURL
    replyClassifierOpenAIModel = defaults.string(forKey: Keys.replyClassifierOpenAIModel) ?? ""
    replyClassifierDownloadSource =
      defaults.string(forKey: Keys.replyClassifierDownloadSource)
      .flatMap(LocalModelDownloadSource.init(rawValue:)) ?? .modelScope
    replyClassifierLocalModelPath =
      defaults.string(forKey: Keys.replyClassifierLocalModelPath) ?? ""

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

  func notifyReplyClassificationChanged() {
    NotificationCenter.default.post(
      name: Self.replyClassificationDidChangeNotification, object: self)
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
    static let useReplyClassification = SettingsStore.useReplyClassificationKey
    static let replyClassifierBackend = SettingsStore.replyClassifierBackendKey
    static let replyClassifierOpenAIBaseURL = SettingsStore.replyClassifierOpenAIBaseURLKey
    static let replyClassifierOpenAIModel = SettingsStore.replyClassifierOpenAIModelKey
    static let replyClassifierDownloadSource = SettingsStore.replyClassifierDownloadSourceKey
    static let replyClassifierLocalModelPath = SettingsStore.replyClassifierLocalModelPathKey
  }
}
