import AppKit
import SwiftUI
import XCTest

@testable import Winnow

final class WinnowMotionTests: XCTestCase {
  func testMotionDurationsRespectFasterExitHierarchy() {
    XCTAssertLessThan(WinnowMotion.appKitFastExit, WinnowMotion.appKitFast)
    XCTAssertLessThan(WinnowMotion.appKitModerateExit, WinnowMotion.appKitModerate)
    XCTAssertLessThan(WinnowMotion.appKitPanelExit, WinnowMotion.appKitPanelEnter)
    XCTAssertLessThan(WinnowMotion.appKitToastExit, WinnowMotion.appKitToastEnter)
  }

  func testConcentricCornerRadiiAlign() {
    XCTAssertEqual(
      WinnowMotion.modeSwitcherCornerRadius,
      WinnowMotion.pillCornerRadius + WinnowMotion.modeSwitcherPadding
    )
  }

  func testReduceMotionDisablesSwiftUIAnimations() {
    XCTAssertNil(WinnowMotion.swiftUI(.fast, reduceMotion: true))
    XCTAssertNil(WinnowMotion.swiftUI(.moderate, reduceMotion: true))
    XCTAssertNil(WinnowMotion.swiftUI(.slow, reduceMotion: true))
    XCTAssertNil(WinnowMotion.swiftUIExit(.fast, reduceMotion: true))
    XCTAssertNotNil(WinnowMotion.swiftUI(.fast, reduceMotion: false))
    XCTAssertNotNil(WinnowMotion.swiftUIExit(.slow, reduceMotion: false))
  }

  @MainActor
  func testNoticeControllerSupersedingShowCancelsPreviousClose() async throws {
    let controller = WorkNavigationNoticeController(dismissDelay: .milliseconds(500))
    controller.show(WorkNavigationFeedback(title: "第一条提示", message: "", canRetry: false))
    XCTAssertTrue(controller.isVisible)
    controller.close()
    controller.show(WorkNavigationFeedback(title: "第二条提示", message: "", canRetry: false))
    try await Task.sleep(for: .milliseconds(260))
    XCTAssertTrue(
      controller.isVisible,
      "Stale close completion handler must not hide a newer notice"
    )
    controller.close()
    for _ in 0..<30 {
      if !controller.isVisible { break }
      try await Task.sleep(for: .milliseconds(20))
    }
    XCTAssertFalse(controller.isVisible)
  }

  @MainActor
  func testCaptureUICheckSnapshots() async throws {
    guard let outputDir = ProcessInfo.processInfo.environment["WINNOW_UI_CHECK_DIR"] else {
      throw XCTSkip("仅在 UI Check 多态截图核验时运行")
    }
    _ = NSApplication.shared
    let dirURL = URL(fileURLWithPath: outputDir)
    try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)

    func savePNG(_ view: NSView, name: String) throws {
      view.layoutSubtreeIfNeeded()
      view.displayIfNeeded()
      let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
      view.cacheDisplay(in: view.bounds, to: rep)
      let data = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
      try data.write(to: dirURL.appendingPathComponent("\(name).png"))
    }

    let now = Date()
    let sampleItems: [WorkItem] = [
      WorkItem(
        source: .codex,
        id: "run-active",
        project: "winnow",
        title: "优化全局搜索弹窗与滑动高亮胶囊",
        status: .running,
        updated: now.addingTimeInterval(-35),
        workspaces: ["/Users/james/work/winnow"],
        gitBranch: "main"
      ),
      WorkItem(
        source: .openCode,
        id: "run-stalled",
        project: "tourmind",
        title: "排查长任务静止超过阈值未回写问题",
        status: .running,
        updated: now.addingTimeInterval(-25 * 60),
        workspaces: ["/Users/james/work/tourmind"],
        gitBranch: "fix/timeout"
      ),
      WorkItem(
        source: .claudeCode,
        id: "blocked-1",
        project: "winnow",
        title: "等待确认 Release 签名身份与安装目录",
        status: .blocked,
        updated: now.addingTimeInterval(-4 * 60),
        url: URL(string: "claude://session/blocked-1"),
        requestID: "req-1",
        workspaces: ["/Users/james/work/winnow"],
        statusReason: "需要人工确认覆盖 /Applications/Winnow.app",
        gitBranch: "feat/ui-polish"
      ),
    ]

    // 1. Work Center wide light & dark + compact detail
    let center = WorkCenterWindowController { _ in }
    let window = try XCTUnwrap(center.window)
    defer { window.close() }
    center.model.isWindowVisible = true
    center.model.replace(sampleItems, warning: "", disabled: [])
    center.model.openDestination(.needsAttention)
    center.model.selection = sampleItems[2].key

    for (name, appearance) in [
      ("workcenter-wide-light", NSAppearance.Name.aqua),
      ("workcenter-wide-dark", NSAppearance.Name.darkAqua),
    ] {
      window.appearance = NSAppearance(named: appearance)
      window.setContentSize(NSSize(width: 1080, height: 660))
      window.orderFront(nil)
      try await Task.sleep(for: .milliseconds(250))
      try savePNG(try XCTUnwrap(window.contentView), name: name)
    }

