import Foundation
import XCTest

@testable import Winnow

final class BosunWorkSourceTests: XCTestCase {
  private var home: URL!

  override func setUpWithError() throws {
    home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    try FileManager.default.removeItem(at: home)
  }

  func testMissingRegistryReturnsNoItemsAndDoesNotCreateIt() throws {
    XCTAssertTrue(try BosunWorkSource.load(home: home).isEmpty)
    XCTAssertFalse(FileManager.default.fileExists(atPath: registry.path))
  }

  func testProjectsWithoutPersonalTaskEvidenceReturnNoItems() throws {
    let first = try directory("first")
    let second = try directory("second")
    try write([
      ["name": "同名项目", "path": first.path, "git_user": ["email": "me@example.test"]],
      ["name": "同名项目", "path": second.path],
      ["name": "重复注册", "path": first.path, "repo_root": first.path],
    ])
    let before = try Data(contentsOf: registry)
    let snapshot = try BosunWorkSource.snapshot(home: home)
    XCTAssertTrue(snapshot.items.isEmpty)
    XCTAssertTrue(snapshot.warnings.contains { $0.contains("无法确认本人身份") })
    XCTAssertEqual(try Data(contentsOf: registry), before)
  }

  func testUnavailableAndInvalidProjectsAreOmitted() throws {
    try write([
      ["name": "消失", "path": home.appendingPathComponent("missing").path],
      ["name": "相对路径", "path": "relative"],
      ["name": " ", "path": home.path],
      ["name": "无效身份", "path": home.path, "repo_root": "relative"],
    ])
    XCTAssertTrue(try BosunWorkSource.load(home: home).isEmpty)
  }

  func testUnsupportedSchemaDoesNotGuess() throws {
    try write([["name": "项目", "path": home.path]], schema: 99)
    let snapshot = try BosunWorkSource.snapshot(home: home)
    XCTAssertTrue(snapshot.items.isEmpty)
    XCTAssertEqual(snapshot.warnings, ["不支持的注册表版本"])
  }

  func testMalformedRegistryReportsFailure() throws {
    try write([])
    try Data("{".utf8).write(to: registry)
    XCTAssertThrowsError(try BosunWorkSource.load(home: home))
  }

  func testAggregatesOnlyExplicitlyAssignedReviewAndBlockedTasks() throws {
    let repo = try directory("repo")
    try write([project(repo)])
    try task(repo, id: "review", status: "in_review", title: "'验收: 修复 ''引号''' ")
    try task(
      repo, id: "blocked", status: "in_progress",
      extra: "work_block:\n  reason: 等待授权\n  since: '2026-12-14T01:00:00Z'")
    try task(repo, id: "other", status: "in_review", owner: "other@example.test")
    try task(repo, id: "unassigned", status: "in_review", owner: "")
    try task(repo, id: "running", status: "in_progress")
    try task(repo, id: "done", status: "done", extra: "work_block:\n  reason: old")
    try task(repo, id: "todo", status: "todo")
    try task(repo, id: "canceled", status: "canceled")
    try task(repo, id: "archived", status: "archived")
    let registryBefore = try Data(contentsOf: registry)
    let items = try BosunWorkSource.load(home: home)
    XCTAssertEqual(items.count, 2)
    XCTAssertEqual(items.first(where: { $0.id.hasSuffix(":review") })?.title, "验收: 修复 '引号'")
    XCTAssertEqual(items.first(where: { $0.id.hasSuffix(":review") })?.status, .review)
    XCTAssertNil(items.first(where: { $0.id.hasSuffix(":review") })?.statusReason)
    XCTAssertEqual(items.first(where: { $0.id.hasSuffix(":blocked") })?.status, .blocked)
    XCTAssertEqual(items.first(where: { $0.id.hasSuffix(":blocked") })?.statusReason, "等待授权")
    for item in items {
      XCTAssertEqual(item.source, .bosun)
      XCTAssertNil(item.reply)
      XCTAssertNil(item.url)
      XCTAssertEqual(item.updated.timeIntervalSince1970, 1_797_210_000.125, accuracy: 0.001)
    }
    XCTAssertEqual(try Data(contentsOf: registry), registryBefore)
  }

