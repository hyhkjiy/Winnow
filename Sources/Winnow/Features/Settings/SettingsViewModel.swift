import AppKit
import Observation
import UniformTypeIdentifiers

struct HookIntegrationStatus: Equatable, Sendable {
  let integration: HookIntegration
  var state: HookInstallState = .notInstalled
  var cliDetected = false
  var summary: String?
  var configPath: String
  var backupPath: String
  var feedbackMessage: String?
}

@MainActor
@Observable
final class SettingsViewModel {
  let settings: SettingsStore
  let siteLibrary: SiteLibrary
  let permissions: PermissionStatusMonitor
  let launchAtLogin: LaunchAtLoginService
  let hotKeyCoordinator: HotKeyCoordinator?

  private let importCoordinator: ChromeBookmarkImportCoordinator
  private let hookHome: URL
  private let hookExecutableURL: URL
  private let replyClassifierAvailabilityProvider: () -> ReplyClassifierAvailability
  private let apiKeyStore: any ReplyClassifierAPIKeyStoring
  private let localModelManager: LocalModelManager
  private(set) var importingBrowsers: Set<ChromiumBookmarkBrowser> = []

  var isImporting: Bool { !importingBrowsers.isEmpty }

  func isImporting(_ browser: ChromiumBookmarkBrowser) -> Bool {
    importingBrowsers.contains(browser)
  }
  private(set) var hookStatuses: [HookIntegration: HookIntegrationStatus] = [:]
  private(set) var antigravityDetected = false
  private(set) var replyClassifierAvailability: ReplyClassifierAvailability = .unavailable
  var openAIAPIKeyInput = ""
  private(set) var hasStoredOpenAIAPIKey = false
  private(set) var isTestingOpenAI = false
  private(set) var openAITestFeedback: (message: String, isError: Bool)?
  private(set) var localModelState: LocalModelState = .notDownloaded
  var recordingAction: HotKeyAction?
  private(set) var shortcutFeedback: [HotKeyAction: String] = [:]

  var hookLinkPath: String {
    WorkHookInstaller.hookLinkURL(home: hookHome).path
  }

  func hookStatus(for integration: HookIntegration) -> HookIntegrationStatus {
    hookStatuses[integration]
      ?? HookIntegrationStatus(
        integration: integration,
        configPath: integration.configURL(home: hookHome).path,
        backupPath: integration.backupURL(home: hookHome).path)
  }

  private var lastRefreshedAt: TimeInterval?

  init(
    settings: SettingsStore,
    siteLibrary: SiteLibrary,
    permissions: PermissionStatusMonitor,
    hotKeyCoordinator: HotKeyCoordinator? = nil,
    hookHome: URL = FileManager.default.homeDirectoryForCurrentUser,
    hookExecutableURL: URL = Bundle.main.executableURL
      ?? URL(fileURLWithPath: "/Applications/Winnow.app/Contents/MacOS/Winnow"),
    replyClassifierAvailabilityProvider: @escaping () -> ReplyClassifierAvailability = {
      ReplyClassifier.currentAvailability()
    },
    apiKeyStore: any ReplyClassifierAPIKeyStoring = KeychainReplyClassifierAPIKeyStore.shared,
    localModelManager: LocalModelManager = LocalModelManager()
  ) {
    self.settings = settings
    self.siteLibrary = siteLibrary
    self.permissions = permissions
    self.hotKeyCoordinator = hotKeyCoordinator
    self.hookHome = hookHome
    self.hookExecutableURL = hookExecutableURL
    self.replyClassifierAvailabilityProvider = replyClassifierAvailabilityProvider
    self.apiKeyStore = apiKeyStore
    self.localModelManager = localModelManager
    launchAtLogin = LaunchAtLoginService()
    importCoordinator = ChromeBookmarkImportCoordinator(siteLibrary: siteLibrary)
  }

  func refresh() {
    lastRefreshedAt = ProcessInfo.processInfo.systemUptime
    permissions.refresh()
    permissions.refreshBrowserAutomation()
    launchAtLogin.refresh()
    replyClassifierAvailability = replyClassifierAvailabilityProvider()
    refreshOpenAIKeyState()
    refreshLocalModelState()
    refreshHookStatus()
  }

