import XCTest

@testable import Winnow

@MainActor
final class WorkItemOpenerTests: XCTestCase {
  func testMissingAppReturnsFailureWithoutOpening() async {
    let opener = WorkItemOpener(
      applicationURL: { _ in nil },
      openLink: { _, _ in XCTFail() }, openApplication: { _ in XCTFail() })
    let result = await opener.open(item())
    guard case .failed(let reason) = result else { return XCTFail("应报告未安装") }
    XCTAssertTrue(reason.contains("未找到"))
  }

  func testAppSuccessIsOnlyApplicationOpenedAndLinkSuccessOnlyDispatched() async {
    let app = URL(fileURLWithPath: "/Applications/Codex.app")
    var apps: [URL] = []
    var links: [URL] = []
    var copied: [String] = []
    let opener = WorkItemOpener(
      applicationURL: { _ in app },
      openLink: { url, target in
        XCTAssertEqual(target, app)
        links.append(url)
      },
      openApplication: { apps.append($0) },
      copyText: { copied.append($0) })
    let applicationResult = await opener.open(item(title: "检查状态映射"))
    XCTAssertEqual(applicationResult, .applicationOpened)
    XCTAssertEqual(apps, [app])
    XCTAssertEqual(copied, ["检查状态映射"])
    let url = URL(string: "codex://threads/a")!
    let linkResult = await opener.open(item(title: "带链接会话", url: url))
    XCTAssertEqual(linkResult, .linkDispatched)
    XCTAssertEqual(links, [url])
    XCTAssertEqual(apps.count, 1)
    XCTAssertEqual(copied.count, 1)
  }

  func testFallbackTitleCopiesNativeIDAndFailuresDoNotCopy() async {
    var copied: [String] = []
    let app = URL(fileURLWithPath: "/Applications/Antigravity.app")
    let opener = WorkItemOpener(
      applicationURL: { _ in app },
      openLink: { _, _ in },
      openApplication: { _ in },
      copyText: { copied.append($0) })
    let fallbackItem = WorkItem(
      source: .antigravity, id: "conv-123", project: "winnow", title: "Antigravity 会话",
      status: .running, updated: Date())
    let result = await opener.open(fallbackItem)
    XCTAssertEqual(result, .applicationOpened)
    XCTAssertEqual(copied, ["conv-123"])

    let failingOpener = WorkItemOpener(
      applicationURL: { _ in app },
      openLink: { _, _ in },
      openApplication: { _ in throw URLError(.cannotOpenFile) },
      copyText: { _ in XCTFail("打开应用失败不应写入剪贴板") })
    let failed = await failingOpener.open(item(title: "不应复制"))
    guard case .failed = failed else { return XCTFail("应返回失败") }
  }

  func testLinkFailureDoesNotSilentlyOpenAppOrReportSuccess() async {
    let opener = WorkItemOpener(
      applicationURL: { _ in URL(fileURLWithPath: "/app") },
      openLink: { _, _ in throw URLError(.cannotOpenFile) },
      openApplication: { _ in XCTFail("链接失败不应伪装成应用打开成功") },
      copyText: { _ in XCTFail("链接失败不应写入剪贴板") })
    let result = await opener.open(item(url: URL(string: "codex://threads/a")))
    guard case .failed = result else { return XCTFail("应保留失败结果") }
  }

