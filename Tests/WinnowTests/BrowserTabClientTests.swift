import XCTest

@testable import Winnow

final class BrowserTabClientTests: XCTestCase {
  func testDiscoveryOnlyContactsRunningSupportedBrowsersAndPreservesPartialResults() async {
    let runner = StubBrowserScriptRunner(outputs: [
      .success(
        """
        {"windows":[{"id":12,"title":"Browser window","bounds":[10,20,900,700],"tabs":[
        {"title":"A","url":"https://example.com/a","nativeIdentifier":"99"},
        {"title":"B","url":"https://example.com/b","nativeIdentifier":"100"}]}]}
        """),
      .success("{\"error\":\"permission\"}"),
    ])
    let client = AppleScriptBrowserTabClient(
      runner: runner,
      runningBrowsers: {
        ["com.google.Chrome", "com.apple.Safari", "org.mozilla.firefox"]
      }, processIdentifiers: { ["com.google.Chrome": 42, "com.apple.Safari": 43] })
    let report = await client.discoverTabs()
    XCTAssertEqual(report.tabs.map(\.title), ["A", "B"])
    XCTAssertEqual(report.tabs.map(\.index), [1, 2])
    XCTAssertEqual(report.tabs[0].windowFrame, CGRect(x: 10, y: 20, width: 900, height: 700))
    XCTAssertEqual(
      report.tabs[0].siblingFingerprint, ["1:Ahttps://example.com/a", "1:Bhttps://example.com/b"])
    XCTAssertEqual(report.unavailableBrowsers, ["Safari"])
    let scripts = await runner.scripts
    XCTAssertEqual(scripts.count, 2)
  }

  func testStoppedBrowsersAreNeverContactedForDiscoveryOrAction() async {
    let runner = StubBrowserScriptRunner(outputs: [])
    let client = AppleScriptBrowserTabClient(runner: runner, runningBrowsers: { [] })
    let report = await client.discoverTabs()
    XCTAssertEqual(report, BrowserTabDiscoveryReport())
    do {
      try await client.close(safariTab())
      XCTFail("Stopped browsers must not be contacted")
    } catch {
      XCTAssertEqual(error as? BrowserTabError, .unavailable)
    }
    let scripts = await runner.scripts
    XCTAssertTrue(scripts.isEmpty)
  }

  func testSafariAmbiguousAndInvalidSnapshotsAreRejectedBeforeAppleEvents() async {
    let runner = StubBrowserScriptRunner(outputs: [])
    let client = AppleScriptBrowserTabClient(
      runner: runner, runningBrowsers: { ["com.apple.Safari"] },
      processIdentifiers: { ["com.apple.Safari": 43] })
    let fingerprint = BrowserTab.fingerprint(title: "A", url: "https://example.com")
    for (tab, expectedError) in [
      (safariTab(siblings: [fingerprint, fingerprint]), BrowserTabError.ambiguous),
      (safariTab(siblings: []), BrowserTabError.changed),
    ] {
      do {
        try await client.close(tab)
        XCTFail("Invalid snapshot must fail closed")
      } catch { XCTAssertEqual(error as? BrowserTabError, expectedError) }
    }
    let scripts = await runner.scripts
    XCTAssertTrue(scripts.isEmpty)
  }

  func testPermissionAndSnapshotErrorsAreHumanReadableAndExcludePrivateData() async {
    let runner = StubBrowserScriptRunner(outputs: [.success("{\"error\":\"permission\"}")])
    let client = AppleScriptBrowserTabClient(
      runner: runner, runningBrowsers: { ["com.apple.Safari"] },
      processIdentifiers: { ["com.apple.Safari": 43] })
    do {
      try await client.activate(safariTab())
      XCTFail("Permission denial must be surfaced")
    } catch {
      XCTAssertEqual(error as? BrowserTabError, .permissionDenied)
      XCTAssertTrue(error.localizedDescription.contains("自动化"))
      XCTAssertFalse(error.localizedDescription.contains("https://"))
    }
  }

  func testNativeChromeIdentityDoesNotDependOnTabPositionOrTitle() {
    let first = chromeTab(title: "A", index: 1)
    let moved = chromeTab(title: "B", index: 7)
    XCTAssertEqual(first.id, moved.id)
    XCTAssertEqual(BrowserTab.fingerprint(title: "😀", url: "x"), "2:😀x")
  }