  func testLegacyOwnershipAndMissingPersonalIdentity() throws {
    let repo = try directory("repo")
    try task(
      repo, id: "legacy", status: "in_review", owner: nil,
      extra: "last_actor:\n  type: human\n  email: me@example.test")
    try write([project(repo)])
    let legacy = try BosunWorkSource.load(home: home)
    XCTAssertEqual(legacy.count, 1)
    XCTAssertEqual(legacy[0].status, .review)
    XCTAssertTrue(legacy[0].assigneeLegacyFallback)
    XCTAssertEqual(legacy[0].title, "验收任务")
    try task(repo, id: "owned", status: "in_review")
    try write([["name": "项目", "path": repo.path, "repo_root": repo.path]])
    let unknown = try BosunWorkSource.snapshot(home: home)
    XCTAssertTrue(unknown.items.isEmpty)
    XCTAssertTrue(unknown.warnings.contains { $0.contains("无法确认本人身份") })
  }

  func testSameTaskIDInDifferentProjectsDoesNotCollideAndDuplicateProjectIsIgnored() throws {
    let first = try directory("first")
    let second = try directory("second")
    var firstProject = project(first)
    firstProject["workspace_key"] = "workspace:first"
    var secondProject = project(second)
    secondProject["workspace_key"] = "workspace:second"
    try write([firstProject, firstProject, secondProject])
    try task(first, id: "same", status: "in_review", workspace: "workspace:first")
    try task(second, id: "same", status: "in_review", workspace: "workspace:second")
    let items = try BosunWorkSource.load(home: home)
    XCTAssertEqual(items.count, 2)
    XCTAssertEqual(Set(items.map(\.id)).count, 2)
    XCTAssertEqual(Set(items.compactMap(\.workspaceKey)), ["workspace:first", "workspace:second"])
  }

