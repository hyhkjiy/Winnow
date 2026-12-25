import AppKit
import Combine
import XCTest

@testable import Winnow

@MainActor
final class WorkCenterTests: XCTestCase {
  private func item(
    _ id: String, _ status: WorkStatus, source: WorkSource = .codex,
    project: String = "A", age: TimeInterval = 0
  ) -> WorkItem {
    WorkItem(
      source: source, id: id, project: project, title: "测试 \(id)", status: status,
      updated: Date().addingTimeInterval(-age))
  }

  func testViewsAndCombinedFilters() async {
    let model = WorkCenterModel()
    var possible = item("u", .possible)
    possible.observedStatus = .unread
    model.replace(
      [
        item("a", .waiting), item("b", .blocked, source: .bosun), possible,
        item("r", .review, source: .bosun), item("run", .running, project: "B"),
        item("old", .ended, age: 90000), item("x", .unknown, source: .openCode),
      ],
      warning: "OpenCode 部分不可用", disabled: [.antigravity])
    let expected: [WorkCenterSection: [String]] = [
      .attention: ["a", "b"], .possible: ["u"],
      .review: ["r"], .unread: ["u"], .running: ["run"], .sessions: ["a", "u", "run", "old", "x"],
    ]
    for (section, ids) in expected {
      model.section = section
      XCTAssertEqual(model.items.map(\.id), ids)
    }
    model.section = .sessions
    model.source = .codex
    model.project = "A"
    model.period = .day
    XCTAssertEqual(model.items.map(\.id), ["a", "u"])
    model.query = "U"
    XCTAssertEqual(model.selected?.factStatus, .unread)
    model.query = "empty"
    XCTAssertNil(model.selected)
    XCTAssertTrue(model.coverage.contains("OpenCode"))
    XCTAssertTrue(model.coverage.contains("Antigravity"))
  }

  func testSelectionUsesIdentityThenSurvivingNeighbor() async {
    let model = WorkCenterModel()
    let rows = ["a", "b", "c", "d"].map { item($0, .waiting) }
    model.replace(Array(rows.prefix(3)), warning: "", disabled: [])
    model.selection = rows[1].key
    model.replace([rows[3], rows[2], rows[1], rows[0]], warning: "", disabled: [])
    XCTAssertEqual(model.selected?.id, "b")
    model.replace([rows[2], rows[0]], warning: "", disabled: [])
    XCTAssertEqual(model.selected?.id, "a")
    model.replace([], warning: "", disabled: [])
    XCTAssertNil(model.selection)
  }

  func testWindowKeepsStateAndRecoversFromOffscreenFrame() async throws {
    _ = NSApplication.shared
    let center = WorkCenterWindowController { _ in XCTFail("仅选择不应跳转") }
    let window = try XCTUnwrap(center.window)
    defer { window.close() }
    center.model.replace([item("a", .waiting)], warning: "", disabled: [])
    center.model.query = "a"
    window.setFrameOrigin(NSPoint(x: 50000, y: 50000))
    NotificationCenter.default.post(
      name: NSApplication.didChangeScreenParametersNotification, object: NSApp)
    XCTAssertTrue(NSScreen.screens.contains { $0.visibleFrame.intersects(window.frame) })
    for width in [480.0, 1080.0] {
      window.setContentSize(NSSize(width: width, height: 550))
      window.contentView?.layoutSubtreeIfNeeded()
      XCTAssertEqual(center.model.selected?.id, "a")
      XCTAssertEqual(center.model.query, "a")
    }
  }

  func testDefaultNeedsAttentionMergesActionableItemsAndAttentionFilterSubsets() async {
    let model = WorkCenterModel()
    let now = Date()
    var possible = item("p", .possible)
    possible.observedStatus = .unread
    let items = [
      WorkItem(source: .codex, id: "w", project: "A", title: "Wait", status: .waiting, updated: now.addingTimeInterval(-30)),
      WorkItem(source: .bosun, id: "b", project: "A", title: "Block", status: .blocked, updated: now.addingTimeInterval(-20)),
      possible,
      WorkItem(source: .bosun, id: "r", project: "A", title: "Review", status: .review, updated: now.addingTimeInterval(-10)),
      WorkItem(source: .openCode, id: "u", project: "A", title: "Unread", status: .unread, updated: now),
      WorkItem(source: .codex, id: "run", project: "A", title: "Run", status: .running, updated: now),
    ]
    model.replace(items, warning: "", disabled: [])
    XCTAssertEqual(model.destination, .needsAttention)
    XCTAssertNil(model.attentionFilter)
    XCTAssertEqual(model.items.map(\.id), ["b", "w", "p", "u", "r"])
    XCTAssertEqual(model.groupedItems.map(\.title), ["受阻与等你", "可能需回复", "未读结果", "待验收"])
    XCTAssertEqual(model.attentionTotalCount, 5)
    XCTAssertEqual(model.blockedTotalCount, 2)

    model.attentionFilter = .review
    XCTAssertEqual(model.items.map(\.id), ["r"])
    model.attentionFilter = .attention
    XCTAssertEqual(model.items.map(\.id), ["w", "b"])
  }

