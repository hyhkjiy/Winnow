import Foundation

enum WorkOpenResult: Equatable {
  case linkDispatched
  case applicationOpened
  case terminalFocused(String)
  case terminalAppFallback(String)
  case resumeCommandCopied(String)
  case antigravityFocused
  case antigravitySearchOpened(query: String, matchCount: Int)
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
    if !item.canNavigateDirectly {
      showCenter(.attention, item.key)
      present(
        WorkNavigationFeedback(
          title: item.isCLI ? "暂无活动终端绑定" : "仅可打开来源应用",
          message: item.isCLI
            ? "这条 CLI 会话暂无活动终端定位线索，可在工作中心点击复制恢复命令。本轮先跳过此请求版本，再次处理下一个会继续前进。"
            : "这条请求没有直达链接，请在工作中心查看线索并打开应用。本轮先跳过此请求版本，再次处理下一个会继续前进；请求仍保留，实际解除以来源为准。",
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
      switch result {
      case .linkDispatched, .terminalFocused, .antigravityFocused:
        break
      case .antigravitySearchOpened(let query, let matchCount):
        if matchCount >= 2 {
          present(
            WorkNavigationFeedback(
              title: "已在 Antigravity 搜索（\(matchCount) 条同名）",
              message: "已填入「\(query)」，请在搜索弹窗确认目标会话并回车。",
              item: item))
        } else if matchCount == 0 {
          present(
            WorkNavigationFeedback(
              title: "已在 Antigravity 打开会话搜索",
              message: "已填入「\(query)」，未确认唯一匹配项，请在弹窗中选择目标会话。",
              item: item))
        } else {
          present(
            WorkNavigationFeedback(
              title: "已在 Antigravity 打开会话搜索",
              message: "已填入「\(query)」，请在弹窗中按回车确认进入。",
              item: item))
        }
      case .terminalAppFallback(let appName):
        if let clue = WorkItemOpener.clipboardClue(for: item) {
          present(
            WorkNavigationFeedback(
              title: "已激活 \(appName)（未匹配具体标签页）",
              message: "已复制「\(clue)」以便在终端中查找。",
              item: item))
        } else {
          present(
            WorkNavigationFeedback(
              title: "已激活 \(appName)",
              message: "未匹配到具体终端标签页，请在终端窗口中查看。",
              item: item))
        }
      case .resumeCommandCopied(let command):
        present(
          WorkNavigationFeedback(
            title: "已复制恢复命令",
            message: "该 CLI 会话暂无活动终端绑定，已复制 `\(command)`，请在终端中粘贴继续。",
            item: item))
      case .applicationOpened:
        switch WorkItemOpener.clipboardClueDetail(for: item) {
        case .title(let clue):
          present(
            WorkNavigationFeedback(
              title: "已打开 \(item.source.rawValue)（已复制标题）",
              message: item.source == .antigravity
                ? "未能自动定位到该会话，已复制标题「\(clue)」，可在应用内搜索定位。"
                : "暂不支持直达会话，已复制「\(clue)」，可在应用侧栏搜索定位。",
              item: item))
        case .identifier(let id):
          present(
            WorkNavigationFeedback(
              title: "已打开 \(item.source.rawValue)（已复制会话 ID）",
              message: item.source == .antigravity
                ? "该会话缺少标题或未能自动定位，已复制会话 ID「\(id)」，请在应用内手动查找。"
                : "暂不支持直达会话，已复制会话 ID「\(id)」，请在应用内定位该会话。",
              item: item))
        case nil:
          present(
            WorkNavigationFeedback(
              title: "已打开 \(item.source.rawValue)",
              message: item.source == .antigravity
                ? "未能自动定位到该会话，请在应用内手动查找。"
                : "暂不支持直达会话，请在应用内定位该会话。",
              item: item))
        }
      case .failed(let reason):
        present(
          WorkNavigationFeedback(
            title: "打开失败",
            message: reason,
            item: item, canRetry: true))
      }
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
      if result != .restored {
        present(WorkNavigationFeedback(title: result.title, message: result.message))
      }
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
