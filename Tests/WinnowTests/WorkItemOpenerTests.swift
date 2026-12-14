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
    let opener = WorkItemOpener(
      applicationURL: { _ in app },
      openLink: { url, target in
        XCTAssertEqual(target, app)
        links.append(url)
      },
      openApplication: { apps.append($0) })
    let applicationResult = await opener.open(item())
    XCTAssertEqual(applicationResult, .applicationOpened)
    XCTAssertEqual(apps, [app])
    let url = URL(string: "codex://threads/a")!
    let linkResult = await opener.open(item(url: url))
    XCTAssertEqual(linkResult, .linkDispatched)
    XCTAssertEqual(links, [url])
    XCTAssertEqual(apps.count, 1)
  }

  func testLinkFailureDoesNotSilentlyOpenAppOrReportSuccess() async {
    let opener = WorkItemOpener(
      applicationURL: { _ in URL(fileURLWithPath: "/app") },
      openLink: { _, _ in throw URLError(.cannotOpenFile) },
      openApplication: { _ in XCTFail("链接失败不应伪装成应用打开成功") })
    let result = await opener.open(item(url: URL(string: "codex://threads/a")))
    guard case .failed = result else { return XCTFail("应保留失败结果") }
  }

  private func item(url: URL? = nil) -> WorkItem {
    WorkItem(
      source: .codex, id: "a", project: "p", title: "a", status: .waiting,
      updated: Date(), url: url)
  }
}