  /// 避免打开设置窗口时 `show()`、App 激活和多个 Tab `onAppear` 在短时间内重复执行同步 IO。
  func refreshIfStale(minimumInterval: TimeInterval = 0.5) {
    if let lastRefreshedAt,
      ProcessInfo.processInfo.systemUptime - lastRefreshedAt < minimumInterval
    {
      return
    }
    refresh()
  }

  func beginRecording(_ action: HotKeyAction) {
    shortcutFeedback.removeValue(forKey: action)
    recordingAction = action
    hotKeyCoordinator?.setRecording(true)
  }

  func cancelShortcutRecording() {
    if recordingAction != nil {
      recordingAction = nil
    }
    hotKeyCoordinator?.setRecording(false)
  }

  func commitShortcut(_ shortcut: KeyShortcut, for action: HotKeyAction) {
    recordingAction = nil
    if let hotKeyCoordinator {
      let state = hotKeyCoordinator.update(action, to: shortcut)
      hotKeyCoordinator.setRecording(false)
      if case .failed(let message) = state {
        shortcutFeedback[action] = message
      } else {
        shortcutFeedback.removeValue(forKey: action)
      }
      return
    }
    let validation = ShortcutValidator.validate(
      shortcut,
      for: action,
      existing: settings.allShortcuts
    )
    if case .invalid(let message) = validation {
      shortcutFeedback[action] = message
      return
    }
    settings.setShortcut(shortcut, for: action)
    shortcutFeedback.removeValue(forKey: action)
  }

  func clearShortcut(for action: HotKeyAction) {
    if recordingAction == action {
      recordingAction = nil
    }
    if let hotKeyCoordinator {
      _ = hotKeyCoordinator.update(action, to: nil)
      hotKeyCoordinator.setRecording(false)
    } else {
      settings.setShortcut(nil, for: action)
    }
    shortcutFeedback.removeValue(forKey: action)
  }

  func resetShortcut(for action: HotKeyAction) {
    if recordingAction == action {
      recordingAction = nil
    }
    if let hotKeyCoordinator {
      let state = hotKeyCoordinator.reset(action)
      hotKeyCoordinator.setRecording(false)
      if case .failed(let message) = state {
        shortcutFeedback[action] = message
      } else {
        shortcutFeedback.removeValue(forKey: action)
      }
    } else {
      settings.setShortcut(action.defaultShortcut, for: action)
      shortcutFeedback.removeValue(forKey: action)
    }
  }

  func resetAllShortcuts() {
    recordingAction = nil
    if let hotKeyCoordinator {
      hotKeyCoordinator.resetAll()
      hotKeyCoordinator.setRecording(false)
    } else {
      for action in HotKeyAction.allCases {
        settings.setShortcut(action.defaultShortcut, for: action)
      }
    }
    shortcutFeedback.removeAll()
  }

  func shortcutState(for action: HotKeyAction) -> ShortcutRegistrationState {
    if let hotKeyCoordinator {
      return hotKeyCoordinator.state(for: action)
    }
    return settings.shortcut(for: action) == nil ? .disabled : .active
  }

  var hasCustomizedShortcuts: Bool {
    HotKeyAction.allCases.contains { settings.isShortcutCustomized(for: $0) }
  }

  func refreshHookStatus() {
    antigravityDetected = WorkHookInstaller.isAntigravityDetected(home: hookHome)
    let status = WorkHookStatusStore.load(home: hookHome)
    for integration in HookIntegration.allCases {
      let existingFeedback = hookStatuses[integration]?.feedbackMessage
      let summary: String? =
        if let entry = status.sources[integration.workSource.rawValue] {
          "最近收到 \(entry.lastKind.rawValue)（\(WorkDiagnostics.formatAge(max(0, Date().timeIntervalSince(entry.lastReceivedAt))))） · 累计 \(entry.receivedCount) 条"
        } else {
          nil
        }
      hookStatuses[integration] = HookIntegrationStatus(
        integration: integration,
        state: WorkHookInstaller.state(
          for: integration, home: hookHome, executableURL: hookExecutableURL),
        cliDetected: WorkHookInstaller.isCLIDetected(for: integration, home: hookHome),
        summary: summary,
        configPath: integration.configURL(home: hookHome).path,
        backupPath: integration.backupURL(home: hookHome).path,
        feedbackMessage: existingFeedback)
    }
  }