  /// Run the actual generated JXA against a fake Application. No browser is accessed.
  func testSafariScriptRejectsReorderingAndDuplicatesWithoutClosing() async throws {
    let tab = safariTab(
      siblings: ["1:Ahttps://example.com", "1:Bhttps://example.org"], processIdentifier: nil)
    let safari = try browser("com.apple.Safari")
    let script = BrowserTabScripts.action(.close, browser: safari, tab: tab)
    let reordered = try await executeMocked(
      script, tabs: "[makeTab('B','https://example.org',2), makeTab('A','https://example.com',1)]")
    XCTAssertEqual(reordered, "{\"error\":\"changed\"}")
    let duplicates = safariTab(
      siblings: ["1:Ahttps://example.com", "1:Ahttps://example.com"], processIdentifier: nil)
    let duplicateResult = try await executeMocked(
      BrowserTabScripts.action(.close, browser: safari, tab: duplicates),
      tabs: "[makeTab('A','https://example.com',1), makeTab('A','https://example.com',2)]"
    )
    XCTAssertEqual(duplicateResult, "{\"error\":\"ambiguous\"}")
  }

  func testChromeScriptResolvesNativeIDInsteadOfSavedPosition() async throws {
    let tab = chromeTab(title: "A", index: 1)
    let script = BrowserTabScripts.action(
      .close, browser: try browser("com.google.Chrome"), tab: tab)
    let output = try await executeMocked(
      script, tabs: "[makeTab('Other','other',10), makeTab('A','https://example.com',99)]"
    )
    XCTAssertEqual(output, "{\"ok\":true}")
    // makeTab.close() throws unless id == 99, proving the second, re-resolved tab was used.
  }

  func testEgoLiteDiscoveryAndNativeIDCloseUseChromiumDialect() async throws {
    let runner = StubBrowserScriptRunner(outputs: [
      .success(
        """
        {"windows":[{"id":670352917,"title":"ego window","bounds":[0,0,1200,800],"tabs":[
        {"title":"Docs","url":"https://example.com/docs","nativeIdentifier":"99"}]}]}
        """)
    ])
    let client = AppleScriptBrowserTabClient(
      runner: runner,
      runningBrowsers: { ["com.citrolabs.ego.lite"] },
      processIdentifiers: { ["com.citrolabs.ego.lite": 77] }
    )
    let report = await client.discoverTabs()
    XCTAssertTrue(report.unavailableBrowsers.isEmpty)
    XCTAssertEqual(report.tabs.count, 1)
    let tab = try XCTUnwrap(report.tabs.first)
    XCTAssertEqual(tab.browserBundleIdentifier, "com.citrolabs.ego.lite")
    XCTAssertEqual(tab.browserName, "ego lite")
    XCTAssertEqual(tab.nativeIdentifier, "99")
    XCTAssertEqual(tab.processIdentifier, 77)

    let closeTarget = BrowserTab(
      browserBundleIdentifier: tab.browserBundleIdentifier,
      browserName: tab.browserName,
      windowIdentifier: tab.windowIdentifier,
      windowTitle: tab.windowTitle,
      title: tab.title,
      url: tab.url,
      index: tab.index,
      nativeIdentifier: tab.nativeIdentifier,
      windowFrame: tab.windowFrame,
      siblingFingerprint: tab.siblingFingerprint,
      processIdentifier: nil
    )
    let script = BrowserTabScripts.action(
      .close, browser: try browser("com.citrolabs.ego.lite"), tab: closeTarget)
    let output = try await executeMocked(
      script, tabs: "[makeTab('Other','other',10), makeTab('Docs','https://example.com/docs',99)]"
    )
    XCTAssertEqual(output, "{\"ok\":true}")
  }

  func testScriptSafelyTreatsQuotesAndNewlinesAsData() async throws {
    let title = "A\"; throw new Error('injected'); //\n😀"
    let url = "https://example.com/\"\\path\nvalue"
    let tab = BrowserTab(
      browserBundleIdentifier: "com.google.Chrome", browserName: "Chrome", windowIdentifier: 12,
      windowTitle: title, title: title, url: url, index: 1, nativeIdentifier: "99"
    )
    let encodedTitle = String(decoding: try JSONEncoder().encode(title), as: UTF8.self)
    let encodedURL = String(decoding: try JSONEncoder().encode(url), as: UTF8.self)
    let output = try await executeMocked(
      BrowserTabScripts.action(.close, browser: try browser("com.google.Chrome"), tab: tab),
      tabs: "[makeTab(\(encodedTitle),\(encodedURL),99)]"
    )
    XCTAssertEqual(output, "{\"ok\":true}")
  }