  func testRepoRootAndCanonicalPathDetermineCheckoutInsteadOfProjectName() throws {
    let repo = try directory("--仓库.name--")
    let subdirectory = repo.appendingPathComponent("sub")
    try FileManager.default.createDirectory(at: subdirectory, withIntermediateDirectories: true)
    let alias = home.appendingPathComponent("alias")
    try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: repo)
    var registration = project(alias)
    registration["path"] = subdirectory.path
    try write([registration])
    try task(repo, id: "review", status: "in_review")
    XCTAssertEqual(try BosunWorkSource.load(home: home).count, 1)
  }

  func testHandoffAndAcceptanceReceiptsDoNotOverrideInboxStatus() throws {
    let repo = try directory("repo")
    try write([project(repo)])
    try task(
      repo, id: "partial", status: "in_review",
      extra: """
        partial_handoff:
          blocked_summary: 等待环境
          remaining_acceptance_ids:
          - AC-1
        """
    )
    try task(
      repo, id: "acceptance", status: "in_review",
      extra: """
        acceptance:
        - id: AC-1
          checked: true
          blocked_reason: 历史阻塞
        - id: AC-2
          checked: false
          blocked_reason: 当前阻塞
        """
    )
    try task(
      repo, id: "cleared", status: "in_review",
      extra: """
        acceptance:
        - id: AC-1
          checked: true
          blocked_reason: 历史阻塞
        partial_handoff:
          completed_and_verified: 已完成
          remaining_acceptance_ids:
          - AC-2
        """
    )
    let items = try BosunWorkSource.load(home: home)
    XCTAssertEqual(items.count, 3)
    XCTAssertTrue(items.allSatisfy { $0.status == .review })
  }

  func testMalformedUnsupportedAndForeignSnapshotsAreSkippedIndependently() throws {
    let repo = try directory("repo")
    var registration = project(repo)
    registration["workspace_key"] = "workspace:test"
    try write([registration])
    try task(repo, id: "good", status: "in_review", title: #""修复\n引号\"""#)
    try task(repo, id: "foreign", status: "in_review", workspace: "other")
    try task(repo, id: "duplicate", status: "in_review", extra: "status: in_review")
    try task(repo, id: "multiline", status: "in_review", title: "|-\n  多行标题")
    try task(repo, id: "bad-date", status: "in_review", updated: "yesterday")
    try task(repo, id: "unsupported", status: "in_review", schema: 99)
    let items = try BosunWorkSource.load(home: home)
    XCTAssertEqual(items.filter { $0.status == .review }.count, 1)
    XCTAssertEqual(items.first?.title, "修复\n引号\"")
    XCTAssertEqual(items.count, 1)
    XCTAssertFalse(try BosunWorkSource.snapshot(home: home).warnings.isEmpty)
  }

  func testTaskFilesAreUnchangedAndRenamedOrSymlinkedSnapshotsAreIgnored() throws {
    let repo = try directory("repo")
    try write([project(repo)])
    let file = try task(repo, id: "good", status: "in_review")
    let before = try Data(contentsOf: file)
    let renamed = try task(repo, id: "original", status: "in_review")
    try FileManager.default.moveItem(
      at: renamed, to: renamed.deletingLastPathComponent().appendingPathComponent("renamed.yaml"))
    try FileManager.default.createSymbolicLink(
      at: file.deletingLastPathComponent().appendingPathComponent("linked.yaml"),
      withDestinationURL: file)
    let broken = file.deletingLastPathComponent().appendingPathComponent("broken.yaml")
    try Data("not a task".utf8).write(to: broken)
    let items = try BosunWorkSource.load(home: home)
    XCTAssertEqual(items.filter { $0.status == .review }.count, 1)
    XCTAssertEqual(items.count, 1)
    XCTAssertFalse(try BosunWorkSource.snapshot(home: home).warnings.isEmpty)
    XCTAssertEqual(try Data(contentsOf: file), before)
  }

  func testOwnershipProjectionMatchesBosunSchemaOne() {
    typealias Ownership = BosunWorkSource.Ownership
    let me = "me@example.test"
    let other = "other@example.test"
    let actor = ["", "  type: agent", "  email: \(me)"]
    let samples: [(String?, [String]?, [String]?, Ownership)] = [
      ("本人", ["", "  email: \(me)"], actor, .explicit(me)),
      ("他人优先", ["", "  email: \(other)"], actor, .explicit(other)),
      ("显式未分配", ["", "  email: ''"], actor, .unassigned),
      ("空对象", ["{}"], actor, .unassigned),
      ("缺省邮箱", ["", "  display_name: 待分配"], actor, .unassigned),
      ("兼容本人", nil, actor, .legacy(me)),
      ("null 兼容", ["null"], actor, .legacy(me)),
      ("波浪 null", ["~"], actor, .legacy(me)),
      ("空 null", [""], actor, .legacy(me)),
      ("兼容他人", nil, ["", "  type: human", "  email: \(other)"], .legacy(other)),
      ("系统", nil, ["", "  type: system", "  email: \(me)"], .unassigned),
      ("未知类型", nil, ["", "  type: future", "  email: \(me)"], .unresolved),
      ("未知操作者", nil, nil, .unresolved),
      ("操作者无邮箱", nil, ["", "  type: agent"], .unassigned),
      ("损坏负责人", ["[]"], actor, .unresolved),
      ("损坏邮箱", ["", "  email: []"], actor, .unresolved),
    ]
    for (name, assignee, lastActor, expected) in samples {
      var fields: [String: [String]] = [:]
      fields["assignee"] = assignee
      fields["last_actor"] = lastActor
      XCTAssertEqual(BosunWorkSource.ownership(fields), expected, name ?? "")
    }
  }

  func testPersonalReviewAndBlockedSetsAndLegacyPresentation() throws {
    let repo = try directory("repo")
    var registration = project(repo)
    registration["workspace_key"] = "workspace:test"
    try write([registration])
    let actor = "last_actor:\n  type: agent\n  email: me@example.test"
    try task(repo, id: "explicit-me", status: "in_review", extra: actor)
    try task(
      repo, id: "explicit-other", status: "in_review", owner: "other@example.test", extra: actor)
    try task(repo, id: "legacy-me", status: "in_review", owner: nil, extra: actor)
    try task(
      repo, id: "legacy-block", status: "todo", owner: nil,
      extra: actor + "\nwork_block:\n  reason: 等待确认")
    try task(
      repo, id: "legacy-other", status: "in_review", owner: nil,
      extra: "last_actor:\n  type: human\n  email: other@example.test")
    try task(repo, id: "unassigned", status: "in_review", owner: "", extra: actor)
    try task(repo, id: "foreign", status: "in_review", owner: nil, extra: actor, workspace: "other")
    try task(repo, id: "unknown", status: "in_review", owner: nil)
    let items = try BosunWorkSource.load(home: home)
    XCTAssertEqual(
      Set(items.filter { $0.status == .review }.map { $0.id.components(separatedBy: ":").last! }),
      ["explicit-me", "legacy-me"])
    XCTAssertEqual(
      Set(items.filter { $0.status == .blocked }.map { $0.id.components(separatedBy: ":").last! }),
      ["legacy-block"])
    XCTAssertTrue(items.first { $0.id.hasSuffix(":legacy-me") }!.assigneeLegacyFallback)
    XCTAssertEqual(items.first { $0.id.hasSuffix(":legacy-me") }!.title, "验收任务")
    XCTAssertEqual(items.first { $0.id.hasSuffix(":explicit-me") }!.title, "验收任务")
    XCTAssertEqual(items.count, 3)
    XCTAssertTrue(
      try BosunWorkSource.snapshot(home: home).warnings.contains {
        $0.contains("无法解析的负责人")
      })
  }

  func testNullAssigneeUsesLegacyButExplicitUnassignedDoesNot() throws {
    let repo = try directory("repo")
    try write([project(repo)])
    let actor = "last_actor:\n  type: human\n  email: me@example.test"
    try task(
      repo, id: "null-owner", status: "in_review", owner: nil, extra: "assignee: null\n" + actor)
    try task(
      repo, id: "empty-owner", status: "in_review", owner: nil, extra: "assignee: {}\n" + actor)
    let items = try BosunWorkSource.load(home: home)
    XCTAssertEqual(items.count, 1)
    XCTAssertTrue(items[0].id.hasSuffix(":null-owner"))
  }

  func testConflictMarkersAreLimitedAndDoNotHideValidTasks() throws {
    let repo = try directory("repo")
    try write([project(repo)])
    try task(repo, id: "good", status: "in_review")
    let conflict = try task(repo, id: "conflict", status: "in_review")
    try Data("<<<<<<< local\nassignee: {}\n=======\nassignee: null\n>>>>>>> remote".utf8).write(
      to: conflict)
    let before = try Data(contentsOf: conflict)
    let items = try BosunWorkSource.load(home: home)
    XCTAssertEqual(items.filter { $0.status == .review }.count, 1)
    XCTAssertEqual(items.count, 1)
    XCTAssertTrue(try BosunWorkSource.snapshot(home: home).warnings.contains { $0.contains("冲突") })
    XCTAssertEqual(try Data(contentsOf: conflict), before)
  }

  func testClosedAndCanceledTasksDoNotProduceWarnings() throws {
    let repo = try directory("repo")
    try write([project(repo)])
    for status in ["done", "canceled", "archived"] {
      try task(repo, id: status, status: status, owner: nil, title: "|-\n  历史标题", updated: "old")
    }
    let snapshot = try BosunWorkSource.snapshot(home: home)
    XCTAssertTrue(snapshot.items.isEmpty)
    XCTAssertTrue(snapshot.warnings.isEmpty)
  }

  @MainActor
  func testSourceWarningsAndLegacyFlagDoNotPolluteTasksAndBosunCanBeDisabled() async throws {
    let repo = try directory("repo")
    try write([project(repo)])
    let file = try task(
      repo, id: "review", status: "in_review", owner: nil,
      extra: "last_actor:\n  type: agent\n  email: me@example.test")
    let unknown = try task(repo, id: "unknown", status: "in_review", owner: nil)
    let before = try Data(contentsOf: file)
    let registryBefore = try Data(contentsOf: registry)
    let capturedHome = try XCTUnwrap(home)
    let suite = UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let session = SearchSession()
    let index = WorkIndex(
      session: session, defaults: defaults,
      loadSnapshot: { source, _ in
        if source == .bosun { return try BosunWorkSource.snapshot(home: capturedHome) }
        return WorkSourceSnapshot(items: [
          WorkItem(
            source: source, id: "other", project: "项目",
            title: "原任务", status: .running, updated: .distantPast)
        ])
      })
    let totalSources = WorkSource.allCases.count
    index.refresh()
    try await eventually {
      session.workItems.count == totalSources && session.workWarning.contains("无法解析的负责人")
    }
    let legacy = try XCTUnwrap(session.workItems.first { $0.source == .bosun })
    XCTAssertEqual(legacy.title, "验收任务")
    XCTAssertTrue(legacy.assigneeLegacyFallback)
    XCTAssertTrue(session.workWarning.contains("1 项按旧任务规则兼容归属"))
    XCTAssertEqual(session.workItems.filter { $0.status == .review }.count, 1)
    try FileManager.default.removeItem(at: unknown)
    index.refresh()
    try await eventually { !session.workWarning.contains("无法解析的负责人") }
    XCTAssertEqual(session.workItems.count, totalSources)
    XCTAssertTrue(session.workWarning.contains("旧任务规则兼容归属"))
    XCTAssertTrue(session.workAlert.isEmpty)
    index.toggle(.bosun)
    try await eventually { session.workItems.count == totalSources - 1 }
    XCTAssertTrue(session.workItems.allSatisfy { $0.source != .bosun })
    XCTAssertTrue(session.workWarning.isEmpty)
    XCTAssertEqual(try Data(contentsOf: file), before)
    XCTAssertEqual(try Data(contentsOf: registry), registryBefore)
  }

  @MainActor
  private func eventually(_ condition: () -> Bool) async throws {
    for _ in 0..<100 {
      if condition() { return }
      try await Task.sleep(for: .milliseconds(20))
    }
    XCTFail("来源加载未在预期时间内完成")
  }

  func testCapturedBosunSummaryMatchesSameSnapshot() throws {
    let environment = ProcessInfo.processInfo.environment
    guard let path = environment["WINNOW_BOSUN_SNAPSHOT_HOME"],
      let expectedPath = environment["WINNOW_BOSUN_EXPECTED"]
    else { throw XCTSkip("仅在实际 Bosun 快照对照时运行") }
    let expected = try JSONDecoder().decode(
      [String: Int].self,
      from: Data(contentsOf: URL(fileURLWithPath: expectedPath)))
    let snapshot = try BosunWorkSource.snapshot(home: URL(fileURLWithPath: path))
    let items = snapshot.items
    let actual = Dictionary(
      uniqueKeysWithValues: items.map {
        ($0.id, $0.status.rawValue)
      })
    XCTAssertEqual(actual, expected)
    print(
      "Bosun snapshot comparison: review=\(items.filter { $0.status == .review }.count), blocked=\(items.filter { $0.status == .blocked }.count), limitations=\(snapshot.warnings.count), differences=\(actual == expected ? 0 : 1)"
    )
  }

  func testReviewRequestIdentityUsesLifecycleEventNotTitleOrTaskVersion() throws {
    let repo = try directory("repo")
    try write([project(repo)])
    let file = try task(repo, id: "review-identity", status: "in_review", extra: "version: 5")
    let events = file.deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("events/review-identity")
    try FileManager.default.createDirectory(at: events, withIntermediateDirectories: true)
    func event(_ version: Int, _ transaction: String, changes: [String: Any]) throws {
      try JSONSerialization.data(withJSONObject: [
        "schema_version": 1, "task_id": "review-identity", "after_version": version,
        "transaction_id": transaction, "changes": changes,
      ]).write(to: events.appendingPathComponent("\(version).json"))
    }
    try event(3, "review-A", changes: ["status": ["before": "in_progress", "after": "in_review"]])
    try event(5, "renamed", changes: ["title": ["after": "Renamed"]])
    let before = try Data(contentsOf: events.appendingPathComponent("3.json"))
    let first = try XCTUnwrap(BosunWorkSource.load(home: home).first?.requestKey)
    try task(
      repo, id: "review-identity", status: "in_review", title: "Renamed", extra: "version: 8")
    XCTAssertEqual(try BosunWorkSource.load(home: home).first?.requestKey, first)
    try event(9, "review-B", changes: ["status": ["before": "in_progress", "after": "in_review"]])
    // Future events cannot alter the identity of an older task snapshot.
    XCTAssertEqual(try BosunWorkSource.load(home: home).first?.requestKey, first)
    try task(repo, id: "review-identity", status: "in_review", extra: "version: 9")
    XCTAssertNotEqual(try BosunWorkSource.load(home: home).first?.requestKey, first)
    XCTAssertEqual(try Data(contentsOf: events.appendingPathComponent("3.json")), before)
  }

  func testLoadAndHistoryQueryProduceCanonicalBosunDeepLinks() throws {
    let repo = try directory("repo")
    var registration = project(repo)
    registration["workspace_key"] = "gitee.com/jiy/bosun"
    let secondRepo = try directory("second")
    var secondRegistration = project(secondRepo)
    secondRegistration["workspace_key"] = "workspace:first"
    try write([registration, secondRegistration])
    try task(
      repo, id: "T-261207-jx0-www8", status: "in_review", workspace: "gitee.com/jiy/bosun")
    try task(
      secondRepo, id: "T-20261117-001", status: "done", workspace: "workspace:first")

    let activeItems = try BosunWorkSource.load(home: home)
    XCTAssertEqual(activeItems.count, 1)
    XCTAssertEqual(
      activeItems[0].url?.absoluteString,
      "bosun://task?project=gitee.com%2Fjiy%2Fbosun&id=T-261207-jx0-www8")

    let historyQuery = try XCTUnwrap(WorkHistoryQuery("T-20261117-001", scope: .tasks))
    let historyItems = try BosunWorkSource.snapshot(home: home, history: historyQuery).items
    XCTAssertEqual(historyItems.count, 1)
    XCTAssertEqual(
      historyItems[0].url?.absoluteString,
      "bosun://task?project=workspace%3Afirst&id=T-20261117-001")
  }

  func testTaskURLValidationAndPercentEncoding() {
    XCTAssertEqual(
      BosunWorkSource.taskURL(workspaceKey: "gitee.com/jiy/bosun", id: "T-261207-jx0-www8")?
        .absoluteString,
      "bosun://task?project=gitee.com%2Fjiy%2Fbosun&id=T-261207-jx0-www8")
    XCTAssertEqual(
      BosunWorkSource.taskURL(workspaceKey: "a-b.c_d~e 1/中文", id: "T-20261117-001")?
        .absoluteString,
      "bosun://task?project=a-b.c_d~e%201%2F%E4%B8%AD%E6%96%87&id=T-20261117-001")

    for badProject in [
      nil, "", "   ", "bad\nkey", "/Users/a/b", "~/repo", "~", ".", "..", "./repo", "../repo",
      "local/../etc", "C:\\work", "C:", "https://user@host/repo", "file:///a",
      "gitee.com/user@org/repo", "a\\b",
    ] {
      XCTAssertNil(
        BosunWorkSource.taskURL(workspaceKey: badProject, id: "T-261207-jx0-www8"),
        "Expected nil for project \(String(describing: badProject))")
    }

    for badID in [
      "review", "T-bad", "T-261207-7i3-9m2x", "T-261207-7l3-9m2x", "T-261207-7o3-9m2x",
      "T-261207-7u3-9m2x", "T-261207-JX0-www8", "T-261207-jx0-WWW8", "T-20261207-",
      "T-20261207-12345678901", "T-261207-jx0-www8-extra",
    ] {
      XCTAssertNil(
        BosunWorkSource.taskURL(workspaceKey: "gitee.com/jiy/bosun", id: badID),
        "Expected nil for id \(badID)")
    }
  }

  private var registry: URL {
    home.appendingPathComponent("Library/Application Support/Bosun/state.json")
  }

  private func directory(_ name: String) throws -> URL {
    let url = home.appendingPathComponent(name)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }

  private func write(_ projects: [[String: Any]], schema: Int = 2) throws {
    try FileManager.default.createDirectory(
      at: registry.deletingLastPathComponent(), withIntermediateDirectories: true)
    try JSONSerialization.data(withJSONObject: ["schema_version": schema, "projects": projects])
      .write(to: registry)
  }

  private func project(_ repo: URL) -> [String: Any] {
    [
      "name": "项目", "path": repo.path, "repo_root": repo.path,
      "git_user": ["email": " ME@example.test "],
    ]
  }

  @discardableResult
  private func task(
    _ repo: URL, id: String, status: String, owner: String? = "me@example.test",
    title: String = "验收任务", extra: String = "", workspace: String = "workspace:test",
    schema: Int = 1, updated: String = "2026-12-14T01:00:00.125Z"
  ) throws -> URL {
    let canonical = repo.standardizedFileURL.resolvingSymlinksInPath()
    let hash = canonical.path.utf8.reduce(UInt64(0xcbf2_9ce4_8422_2325)) {
      ($0 ^ UInt64($1)) &* 1_099_511_628_211
    }
    let raw = canonical.lastPathComponent.unicodeScalars.map {
      $0.isASCII && (CharacterSet.alphanumerics.contains($0) || "-_.".unicodeScalars.contains($0))
        ? String($0) : "-"
    }.joined().trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    let slug = raw.isEmpty ? "project" : String(raw.prefix(48))
    let directory = registry.deletingLastPathComponent().appendingPathComponent(
      "ledger/\(slug)-\(String(format: "%016llx", hash))/.taskboard/tasks")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let assignee = owner.map { "assignee:\n  email: '\($0)'\n" } ?? ""
    let contents = """
      schema_version: \(schema)
      id: \(id)
      title: \(title)
      status: \(status)
      workspace_key: \(workspace)
      updated_at: '\(updated)'
      \(assignee)\(extra)
      """
    let file = directory.appendingPathComponent("\(id).yaml")
    try Data(contents.utf8).write(to: file)
    return file
  }
}
