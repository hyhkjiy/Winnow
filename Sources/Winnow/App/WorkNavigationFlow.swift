import Foundation

enum WorkOpenResult: Equatable {
  case linkDispatched
  case applicationOpened
  case failed(String)
}

struct WorkNavigationFeedback {
  let title: String
  let message: String
  var item: WorkItem? = nil
  var canRetry = false

  var section: WorkCenterSection {
    guard let item else { return .attention }
    return WorkMenuSummary.sections.first { $0.includes(item) } ?? .sessions
  }

  var targetClues: String {
    guard let item else { return "" }
    return [item.source.rawValue, item.project, item.title, item.id, item.url?.absoluteString]
      .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")
  }
}

/// A batch records attempted request versions, never source resolution or successful positioning.
@MainActor
final class WorkNavigationFlow {
  private enum RequestVersion: Hashable {
    case native(String)
    case fallback(updated: Date, status: WorkStatus)
  }

  private(set) var isBusy = false
  private(set) var isActive = false
  private var skipped: [String: Set<RequestVersion>] = [:]
  private var origin: WorkNavigationOrigin?
  private let captureOrigin: () -> WorkNavigationOrigin?
  private let restoreOrigin: (WorkNavigationOrigin) async -> WorkWindowReturnResult
  private let openItem: (WorkItem) async -> WorkOpenResult
  private let showCenter: (WorkCenterSection, String?) -> Void
  private let hide: () -> Void
  private let present: (WorkNavigationFeedback) -> Void

  init(
    captureOrigin: @escaping () -> WorkNavigationOrigin?,
    restoreOrigin: @escaping (WorkNavigationOrigin) async -> WorkWindowReturnResult,
    openItem: @escaping (WorkItem) async -> WorkOpenResult,
    showCenter: @escaping (WorkCenterSection, String?) -> Void,
    hide: @escaping () -> Void,
    present: @escaping (WorkNavigationFeedback) -> Void
  ) {
    self.captureOrigin = captureOrigin
    self.restoreOrigin = restoreOrigin
    self.openItem = openItem
    self.showCenter = showCenter
    self.hide = hide
    self.present = present
  }

  func resetSkipped() { skipped.removeAll() }

  func next(_ items: [WorkItem], hasUnread: Bool = false) {
    guard !isBusy else { return }
    guard
      let item = items.first(where: {
        ($0.factStatus == .waiting || $0.factStatus == .blocked)
          && !skipped[$0.key, default: []].contains(version($0))
      })
    else {
      if isActive {
        goBack()
      } else {
        showCenter(hasUnread ? .unread : .attention, nil)
        present(
          WorkNavigationFeedback(
            title: "当前没有需要连续处理的请求",
            message: "连续处理仅包含明确等你回答和需干预的事项。未读结果、可能需回复和待验收可在工作中心主动查看；来源不可用时请检查覆盖范围。"))
      }
      return
    }
    if !isActive {
      origin = captureOrigin()
      isActive = true
    }
    skip(item)
    if item.url == nil {
      showCenter(.attention, item.key)
      present(
        WorkNavigationFeedback(
          title: "仅可打开来源应用",
          message: "这条请求没有直达链接，请在工作中心查看线索并打开应用。本轮先跳过此请求版本，再次处理下一个会继续前进；请求仍保留，实际解除以来源为准。",
          item: item))
    } else {
      open(item)
    }
  }

  func open(_ item: WorkItem) {
    guard !isBusy else { return }
    if isActive { skip(item) }
    isBusy = true
    hide()
    Task {
      defer { isBusy = false }
      let result = await openItem(item)
      let feedback: WorkNavigationFeedback
      switch result {
      case .linkDispatched:
        feedback = WorkNavigationFeedback(
          title: "已发送来源直达链接 · 定位未确认",
          message: "系统已接受打开请求，但来源未返回目标定位回执。请核对是否到达这条工作；请求状态仍以来源为准，可重试或在工作中心继续处理。",
          item: item, canRetry: true)
      case .applicationOpened:
        feedback = WorkNavigationFeedback(
          title: "已打开应用 · 尚未定位到请求",
          message: "仅打开了来源应用，请用下方线索查找目标。本轮会继续下一个请求，实际解除以来源为准。",
          item: item, canRetry: true)
      case .failed(let reason):
        feedback = WorkNavigationFeedback(
          title: "打开失败",
          message: "\(reason)\n请求仍保留，可重试或复制线索手动查找；本轮继续下一个请求。",
          item: item, canRetry: true)
      }
      present(feedback)
    }
  }

  func goBack() {
    guard !isBusy else { return }
    guard isActive else {
      present(WorkNavigationFeedback(title: "没有可返回的连续处理批次", message: "从原窗口开始处理下一个后，可在中途或本轮结束时返回。"))
      return
    }
    isBusy = true
    hide()
    Task {
      defer {
        skipped.removeAll()
        origin = nil
        isActive = false
        isBusy = false
      }
      let result: WorkWindowReturnResult
      if let origin { result = await restoreOrigin(origin) } else { result = .unavailable }
      present(
        WorkNavigationFeedback(
          title: result.title,
          message: result.message + "\n本轮记录已清理；这不代表来源请求已解除。"))
    }
  }

  private func version(_ item: WorkItem) -> RequestVersion {
    if let key = item.requestKey { return .native(key) }
    return .fallback(updated: item.updated, status: item.factStatus)
  }

  private func skip(_ item: WorkItem) {
    skipped[item.key, default: []].insert(version(item))
  }
}
