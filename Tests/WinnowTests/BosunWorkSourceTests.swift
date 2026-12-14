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
    let items = try BosunWorkSource.load(home: home)
    XCTAssertTrue(items.isEmpty)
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
    XCTAssertTrue(try BosunWorkSource.load(home: home).isEmpty)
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
    XCTAssertEqual(items.first(where: { $0.id.hasSuffix(":blocked") })?.status, .blocked)
    for item in items {
      XCTAssertEqual(item.source, .bosun)
      XCTAssertNil(item.reply)
      XCTAssertNil(item.url)
      XCTAssertEqual(item.updated.timeIntervalSince1970, 1_797_210_000.125, accuracy: 0.001)
    }
    XCTAssertEqual(try Data(contentsOf: registry), registryBefore)
  }

  func testMissingIdentityOrAssigneeNeverUsesLastActor() throws {
    let repo = try directory("repo")
    try task(
      repo, id: "legacy", status: "in_review", owner: nil,
      extra: "last_actor:\n  type: human\n  email: me@example.test")
    try write([project(repo)])
    XCTAssertTrue(try BosunWorkSource.load(home: home).isEmpty)
    try task(repo, id: "owned", status: "in_review")
    try write([["name": "项目", "path": repo.path, "repo_root": repo.path]])
    XCTAssertTrue(try BosunWorkSource.load(home: home).isEmpty)
  }

  func testSameTaskIDInDifferentProjectsDoesNotCollideAndDuplicateProjectIsIgnored() throws {
    let first = try directory("first")
    let second = try directory("second")
    try write([project(first), project(first), project(second)])
    try task(first, id: "same", status: "in_review")
    try task(second, id: "same", status: "in_review")
    let items = try BosunWorkSource.load(home: home)
    XCTAssertEqual(items.count, 2)
    XCTAssertEqual(Set(items.map(\.id)).count, 2)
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

  func testPartialHandoffAndUncheckedAcceptanceAreExplicitBlocks() throws {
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
    XCTAssertEqual(items.filter { $0.status == .blocked }.count, 2)
    XCTAssertEqual(items.first(where: { $0.id.hasSuffix(":cleared") })?.status, .review)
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
    XCTAssertEqual(items.count, 1)
    XCTAssertEqual(items.first?.title, "修复\n引号\"")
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
    XCTAssertEqual(try BosunWorkSource.load(home: home).count, 1)
    XCTAssertEqual(try Data(contentsOf: file), before)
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