    // Running view showing both active orb and stalled frozen orange orb
    center.model.openDestination(.running)
    for (name, appearance) in [
      ("workcenter-running-light", NSAppearance.Name.aqua),
      ("workcenter-running-dark", NSAppearance.Name.darkAqua),
    ] {
      window.appearance = NSAppearance(named: appearance)
      try await Task.sleep(for: .milliseconds(220))
      try savePNG(try XCTUnwrap(window.contentView), name: name)
    }

    // Project + filtered view
    if let projectID = center.model.projectSummaries.first?.id {
      center.model.openDestination(.project(projectID))
      center.model.source = .codex
      for (name, appearance) in [
        ("workcenter-project-filtered-light", NSAppearance.Name.aqua),
        ("workcenter-project-filtered-dark", NSAppearance.Name.darkAqua),
      ] {
        window.appearance = NSAppearance(named: appearance)
        try await Task.sleep(for: .milliseconds(220))
        try savePNG(try XCTUnwrap(window.contentView), name: name)
      }
      center.model.source = nil
    }

    // Snoozed empty state
    center.model.openDestination(.snoozed)
    for (name, appearance) in [
      ("workcenter-snoozed-empty-light", NSAppearance.Name.aqua),
      ("workcenter-snoozed-empty-dark", NSAppearance.Name.darkAqua),
    ] {
      window.appearance = NSAppearance(named: appearance)
      try await Task.sleep(for: .milliseconds(220))
      try savePNG(try XCTUnwrap(window.contentView), name: name)
    }

    // Compact 460x420 detail & list view
    center.model.openDestination(.needsAttention)
    center.model.selection = sampleItems[2].key
    window.appearance = NSAppearance(named: .aqua)
    window.setContentSize(NSSize(width: 460, height: 420))
    try await Task.sleep(for: .milliseconds(220))
    try savePNG(try XCTUnwrap(window.contentView), name: "workcenter-compact-detail")
    center.model.selection = nil
    for (name, appearance) in [
      ("workcenter-compact-list-light", NSAppearance.Name.aqua),
      ("workcenter-compact-list-dark", NSAppearance.Name.darkAqua),
    ] {
      window.appearance = NSAppearance(named: appearance)
      try await Task.sleep(for: .milliseconds(200))
      try savePNG(try XCTUnwrap(window.contentView), name: name)
    }

    // 2. Launcher switcher light & dark + work mode light & dark + overflowing bottom fade
    let session = SearchSession()
    session.replaceWindows(with: [
      WindowItem(processIdentifier: 10, applicationName: "Xcode", title: "WinnowMotion.swift"),
      WindowItem(processIdentifier: 20, applicationName: "Ghostty", title: "winnow — zsh"),
    ])
    session.replaceSites(with: [
      SiteItem(
        title: "Stringers 设计 Skill 库", url: "https://stringers.io/skills/",
        source: .chromeBookmarkBackup)
    ])
    session.replaceWork(sampleItems, warning: "")
    let launcherVC = SearchPanelViewController(
      session: session,
      recordSearchHint: { false },
      modeSwitchShortcut: { .defaultModeSwitch })
    let launcherPanel = SearchPanel(
      contentRect: NSRect(x: 100, y: 100, width: 640, height: 380),
      styleMask: [.borderless], backing: .buffered, defer: false)
    launcherPanel.contentViewController = launcherVC
    launcherPanel.setContentSize(NSSize(width: 640, height: 380))
    defer {
      launcherPanel.orderOut(nil)
      launcherPanel.contentViewController = nil
    }
    launcherVC.setPrimary(true)
    launcherPanel.orderFront(nil)

    for (name, mode, appearance) in [
      ("launcher-switcher-light", LauncherMode.switcher, NSAppearance.Name.aqua),
      ("launcher-switcher-dark", LauncherMode.switcher, NSAppearance.Name.darkAqua),
      ("launcher-work-light", LauncherMode.workCenter, NSAppearance.Name.aqua),
      ("launcher-work-dark", LauncherMode.workCenter, NSAppearance.Name.darkAqua),
    ] {
      session.setMode(mode, preserveQuery: false)
      launcherPanel.appearance = NSAppearance(named: appearance)
      try await Task.sleep(for: .milliseconds(200))
      try savePNG(launcherVC.view, name: name)
    }

    session.replaceWindows(
      with: (0..<14).map {
        WindowItem(
          processIdentifier: pid_t(100 + $0),
          applicationName: "App \($0)",
          title: "Overflow Window \($0)")
      })
    session.setMode(.switcher, preserveQuery: false)
    launcherPanel.setContentSize(NSSize(width: 640, height: 290))
    for (name, appearance) in [
      ("launcher-overflow-light", NSAppearance.Name.aqua),
      ("launcher-overflow-dark", NSAppearance.Name.darkAqua),
    ] {
      launcherPanel.appearance = NSAppearance(named: appearance)
      try await Task.sleep(for: .milliseconds(200))
      try savePNG(launcherVC.view, name: name)
    }