  func testProjectAggregationMultiWorkspaceAndStalledRunningAndWindowMatching() async throws {
    let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let repoA = temp.appendingPathComponent("alpha")
    let repoB = temp.appendingPathComponent("beta")
    try FileManager.default.createDirectory(at: repoA.appendingPathComponent(".git"), withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: repoB, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: temp) }

    let now = Date()
    let codexA = WorkItem(
      source: .codex, id: "c1", project: "alpha", title: "Codex A", status: .blocked,
      updated: now.addingTimeInterval(-10), workspaces: [repoA.path])
    let bosunA = WorkItem(
      source: .bosun, id: "bosun:alpha:T-1", project: "alpha", title: "Bosun A", status: .review,
      updated: now.addingTimeInterval(-5), workspaces: [repoA.path], statusReason: "需要验收")
    let agMulti = WorkItem(
      source: .antigravity, id: "ag1", project: "alpha", title: "Multi AG", status: .running,
      updated: now.addingTimeInterval(-600), workspaces: [repoA.absoluteURL.absoluteString, repoB.absoluteURL.absoluteString])
    let openCodeB = WorkItem(
      source: .openCode, id: "ses_b", project: "beta", title: "OC B", status: .running,
      updated: now.addingTimeInterval(-20), workspaces: [repoB.path])

    let model = WorkCenterModel()
    model.replace([codexA, bosunA, agMulti, openCodeB], warning: "", disabled: [])
    XCTAssertEqual(model.stalledRunningCount, 1)

    model.openDestination(.running)
    XCTAssertEqual(model.groupedItems.map(\.id), ["stalled", "active"])
    XCTAssertEqual(model.items.map(\.id), ["ag1", "ses_b"])

    let alphaSummary = try XCTUnwrap(model.projectSummaries.first { $0.name == "alpha" })
    let betaSummary = try XCTUnwrap(model.projectSummaries.first { $0.name == "beta" })
    XCTAssertEqual(alphaSummary.attentionCount, 2)
    XCTAssertEqual(alphaSummary.runningCount, 1)
    XCTAssertEqual(alphaSummary.stalledCount, 1)
    XCTAssertEqual(alphaSummary.totalCount, 3)
    XCTAssertEqual(betaSummary.totalCount, 2)

    model.openDestination(.project(alphaSummary.id))
    XCTAssertEqual(Set(model.items.map(\.id)), Set(["c1", "bosun:alpha:T-1", "ag1"]))
    XCTAssertEqual(model.groupedItems.map(\.id), ["project-attention", "project-running"])

