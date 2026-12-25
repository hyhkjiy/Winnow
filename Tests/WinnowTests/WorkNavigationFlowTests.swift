import XCTest

@testable import Winnow

@MainActor
final class WorkNavigationFlowTests: XCTestCase {
  private func item(
    _ id: String, _ status: WorkStatus = .waiting, time: TimeInterval = 1,
    linked: Bool = false
  ) -> WorkItem {
    WorkItem(
      source: .codex, id: id, project: "项目 \(id)", title: "工作 \(id)", status: status,
      updated: Date(timeIntervalSince1970: time),
      url: linked ? URL(string: "codex://threads/\(id)") : nil)
  }

  func testAppOnlyThenLinkedRequestSkipsOrdinaryAndInferredResults() async {
    let harness = Harness()
    let a = item("A")
    let b = item("B", .blocked, linked: true)
    let c = item("C", .unread)
    var possible = item("P", .possible)
    possible.observedStatus = .unread
    let items = [a, b, c, possible, item("R", .review)]
    harness.flow.next(items)
    XCTAssertEqual(harness.events, ["capture", "center"])
    XCTAssertEqual(harness.shown.last?.1, a.key)
    XCTAssertTrue(harness.opened.isEmpty)
    harness.flow.next(items)
    await harness.settle()
    XCTAssertEqual(harness.opened, [b])
    XCTAssertEqual(harness.feedback.count, 1)
    XCTAssertEqual(harness.captures, 1)
    harness.flow.next(items)
    await harness.settle()
    XCTAssertEqual(harness.restores, 1)
    XCTAssertFalse(harness.flow.isActive)
    XCTAssertEqual(harness.feedback.count, 1)
    // Ending the batch clears its skips. The source request was never resolved locally.
    harness.flow.next(items)
    XCTAssertEqual(harness.shown.last?.1, a.key)
    XCTAssertEqual(harness.captures, 2)
  }

  func testNewRequestVersionReentersWithoutRevisitingOlderVersion() async {
    let harness = Harness()
    let old = item("A")
    let new = item("A", time: 2)
    let b = item("B")
    harness.flow.next([old, b])
    harness.flow.next([new, b])
    XCTAssertEqual(harness.shown.map { $0.1 }, [old.key, new.key])
    harness.flow.next([old, b])
    XCTAssertEqual(harness.shown.last?.1, b.key)
    // A factual transition to a blocked request also counts as a new version.
    harness.flow.next([item("A", .blocked, time: 2), b])
    XCTAssertEqual(harness.shown.last?.1, new.key)
  }

  func testNativeRequestIdentitySurvivesMetadataChangesButNewRequestReenters() async {
    let harness = Harness()
    var a = item("A")
    a.requestID = "request-A"
    let b = item("B")
    harness.flow.next([a, b])
    let changed = WorkItem(
      source: a.source, id: a.id, project: a.project, title: "已改名", status: .blocked,
      updated: a.updated.addingTimeInterval(60), requestID: a.requestID)
    harness.flow.next([changed, b])
    XCTAssertEqual(harness.shown.map { $0.1 }, [a.key, b.key])
    var newRequest = changed
    newRequest.requestID = "request-B"
    harness.flow.next([newRequest, b])
    XCTAssertEqual(harness.shown.map { $0.1 }, [a.key, b.key, newRequest.key])
    // Reverting metadata or re-observing an older native request does not revisit either one.
    harness.flow.next([a, newRequest, b])
    await harness.settle()
    XCTAssertEqual(harness.restores, 1)
    XCTAssertEqual(harness.shown.count, 3)
  }

  func testFailedLinkRetainsCluesAndRetryButNextAdvances() async {
    let harness = Harness()
    harness.result = .failed("链接处理失败")
    let a = item("A", linked: true)
    let b = item("B")
    harness.flow.next([a, b])
    await harness.settle()
    XCTAssertEqual(harness.feedback.last?.title, "打开失败")
    XCTAssertTrue(harness.feedback.last?.canRetry == true)
    XCTAssertTrue(harness.feedback.last?.targetClues.contains(a.url!.absoluteString) == true)
    XCTAssertEqual(harness.feedback.last?.item, a)
    harness.flow.open(a)
    await harness.settle()
    XCTAssertEqual(harness.opened.count, 2)
    harness.flow.next([a, b])
    XCTAssertEqual(harness.shown.last?.1, b.key)
  }