  func installHook(_ integration: HookIntegration) {
    if integration.isSharedConfig,
      !confirmSharedHookChange(integration: integration, isUninstall: false)
    {
      return
    }
    do {
      try WorkHookInstaller.install(integration, home: hookHome, executableURL: hookExecutableURL)
      refreshHookStatus()
      var entry = hookStatus(for: integration)
      entry.feedbackMessage =
        switch integration {
        case .openCode: "已写入 OpenCode 插件与入口软链，请重启 OpenCode 后生效。"
        case .codex: "已增量更新 Codex hooks.json，首次触发时请在 Codex TUI 确认信任。"
        case .claudeCode: "已增量合并 Claude Code settings.json（已自动备份原文件）。"
        case .geminiCLI: "已增量合并 Gemini CLI settings.json（已自动备份原文件）。"
        }
      hookStatuses[integration] = entry
    } catch {
      presentError(title: "无法配置 \(integration.displayName) Hook", error: error)
    }
  }

  func uninstallHook(_ integration: HookIntegration) {
    if integration.isSharedConfig,
      !confirmSharedHookChange(integration: integration, isUninstall: true)
    {
      return
    }
    do {
      try WorkHookInstaller.uninstall(integration, home: hookHome)
      refreshHookStatus()
      var entry = hookStatus(for: integration)
      entry.feedbackMessage =
        integration == .openCode
        ? "已卸载 OpenCode 插件与未占用的入口软链，请重启 OpenCode 后生效。"
        : "已从 \(integration.displayName) 配置移除 Winnow Hook（已自动备份原文件）。"
      hookStatuses[integration] = entry
    } catch {
      presentError(title: "无法卸载 \(integration.displayName) Hook", error: error)
    }
  }

  func revealHookConfig(_ integration: HookIntegration) {
    let configURL = integration.configURL(home: hookHome)
    let fm = FileManager.default
    if fm.fileExists(atPath: configURL.path) {
      NSWorkspace.shared.activateFileViewerSelecting([configURL])
      return
    }
    let parentDir = configURL.deletingLastPathComponent()
    if fm.fileExists(atPath: parentDir.path) {
      NSWorkspace.shared.open(parentDir)
      return
    }
    let grandParentDir = parentDir.deletingLastPathComponent()
    if fm.fileExists(atPath: grandParentDir.path) {
      NSWorkspace.shared.open(grandParentDir)
    }
  }

  func copyManualHookCommand(_ integration: HookIntegration) {
    let command = WorkHookInstaller.manualInstallCommand(
      for: integration, executableURL: hookExecutableURL)
    let pasteboard = NSPasteboard.general
    pasteboard.clearContents()
    pasteboard.setString(command, forType: .string)
    var entry = hookStatus(for: integration)
    entry.feedbackMessage = "已复制手动配置命令。"
    hookStatuses[integration] = entry
  }

  private func confirmSharedHookChange(
    integration: HookIntegration,
    isUninstall: Bool
  ) -> Bool {
    let configPath = integration.configURL(home: hookHome).path
    let backupPath = integration.backupURL(home: hookHome).path
    let alert = NSAlert()
    alert.alertStyle = .informational
    if isUninstall {
      alert.messageText = "将从 \(integration.displayName) 配置文件移除 Winnow Hook"
      alert.informativeText =
        "目标文件：\(configPath)\n修改前会自动备份到：\(backupPath)\n\n仅移除 Winnow 托管的 Hook 条目，保留其他配置。"
      alert.addButton(withTitle: "继续卸载")
    } else {
      alert.messageText = "将增量更新 \(integration.displayName) 配置文件"
      alert.informativeText =
        "目标文件：\(configPath)\n修改前会自动备份到：\(backupPath)\n\nWinnow 仅添加或更新自身的 Hook 条目，不会删除已有配置。"
      alert.addButton(withTitle: "继续安装")
    }
    alert.addButton(withTitle: "取消")
    NSApplication.shared.activate(ignoringOtherApps: true)
    return alert.runModal() == .alertFirstButtonReturn
  }

  func chooseSiteCatalog() {
    let panel = NSSavePanel()
    panel.title = "选择网站目录"
    panel.nameFieldStringValue = siteLibrary.catalogURL.lastPathComponent
    panel.directoryURL = siteLibrary.catalogURL.deletingLastPathComponent()
    panel.allowedContentTypes = [.json]
    panel.canCreateDirectories = true
    guard panel.runModal() == .OK, let url = panel.url else {
      return
    }
    do {
      try siteLibrary.setCatalogURL(url)
    } catch {
      presentError(title: "无法切换网站目录", error: error)
    }
  }

