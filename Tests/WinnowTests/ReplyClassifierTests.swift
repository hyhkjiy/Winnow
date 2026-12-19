import XCTest

@testable import Winnow

final class ReplyClassifierTests: XCTestCase {
  func testEmptyAndWhitespaceTextReturnsFalseWithoutCheckingAvailability() async throws {
    let checked = SendableBox(false)
    let classifier = ReplyClassifier(
      availability: {
        checked.set(true)
        return .appleIntelligenceNotEnabled
      },
      evaluate: { _ in
        XCTFail("Empty text should not invoke evaluator")
        return true
      })

    let empty = try await classifier.needsReply("")
    let whitespace = try await classifier.needsReply("  \n\t ")
    XCTAssertFalse(empty)
    XCTAssertFalse(whitespace)
    XCTAssertFalse(checked.get())
  }

  func testUnavailableModelThrowsWithoutCallingEvaluator() async {
    let classifier = ReplyClassifier(
      availability: { .appleIntelligenceNotEnabled },
      evaluate: { _ in
        XCTFail("Unavailable model should not invoke evaluator")
        return true
      })

    do {
      _ = try await classifier.needsReply("请确认是否继续")
      XCTFail("Expected unavailable error")
    } catch {
      XCTAssertEqual(
        error as? ReplyClassifier.ClassificationError,
        .unavailable(.appleIntelligenceNotEnabled))
    }
  }

  func testTrimsAndClipsInputToLast1500Characters() async throws {
    let captured = SendableBox("")
    let classifier = ReplyClassifier(
      availability: { .available },
      evaluate: { input in
        captured.set(input)
        return true
      })

    let prefix = String(repeating: "a", count: 200)
    let suffix = String(repeating: "b", count: ReplyClassifier.maxInputCharacters)
    let result = try await classifier.needsReply("  \(prefix)\(suffix) \n ")

    XCTAssertTrue(result)
    XCTAssertEqual(captured.get(), suffix)
    XCTAssertEqual(captured.get().count, ReplyClassifier.maxInputCharacters)
  }

  func testReturnsEvaluatorResultWhenAvailable() async throws {
    let yesClassifier = ReplyClassifier(availability: { .available }, evaluate: { _ in true })
    let noClassifier = ReplyClassifier(availability: { .available }, evaluate: { _ in false })

    let yesResult = try await yesClassifier.needsReply("请选择方案 A 还是方案 B？")
    let noResult = try await noClassifier.needsReply("已完成全部修改并测试通过。")
    XCTAssertTrue(yesResult)
    XCTAssertFalse(noResult)
  }

  func testCancelledTaskThrowsCancellationError() async {
    let classifier = ReplyClassifier(
      availability: { .available },
      evaluate: { _ in true })

    let task = Task {
      try await Task.sleep(nanoseconds: 50_000_000)
      return try await classifier.needsReply("hello")
    }
    task.cancel()

    do {
      _ = try await task.value
      XCTFail("Expected CancellationError")
    } catch is CancellationError {
    } catch {
      XCTFail("Unexpected error: \(error)")
    }
  }

  func testParseBinaryAnswerVariants() {
    XCTAssertEqual(ReplyClassifier.parseBinaryAnswer("YES"), true)
    XCTAssertEqual(ReplyClassifier.parseBinaryAnswer("no."), false)
    XCTAssertEqual(ReplyClassifier.parseBinaryAnswer("True"), true)
    XCTAssertEqual(ReplyClassifier.parseBinaryAnswer("false"), false)
    XCTAssertEqual(ReplyClassifier.parseBinaryAnswer("{\"needs_reply\": true}"), true)
    XCTAssertEqual(ReplyClassifier.parseBinaryAnswer("{\"needsReply\": false}"), false)
    XCTAssertEqual(ReplyClassifier.parseBinaryAnswer("<think>hmm\nmaybe</think>\nYES."), true)
    XCTAssertNil(ReplyClassifier.parseBinaryAnswer("maybe"))
    XCTAssertNil(ReplyClassifier.parseBinaryAnswer("   "))
  }