  func testBrowserRestartInvalidatesSavedTargetBeforeEnqueuingAction() async {
    let runner = StubBrowserScriptRunner(outputs: [])
    let client = AppleScriptBrowserTabClient(
      runner: runner, runningBrowsers: { ["com.apple.Safari"] },
      processIdentifiers: { ["com.apple.Safari": 44] }
    )
    do {
      try await client.close(safariTab())
      XCTFail("A restarted browser must not receive an action for the old process")
    } catch { XCTAssertEqual(error as? BrowserTabError, .changed) }
    let scripts = await runner.scripts
    XCTAssertTrue(scripts.isEmpty)
  }

  func testScriptRechecksProcessIdentityAtWorkerExecutionBeforeReadingTabs() async throws {
    let tab = safariTab(processIdentifier: -1)
    let script = BrowserTabScripts.action(
      .close, browser: try browser("com.apple.Safari"), tab: tab)
    let output = try await executeMocked(
      script, tabs: "(function(){throw new Error('must not read tabs');})()")
    XCTAssertEqual(output, "{\"error\":\"unavailable\"}")
  }

  func testRunnerBoundsHungScriptAndRecoversForNextRequest() async throws {
    let runner = BrowserTabScriptRunner(timeout: 0.1)
    let start = Date()
    do {
      _ = try await runner.execute("while (true) {}")
      XCTFail("Infinite script must time out")
    } catch { XCTAssertEqual(error as? BrowserTabError, .timedOut) }
    XCTAssertLessThan(Date().timeIntervalSince(start), 2)
    let output = try await runner.execute("JSON.stringify({ok:true});")
    XCTAssertEqual(output, "{\"ok\":true}")
  }

  func testRunnerCancelsSubprocessWhenTaskCancelled() async throws {
    let runner = BrowserTabScriptRunner(timeout: 10)
    let start = Date()
    let task = Task {
      try await runner.execute("while (true) {}")
    }
    try await Task.sleep(nanoseconds: 100_000_000)
    task.cancel()
    do {
      _ = try await task.value
      XCTFail("Cancelled script must throw CancellationError")
    } catch is CancellationError {
      // Expected.
    } catch {
      XCTFail("Unexpected error: \(error)")
    }
    XCTAssertLessThan(Date().timeIntervalSince(start), 3)
  }

  private func browser(_ bundleIdentifier: String) throws -> BrowserTabScripts.Browser {
    try XCTUnwrap(
      BrowserTabScripts.supportedBrowsers.first(where: { $0.bundleIdentifier == bundleIdentifier })
    )
  }

  private func safariTab(siblings: [String]? = nil, processIdentifier: pid_t? = 43) -> BrowserTab {
    BrowserTab(
      browserBundleIdentifier: "com.apple.Safari", browserName: "Safari", windowIdentifier: 12,
      windowTitle: "Window", title: "A", url: "https://example.com", index: 1,
      siblingFingerprint: siblings ?? ["1:Ahttps://example.com"],
      processIdentifier: processIdentifier
    )
  }

  private func chromeTab(title: String, index: Int) -> BrowserTab {
    BrowserTab(
      browserBundleIdentifier: "com.google.Chrome", browserName: "Chrome", windowIdentifier: 12,
      windowTitle: "Window", title: title, url: "https://example.com", index: index,
      nativeIdentifier: "99"
    )
  }

  private func executeMocked(_ script: String, tabs: String) async throws -> String {
    precondition(script.hasSuffix("})(Application);"))
    let result =
      mockBrowser(tabs: tabs)
      + script.replacingOccurrences(of: "})(Application);", with: "})(mockApplication);")
    precondition(result.range(of: #"\bApplication\b"#, options: .regularExpression) == nil)
    return try await BrowserTabScriptRunner(timeout: 2).execute(result)
  }

  private func mockBrowser(tabs: String) -> String {
    """
    function makeTab(name,url,id) { return {
      name:function(){return name;}, title:function(){return name;},
      url:function(){return url;}, id:function(){return id;},
      close:function(){if(id !== 99) throw new Error('wrong tab');}
    }; }
    var mockApplication = function() { return {
      running:function(){return true;},
      windows:function(){return [{id:function(){return 12;},tabs:function(){return \(tabs);}}];}
    }; };
    """
  }
}

private actor StubBrowserScriptRunner: BrowserTabScriptRunning {
  private var outputs: [Result<String, BrowserTabError>]
  private(set) var scripts: [String] = []

  init(outputs: [Result<String, BrowserTabError>]) { self.outputs = outputs }

  func execute(_ script: String) async throws -> String {
    scripts.append(script)
    guard !outputs.isEmpty else { throw BrowserTabError.failed }
    return try outputs.removeFirst().get()
  }
}