  func testCLITerminalHintFocusFallbackAndResumeCommand() async {
    let hint = WorkHookTerminalHint(tty: "/dev/ttys002", tmuxPane: "%1", termProgram: "iTerm.app")
    var focusedHints: [WorkHookTerminalHint] = []
    var copied: [String] = []

    let focusOpener = WorkItemOpener(
      applicationURL: { _ in nil },
      openLink: { _, _ in XCTFail() },
      openApplication: { _ in XCTFail() },
      openTerminal: { h in
        focusedHints.append(h)
        return .focused("iTerm2")
      },
      copyText: { copied.append($0) })

    let cliWithHint = WorkItem(
      source: .claudeCode, id: "ses-123", project: "winnow", title: "Fix tests",
      status: .waiting, updated: Date(), isCLI: true, terminalHint: hint)
    let focusResult = await focusOpener.open(cliWithHint)
    XCTAssertEqual(focusResult, .terminalFocused("iTerm2"))
    XCTAssertEqual(focusedHints, [hint])
    XCTAssertTrue(copied.isEmpty)

    let fallbackOpener = WorkItemOpener(
      applicationURL: { _ in nil },
      openLink: { _, _ in XCTFail() },
      openApplication: { _ in XCTFail() },
      openTerminal: { _ in .appFallback("iTerm2") },
      copyText: { copied.append($0) })
    let fallbackResult = await fallbackOpener.open(cliWithHint)
    XCTAssertEqual(fallbackResult, .terminalAppFallback("iTerm2"))
    XCTAssertEqual(copied, ["Fix tests"])

    // CLI without terminal hint copies resume command without opening any app
    copied.removeAll()
    let cliOpener = WorkItemOpener(
      applicationURL: { _ in nil },
      openLink: { _, _ in XCTFail() },
      openApplication: { _ in XCTFail("CLI 会话不应打开桌面应用") },
      openTerminal: { _ in
        XCTFail("无终端绑定不应调用终端定位")
        return .failed("unexpected")
      },
      openAntigravity: { _ in
        XCTFail("Antigravity CLI 会话不应走桌面直达")
        return .fallback(reason: nil)
      },
      copyText: { copied.append($0) })
    for (source, expected) in [
      (WorkSource.codex, "codex resume ses-123"),
      (WorkSource.claudeCode, "claude --resume ses-123"),
      (WorkSource.geminiCLI, "gemini --resume ses-123"),
      (WorkSource.antigravity, "agy --resume ses-123"),
    ] {
      let noHintCLI = WorkItem(
        source: source, id: "ses-123", project: "winnow", title: "History",
        status: .ended, updated: Date(), isCLI: true)
      let res = await cliOpener.open(noHintCLI)
      XCTAssertEqual(res, .resumeCommandCopied(expected))
    }
    XCTAssertEqual(
      copied,
      [
        "codex resume ses-123", "claude --resume ses-123", "gemini --resume ses-123",
        "agy --resume ses-123",
      ])

    // Unsafe session ID rejects resumeCommand
    let unsafeCLI = WorkItem(
      source: .claudeCode, id: "bad; rm -rf", project: "winnow", title: "Unsafe",
      status: .ended, updated: Date(), isCLI: true)
    XCTAssertNil(unsafeCLI.resumeCommand)
  }

  func testAntigravityNavigatorResultsAndFallback() async {
    let app = URL(fileURLWithPath: "/Applications/Antigravity.app")
    let agItem = WorkItem(
      source: .antigravity, id: "ag-123", project: "winnow", title: "Direct AG",
      status: .waiting, updated: Date())

    for successResult: AntigravityNavigationResult in [
      .windowRaised, .sidebarSelected, .searchSelected,
    ] {
      let opener = WorkItemOpener(
        applicationURL: { _ in app },
        openLink: { _, _ in XCTFail() },
        openApplication: { _ in XCTFail("直达成功不应再打开应用") },
        openAntigravity: { _ in successResult },
        copyText: { _ in XCTFail("直达成功不应修改剪贴板") })
      let result = await opener.open(agItem)
      XCTAssertEqual(result, .antigravityFocused)
    }

    let confirmOpener = WorkItemOpener(
      applicationURL: { _ in app },
      openLink: { _, _ in XCTFail() },
      openApplication: { _ in XCTFail("搜索弹窗已打开不应重复打开应用") },
      openAntigravity: { _ in .searchNeedsConfirmation(query: "Direct AG", matchCount: 2) },
      copyText: { _ in XCTFail("搜索弹窗已打开不应修改剪贴板") })
    let confirmResult = await confirmOpener.open(agItem)
    XCTAssertEqual(confirmResult, .antigravitySearchOpened(query: "Direct AG", matchCount: 2))

    var openedApps: [URL] = []
    var copied: [String] = []
    let fallbackOpener = WorkItemOpener(
      applicationURL: { _ in app },
      openLink: { _, _ in XCTFail() },
      openApplication: { openedApps.append($0) },
      openAntigravity: { _ in .fallback(reason: nil) },
      copyText: { copied.append($0) })
    let fallbackResult = await fallbackOpener.open(agItem)
    XCTAssertEqual(fallbackResult, .applicationOpened)
    XCTAssertEqual(openedApps, [app])
    XCTAssertEqual(copied, ["Direct AG"])
  }

  private func item(title: String = "a", url: URL? = nil) -> WorkItem {
    WorkItem(
      source: .codex, id: "a", project: "p", title: title, status: .waiting,
      updated: Date(), url: url)
  }
}
