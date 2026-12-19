import Darwin
import Foundation

protocol BrowserTabScriptRunning: Sendable {
  func execute(_ script: String) async throws -> String
}

/// osascript runs on a dedicated serial worker. A hung Apple Event cannot block the main thread
/// or hold the worker indefinitely. Source and output remain in memory; pipe drains run concurrently.
final class BrowserTabScriptRunner: BrowserTabScriptRunning, @unchecked Sendable {
  private let queue: DispatchQueue
  private let timeout: TimeInterval

  /// - Parameter concurrent: 标签页发现可让多个浏览器并行执行；动作类脚本保持串行。
  init(timeout: TimeInterval = 15, concurrent: Bool = false, label: String = "app.winnow.browser-tabs")
  {
    self.timeout = max(0.05, timeout)
    queue = DispatchQueue(
      label: label, qos: .userInitiated, attributes: concurrent ? .concurrent : [])
  }

  func execute(_ script: String) async throws -> String {
    try Task.checkCancellation()
    let cancellation = ProcessCancellationBox()
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        queue.async { [self] in
          do { continuation.resume(returning: try run(script, cancellation: cancellation)) } catch {
            continuation.resume(throwing: error)
          }
        }
      }
    } onCancel: {
      cancellation.cancel()
    }
  }

  private func run(_ script: String, cancellation: ProcessCancellationBox) throws -> String {
    if cancellation.isCancelled { throw CancellationError() }
    let input = Pipe()
    let output = Pipe()
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
    process.arguments = ["-l", "JavaScript", "-"]
    process.standardInput = input
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    let completed = DispatchSemaphore(value: 0)
    process.terminationHandler = { _ in completed.signal() }
    do { try process.run() } catch { throw BrowserTabError.failed }
    guard cancellation.register(process) else {
      process.terminate()
      if completed.wait(timeout: .now() + 0.2) == .timedOut {
        kill(process.processIdentifier, SIGKILL)
      }
      throw CancellationError()
    }
    defer { cancellation.clear(process) }
    // Suppress SIGPIPE when a timed-out child exits before consuming a large snapshot.
    _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
    DispatchQueue.global(qos: .userInitiated).async {
      defer { try? input.fileHandleForWriting.close() }
      try? input.fileHandleForWriting.write(contentsOf: Data(script.utf8))
    }
    let buffer = BrowserScriptOutputBuffer()
    let drained = DispatchSemaphore(value: 0)
    DispatchQueue.global(qos: .userInitiated).async {
      defer {
        try? output.fileHandleForReading.close()
        drained.signal()
      }
      while let chunk = try? output.fileHandleForReading.read(upToCount: 64 * 1024), !chunk.isEmpty
      {
        buffer.append(chunk)
      }
    }
    if completed.wait(timeout: .now() + timeout) == .timedOut {
      process.terminate()
      if completed.wait(timeout: .now() + 0.2) == .timedOut {
        kill(process.processIdentifier, SIGKILL)
      }
      if cancellation.isCancelled { throw CancellationError() }
      throw BrowserTabError.timedOut
    }
    if cancellation.isCancelled { throw CancellationError() }
    guard process.terminationStatus == 0 else { throw BrowserTabError.failed }
    guard drained.wait(timeout: .now() + 1) == .success,
      let data = buffer.result(), let result = String(data: data, encoding: .utf8)
    else {
      throw BrowserTabError.failed
    }
    return result.trimmingCharacters(in: .whitespacesAndNewlines)
  }
}

private final class ProcessCancellationBox: @unchecked Sendable {
  private let lock = NSLock()
  private var cancelled = false
  private var process: Process?

  var isCancelled: Bool {
    lock.lock()
    defer { lock.unlock() }
    return cancelled
  }

  func register(_ process: Process) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    if cancelled { return false }
    self.process = process
    return true
  }

  func clear(_ process: Process) {
    lock.lock()
    if self.process === process {
      self.process = nil
    }
    lock.unlock()
  }

  func cancel() {
    lock.lock()
    cancelled = true
    let running = process
    lock.unlock()
    if let running, running.isRunning {
      running.terminate()
    }
  }
}

private final class BrowserScriptOutputBuffer: @unchecked Sendable {
  private let lock = NSLock()
  private var data = Data()
  private var overflowed = false

  func append(_ chunk: Data) {
    lock.lock()
    defer { lock.unlock() }
    guard !overflowed, data.count + chunk.count <= 16 * 1024 * 1024 else {
      overflowed = true
      data.removeAll()
      return
    }
    data.append(chunk)
  }

  func result() -> Data? {
    lock.lock()
    defer { lock.unlock() }
    return overflowed ? nil : data
  }
}
