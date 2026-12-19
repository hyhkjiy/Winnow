import Combine
import Foundation

@MainActor
final class WorkHistorySearch {
  private struct Request: Equatable {
    let query: WorkHistoryQuery
    let sources: [WorkSource]
  }

  private weak var session: SearchSession?
  private let defaults: UserDefaults
  private let load: @Sendable (WorkSource, WorkHistoryQuery) async throws -> WorkHistoryResult
  private let debounceNanoseconds: UInt64
  private let progressivePublishInterval: TimeInterval
  private var subscriptions = Set<AnyCancellable>()
  private var request: Request?
  private var generation = UUID()
  private var task: Task<Void, Never>?

  init(
    session: SearchSession, defaults: UserDefaults = .standard,
    debounceNanoseconds: UInt64 = 150_000_000,
    progressivePublishInterval: TimeInterval = 0.2,
    load: @escaping @Sendable (WorkSource, WorkHistoryQuery) async throws -> WorkHistoryResult = {
      source, query in
      try await Task.detached(priority: .utility) {
        try WorkHistorySource.search(
          source, query: query, home: FileManager.default.homeDirectoryForCurrentUser)
      }.value
    }
  ) {
    self.session = session
    self.defaults = defaults
    self.load = load
    self.debounceNanoseconds = debounceNanoseconds
    self.progressivePublishInterval = progressivePublishInterval
    session.$query.combineLatest(session.$scope).sink { [weak self] query, scope in
      self?.schedule(query: query, scope: scope)
    }.store(in: &subscriptions)
    NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification, object: defaults)
      .receive(on: DispatchQueue.main)
      .sink { [weak self] _ in
        guard let self, let session = self.session else { return }
        self.schedule(query: session.query, scope: session.scope)
      }.store(in: &subscriptions)
  }

  deinit { task?.cancel() }

  private func makeRequest(query: String, scope: SearchScope) -> Request? {
    guard let parsed = WorkHistoryQuery(query, scope: scope) else { return nil }
    return Request(
      query: parsed,
      sources: parsed.sources(scope: scope, query: query).filter {
        !defaults.bool(forKey: "work.disabled.\($0.rawValue)")
      })
  }

  private func schedule(query: String, scope: SearchScope) {
    let next = makeRequest(query: query, scope: scope)
    guard next != request else { return }
    request = next
    generation = UUID()
    task?.cancel()
    task = nil
    guard let next else {
      session?.replaceWorkHistory([], warning: "", coverage: "")
      return
    }
    // 保留上一轮的覆盖说明和警告直到新结果返回：它们基本与查询词无关，
    // 每次按键清空再恢复会让页脚高度来回跳动。
    session?.beginWorkHistorySearch()
    let generation = generation
    let delay = debounceNanoseconds
    let publishInterval = progressivePublishInterval
    task = Task { @MainActor [weak self, load] in
      do { try await Task.sleep(nanoseconds: delay) } catch { return }
      guard !Task.isCancelled else { return }
      var items: [WorkItem] = []
      var warnings: [String] = []
      var coverage: [String] = []
      var lastPublish = ProcessInfo.processInfo.systemUptime
      var hasUnpublishedResults = false
      @MainActor func isCurrent() -> Bool {
        guard let self, let session = self.session, !Task.isCancelled,
          self.generation == generation
        else { return false }
        return self.makeRequest(query: session.query, scope: session.scope) == next
      }
      @MainActor func publish() {
        guard let session = self?.session else { return }
        var seen = Set<String>()
        let unique = items.sorted {
          let leftExact = $0.nativeID == next.query.term || $0.id == next.query.term
          let rightExact = $1.nativeID == next.query.term || $1.id == next.query.term
          if leftExact != rightExact { return leftExact }
          return $0.updated == $1.updated ? $0.key < $1.key : $0.updated > $1.updated
        }.filter { seen.insert($0.key).inserted }
        session.replaceWorkHistory(
          unique,
          warning: warnings.sorted().joined(separator: "；"),
          coverage: coverage.sorted().joined(separator: "\n"))
        lastPublish = ProcessInfo.processInfo.systemUptime
        hasUnpublishedResults = false
      }
      await withTaskGroup(of: (WorkSource, Result<WorkHistoryResult, Error>).self) { group in
        for source in next.sources {
          group.addTask {
            do { return (source, .success(try await load(source, next.query))) } catch {
              return (source, .failure(error))
            }
          }
        }
        for await (source, result) in group {
          guard isCurrent() else { continue }
          switch result {
          case .success(let result):
            items += result.items.filter { $0.source == source && next.query.matches($0) }.map {
              var item = $0
              item.reply = nil
              return item
            }
            if !result.coverage.isEmpty { coverage.append(result.coverage) }
            warnings += result.warnings
          case .failure(let error):
            let reason = (error as? WorkDatabase.Failure)?.kind.label ?? "历史索引不可用"
            let message = "\(source.rawValue)：\(reason)，覆盖不完整"
            warnings.append(message)
            coverage.append(message)
          }
          hasUnpublishedResults = true
          // 各来源结果合并发布；只有某个来源特别慢时才按间隔先发布已到的结果，
          // 避免每个来源各触发一次完整的结果树重建。
          if ProcessInfo.processInfo.systemUptime - lastPublish >= publishInterval {
            publish()
          }
        }
      }
      guard isCurrent(), let self else { return }
      self.task = nil
      if next.sources.isEmpty {
        self.session?.replaceWorkHistory([], warning: "工作来源均已关闭", coverage: "")
      } else if hasUnpublishedResults {
        publish()
      } else {
        self.session?.finishWorkHistorySearch()
      }
    }
  }
}