  func revealSiteCatalog() {
    siteLibrary.revealCatalog()
  }

  func reloadSites() {
    siteLibrary.reload()
  }

  func setBookmarkBrowserEnabled(_ enabled: Bool, for browser: ChromiumBookmarkBrowser) {
    if !enabled {
      siteLibrary.setBookmarkBrowserEnabled(false, for: browser)
      return
    }
    if siteLibrary.bookmarkDirectoryURL(for: browser) != nil {
      siteLibrary.setBookmarkBrowserEnabled(true, for: browser)
      return
    }
    guard let directory = pickBookmarkDirectory(for: browser) else {
      return
    }
    do {
      try siteLibrary.setBookmarkDirectory(directory, for: browser)
    } catch {
      presentError(title: "无法读取 \(browser.displayName) 数据目录", error: error)
    }
  }

  func changeBookmarkDirectory(for browser: ChromiumBookmarkBrowser) {
    guard let directory = pickBookmarkDirectory(for: browser) else {
      return
    }
    do {
      try siteLibrary.setBookmarkDirectory(directory, for: browser)
    } catch {
      presentError(title: "无法读取 \(browser.displayName) 数据目录", error: error)
    }
  }

  func changeChromeDirectory() {
    changeBookmarkDirectory(for: .chrome)
  }

  func importBookmarks(for browser: ChromiumBookmarkBrowser) {
    guard !importingBrowsers.contains(browser) else {
      return
    }
    importingBrowsers.insert(browser)
    Task { @MainActor [weak self] in
      guard let self else { return }
      defer { importingBrowsers.remove(browser) }
      await Task.yield()
      importCoordinator.run(
        for: browser,
        using: ChromeBookmarkImportPrompts(
          selectDirectory: { [weak self] _ in
            self?.pickBookmarkDirectory(for: browser)
          },
          confirmBackupUse: { [weak self] backupCount, details in
            self?.confirmBackupUse(backupCount: backupCount, details: details) ?? false
          },
          report: { [weak self] outcome in
            self?.report(outcome, for: browser)
          }
        )
      )
    }
  }

  func importChromeBookmarks() {
    importBookmarks(for: .chrome)
  }

  func setLaunchAtLogin(_ enabled: Bool) {
    do {
      if try launchAtLogin.setEnabled(enabled) {
        presentLaunchAtLoginApproval()
      }
    } catch {
      presentError(title: "无法更改登录时启动", error: error)
    }
  }

  func openLoginItemsSettings() {
    launchAtLogin.openSystemSettings()
  }

  func requestAccessibility() {
    permissions.requestAccessibility()
  }

  func requestScreenCapture() {
    permissions.requestScreenCapture()
  }

  func requestBrowserAutomation(for bundleIdentifier: String) {
    permissions.requestBrowserAutomation(for: bundleIdentifier)
  }

  func openBrowserAutomationSettings() {
    permissions.openBrowserAutomationSettings()
  }

  func openAppleIntelligenceSettings() {
    if let url = URL(
      string: "x-apple.systempreferences:com.apple.Siri-Settings.extension"),
      NSWorkspace.shared.open(url)
    {
      return
    }
    if let fallback = URL(string: "x-apple.systempreferences:") {
      NSWorkspace.shared.open(fallback)
    }
  }

  func saveOpenAIAPIKey() {
    do {
      try apiKeyStore.saveAPIKey(openAIAPIKeyInput)
      let trimmed = openAIAPIKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
      openAIAPIKeyInput = trimmed
      hasStoredOpenAIAPIKey = !trimmed.isEmpty
      openAITestFeedback = nil
      settings.notifyReplyClassificationChanged()
    } catch {
      presentError(title: "无法保存 API Key", error: error)
    }
  }

  func clearOpenAIAPIKey() {
    do {
      try apiKeyStore.deleteAPIKey()
      openAIAPIKeyInput = ""
      hasStoredOpenAIAPIKey = false
      openAITestFeedback = nil
      settings.notifyReplyClassificationChanged()
    } catch {
      presentError(title: "无法清除 API Key", error: error)
    }
  }

