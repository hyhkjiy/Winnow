import AppKit
import Observation
import UniformTypeIdentifiers

@MainActor
@Observable
final class SettingsViewModel {
  let settings: SettingsStore
  let siteLibrary: SiteLibrary
  let permissions: PermissionStatusMonitor
  let launchAtLogin: LaunchAtLoginService

  private let importCoordinator: ChromeBookmarkImportCoordinator
  private(set) var isImporting = false

  init(
    settings: SettingsStore,
    siteLibrary: SiteLibrary,
    permissions: PermissionStatusMonitor
  ) {
    self.settings = settings
    self.siteLibrary = siteLibrary
    self.permissions = permissions
    launchAtLogin = LaunchAtLoginService()
    importCoordinator = ChromeBookmarkImportCoordinator(siteLibrary: siteLibrary)
  }

  func refresh() {
    permissions.refresh()
    launchAtLogin.refresh()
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

  func changeChromeDirectory() {
    guard let directory = pickChromeDirectory() else {
      return
    }
    do {
      try siteLibrary.setChromeBookmarkDirectory(directory)
    } catch {
      presentError(title: "无法读取 Chrome 数据目录", error: error)
    }
  }

  func importChromeBookmarks() {
    guard !isImporting else {
      return
    }
    isImporting = true
    Task { @MainActor [weak self] in
      guard let self else { return }
      defer { isImporting = false }
      await Task.yield()
      importCoordinator.run(
        using: ChromeBookmarkImportPrompts(
          selectDirectory: { [weak self] _ in
            self?.pickChromeDirectory()
          },
          confirmBackupUse: { [weak self] backupCount, details in
            self?.confirmBackupUse(backupCount: backupCount, details: details) ?? false
          },
          report: { [weak self] outcome in
            self?.report(outcome)
          }
        )
      )
    }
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

  private func pickChromeDirectory() -> URL? {
    let panel = NSOpenPanel()
    panel.title = "授权 Chrome 数据目录"
    panel.message = "选择 Google Chrome 的数据文件夹。macOS 只会授予 Winnow 读取该目录的权限。"
    panel.prompt = "授权"
    panel.directoryURL =
      siteLibrary.chromeBookmarkDirectoryURL ?? ChromeBookmarkSource.defaultChromeDirectory
    panel.canChooseFiles = false
    panel.canChooseDirectories = true
    panel.canCreateDirectories = false
    panel.allowsMultipleSelection = false
    panel.resolvesAliases = true
    let delegate = ChromeDirectoryPanelDelegate()
    panel.delegate = delegate
    guard panel.runModal() == .OK, let url = panel.url else {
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

  private func report(_ outcome: ChromeBookmarkImportOutcome) {
    switch outcome {
    case .imported(let summary):
      let alert = NSAlert()
      alert.alertStyle = summary.errors.isEmpty ? .informational : .warning
      alert.messageText = "Chrome 书签已导入"
      alert.informativeText = [
        "新增 \(summary.added) 个，补充 \(summary.updated) 个。",
        summary.usedBackups > 0 ? "使用了 \(summary.usedBackups) 个 profile 的备份。" : "",
        summary.errors.isEmpty ? "" : "部分 profile 未能读取：\(summary.errors.joined(separator: "；"))",
      ].filter { !$0.isEmpty }.joined(separator: "\n")
      alert.addButton(withTitle: "好")
      NSApplication.shared.activate(ignoringOtherApps: true)
      alert.runModal()
    case .failed(let message):
      presentMessage(title: "无法导入 Chrome 书签", message: message)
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
private final class ChromeDirectoryPanelDelegate: NSObject, NSOpenSavePanelDelegate {
  func panel(_ sender: Any, validate url: URL) throws {
    guard ChromeBookmarkSource.hasChromeDirectoryName(url) else {
      throw ChromeDirectoryPickerError.invalidDirectory
    }
  }
}

private enum ChromeDirectoryPickerError: LocalizedError {
  case invalidDirectory

  var errorDescription: String? {
    "请选择名为 Chrome 的 Google Chrome 数据文件夹。"
  }
}
