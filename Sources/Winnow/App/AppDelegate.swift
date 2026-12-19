import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
  private let environment = AppEnvironment.live()
  private var statusItemController: StatusItemController?
  private var workspaceObservers: [NSObjectProtocol] = []
  private var reconciliationTimer: Timer?
  private lazy var work = WorkNavigation(environment: environment)

  func applicationDidFinishLaunching(_ notification: Notification) {
    environment.windowEventMonitor.onWindowStateChanged = { [weak self] in
      self?.environment.overlayCoordinator.requestRefresh()
    }
    environment.windowEventMonitor.start()
    let workspaceNotifications: [Notification.Name] = [
      NSWorkspace.didLaunchApplicationNotification,
      NSWorkspace.didTerminateApplicationNotification,
      NSWorkspace.didActivateApplicationNotification,
      NSWorkspace.didHideApplicationNotification,
      NSWorkspace.didUnhideApplicationNotification,
      NSWorkspace.activeSpaceDidChangeNotification,
      NSWorkspace.didWakeNotification,
      NSWorkspace.sessionDidBecomeActiveNotification,
    ]
    workspaceObservers = workspaceNotifications.map { name in
      NSWorkspace.shared.notificationCenter.addObserver(
        forName: name, object: nil, queue: .main
      ) { [weak self] _ in
        Task { @MainActor in self?.reconcileWindows() }
      }
    }
    // AX notifications are not guaranteed. Reconcile even when no event arrives.
    reconciliationTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) {
      [weak self] _ in
      Task { @MainActor in self?.reconcileWindows() }
    }
    reconciliationTimer?.tolerance = 3
    environment.overlayCoordinator.requestRefresh()
    environment.hotKeyCoordinator.onTrigger = { [weak self] action in
      guard let self else { return }
      switch action {
      case .launcher:
        self.environment.overlayCoordinator.toggle(mode: .switcher)
      case .workCenter:
        self.environment.overlayCoordinator.toggle(mode: .workCenter)
      case .nextWork:
        self.work.next()
      case .modeSwitch:
        break
      }
    }
    work.onSummary = { [weak self] summary in self?.statusItemController?.updateWork(summary) }

    statusItemController = StatusItemController(
      workMenu: work.menu,
      onToggleOverlay: { [weak self] in
        self?.environment.overlayCoordinator.toggle()
      },
      onOpenSettings: { [weak self] in
        self?.environment.settingsWindowController.show()
      },
      permissionStatus: environment.permissionStatus,
      onDiscoverWindows: { [weak self] in
        guard let self else {
          return []
        }
        return try await self.environment.windowDiscovery.discoverWindowsForPresentation()
      },
      onActivateWindow: { [weak self] window in
        guard let self else {
          return
        }

        do {
          try await self.environment.windowActivator.activate(window)
        } catch {
          PrivacyLogger.windowFailure(
            processIdentifier: window.processIdentifier,
            code: -1
          )
        }
      }
    )

    work.start()
    environment.hotKeyCoordinator.applyAll()
  }

  func applicationWillTerminate(_ notification: Notification) {
    work.stop()
    reconciliationTimer?.invalidate()
    for observer in workspaceObservers {
      NSWorkspace.shared.notificationCenter.removeObserver(observer)
    }
    workspaceObservers.removeAll()
    environment.windowEventMonitor.stop()
    environment.hotKeyCoordinator.unregisterAll()
    environment.overlayCoordinator.hide()
  }

  func applicationDidBecomeActive(_ notification: Notification) {
    environment.windowEventMonitor.synchronizeRunningApplications()
    environment.permissionStatus.refresh()
    environment.settingsWindowController.refreshDynamicStateIfVisible()
    guard
      environment.overlayCoordinator.isVisible,
      environment.searchSession.phase == .accessibilityPermissionRequired
    else {
      return
    }
    environment.overlayCoordinator.refreshWindows()
  }

  @objc
  func showSettings(_ sender: Any?) {
    environment.settingsWindowController.show()
  }

  private func reconcileWindows() {
    environment.windowEventMonitor.synchronizeRunningApplications()
    environment.overlayCoordinator.requestRefresh()
  }
}
