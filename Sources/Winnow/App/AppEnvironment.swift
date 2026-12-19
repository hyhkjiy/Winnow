import AppKit

@MainActor
final class AppEnvironment {
  let permissionClient: AccessibilityPermissionClient
  let screenCapturePermissionClient: ScreenCapturePermissionClient
  let hotKeyManager: GlobalHotKeyManager
  let hotKeyCoordinator: HotKeyCoordinator
  let searchSession: SearchSession
  let overlayCoordinator: OverlayCoordinator
  let siteLibrary: SiteLibrary
  let settingsStore: SettingsStore
  let permissionStatus: PermissionStatusMonitor
  let settingsWindowController: SettingsWindowController
  let windowDiscovery: any WindowDiscovering
  let windowActivator: any WindowActivating
  let windowEventMonitor: AXWindowEventMonitor
  private let workHistorySearch: WorkHistorySearch?

  init(
    permissionClient: AccessibilityPermissionClient,
    screenCapturePermissionClient: ScreenCapturePermissionClient,
    hotKeyManager: GlobalHotKeyManager,
    hotKeyCoordinator: HotKeyCoordinator,
    searchSession: SearchSession,
    overlayCoordinator: OverlayCoordinator,
    siteLibrary: SiteLibrary,
    settingsStore: SettingsStore,
    permissionStatus: PermissionStatusMonitor,
    settingsWindowController: SettingsWindowController,
    windowDiscovery: any WindowDiscovering,
    windowActivator: any WindowActivating,
    windowEventMonitor: AXWindowEventMonitor,
    workHistorySearch: WorkHistorySearch? = nil
  ) {
    self.workHistorySearch = workHistorySearch
    self.permissionClient = permissionClient
    self.screenCapturePermissionClient = screenCapturePermissionClient
    self.hotKeyManager = hotKeyManager
    self.hotKeyCoordinator = hotKeyCoordinator
    self.searchSession = searchSession
    self.overlayCoordinator = overlayCoordinator
    self.siteLibrary = siteLibrary
    self.settingsStore = settingsStore
    self.permissionStatus = permissionStatus
    self.settingsWindowController = settingsWindowController
    self.windowDiscovery = windowDiscovery
    self.windowActivator = windowActivator
    self.windowEventMonitor = windowEventMonitor
  }

  static func live() -> AppEnvironment {
    let permissionClient = AccessibilityPermissionClient()
    let screenCapturePermissionClient = ScreenCapturePermissionClient()
    let browserAutomationPermissionClient = BrowserAutomationPermissionClient()
    // 与 SettingsStore.shared 保持同一实例，避免设置窗口和浮层、工作中心读到不同状态。
    let settingsStore = SettingsStore.shared
    let permissionStatus = PermissionStatusMonitor(
      accessibilityClient: permissionClient,
      screenCaptureClient: screenCapturePermissionClient,
      browserAutomationClient: browserAutomationPermissionClient
    )
    let searchSession = SearchSession()
    let siteLibrary = SiteLibrary(settings: settingsStore)
    siteLibrary.onSitesChanged = { sites, usage in
      searchSession.replaceSites(with: sites, usage: usage)
    }
    let accessibilityClient = LiveAXWindowSystemClient()
    let accessibilityQueue = DispatchQueue(
      label: "app.winnow.accessibility",
      qos: .userInitiated
    )
    let windowDiscovery = AXWindowDiscovery(
      systemClient: accessibilityClient,
      inventoryClient: LiveWindowInventoryClient(
        permissionClient: screenCapturePermissionClient
      ),
      queue: accessibilityQueue
    )
    let windowActivator = AXWindowActivator(
      systemClient: accessibilityClient,
      windowDiscovery: windowDiscovery
    )
    let browserTabs = AppleScriptBrowserTabClient(
      discoveryRunner: BrowserTabScriptRunner(
        timeout: 4, concurrent: true, label: "app.winnow.browser-tabs.discovery"))
    let overlayCoordinator = OverlayCoordinator(
      session: searchSession,
      onDiscoverWindows: {
        try await windowDiscovery.discoverReportForPresentation()
      },
      onActivateWindow: { window in
        do {
          try await windowActivator.activate(window)
        } catch {
          PrivacyLogger.windowFailure(
            processIdentifier: window.processIdentifier,
            code: -1
          )
        }
      },
      onRequestAccessibility: {
        permissionClient.requestAccess()
      },
      closeCommandController: .live(settings: settingsStore, browserTabs: browserTabs),
      onDiscoverTabs: { await browserTabs.discoverTabs() },
      onActivateTab: { try await browserTabs.activate($0) },
      onReloadSites: {
        siteLibrary.reload()
      },
      onOpenSite: { site in
        if let url = URLNormalizer.normalizedURL(site.url) {
          siteLibrary.recordOpen(site)
          NSWorkspace.shared.open(url)
        } else {
          NSSound.beep()
        }
      },
      onOpenLink: { url in
        NSWorkspace.shared.open(url)
      },
      onSearchWeb: { query in
        var components = URLComponents(string: "https://www.google.com/search")
        components?.queryItems = [URLQueryItem(name: "q", value: query)]
        if let url = components?.url {
          NSWorkspace.shared.open(url)
        }
      },
      settings: settingsStore
    )
    siteLibrary.load()

    let hotKeyManager = GlobalHotKeyManager(identifier: HotKeyAction.launcher.carbonID)
    let hotKeyCoordinator = HotKeyCoordinator(
      settings: settingsStore,
      makeRegisterer: { action in
        if action == .launcher { return hotKeyManager }
        return GlobalHotKeyManager(identifier: action.carbonID)
      }
    )

    return AppEnvironment(
      permissionClient: permissionClient,
      screenCapturePermissionClient: screenCapturePermissionClient,
      hotKeyManager: hotKeyManager,
      hotKeyCoordinator: hotKeyCoordinator,
      searchSession: searchSession,
      overlayCoordinator: overlayCoordinator,
      siteLibrary: siteLibrary,
      settingsStore: settingsStore,
      permissionStatus: permissionStatus,
      settingsWindowController: SettingsWindowController(
        permissionStatus: permissionStatus,
        settings: settingsStore,
        siteLibrary: siteLibrary,
        hotKeyCoordinator: hotKeyCoordinator
      ),
      windowDiscovery: windowDiscovery,
      windowActivator: windowActivator,
      windowEventMonitor: AXWindowEventMonitor(),
      workHistorySearch: WorkHistorySearch(session: searchSession)
    )
  }
}