  func testOpenAIConnection() {
    guard !isTestingOpenAI else { return }
    let trimmedKey = openAIAPIKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmedKey != apiKeyStore.loadAPIKey() {
      do {
        try apiKeyStore.saveAPIKey(trimmedKey)
        openAIAPIKeyInput = trimmedKey
        hasStoredOpenAIAPIKey = !trimmedKey.isEmpty
        settings.notifyReplyClassificationChanged()
      } catch {
        openAITestFeedback = ("保存 API Key 失败：\(error.localizedDescription)", true)
        return
      }
    }

    isTestingOpenAI = true
    openAITestFeedback = nil
    let config = OpenAIReplyClassifier.Configuration(
      baseURL: settings.replyClassifierOpenAIBaseURL,
      model: settings.replyClassifierOpenAIModel,
      apiKey: trimmedKey)

    Task { [weak self] in
      guard let self else { return }
      do {
        let ok = try await OpenAIReplyClassifier(configuration: config).testConnection()
        self.isTestingOpenAI = false
        self.openAITestFeedback = ok ? ("连接成功，接口响应正常。", false) : ("接口未返回有效内容。", true)
      } catch let error as ReplyClassifier.ClassificationError {
        self.isTestingOpenAI = false
        self.openAITestFeedback = (error.shortReason, true)
      } catch {
        self.isTestingOpenAI = false
        self.openAITestFeedback = ("连接失败：\(error.localizedDescription)", true)
      }
    }
  }

  func refreshLocalModelState() {
    localModelState = localModelManager.state(for: settings.replyClassifierLocalModelPath)
  }

  func downloadLocalModel() {
    localModelManager.startDownload(from: settings.replyClassifierDownloadSource) {
      [weak self] state in
      guard let self else { return }
      self.localModelState = state
      if case .ready = state {
        if !self.settings.replyClassifierLocalModelPath.isEmpty {
          self.settings.replyClassifierLocalModelPath = ""
        } else {
          self.settings.notifyReplyClassificationChanged()
        }
      }
    }
  }

  func cancelLocalModelDownload() {
    localModelManager.cancelDownload()
    refreshLocalModelState()
  }

  func deleteLocalModel() {
    Task { await LocalGGUFClassifier.shared.unload() }
    do {
      try localModelManager.deleteManagedModel()
      refreshLocalModelState()
      settings.notifyReplyClassificationChanged()
    } catch {
      presentError(title: "无法删除本地模型", error: error)
    }
  }

  func chooseLocalModelFile() {
    let panel = NSOpenPanel()
    panel.title = "选择本地 GGUF 模型文件"
    panel.message = "选择一个适用于文本对话的 .gguf 量化模型文件。"
    panel.prompt = "选择"
    panel.canChooseFiles = true
    panel.canChooseDirectories = false
    panel.allowsMultipleSelection = false
    if let ggufType = UTType(filenameExtension: "gguf") {
      panel.allowedContentTypes = [ggufType]
    }
    guard panel.runModal() == .OK, let url = panel.url else { return }
    settings.replyClassifierLocalModelPath = url.path
    refreshLocalModelState()
  }

  func resetLocalModelToDefault() {
    settings.replyClassifierLocalModelPath = ""
    refreshLocalModelState()
  }

  func formatByteProgress(received: Int64, total: Int64?) -> String {
    let formatter = ByteCountFormatter()
    formatter.allowedUnits = [.useMB, .useGB]
    formatter.countStyle = .file
    let receivedText = formatter.string(fromByteCount: received)
    if let total, total > 0 {
      let totalText = formatter.string(fromByteCount: total)
      return "\(receivedText) / \(totalText)"
    }
    return receivedText
  }

  private func refreshOpenAIKeyState() {
    let stored = apiKeyStore.loadAPIKey()
    hasStoredOpenAIAPIKey = !stored.isEmpty
    if openAIAPIKeyInput.isEmpty && !stored.isEmpty {
      openAIAPIKeyInput = stored
    }
  }

