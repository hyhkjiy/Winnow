import Foundation
import SQLite3
import XCTest

@testable import Winnow

final class WorkDiagnosticsTests: XCTestCase {
  func testSnapshotWarningsAndLegacyOwnershipSurviveAntigravityFailure() {
    for failAntigravity in [false, true] {
      let report = WorkDiagnostics.report(
        home: URL(fileURLWithPath: "/private/home"),
        loadSnapshot: { source, _ in
          if source == .antigravity && failAntigravity {
            throw WorkDatabase.Failure(
              kind: .inaccessible, operation: .open, sqliteCode: SQLITE_CANTOPEN)
          }
          guard source == .bosun else { return WorkSourceSnapshot(items: []) }
          let item = WorkItem(
            source: .bosun, id: "private-id", project: "private-project", title: "private-title",
            status: .review, updated: Date(), assigneeLegacyFallback: true)
          return WorkSourceSnapshot(items: [item], warnings: ["1 个任务无法解析的负责人"])
        })
      XCTAssertEqual(report.succeeded, !failAntigravity)
      XCTAssertTrue(report.lines.contains("Bosun 1 · 待验收 1"))
      XCTAssertTrue(report.lines.contains("Bosun 来源受限 · 1 个任务无法解析的负责人"))
      XCTAssertTrue(report.lines.contains("Bosun 旧任务兼容归属 1"))
      XCTAssertEqual(report.lines.contains { $0.hasPrefix("Antigravity 读取失败") }, failAntigravity)
      XCTAssertFalse(report.lines.joined().contains("private"))
    }
  }

  func testEmptySourceIsSuccessfulAndDistinctFromEveryFailureCategory() {
    let home = URL(fileURLWithPath: "/private/personal/home")
    let empty = WorkDiagnostics.report(
      home: home, loadSnapshot: { _, _ in WorkSourceSnapshot(items: []) })
    XCTAssertTrue(empty.succeeded)
    XCTAssertEqual(empty.lines.count, WorkSource.allCases.count)
    XCTAssertEqual(empty.lines[2], "Antigravity 0 · 无记录")
    for kind: WorkDatabase.Failure.Kind in [
      .inaccessible, .busy, .unsupportedSchema, .corrupt, .readFailed,
    ] {
      let report = WorkDiagnostics.report(
        home: home,
        loadSnapshot: { source, _ in
          if source == .antigravity {
            throw WorkDatabase.Failure(kind: kind, operation: .step, sqliteCode: SQLITE_BUSY)
          }
          return WorkSourceSnapshot(items: [
            WorkItem(
              source: source, id: "private-id", project: "private-project", title: "private-title",
              status: .unknown, updated: Date(), reply: "private-body")
          ])
        })
      XCTAssertFalse(report.succeeded)
      XCTAssertEqual(report.lines.filter { $0.contains("读取失败") }.count, 1)
      XCTAssertEqual(report.lines[2], "Antigravity 读取失败 · \(kind.rawValue) · step · sqlite=5")
      XCTAssertTrue(report.lines[0].contains("Codex 1"))
      XCTAssertTrue(report.lines[1].contains("OpenCode 1"))
      XCTAssertTrue(report.lines[3].contains("Bosun 1"))
      XCTAssertFalse(report.lines.joined().contains("private"))
    }
  }

  func testUnknownErrorDoesNotExposeItsDescriptionOrPaths() {
    let report = WorkDiagnostics.report(
      home: URL(fileURLWithPath: "/private/home"),
      loadSnapshot: { _, _ in
        throw NSError(
          domain: "private-domain", code: 1,
          userInfo: [NSLocalizedDescriptionKey: "private title body /personal/path"])
      })
    XCTAssertFalse(report.succeeded)
    XCTAssertEqual(report.lines, WorkSource.allCases.map { "\($0.rawValue) 读取失败" })
  }
}