  func testApplicationOpenDoesNotConfirmPositionOrStartBatch() async {
    let harness = Harness()
    harness.result = .applicationOpened
    let a = item("A")
    harness.flow.open(a)
    await harness.settle()
    XCTAssertEqual(harness.feedback.count, 1)
    let notice = try? XCTUnwrap(harness.feedback.first)
    XCTAssertTrue(notice?.title.contains("已打开") == true)
    XCTAssertTrue(notice?.message.contains(a.title) == true)
    XCTAssertFalse(notice?.canRetry ?? true)
    XCTAssertFalse(harness.flow.isActive)
    XCTAssertEqual(harness.captures, 0)
  }

  func testRapidNextOpenAndReturnShareOneBusyGate() async {
    let harness = Harness()
    harness.holdOpen = true
    let a = item("A", linked: true)
    let b = item("B", linked: true)
    harness.flow.next([a, b])
    XCTAssertTrue(harness.flow.isBusy)
    harness.flow.next([a, b])
    harness.flow.open(a)
    harness.flow.goBack()
    while harness.openContinuation == nil { await Task.yield() }
    XCTAssertEqual(harness.opened, [a])
    XCTAssertEqual(harness.restores, 0)
    harness.openContinuation?.resume()
    await harness.settle()
    harness.holdReturn = true
    harness.flow.goBack()
    harness.flow.goBack()
    harness.flow.next([a, b])
    while harness.returnContinuation == nil { await Task.yield() }
    XCTAssertEqual(harness.restores, 1)
    XCTAssertEqual(harness.opened, [a])
    harness.returnContinuation?.resume()
    await harness.settle()
    XCTAssertFalse(harness.flow.isActive)
  }

  func testEmptyAndUnreadOnlyExplainScopeWithoutCapturingOrigin() async {
    let harness = Harness()
    harness.flow.next([])
    XCTAssertEqual(harness.shown.last?.0, .attention)
    harness.flow.next([item("U", .unread)], hasUnread: true)
    XCTAssertEqual(harness.shown.last?.0, .unread)
    XCTAssertTrue(harness.feedback.last?.message.contains("明确等你回答和需干预") == true)
    XCTAssertEqual(harness.captures, 0)
    XCTAssertFalse(harness.flow.isActive)
  }

  func testMidBatchReturnClearsSkipsEvenWhenOriginUnavailable() async {
    let harness = Harness()
    harness.returnResult = .applicationOnly
    let a = item("A")
    let b = item("B")
    harness.flow.next([a, b])
    harness.flow.goBack()
    await harness.settle()
    XCTAssertTrue(harness.feedback.last?.title.contains("原窗口未确认") == true)
    harness.flow.next([a, b])
    XCTAssertEqual(harness.shown.last?.1, a.key)
  }

  func testNoticeControllerIsBorderlessAndAutoDismisses() async throws {
    let controller = WorkNavigationNoticeController(dismissDelay: .milliseconds(80))
    controller.show(WorkNavigationFeedback(title: "打开失败", message: "未找到来源应用", canRetry: true))
    XCTAssertTrue(controller.isVisible)
    let styleMask = try XCTUnwrap(controller.styleMask)
    XCTAssertTrue(styleMask.contains(.borderless))
    XCTAssertFalse(styleMask.contains(.titled))
    for _ in 0..<50 {
      if !controller.isVisible { break }
      try await Task.sleep(for: .milliseconds(20))
    }
    XCTAssertFalse(controller.isVisible)
  }

  func testNextDispatchesDirectlyToCLIItemWithTerminalHint() async {
    let harness = Harness()
    harness.result = .terminalFocused("iTerm2")
    let cliWithHint = WorkItem(
      source: .claudeCode, id: "cl-1", project: "demo", title: "Needs permission",
      status: .waiting, updated: Date(timeIntervalSince1970: 10), isCLI: true,
      terminalHint: WorkHookTerminalHint(tty: "/dev/ttys003", tmuxPane: nil, termProgram: "iTerm.app"))
    harness.flow.next([cliWithHint])
    await harness.settle()
    XCTAssertEqual(harness.opened, [cliWithHint])
    XCTAssertTrue(harness.shown.isEmpty)
    XCTAssertTrue(harness.feedback.isEmpty)
  }

