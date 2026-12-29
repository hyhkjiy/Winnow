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
  static let shortcutsDidChangeNotification = Notification.Name(
    "Winnow.shortcutsDidChange")

  private struct StoredShortcut: Codable {
    let shortcut: KeyShortcut?
  }

  @ObservationIgnored private let defaults: UserDefaults
  @ObservationIgnored private let searchHintPresentationLimit: Int
  @ObservationIgnored private var isInitialized = false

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

  private(set) var bookmarkDirectoryURLs: [ChromiumBookmarkBrowser: URL]
  private(set) var bookmarkBrowserEnabledOverrides: [ChromiumBookmarkBrowser: Bool]

  var chromeBookmarkDirectoryURL: URL? {
    get { bookmarkDirectoryURL(for: .chrome) }
    set { setBookmarkDirectoryURL(newValue, for: .chrome) }
  }

  var launcherShortcut: KeyShortcut? {
    didSet {
      guard isInitialized, oldValue != launcherShortcut else { return }
      persistShortcut(launcherShortcut, forKey: Keys.launcherShortcut)
      notifyShortcutsChanged()
    }
  }

  var workCenterShortcut: KeyShortcut? {
    didSet {
      guard isInitialized, oldValue != workCenterShortcut else { return }
      persistShortcut(workCenterShortcut, forKey: Keys.workCenterShortcut)
      notifyShortcutsChanged()
    }
  }

  var nextWorkShortcut: KeyShortcut? {
    didSet {
      guard isInitialized, oldValue != nextWorkShortcut else { return }
      persistShortcut(nextWorkShortcut, forKey: Keys.nextWorkShortcut)
      defaults.set(nextWorkShortcut != nil, forKey: Keys.legacyNextKey)
      notifyShortcutsChanged()
    }
  }

  var modeSwitchShortcut: KeyShortcut? {
    didSet {
      guard isInitialized, oldValue != modeSwitchShortcut else { return }
      persistShortcut(modeSwitchShortcut, forKey: Keys.modeSwitchShortcut)
      notifyShortcutsChanged()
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

    var loadedBookmarkDirectories: [ChromiumBookmarkBrowser: URL] = [:]
    for browser in ChromiumBookmarkBrowser.allCases {
      if let path = defaults.string(forKey: Keys.bookmarkDirectoryPath(for: browser)),
        !path.isEmpty
      {
        loadedBookmarkDirectories[browser] = URL(fileURLWithPath: path, isDirectory: true)
      }
    }
    bookmarkDirectoryURLs = loadedBookmarkDirectories

    if let rawEnabled = defaults.dictionary(forKey: Keys.bookmarkBrowserEnabled) as? [String: Bool]
    {
      var loadedEnabled: [ChromiumBookmarkBrowser: Bool] = [:]
      for (key, value) in rawEnabled {
        if let browser = ChromiumBookmarkBrowser(rawValue: key) {
          loadedEnabled[browser] = value
        }
      }
      bookmarkBrowserEnabledOverrides = loadedEnabled
    } else {
      bookmarkBrowserEnabledOverrides = [:]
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

    launcherShortcut = Self.loadShortcut(
      from: defaults, forKey: Keys.launcherShortcut, defaultValue: HotKeyAction.launcher.defaultShortcut)
    workCenterShortcut = Self.loadShortcut(
      from: defaults, forKey: Keys.workCenterShortcut,
      defaultValue: HotKeyAction.workCenter.defaultShortcut)
    if defaults.object(forKey: Keys.nextWorkShortcut) != nil {
      nextWorkShortcut = Self.loadShortcut(
        from: defaults, forKey: Keys.nextWorkShortcut, defaultValue: nil)
    } else {
      nextWorkShortcut = defaults.bool(forKey: Keys.legacyNextKey) ? .defaultNextWork : nil
    }
    modeSwitchShortcut = Self.loadShortcut(
      from: defaults, forKey: Keys.modeSwitchShortcut,
      defaultValue: HotKeyAction.modeSwitch.defaultShortcut)
    isInitialized = true
  }

  func bookmarkDirectoryURL(for browser: ChromiumBookmarkBrowser) -> URL? {
    bookmarkDirectoryURLs[browser]
  }

  func setBookmarkDirectoryURL(_ url: URL?, for browser: ChromiumBookmarkBrowser) {
    let key = Keys.bookmarkDirectoryPath(for: browser)
    if let url {
      bookmarkDirectoryURLs[browser] = url
      defaults.set(url.path, forKey: key)
    } else {
      bookmarkDirectoryURLs.removeValue(forKey: browser)
      defaults.removeObject(forKey: key)
    }
  }

  func isBookmarkBrowserEnabled(_ browser: ChromiumBookmarkBrowser) -> Bool {
    bookmarkBrowserEnabledOverrides[browser] ?? (bookmarkDirectoryURLs[browser] != nil)
  }

  func setBookmarkBrowserEnabled(_ enabled: Bool, for browser: ChromiumBookmarkBrowser) {
    bookmarkBrowserEnabledOverrides[browser] = enabled
    var serialized: [String: Bool] = [:]
    for (key, value) in bookmarkBrowserEnabledOverrides {
      serialized[key.rawValue] = value
    }
    defaults.set(serialized, forKey: Keys.bookmarkBrowserEnabled)
  }

  func shortcut(for action: HotKeyAction) -> KeyShortcut? {
    switch action {
    case .launcher: launcherShortcut
    case .workCenter: workCenterShortcut
    case .nextWork: nextWorkShortcut
    case .modeSwitch: modeSwitchShortcut
    }
  }

  func setShortcut(_ shortcut: KeyShortcut?, for action: HotKeyAction) {
    switch action {
    case .launcher: launcherShortcut = shortcut
    case .workCenter: workCenterShortcut = shortcut
    case .nextWork: nextWorkShortcut = shortcut
    case .modeSwitch: modeSwitchShortcut = shortcut
    }
  }

  func isShortcutCustomized(for action: HotKeyAction) -> Bool {
    shortcut(for: action) != action.defaultShortcut
  }

  var allShortcuts: [HotKeyAction: KeyShortcut?] {
    [
      .launcher: launcherShortcut,
      .workCenter: workCenterShortcut,
      .nextWork: nextWorkShortcut,
      .modeSwitch: modeSwitchShortcut,
    ]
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
    guard isInitialized else { return }
    NotificationCenter.default.post(
      name: Self.replyClassificationDidChangeNotification, object: self)
  }

  func notifyShortcutsChanged() {
    guard isInitialized else { return }
    NotificationCenter.default.post(
      name: Self.shortcutsDidChangeNotification, object: self)
  }

  private static func loadShortcut(
    from defaults: UserDefaults, forKey key: String, defaultValue: KeyShortcut?
  ) -> KeyShortcut? {
    guard let data = defaults.data(forKey: key) else {
      return defaultValue
    }
    guard let stored = try? JSONDecoder().decode(StoredShortcut.self, from: data) else {
      return defaultValue
    }
    return stored.shortcut
  }

  private func persistShortcut(_ shortcut: KeyShortcut?, forKey key: String) {
    if let data = try? JSONEncoder().encode(StoredShortcut(shortcut: shortcut)) {
      defaults.set(data, forKey: key)
    }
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
    static let egoLiteBookmarkDirectoryPath = "egoLiteBookmarkDirectoryPath"
    static let bookmarkBrowserEnabled = "bookmarkBrowserEnabled"

    static func bookmarkDirectoryPath(for browser: ChromiumBookmarkBrowser) -> String {
      switch browser {
      case .chrome: chromeBookmarkDirectoryPath
      case .egoLite: egoLiteBookmarkDirectoryPath
      }
    }
    static let searchHintPresentationCount = "searchHintPresentationCount"
    static let workSourceBadgeColors = "work.sourceBadgeColors"
    static let useReplyClassification = SettingsStore.useReplyClassificationKey
    static let replyClassifierBackend = SettingsStore.replyClassifierBackendKey
    static let replyClassifierOpenAIBaseURL = SettingsStore.replyClassifierOpenAIBaseURLKey
    static let replyClassifierOpenAIModel = SettingsStore.replyClassifierOpenAIModelKey
    static let replyClassifierDownloadSource = SettingsStore.replyClassifierDownloadSourceKey
    static let replyClassifierLocalModelPath = SettingsStore.replyClassifierLocalModelPathKey
    static let launcherShortcut = "shortcut.launcher"
    static let workCenterShortcut = "shortcut.workCenter"
    static let nextWorkShortcut = "shortcut.nextWork"
    static let modeSwitchShortcut = "shortcut.modeSwitch"
    static let legacyNextKey = "work.nextKey"
  }
}
