import AppKit

@MainActor
struct WorkItemOpener {
  let applicationURL: (String) -> URL?
  let openLink: (URL, URL) async throws -> Void
  let openApplication: (URL) async throws -> Void
  let openTerminal: (WorkHookTerminalHint) async -> WorkTerminalFocusResult
  let openAntigravity: (WorkItem) async -> AntigravityNavigationResult
  let copyText: (String) -> Void

  init(
    applicationURL: @escaping (String) -> URL?,
    openLink: @escaping (URL, URL) async throws -> Void,
    openApplication: @escaping (URL) async throws -> Void,
    openTerminal: @escaping (WorkHookTerminalHint) async -> WorkTerminalFocusResult = { _ in
      .failed("未配置终端定位")
    },
    openAntigravity: @escaping (WorkItem) async -> AntigravityNavigationResult = { _ in
      .fallback(reason: nil)
    },
    copyText: @escaping (String) -> Void = { _ in }
  ) {
    self.applicationURL = applicationURL
    self.openLink = openLink
    self.openApplication = openApplication
    self.openTerminal = openTerminal
    self.openAntigravity = openAntigravity
    self.copyText = copyText
  }

  static var live: WorkItemOpener {
    let workspace = NSWorkspace.shared
    return WorkItemOpener(
      applicationURL: { workspace.urlForApplication(withBundleIdentifier: $0) },
      openLink: { url, app in
        _ = try await workspace.open([url], withApplicationAt: app, configuration: .init())
      },
      openApplication: { app in
        _ = try await workspace.openApplication(at: app, configuration: .init())
      },
      openTerminal: { hint in
        await WorkTerminalNavigator.focus(hint)
      },
      openAntigravity: { item in
        await AntigravityNavigator.navigate(to: item)
      },
      copyText: { text in
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
      })
  }

  enum WorkClipboardClue: Equatable, Sendable {
    case title(String)
    case identifier(String)

    var text: String {
      switch self {
      case .title(let value), .identifier(let value): value
      }
    }
  }

  static func clipboardClueDetail(for item: WorkItem) -> WorkClipboardClue? {
    let title = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
    let fallbacks: Set<String> = [
      "Antigravity 会话", "OpenCode", "Codex", "Claude Code", "Gemini CLI",
    ]
    if !title.isEmpty, !fallbacks.contains(title) {
      return .title(title)
    }
    let native = item.nativeID.trimmingCharacters(in: .whitespacesAndNewlines)
    return native.isEmpty ? nil : .identifier(native)
  }

  static func clipboardClue(for item: WorkItem) -> String? {
    clipboardClueDetail(for: item)?.text
  }

  func open(_ item: WorkItem) async -> WorkOpenResult {
    if let url = item.url {
      guard let app = applicationURL(item.source.bundleID) else {
        return .failed("未找到 \(item.source.rawValue) 应用，请先安装或手动打开来源。")
      }
      do {
        try await openLink(url, app)
        return .linkDispatched
      } catch {
        return .failed(error.localizedDescription)
      }
    }

    if let hint = item.terminalHint {
      switch await openTerminal(hint) {
      case .focused(let appName):
        return .terminalFocused(appName)
      case .appFallback(let appName):
        if let clue = Self.clipboardClue(for: item) {
          copyText(clue)
        }
        return .terminalAppFallback(appName)
      case .failed(let reason):
        if item.isCLI, let command = item.resumeCommand {
          copyText(command)
          return .resumeCommandCopied(command)
        }
        return .failed(reason)
      }
    }

    if item.isCLI {
      if let command = item.resumeCommand {
        copyText(command)
        return .resumeCommandCopied(command)
      }
      return .failed("该 CLI 会话暂无活动终端绑定，请手动在终端中恢复。")
    }

    if item.source == .antigravity {
      switch await openAntigravity(item) {
      case .windowRaised, .sidebarSelected, .searchSelected:
        return .antigravityFocused
      case .searchNeedsConfirmation(let query, let count):
        return .antigravitySearchOpened(query: query, matchCount: count)
      case .fallback:
        break
      }
    }

    guard let app = applicationURL(item.source.bundleID) else {
      return .failed("未找到 \(item.source.rawValue) 应用，请先安装或手动打开来源。")
    }
    do {
      try await openApplication(app)
      if let clue = Self.clipboardClue(for: item) {
        copyText(clue)
      }
      return .applicationOpened
    } catch {
      return .failed(error.localizedDescription)
    }
  }
}
