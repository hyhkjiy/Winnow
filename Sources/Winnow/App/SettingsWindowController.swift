import AppKit
import UniformTypeIdentifiers

@MainActor
final class SettingsWindowController: NSWindowController {
  var onRequestAccessibility: (() -> Void)?
  var onRequestScreenCapture: (() -> Void)?

  private let permissionClient: AccessibilityPermissionClient
  private let screenCapturePermissionClient: ScreenCapturePermissionClient
  private let siteLibrary: SiteLibrary?
  private let accessibilityPermissionLabel = NSTextField(labelWithString: "")
  private let screenCapturePermissionLabel = NSTextField(labelWithString: "")
  private let sitePathLabel = NSTextField(labelWithString: "")
  private let siteStatusLabel = NSTextField(labelWithString: "")
  private let chromePathLabel = NSTextField(labelWithString: "")
  private let chromeStatusLabel = NSTextField(labelWithString: "")
  private let grantChromeAccessButton = NSButton(
    title: "Grant Chrome Access…",
    target: nil,
    action: nil
  )
  private var chromeDirectoryPanelDelegate: ChromeDirectoryPanelDelegate?
  private let closeConfirmationCheckbox = NSButton(
    checkboxWithTitle: "Confirm before closing with Ctrl+Q",
    target: nil,
    action: nil
  )

