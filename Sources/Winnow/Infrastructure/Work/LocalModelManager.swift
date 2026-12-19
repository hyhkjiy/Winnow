import CryptoKit
import Foundation

struct LocalModelSpec: Equatable, Sendable {
  let name: String
  let fileName: String
  let expectedBytes: Int64
  let sha256: String

  static let `default` = LocalModelSpec(
    name: "Qwen2.5-0.5B-Instruct (Q4_K_M)",
    fileName: "qwen2.5-0.5b-instruct-q4_k_m.gguf",
    expectedBytes: 491_400_032,
    sha256: "74a4da8c9fdbcd15bd1f6d01d621410d31c6fc00986f5eb687824e7b93d7a9db"
  )

  func downloadURL(for source: LocalModelDownloadSource) -> URL {
    switch source {
    case .modelScope:
      URL(
        string:
          "https://modelscope.cn/models/Qwen/Qwen2.5-0.5B-Instruct-GGUF/resolve/master/\(fileName)")!
    case .hfMirror:
      URL(
        string:
          "https://hf-mirror.com/Qwen/Qwen2.5-0.5B-Instruct-GGUF/resolve/main/\(fileName)")!
    case .huggingface:
      URL(
        string:
          "https://huggingface.co/Qwen/Qwen2.5-0.5B-Instruct-GGUF/resolve/main/\(fileName)")!
    }
  }
}

enum LocalModelState: Equatable, Sendable {
  case notDownloaded
  case downloading(progress: Double?, receivedBytes: Int64, totalBytes: Int64?)
  case verifying
  case ready(url: URL, fileSize: Int64, isCustom: Bool)
  case failed(message: String)
}