    // 3. Settings tabs (general / websites / integrations) in light & dark
    let settingsRoot = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: settingsRoot) }
    let settingsSuite = "WinnowMotionSnapshot.\(UUID().uuidString)"
    let settingsDefaults = try XCTUnwrap(UserDefaults(suiteName: settingsSuite))
    defer { settingsDefaults.removePersistentDomain(forName: settingsSuite) }
    let settingsStore = SettingsStore(defaults: settingsDefaults)
    settingsStore.siteCatalogURL = settingsRoot.appendingPathComponent("sites.json")
    let siteLibrary = SiteLibrary(settings: settingsStore)
    let permissions = PermissionStatusMonitor(
      accessibilityClient: AccessibilityPermissionClient(),
      screenCaptureClient: ScreenCapturePermissionClient())
    let settingsController = SettingsWindowController(
      permissionStatus: permissions,
      settings: settingsStore,
      siteLibrary: siteLibrary)
    if let settingsWindow = settingsController.window {
      defer { settingsWindow.close() }
      settingsWindow.orderFront(nil)
      func findTabView(in view: NSView) -> NSTabView? {
        if let tabView = view as? NSTabView { return tabView }
        return view.subviews.lazy.compactMap { findTabView(in: $0) }.first
      }
      let tabView = settingsWindow.contentView.flatMap { findTabView(in: $0) }
      let tabs: [(String, Int)] = [("general", 0), ("websites", 1), ("integrations", 3)]
      for (tabName, tabIndex) in tabs {
        if let tabView, tabIndex < tabView.numberOfTabViewItems {
          tabView.selectTabViewItem(at: tabIndex)
        } else if tabIndex != 0 {
          continue
        }
        for (modeName, appearance) in [
          ("light", NSAppearance.Name.aqua),
          ("dark", NSAppearance.Name.darkAqua),
        ] {
          settingsWindow.appearance = NSAppearance(named: appearance)
          try await Task.sleep(for: .milliseconds(220))
          try savePNG(
            try XCTUnwrap(settingsWindow.contentView),
            name: "settings-\(tabName)-\(modeName)")
        }
      }
    }

    // 3. Notice HUD info (light) & error with retry button (dark)
    func captureNotice(
      _ feedback: WorkNavigationFeedback, appearance: NSAppearance.Name, name: String
    )
      throws
    {
      let host = NSHostingView(
        rootView: WorkNavigationNoticePreview(feedback: feedback)
      )
      host.appearance = NSAppearance(named: appearance)
      host.layoutSubtreeIfNeeded()
      let fit = host.fittingSize
      let pad: CGFloat = 16
      let wrapper = NSView(
        frame: NSRect(
          x: 0, y: 0, width: max(260, fit.width) + pad * 2, height: max(48, fit.height) + pad * 2))
      wrapper.wantsLayer = true
      wrapper.appearance = NSAppearance(named: appearance)
      wrapper.layer?.backgroundColor =
        (appearance == .darkAqua ? NSColor(white: 0.12, alpha: 1) : NSColor(white: 0.94, alpha: 1))
        .cgColor
      host.frame = NSRect(x: pad, y: pad, width: max(260, fit.width), height: max(48, fit.height))
      wrapper.addSubview(host)
      try savePNG(wrapper, name: name)
    }

    try captureNotice(
      WorkNavigationFeedback(title: "已返回原窗口", message: "Ghostty · winnow", canRetry: false),
      appearance: .aqua,
      name: "hud-info-light")
    try captureNotice(
      WorkNavigationFeedback(title: "打开失败", message: "未找到来源应用，可重试或手动切换", canRetry: true),
      appearance: .darkAqua,
      name: "hud-error-dark")
  }
}

private struct WorkNavigationNoticePreview: View {
  let feedback: WorkNavigationFeedback
  var body: some View {
    HStack(alignment: .center, spacing: 10) {
      Image(systemName: feedback.canRetry ? "exclamationmark.triangle.fill" : "info.circle.fill")
        .foregroundStyle(feedback.canRetry ? Color.orange : Color.accentColor)
        .font(.system(size: 15, weight: .semibold))
      VStack(alignment: .leading, spacing: 2) {
        Text(feedback.title)
          .font(.subheadline.weight(.semibold))
          .lineLimit(1)
        if !feedback.message.isEmpty {
          Text(feedback.message)
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(2)
        }
      }
      if feedback.canRetry {
        Button("重试") {}
          .controlSize(.small)
          .buttonStyle(.bordered)
      }
      Image(systemName: "xmark")
        .font(.caption2.weight(.semibold))
        .foregroundStyle(.secondary)
        .frame(width: 20, height: 20)
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 10)
    .frame(maxWidth: 380, alignment: .leading)
    .fixedSize(horizontal: false, vertical: true)
    .background(
      .regularMaterial,
      in: RoundedRectangle(cornerRadius: WinnowMotion.cardCornerRadius, style: .continuous)
    )
    .overlay(
      RoundedRectangle(cornerRadius: WinnowMotion.cardCornerRadius, style: .continuous)
        .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.75))
  }
}