    let windows = [
      WindowItem(processIdentifier: 1, applicationBundleIdentifier: "com.microsoft.VSCode", applicationName: "Code", title: "alpha — WorkCenterView.swift"),
      WindowItem(processIdentifier: 2, applicationBundleIdentifier: "com.microsoft.VSCode", applicationName: "Code", title: "alphabet — notes.md"),
      WindowItem(processIdentifier: 3, applicationBundleIdentifier: Bundle.main.bundleIdentifier, applicationName: "Winnow", title: "alpha Winnow"),
    ]
    model.replaceWindows(windows)
    XCTAssertEqual(model.activeProjectWindows.map(\.title), ["alpha — WorkCenterView.swift"])
  }

  func testUnchangedReplaceAndWindowsDoNotEmitObjectWillChange() {
    let model = WorkCenterModel()
    let now = Date()
    let items = [
      WorkItem(source: .codex, id: "a", project: "A", title: "Wait", status: .waiting, updated: now)
    ]
    let windows = [
      WindowItem(processIdentifier: 1, applicationBundleIdentifier: "com.microsoft.VSCode", applicationName: "Code", title: "A — file.swift")
    ]
    model.replace(items, warning: "", disabled: [])
    model.replaceWindows(windows)

    var emissions = 0
    let cancellable = model.objectWillChange.sink { _ in emissions += 1 }
    defer { cancellable.cancel() }

    model.replace(items, warning: "", disabled: [])
    model.replaceWindows(windows)
    XCTAssertEqual(emissions, 0)
  }

  func testSelectedRelatedWindowsAndDisplayPathsUpdateWithSelectionAndWindows() throws {
    let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let repoA = temp.appendingPathComponent("alpha")
    try FileManager.default.createDirectory(at: repoA.appendingPathComponent(".git"), withIntermediateDirectories: true)
    defer {
      try? FileManager.default.removeItem(at: temp)
      WorkAssociationWorkspace.clearCache()
    }

    let now = Date()
    let model = WorkCenterModel()
    let a = WorkItem(
      source: .codex, id: "a", project: "alpha", title: "Task A", status: .waiting,
      updated: now, workspaces: [repoA.path, repoA.path])
    let b = WorkItem(
      source: .codex, id: "b", project: "beta", title: "Task B", status: .waiting,
      updated: now.addingTimeInterval(-10), workspaces: [])
    model.replace([a, b], warning: "", disabled: [])
    XCTAssertEqual(model.selection, a.key)
    XCTAssertEqual(model.selectedDisplayPaths, [repoA.standardizedFileURL.resolvingSymlinksInPath().path])
    XCTAssertTrue(model.selectedRelatedWindows.isEmpty)

    let windowA = WindowItem(
      processIdentifier: 1, applicationBundleIdentifier: "com.microsoft.VSCode",
      applicationName: "Code", title: "alpha — main.swift")
    model.replaceWindows([windowA])
    XCTAssertEqual(model.selectedRelatedWindows.map(\.title), ["alpha — main.swift"])

    model.selection = b.key
    XCTAssertTrue(model.selectedRelatedWindows.isEmpty)
    XCTAssertTrue(model.selectedDisplayPaths.isEmpty)

    model.selection = nil
    XCTAssertTrue(model.selectedRelatedWindows.isEmpty)
    XCTAssertTrue(model.selectedDisplayPaths.isEmpty)
  }

  func testWorkRelativeTimeFormatsBuckets() {
    let now = Date(timeIntervalSince1970: 1_000_000)
    XCTAssertEqual(WorkRelativeTime.string(from: now.addingTimeInterval(10), now: now), "刚刚")
    XCTAssertEqual(WorkRelativeTime.string(from: now.addingTimeInterval(-30), now: now), "刚刚")
    XCTAssertEqual(WorkRelativeTime.string(from: now.addingTimeInterval(-300), now: now), "5 分钟前")
    XCTAssertEqual(WorkRelativeTime.string(from: now.addingTimeInterval(-7200), now: now), "2 小时前")
    XCTAssertEqual(WorkRelativeTime.string(from: now.addingTimeInterval(-3 * 86400), now: now), "3 天前")
  }

  func testWorkSourceBadgePaletteCachesNormalizedColors() {
    let fillLower = WorkSourceBadgePalette.nsFillColor(hex: "#10a37f")
    let fillNormalized = WorkSourceBadgePalette.nsFillColor(hex: "10A37F")
    XCTAssertTrue(fillLower === fillNormalized)

    let borderLower = WorkSourceBadgePalette.nsBorderColor(hex: "#10a37f")
    let borderNormalized = WorkSourceBadgePalette.nsBorderColor(hex: "10A37F")
    XCTAssertTrue(borderLower === borderNormalized)

    let textLower = WorkSourceBadgePalette.nsTextColor(hex: "#10a37f")
    let textNormalized = WorkSourceBadgePalette.nsTextColor(hex: "10A37F")
    XCTAssertTrue(textLower === textNormalized)
  }

  func testIngestHookEventsPublishesOnceForBatch() {
    let session = SearchSession()
    let index = WorkIndex(
      session: session,
      defaults: UserDefaults(suiteName: "WorkCenterTests.\(UUID().uuidString)")!,
      loadSnapshot: { _, _ in WorkSourceSnapshot(items: []) },
      schedulesPersonalRefresh: false,
      terminalHintStoreHome: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    )
    var notifications = 0
    session.onWorkChanged = { notifications += 1 }

    let now = Date()
    let events = [
      WorkHookEvent(
        version: 1, source: .claudeCode, sessionID: "s1", kind: .running,
        requestID: nil, reason: nil, workspace: nil, occurredAt: now, terminal: nil),
      WorkHookEvent(
        version: 1, source: .claudeCode, sessionID: "s2", kind: .waitingInput,
        requestID: "req-1", reason: "需要确认", workspace: nil, occurredAt: now, terminal: nil),
    ]
    index.ingestHookEvents(events)
    XCTAssertEqual(notifications, 1)
    XCTAssertEqual(index.allItems.count, 2)
  }

  func testReplaceWindowsDoesNotPublishObjectWillChangeAndClearFiltersResetsState() {
    let model = WorkCenterModel()
    model.replace(
      [item("a", .waiting, source: .codex, project: "Alpha")],
      warning: "",
      disabled: []
    )

    var changes = 0
    let cancellable = model.objectWillChange.sink { _ in changes += 1 }
    defer { cancellable.cancel() }

    // 无关窗口刷新不应触发整个工作中心视图失效。
    model.replaceWindows([
      WindowItem(processIdentifier: 999, applicationName: "Notes", title: "Scratch")
    ])
    XCTAssertEqual(changes, 0)

    model.project = "Alpha"
    model.source = .codex
    model.period = .day
    model.query = "a"
    model.attentionFilter = .attention
    let changesBeforeClear = changes
    model.clearFilters()
    XCTAssertNil(model.project)
    XCTAssertNil(model.source)
    XCTAssertEqual(model.period, .all)
    XCTAssertEqual(model.query, "")
    XCTAssertNil(model.attentionFilter)
    // 只有清空后的最终一次 filter() 可能触发变化，而不是每个属性各过滤一次。
    XCTAssertLessThanOrEqual(changes - changesBeforeClear, 6)
  }

  func testProjectResolverFiltersHarnessAndTempNoiseProjects() throws {
    let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let normalRepo = temp.appendingPathComponent("winnow")
    let agyTemp = temp.appendingPathComponent("bosun-agy-1234")
    let opencodeTemp = temp.appendingPathComponent("bosun-opencode-test-xyz")
    let harnessRepo = temp.appendingPathComponent("Bosun/chat/harness/run-9")
    for dir in [normalRepo, agyTemp, opencodeTemp, harnessRepo] {
      try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    defer { try? FileManager.default.removeItem(at: temp) }

    let now = Date()
    let items = [
      WorkItem(
        source: .codex, id: "normal", project: "winnow", title: "正常任务", status: .running,
        updated: now, workspaces: [normalRepo.path]),
      WorkItem(
        source: .antigravity, id: "agy", project: "bosun-agy-1234", title: "噪声 AGY",
        status: .running, updated: now, workspaces: [agyTemp.path]),
      WorkItem(
        source: .openCode, id: "oc", project: "bosun-opencode-test-xyz", title: "噪声 OpenCode",
        status: .running, updated: now, workspaces: [opencodeTemp.path]),
      WorkItem(
        source: .codex, id: "harness", project: "run-9", title: "噪声 Harness", status: .waiting,
        updated: now, workspaces: [harnessRepo.path]),
      WorkItem(
        source: .bosun, id: "name-noise", project: "bosun-agy-name-only", title: "噪声名称",
        status: .review, updated: now),
    ]

    let index = WorkProjectResolver.buildIndex(for: items, at: now)
    XCTAssertEqual(index.summaries.map(\.name), ["winnow"])
  }

  func testWorkPathFormatterDecodesFileURLsAndAbbreviatesHome() {
    let home = "/Users/alice"
    XCTAssertEqual(
      WorkPathFormatter.abbreviated("file:///Users/alice/my%20repo", home: home),
      "~/my repo"
    )
    XCTAssertEqual(
      WorkPathFormatter.abbreviated("file:///Users/alice", home: home),
      "~"
    )
    XCTAssertEqual(
      WorkPathFormatter.abbreviated("/Users/alice/work/winnow", home: home),
      "~/work/winnow"
    )
    XCTAssertEqual(
      WorkPathFormatter.abbreviated("/opt/shared/repo", home: home),
      "/opt/shared/repo"
    )
  }

  func testWorkExcerptFormatterSimplifiesFileLinksAndRendersMarkdown() {
    let raw = "已更新 [WorkCenterView.swift](file:///Users/alice/WorkCenterView.swift) 并完成 **验收**\n第二行"
    let simplified = WorkExcerptFormatter.simplifyFileLinks(in: raw)
    XCTAssertEqual(simplified, "已更新 WorkCenterView.swift 并完成 **验收**\n第二行")
    XCTAssertFalse(simplified.contains("file://"))

    let rendered = WorkExcerptFormatter.attributedString(from: raw)
    XCTAssertEqual(String(rendered.characters), "已更新 WorkCenterView.swift 并完成 验收\n第二行")
  }
}