final class LocalModelManager: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
  static var defaultModelsDirectory: URL {
    SiteStoragePaths.applicationSupportDirectory.appendingPathComponent("Models", isDirectory: true)
  }

  let spec: LocalModelSpec
  let modelsDirectory: URL

  private let lock = NSLock()
  private var session: URLSession?
  private var downloadTask: URLSessionDownloadTask?
  private var activeState: LocalModelState?
  private var stateHandler: (@MainActor @Sendable (LocalModelState) -> Void)?
  private var verificationTask: Task<Void, Never>?
  /// 每次开始或取消下载都会递增；迟到的旧回调凭此识别并丢弃，避免清掉新下载的状态。
  private var generation = 0
  private var lastProgressEmission: (progress: Double?, time: TimeInterval)?
  private let progressEmissionInterval: TimeInterval
  private let progressEmissionStep: Double

  init(
    spec: LocalModelSpec = .default,
    modelsDirectory: URL = LocalModelManager.defaultModelsDirectory,
    progressEmissionInterval: TimeInterval = 0.1,
    progressEmissionStep: Double = 0.01
  ) {
    self.spec = spec
    self.modelsDirectory = modelsDirectory
    self.progressEmissionInterval = progressEmissionInterval
    self.progressEmissionStep = progressEmissionStep
    super.init()
  }

  var managedModelURL: URL {
    modelsDirectory.appendingPathComponent(spec.fileName)
  }

  private var tempDownloadURL: URL {
    modelsDirectory.appendingPathComponent(spec.fileName + ".download")
  }

  func state(for customPath: String) -> LocalModelState {
    lock.lock()
    let active = activeState
    lock.unlock()
    if let active {
      return active
    }

    let trimmedCustom = customPath.trimmingCharacters(in: .whitespacesAndNewlines)
    if !trimmedCustom.isEmpty {
      let url = URL(fileURLWithPath: trimmedCustom)
      if let size = regularFileSize(at: url), size > 0 {
        return .ready(url: url, fileSize: size, isCustom: true)
      }
      return .failed(message: "未找到自定义模型文件，请重新选择或恢复默认模型。")
    }

    if let size = regularFileSize(at: managedModelURL), size > 0 {
      return .ready(url: managedModelURL, fileSize: size, isCustom: false)
    }
    return .notDownloaded
  }

  func startDownload(
    from source: LocalModelDownloadSource,
    onStateChange: @escaping @MainActor @Sendable (LocalModelState) -> Void
  ) {
    cancelDownload()

    do {
      try FileManager.default.createDirectory(at: modelsDirectory, withIntermediateDirectories: true)
      if FileManager.default.fileExists(atPath: tempDownloadURL.path) {
        try? FileManager.default.removeItem(at: tempDownloadURL)
      }
    } catch {
      let failure = LocalModelState.failed(message: "无法创建模型目录：\(error.localizedDescription)")
      Task { @MainActor in onStateChange(failure) }
      return
    }

    let config = URLSessionConfiguration.ephemeral
    config.urlCache = nil
    config.httpCookieStorage = nil
    config.requestCachePolicy = .reloadIgnoringLocalCacheData
    config.timeoutIntervalForRequest = 30
    config.timeoutIntervalForResource = 1800

    let delegateQueue = OperationQueue()
    delegateQueue.maxConcurrentOperationCount = 1
    delegateQueue.qualityOfService = .utility

    let newSession = URLSession(configuration: config, delegate: self, delegateQueue: delegateQueue)
    let task = newSession.downloadTask(with: spec.downloadURL(for: source))
    let initialState = LocalModelState.downloading(
      progress: 0, receivedBytes: 0, totalBytes: spec.expectedBytes)

    lock.lock()
    generation += 1
    session = newSession
    downloadTask = task
    stateHandler = onStateChange
    activeState = initialState
    lastProgressEmission = nil
    lock.unlock()

    Task { @MainActor in onStateChange(initialState) }
    task.resume()
  }

  func cancelDownload() {
    lock.lock()
    generation += 1
    let task = downloadTask
    let currentSession = session
    let verify = verificationTask
    downloadTask = nil
    session = nil
    verificationTask = nil
    activeState = nil
    let handler = stateHandler
    stateHandler = nil
    lock.unlock()

    verify?.cancel()
    task?.cancel()
    currentSession?.invalidateAndCancel()
    try? FileManager.default.removeItem(at: tempDownloadURL)

    if let handler {
      let nextState = state(for: "")
      Task { @MainActor in handler(nextState) }
    }
  }

  func deleteManagedModel() throws {
    cancelDownload()
    if FileManager.default.fileExists(atPath: tempDownloadURL.path) {
      try FileManager.default.removeItem(at: tempDownloadURL)
    }
    if FileManager.default.fileExists(atPath: managedModelURL.path) {
      try FileManager.default.removeItem(at: managedModelURL)
    }
  }

  static func computeSHA256(of url: URL) throws -> String {
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    var hasher = SHA256()
    while true {
      try Task.checkCancellation()
      let chunk = try handle.read(upToCount: 1_048_576) ?? Data()
      if chunk.isEmpty { break }
      hasher.update(data: chunk)
    }
    return hasher.finalize().map { String(format: "%02x", $0) }.joined()
  }

  private func regularFileSize(at url: URL) -> Int64? {
    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
      !isDirectory.boolValue
    else {
      return nil
    }
    let values = try? url.resourceValues(forKeys: [.fileSizeKey])
    guard let size = values?.fileSize else { return nil }
    return Int64(size)
  }

  private func currentGeneration(for session: URLSession) -> Int? {
    lock.lock()
    defer { lock.unlock() }
    return self.session === session ? generation : nil
  }

  private func emit(_ state: LocalModelState, generation expected: Int, clearActive: Bool = false) {
    lock.lock()
    guard generation == expected else {
      lock.unlock()
      return
    }
    activeState = clearActive ? nil : state
    let handler = stateHandler
    if clearActive {
      stateHandler = nil
      downloadTask = nil
      let currentSession = session
      session = nil
      currentSession?.finishTasksAndInvalidate()
    }
    lock.unlock()

    if let handler {
      Task { @MainActor in handler(state) }
    }
  }

  func urlSession(
    _ session: URLSession,
    downloadTask: URLSessionDownloadTask,
    didWriteData bytesWritten: Int64,
    totalBytesWritten: Int64,
    totalBytesExpectedToWrite: Int64
  ) {
    let expected = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : spec.expectedBytes
    let progress =
      expected > 0 ? min(1.0, max(0.0, Double(totalBytesWritten) / Double(expected))) : nil
    guard let generation = currentGeneration(for: session),
      shouldEmitProgress(progress)
    else { return }
    emit(
      .downloading(progress: progress, receivedBytes: totalBytesWritten, totalBytes: expected),
      generation: generation)
  }

  /// 进度按时间或幅度节流，避免每个数据块都向主线程派发一次。
  private func shouldEmitProgress(_ progress: Double?) -> Bool {
    let now = ProcessInfo.processInfo.systemUptime
    lock.lock()
    defer { lock.unlock() }
    if let last = lastProgressEmission {
      let elapsed = now - last.time
      let step = abs((progress ?? 0) - (last.progress ?? 0))
      let finished = (progress ?? 0) >= 1
      guard finished || elapsed >= progressEmissionInterval || step >= progressEmissionStep else {
        return false
      }
    }
    lastProgressEmission = (progress, now)
    return true
  }

  func urlSession(
    _ session: URLSession,
    downloadTask: URLSessionDownloadTask,
    didFinishDownloadingTo location: URL
  ) {
    guard let generation = currentGeneration(for: session) else { return }
    if let http = downloadTask.response as? HTTPURLResponse,
      !(200..<300).contains(http.statusCode)
    {
      emit(
        .failed(message: "下载失败（HTTP \(http.statusCode)），请重试或切换下载源。"),
        generation: generation, clearActive: true)
      return
    }

    do {
      try FileManager.default.createDirectory(at: modelsDirectory, withIntermediateDirectories: true)
      if FileManager.default.fileExists(atPath: tempDownloadURL.path) {
        try FileManager.default.removeItem(at: tempDownloadURL)
      }
      try FileManager.default.moveItem(at: location, to: tempDownloadURL)
    } catch {
      emit(
        .failed(message: "保存下载文件失败：\(error.localizedDescription)"),
        generation: generation, clearActive: true)
      return
    }

    emit(.verifying, generation: generation)

    let spec = self.spec
    let tempURL = self.tempDownloadURL
    let finalURL = self.managedModelURL
    let task = Task.detached(priority: .utility) { [weak self] in
      guard let self else { return }
      do {
        let digest = try Self.computeSHA256(of: tempURL)
        try Task.checkCancellation()
        guard digest == spec.sha256 else {
          try? FileManager.default.removeItem(at: tempURL)
          self.emit(
            .failed(message: "文件校验失败（SHA-256 不匹配），请重试或切换下载源。"),
            generation: generation, clearActive: true)
          return
        }
        if FileManager.default.fileExists(atPath: finalURL.path) {
          _ = try FileManager.default.replaceItemAt(finalURL, withItemAt: tempURL)
        } else {
          try FileManager.default.moveItem(at: tempURL, to: finalURL)
        }
        let size = self.regularFileSize(at: finalURL) ?? spec.expectedBytes
        self.emit(
          .ready(url: finalURL, fileSize: size, isCustom: false),
          generation: generation, clearActive: true)
      } catch is CancellationError {
        try? FileManager.default.removeItem(at: tempURL)
      } catch {
        try? FileManager.default.removeItem(at: tempURL)
        self.emit(
          .failed(message: "文件校验失败：\(error.localizedDescription)"),
          generation: generation, clearActive: true)
      }
    }

    lock.lock()
    verificationTask = task
    lock.unlock()
  }

  func urlSession(
    _ session: URLSession,
    task: URLSessionTask,
    didCompleteWithError error: Error?
  ) {
    guard let error else { return }
    // 旧 session 的回调（例如切换下载源后迟到的 .cancelled）不得影响当前下载。
    guard let generation = currentGeneration(for: session) else { return }
    if (error as? URLError)?.code == .cancelled {
      emit(state(for: ""), generation: generation, clearActive: true)
      return
    }
    try? FileManager.default.removeItem(at: tempDownloadURL)
    emit(
      .failed(message: "下载失败：\(error.localizedDescription)"),
      generation: generation, clearActive: true)
  }
}