  func testAntigravityFocusedAndSearchConfirmationFeedback() async {
    let agItem = WorkItem(
      source: .antigravity, id: "ag-1", project: "winnow", title: "AG Task",
      status: .waiting, updated: Date(timeIntervalSince1970: 10))
    XCTAssertTrue(agItem.canNavigateDirectly)

    let harness = Harness()
    harness.result = .antigravityFocused
    harness.flow.open(agItem)
    await harness.settle()
    XCTAssertTrue(harness.feedback.isEmpty)

    harness.result = .antigravitySearchOpened(query: "AG Task", matchCount: 2)
    harness.flow.open(agItem)
    await harness.settle()
    XCTAssertEqual(harness.feedback.count, 1)
    XCTAssertTrue(harness.feedback.last?.title.contains("2 条同名") == true)
    XCTAssertTrue(harness.feedback.last?.message.contains("AG Task") == true)
    XCTAssertFalse(harness.feedback.last?.canRetry ?? true)

    harness.result = .antigravitySearchOpened(query: "AG Task", matchCount: 0)
    harness.flow.open(agItem)
    await harness.settle()
    XCTAssertEqual(harness.feedback.count, 2)
    XCTAssertTrue(harness.feedback.last?.message.contains("未确认唯一匹配项") == true)

    // Desktop fallback with real title
    harness.result = .applicationOpened
    harness.flow.open(agItem)
    await harness.settle()
    XCTAssertTrue(harness.feedback.last?.title.contains("已复制标题") == true)
    XCTAssertTrue(harness.feedback.last?.message.contains("未能自动定位到该会话") == true)
    XCTAssertFalse(harness.feedback.last?.message.contains("暂不支持直达会话") ?? true)

    // Desktop fallback with placeholder title copies session ID
    let agPlaceholder = WorkItem(
      source: .antigravity, id: "ag-uuid-42", project: "winnow", title: "Antigravity 会话",
      status: .waiting, updated: Date(timeIntervalSince1970: 10))
    harness.flow.open(agPlaceholder)
    await harness.settle()
    XCTAssertTrue(harness.feedback.last?.title.contains("已复制会话 ID") == true)
    XCTAssertTrue(harness.feedback.last?.message.contains("ag-uuid-42") == true)
    XCTAssertFalse(harness.feedback.last?.message.contains("暂不支持直达会话") ?? true)

    // CLI item without terminal hint is not directly navigable
    let agCLI = WorkItem(
      source: .antigravity, id: "ag-cli-1", project: "winnow", title: "CLI Task",
      status: .waiting, updated: Date(timeIntervalSince1970: 10), isCLI: true)
    XCTAssertFalse(agCLI.canNavigateDirectly)
  }
}

@MainActor
private final class Harness {
  var result = WorkOpenResult.linkDispatched
  var returnResult = WorkWindowReturnResult.restored
  var captures = 0
  var restores = 0
  var opened: [WorkItem] = []
  var shown: [(WorkCenterSection, String?)] = []
  var feedback: [WorkNavigationFeedback] = []
  var events: [String] = []
  var holdOpen = false
  var holdReturn = false
  var openContinuation: CheckedContinuation<Void, Never>?
  var returnContinuation: CheckedContinuation<Void, Never>?

  lazy var flow = WorkNavigationFlow(
    captureOrigin: {
      self.captures += 1
      self.events.append("capture")
      return WorkNavigationOrigin(
        processIdentifier: 42, bundleIdentifier: "test", launchDate: nil, window: nil)
    },
    restoreOrigin: { _ in
      self.restores += 1
      if self.holdReturn {
        await withCheckedContinuation { self.returnContinuation = $0 }
      }
      return self.returnResult
    },
    openItem: { item in
      self.opened.append(item)
      if self.holdOpen {
        await withCheckedContinuation { self.openContinuation = $0 }
      }
      return self.result
    },
    showCenter: {
      self.events.append("center")
      self.shown.append(($0, $1))
    }, hide: {}, present: { self.feedback.append($0) })

  func settle(file: StaticString = #filePath, line: UInt = #line) async {
    for _ in 0..<1000 {
      if !flow.isBusy { return }
      await Task.yield()
    }
    XCTFail("导航操作未完成", file: file, line: line)
  }
}