  private func pickBookmarkDirectory(for browser: ChromiumBookmarkBrowser) -> URL? {
    let panel = NSOpenPanel()
    panel.title = "授权 \(browser.displayName) 数据目录"
    panel.message =
      "选择 \(browser.displayName) 的数据文件夹（名为“\(browser.expectedDirectoryName)”）。macOS 只会授予 Winnow 读取该目录的权限。"
    panel.prompt = "授权"
    let fm = FileManager.default
    let defaultDir = browser.defaultDirectory
    let parentDir = defaultDir.deletingLastPathComponent()
    let appSupportDir = fm.homeDirectoryForCurrentUser
      .appendingPathComponent("Library/Application Support", isDirectory: true)
    if let existing = siteLibrary.bookmarkDirectoryURL(for: browser) {
      panel.directoryURL = existing
    } else if fm.fileExists(atPath: defaultDir.path) {
      panel.directoryURL = defaultDir
    } else if fm.fileExists(atPath: parentDir.path) {
      panel.directoryURL = parentDir
    } else {
      panel.directoryURL = appSupportDir
    }
    panel.canChooseFiles = false
    panel.canChooseDirectories = true
    panel.canCreateDirectories = false
    panel.allowsMultipleSelection = false
    panel.resolvesAliases = true
    let delegate = BookmarkDirectoryPanelDelegate(browser: browser)
    panel.delegate = delegate
    let response = withExtendedLifetime(delegate) {
      panel.runModal()
    }
    guard response == .OK, let url = panel.url else {
      return nil
    }
    return url
  }

  private func confirmBackupUse(backupCount: Int, details: [String]) -> Bool {
    let alert = NSAlert()
    alert.alertStyle = .informational
    alert.messageText = "主书签为空，备份中有 \(backupCount) 条"
    alert.informativeText = details.joined(separator: "\n")
    alert.addButton(withTitle: "使用备份")
    alert.addButton(withTitle: "跳过备份")
    NSApplication.shared.activate(ignoringOtherApps: true)
    return alert.runModal() == .alertFirstButtonReturn
  }

  private func report(
    _ outcome: ChromeBookmarkImportOutcome,
    for browser: ChromiumBookmarkBrowser
  ) {
    switch outcome {
    case .imported(let summary):
      let alert = NSAlert()
      alert.alertStyle = summary.errors.isEmpty ? .informational : .warning
      alert.messageText = "\(browser.displayName) 书签已导入"
      alert.informativeText = [
        "新增 \(summary.added) 个，补充 \(summary.updated) 个。",
        summary.usedBackups > 0 ? "使用了 \(summary.usedBackups) 个 profile 的备份。" : "",
        summary.errors.isEmpty ? "" : "部分 profile 未能读取：\(summary.errors.joined(separator: "；"))",
      ].filter { !$0.isEmpty }.joined(separator: "\n")
      alert.addButton(withTitle: "好")
      NSApplication.shared.activate(ignoringOtherApps: true)
      alert.runModal()
    case .failed(let message):
      presentMessage(title: "无法导入 \(browser.displayName) 书签", message: message)
    }
  }

  private func presentLaunchAtLoginApproval() {
    let alert = NSAlert()
    alert.alertStyle = .informational
    alert.messageText = "需要在系统设置中批准"
    alert.informativeText =
      "Winnow 已加入登录项，但需要你在“系统设置 → 通用 → 登录项”中批准后才能生效。"
    alert.addButton(withTitle: "打开系统设置")
    alert.addButton(withTitle: "稍后")
    NSApplication.shared.activate(ignoringOtherApps: true)
    if alert.runModal() == .alertFirstButtonReturn {
      launchAtLogin.openSystemSettings()
    }
  }

  private func presentError(title: String, error: Error) {
    presentMessage(title: title, message: error.localizedDescription)
  }

  private func presentMessage(title: String, message: String) {
    let alert = NSAlert()
    alert.alertStyle = .warning
    alert.messageText = title
    alert.informativeText = message
    alert.addButton(withTitle: "好")
    NSApplication.shared.activate(ignoringOtherApps: true)
    alert.runModal()
  }
}

@MainActor
private final class BookmarkDirectoryPanelDelegate: NSObject, NSOpenSavePanelDelegate {
  private let browser: ChromiumBookmarkBrowser

  init(browser: ChromiumBookmarkBrowser) {
    self.browser = browser
  }

  func panel(_ sender: Any, validate url: URL) throws {
    guard browser.matchesDirectoryName(url) else {
      throw BookmarkDirectoryPickerError(browser: browser)
    }
  }
}

private struct BookmarkDirectoryPickerError: LocalizedError {
  let browser: ChromiumBookmarkBrowser

  var errorDescription: String? {
    "请选择名为 \(browser.expectedDirectoryName) 的 \(browser.displayName) 数据文件夹。"
  }
}