  func testLocalModelSpecURLsSHA256AndStateInspection() throws {
    XCTAssertTrue(
      LocalModelSpec.default.downloadURL(for: .modelScope).absoluteString.contains("modelscope.cn"))
    XCTAssertTrue(
      LocalModelSpec.default.downloadURL(for: .hfMirror).absoluteString.contains("hf-mirror.com"))
    XCTAssertTrue(
      LocalModelSpec.default.downloadURL(for: .huggingface).absoluteString.contains("huggingface.co"))

    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

    let manager = LocalModelManager(modelsDirectory: root)
    XCTAssertEqual(manager.state(for: ""), .notDownloaded)

    let missingCustom = root.appendingPathComponent("missing.gguf").path
    if case .failed = manager.state(for: missingCustom) {
    } else {
      XCTFail("Expected failed state for missing custom file")
    }

    let customFile = root.appendingPathComponent("custom.gguf")
    try Data("abc".utf8).write(to: customFile)
    let digest = try LocalModelManager.computeSHA256(of: customFile)
    XCTAssertEqual(digest, "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    XCTAssertEqual(manager.state(for: customFile.path), .ready(url: customFile, fileSize: 3, isCustom: true))

    try Data("gguf".utf8).write(to: manager.managedModelURL)
    XCTAssertEqual(
      manager.state(for: ""),
      .ready(url: manager.managedModelURL, fileSize: 4, isCustom: false))
  }

  func testLocalModelManagerIgnoresLateCancelledCallbackFromOlderSession() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

    let manager = LocalModelManager(modelsDirectory: root)
    manager.startDownload(from: .huggingface) { _ in }
    defer { manager.cancelDownload() }

    // 模拟旧下载源的 URLSession 迟到的 .cancelled 回调；不应清空新下载状态。
    let staleSession = URLSession(configuration: .ephemeral)
    defer { staleSession.invalidateAndCancel() }
    let staleTask = staleSession.dataTask(with: URL(string: "https://example.invalid/old.gguf")!)
    manager.urlSession(staleSession, task: staleTask, didCompleteWithError: URLError(.cancelled))

    try await Task.sleep(nanoseconds: 50_000_000)
    if case .downloading = manager.state(for: "") {
      // Expected: newer download remains active.
    } else {
      XCTFail("Expected active downloading state, got \(manager.state(for: ""))")
    }
  }

  @MainActor
  func testAvailabilityMetadataAndSettingsViewModelRefresh() throws {
    let cases: [ReplyClassifierAvailability] = [
      .available,
      .unsupportedOS,
      .deviceNotEligible,
      .appleIntelligenceNotEnabled,
      .modelNotReady,
      .unavailable,
    ]
    for status in cases {
      XCTAssertFalse(status.badge.isEmpty)
      XCTAssertFalse(status.shortReason.isEmpty)
      XCTAssertFalse(status.detail.isEmpty)
    }
    XCTAssertTrue(ReplyClassifierAvailability.deviceNotEligible.detail.contains("地区"))
    XCTAssertTrue(ReplyClassifierAvailability.available.isAvailable)
    XCTAssertFalse(ReplyClassifierAvailability.modelNotReady.isAvailable)

    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let suite = "WinnowTests.ReplyClassifier.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    let settings = SettingsStore(defaults: defaults)
    settings.siteCatalogURL = root.appendingPathComponent("sites.json")
    let library = SiteLibrary(settings: settings)
    let permissions = PermissionStatusMonitor(
      accessibilityClient: AccessibilityPermissionClient(),
      screenCaptureClient: ScreenCapturePermissionClient())
    let keyStore = InMemoryAPIKeyStore()

    var currentStatus: ReplyClassifierAvailability = .modelNotReady
    let model = SettingsViewModel(
      settings: settings,
      siteLibrary: library,
      permissions: permissions,
      replyClassifierAvailabilityProvider: { currentStatus },
      apiKeyStore: keyStore,
      localModelManager: LocalModelManager(modelsDirectory: root.appendingPathComponent("models")))

    model.refresh()
    XCTAssertEqual(model.replyClassifierAvailability, .modelNotReady)
    XCTAssertFalse(model.hasStoredOpenAIAPIKey)
    XCTAssertEqual(model.localModelState, .notDownloaded)

    model.openAIAPIKeyInput = "  secret-key  "
    model.saveOpenAIAPIKey()
    XCTAssertTrue(model.hasStoredOpenAIAPIKey)
    XCTAssertEqual(keyStore.loadAPIKey(), "secret-key")
    model.clearOpenAIAPIKey()
    XCTAssertFalse(model.hasStoredOpenAIAPIKey)
    XCTAssertEqual(keyStore.loadAPIKey(), "")

    currentStatus = .available
    model.refresh()
    XCTAssertEqual(model.replyClassifierAvailability, .available)
  }
}

private final class SendableBox<Value: Sendable>: @unchecked Sendable {
  private let lock = NSLock()
  private var value: Value

  init(_ value: Value) { self.value = value }

  func get() -> Value {
    lock.lock()
    defer { lock.unlock() }
    return value
  }

  func set(_ newValue: Value) {
    lock.lock()
    value = newValue
    lock.unlock()
  }
}

private final class InMemoryAPIKeyStore: ReplyClassifierAPIKeyStoring, @unchecked Sendable {
  private var stored = ""

  func loadAPIKey() -> String { stored }

  func saveAPIKey(_ value: String) throws {
    stored = value.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  func deleteAPIKey() throws {
    stored = ""
  }
}