  init(
    permissionClient: AccessibilityPermissionClient,
    screenCapturePermissionClient: ScreenCapturePermissionClient,
    siteLibrary: SiteLibrary? = nil
  ) {
    self.permissionClient = permissionClient
    self.screenCapturePermissionClient = screenCapturePermissionClient
    self.siteLibrary = siteLibrary

    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 560, height: 780),
      styleMask: [.titled, .closable],
      backing: .buffered,
      defer: false
    )
    window.title = "Winnow Settings"
    window.isReleasedWhenClosed = false

    super.init(window: window)
    configureContent()
    NotificationCenter.default.addObserver(
      self,
      selector: #selector(preferencesDidChange),
      name: UserDefaults.didChangeNotification,
      object: nil
    )
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  func show() {
    refreshPermissionStatus()
    refreshCloseConfirmation()
    refreshSiteStatus()
    window?.center()
    showWindow(nil)
    NSApplication.shared.activate(ignoringOtherApps: true)
    window?.makeKeyAndOrderFront(nil)
  }

  private func configureContent() {
    let title = NSTextField(labelWithString: "Winnow")
    title.font = .systemFont(ofSize: 24, weight: .semibold)

    let explanation = NSTextField(
      wrappingLabelWithString:
        "Accessibility lets Winnow inspect and focus windows. Screen Recording "
        + "lets it discover more windows on other Spaces. Window data remains in memory."
    )
    explanation.textColor = .secondaryLabelColor

    let siteTitle = NSTextField(labelWithString: "Websites")
    siteTitle.font = .systemFont(ofSize: 16, weight: .semibold)
    let siteExplanation = NSTextField(
      wrappingLabelWithString:
        "sites.json stores the website catalog. Usage is kept separately in "
        + "site-usage.json so opening a site does not dirty a git-backed catalog."
    )
    siteExplanation.textColor = .secondaryLabelColor
    sitePathLabel.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
    sitePathLabel.lineBreakMode = .byTruncatingMiddle
    sitePathLabel.isSelectable = true
    siteStatusLabel.font = .systemFont(ofSize: 11)
    siteStatusLabel.textColor = .secondaryLabelColor
    siteStatusLabel.lineBreakMode = .byTruncatingTail
    siteStatusLabel.maximumNumberOfLines = 2

    let changeSitePathButton = NSButton(
      title: "Change…",
      target: self,
      action: #selector(chooseSiteCatalog))
    let revealSiteButton = NSButton(
      title: "Reveal in Finder",
      target: self,
      action: #selector(revealSiteCatalog))
    let reloadSitesButton = NSButton(
      title: "Reload",
      target: self,
      action: #selector(reloadSites))
    let importBookmarksButton = NSButton(
      title: "Import Chrome Bookmarks…",
      target: self,
      action: #selector(importChromeBookmarks))
    grantChromeAccessButton.target = self
    grantChromeAccessButton.action = #selector(chooseChromeDirectory)
    for button in [
      changeSitePathButton, revealSiteButton, reloadSitesButton, grantChromeAccessButton,
      importBookmarksButton,
    ] {
      button.bezelStyle = .rounded
    }
    let siteButtons = NSStackView(
      views: [changeSitePathButton, revealSiteButton, reloadSitesButton])
    siteButtons.orientation = .horizontal
    siteButtons.spacing = 8

    let chromeTitle = NSTextField(labelWithString: "Chrome Bookmarks")
    chromeTitle.font = .systemFont(ofSize: 16, weight: .semibold)
    let chromeExplanation = NSTextField(
      wrappingLabelWithString:
        "Chrome stores bookmarks in a protected data folder. Choose that folder once "
        + "to grant Winnow read-only access to Chrome data; Full Disk Access is not required. "
        + "Winnow never modifies Chrome files."
    )
    chromeExplanation.textColor = .secondaryLabelColor
    chromePathLabel.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
    chromePathLabel.lineBreakMode = .byTruncatingMiddle
    chromePathLabel.isSelectable = true
    chromeStatusLabel.font = .systemFont(ofSize: 11)
    chromeStatusLabel.textColor = .secondaryLabelColor
    chromeStatusLabel.lineBreakMode = .byTruncatingTail
    chromeStatusLabel.maximumNumberOfLines = 2
    let chromeButtons = NSStackView(views: [grantChromeAccessButton, importBookmarksButton])
    chromeButtons.orientation = .horizontal
    chromeButtons.spacing = 8

    let permissionButton = NSButton(
      title: "Request Accessibility Permission",
      target: self,
      action: #selector(requestPermission)
    )
    permissionButton.bezelStyle = .rounded

    let screenCaptureButton = NSButton(
      title: "Request Screen Recording Permission",
      target: self,
      action: #selector(requestScreenCapturePermission)
    )
    screenCaptureButton.bezelStyle = .rounded
    closeConfirmationCheckbox.target = self
    closeConfirmationCheckbox.action = #selector(toggleCloseConfirmation)

    let stack = NSStackView(
      views: [
        title,
        explanation,
        accessibilityPermissionLabel,
        permissionButton,
        screenCapturePermissionLabel,
        screenCaptureButton,
        closeConfirmationCheckbox,
        NSBox.separatorLine(),
        siteTitle,
        siteExplanation,
        sitePathLabel,
        siteStatusLabel,
        siteButtons,
        NSBox.separatorLine(),
        chromeTitle,
        chromeExplanation,
        chromePathLabel,
        chromeStatusLabel,
        chromeButtons,
      ]
    )
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = 14
    stack.translatesAutoresizingMaskIntoConstraints = false

    guard let contentView = window?.contentView else {
      return
    }

    contentView.addSubview(stack)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 28),
      stack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -28),
      stack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 28),
    ])

    refreshPermissionStatus()
    refreshCloseConfirmation()
    refreshSiteStatus()
  }

  private func refreshCloseConfirmation() {
    closeConfirmationCheckbox.state =
      CloseConfirmationPreferences.shared.requiresConfirmation ? .on : .off
  }

  @objc
  private nonisolated func preferencesDidChange() {
    Task { @MainActor [weak self] in
      self?.refreshCloseConfirmation()
    }
  }

  @objc
  private func toggleCloseConfirmation() {
    CloseConfirmationPreferences.shared.requiresConfirmation =
      closeConfirmationCheckbox.state == .on
    refreshCloseConfirmation()
  }

  private func refreshPermissionStatus() {
    accessibilityPermissionLabel.stringValue =
      permissionClient.isTrusted
      ? "Accessibility: Granted"
      : "Accessibility: Not granted"
    accessibilityPermissionLabel.textColor =
      permissionClient.isTrusted ? .systemGreen : .systemOrange
    screenCapturePermissionLabel.stringValue =
      screenCapturePermissionClient.isGranted
      ? "Screen Recording: Granted"
      : "Screen Recording: Not granted"
    screenCapturePermissionLabel.textColor =
      screenCapturePermissionClient.isGranted ? .systemGreen : .systemOrange
  }

  private func refreshSiteStatus() {
    guard let siteLibrary else {
      sitePathLabel.stringValue = "Website catalog is unavailable."
      siteStatusLabel.stringValue = ""
      chromePathLabel.stringValue = ""
      chromeStatusLabel.stringValue = "Chrome bookmark access is unavailable."
      return
    }
    sitePathLabel.stringValue = siteLibrary.catalogURL.path
    sitePathLabel.toolTip = siteLibrary.catalogURL.path
    if siteLibrary.statusMessage.isEmpty {
      siteStatusLabel.stringValue = "\(siteLibrary.sites.count) sites"
      siteStatusLabel.textColor = .secondaryLabelColor
    } else {
      siteStatusLabel.stringValue = siteLibrary.statusMessage
      siteStatusLabel.textColor = .systemOrange
    }
    siteStatusLabel.toolTip = siteStatusLabel.stringValue
    let chromeDirectory = siteLibrary.chromeBookmarkDirectoryURL
    chromePathLabel.stringValue =
      chromeDirectory?.path ?? "No Chrome data folder selected."
    chromePathLabel.toolTip = chromePathLabel.stringValue
    chromeStatusLabel.stringValue = siteLibrary.chromeBookmarkStatusText
    chromeStatusLabel.toolTip = chromeStatusLabel.stringValue
    switch siteLibrary.chromeBookmarkAccessState {
    case .available:
      chromeStatusLabel.textColor = .secondaryLabelColor
    case .notGranted, .failed:
      chromeStatusLabel.textColor = .systemOrange
    }
    grantChromeAccessButton.title =
      chromeDirectory == nil ? "Grant Chrome Access…" : "Change Chrome Access…"
  }

  @objc
  private func chooseSiteCatalog() {
    guard let siteLibrary, let window else { return }
    let panel = NSSavePanel()
    panel.title = "Choose Website Catalog"
    panel.nameFieldStringValue = siteLibrary.catalogURL.lastPathComponent
    panel.directoryURL = siteLibrary.catalogURL.deletingLastPathComponent()
    panel.allowedContentTypes = [.json]
    panel.canCreateDirectories = true
    panel.beginSheetModal(for: window) { [weak self] response in
      guard response == .OK, let url = panel.url else { return }
      do {
        try siteLibrary.setCatalogURL(url)
      } catch {
        self?.showSiteError(error)
      }
      self?.refreshSiteStatus()
    }
  }

  @objc
  private func revealSiteCatalog() {
    siteLibrary?.revealCatalog()
  }

  @objc
  private func reloadSites() {
    siteLibrary?.reload()
    refreshSiteStatus()
  }

  @objc
  private func chooseChromeDirectory() {
    presentChromeDirectoryPanel(then: nil)
  }

  private func presentChromeDirectoryPanel(then completion: (() -> Void)?) {
    guard let siteLibrary, let window else { return }
    let panel = NSOpenPanel()
    panel.title = "Grant Chrome Access"
    panel.message =
      "Select Google Chrome's data folder. macOS will grant Winnow access only to Chrome data."
    panel.prompt = "Grant Access"
    panel.directoryURL =
      siteLibrary.chromeBookmarkDirectoryURL ?? ChromeBookmarkSource.defaultChromeDirectory
    panel.canChooseFiles = false
    panel.canChooseDirectories = true
    panel.canCreateDirectories = false
    panel.allowsMultipleSelection = false
    panel.resolvesAliases = true
    let panelDelegate = ChromeDirectoryPanelDelegate()
    chromeDirectoryPanelDelegate = panelDelegate
    panel.delegate = panelDelegate
    panel.beginSheetModal(for: window) { [weak self] response in
      guard let self else { return }
      self.chromeDirectoryPanelDelegate = nil
      guard response == .OK, let url = panel.url else { return }
      do {
        try siteLibrary.setChromeBookmarkDirectory(url)
        self.refreshSiteStatus()
        completion?()
      } catch {
        self.refreshSiteStatus()
        self.showSiteError(error)
      }
    }
  }

  @objc
  private func importChromeBookmarks() {
    guard let siteLibrary else { return }
    guard siteLibrary.chromeBookmarkDirectoryURL != nil else {
      presentChromeDirectoryPanel { [weak self] in
        self?.importChromeBookmarks()
      }
      return
    }
    var scan = siteLibrary.scanChromeBookmarks(
      includeBackups: false, previewBackups: true)
    let backupProfiles = scan.profiles.filter {
      $0.primaryCount == 0 && $0.backupCount > 0
    }
    if !backupProfiles.isEmpty {
      let backupCount = backupProfiles.reduce(0) { $0 + $1.backupCount }
      let alert = NSAlert()
      alert.alertStyle = .informational
      alert.messageText = "主书签为空，备份中有 \(backupCount) 条，是否使用备份？"
      alert.informativeText =
        backupProfiles.map {
          "\($0.profileName)：Bookmarks.bak 有 \($0.backupCount) 条"
        }.joined(separator: "\n")
      alert.addButton(withTitle: "使用备份")
      alert.addButton(withTitle: "跳过备份")
      if alert.runModal() == .alertFirstButtonReturn {
        scan = siteLibrary.scanChromeBookmarks(
          includeBackups: true, previewBackups: true)
      }
    }

    guard !scan.profiles.isEmpty else {
      let detail =
        scan.errors.isEmpty
        ? "未找到 Chrome profile。请确认 Chrome 已安装并至少启动过一次。"
        : scan.errors.joined(separator: "；")
      showSiteError(
        NSError(
          domain: "Winnow.Sites", code: 1,
          userInfo: [NSLocalizedDescriptionKey: detail]))
      refreshSiteStatus()
      return
    }

    do {
      let summary = try siteLibrary.importChromeBookmarks(scan)
      let alert = NSAlert()
      alert.alertStyle = summary.errors.isEmpty ? .informational : .warning
      alert.messageText = "Chrome Bookmarks Imported"
      alert.informativeText = [
        "新增 \(summary.added) 个，补充 \(summary.updated) 个。",
        summary.usedBackups > 0 ? "使用了 \(summary.usedBackups) 个 profile 的备份。" : "",
        summary.errors.isEmpty ? "" : "部分 profile 未能读取：\(summary.errors.joined(separator: "；"))",
      ].filter { !$0.isEmpty }.joined(separator: "\n")
      alert.addButton(withTitle: "OK")
      alert.runModal()
    } catch {
      showSiteError(error)
    }
    refreshSiteStatus()
  }

  private func showSiteError(_ error: Error) {
    let alert = NSAlert()
    alert.alertStyle = .warning
    alert.messageText = "Data Access Error"
    alert.informativeText = error.localizedDescription
    alert.addButton(withTitle: "OK")
    alert.runModal()
  }

  @objc
  private func requestPermission() {
    if let onRequestAccessibility {
      onRequestAccessibility()
    } else {
      permissionClient.requestAccess()
    }
    refreshPermissionStatus()
  }

  @objc
  private func requestScreenCapturePermission() {
    if let onRequestScreenCapture {
      onRequestScreenCapture()
    } else {
      screenCapturePermissionClient.requestAccess()
    }
    refreshPermissionStatus()
  }
}

extension NSBox {
  fileprivate static func separatorLine() -> NSBox {
    let box = NSBox()
    box.boxType = .separator
    return box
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
