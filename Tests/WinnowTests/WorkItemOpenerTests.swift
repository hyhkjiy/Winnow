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

  private func item(title: String = "a", url: URL? = nil) -> WorkItem {
    WorkItem(
      source: .codex, id: "a", project: "p", title: title, status: .waiting,
      updated: Date(), url: url)
  }
}
