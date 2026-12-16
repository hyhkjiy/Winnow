import AppKit

@MainActor
struct WorkItemOpener {
  let applicationURL: (String) -> URL?
  let openLink: (URL, URL) async throws -> Void
  let openApplication: (URL) async throws -> Void
  let copyText: (String) -> Void

  init(
    applicationURL: @escaping (String) -> URL?,
    openLink: @escaping (URL, URL) async throws -> Void,
    openApplication: @escaping (URL) async throws -> Void,
    copyText: @escaping (String) -> Void = { _ in }
  ) {
    self.applicationURL = applicationURL
    self.openLink = openLink
    self.openApplication = openApplication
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
      copyText: { text in
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
      })
  }

  static func clipboardClue(for item: WorkItem) -> String? {
    let title = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
    let fallbacks: Set<String> = ["Antigravity 会话", "OpenCode", "Codex"]
    if !title.isEmpty, !fallbacks.contains(title) {
      return title
    }
    let native = item.nativeID.trimmingCharacters(in: .whitespacesAndNewlines)
    return native.isEmpty ? nil : native
  }

  func open(_ item: WorkItem) async -> WorkOpenResult {
    guard let app = applicationURL(item.source.bundleID) else {
      return .failed("未找到 \(item.source.rawValue) 应用，请先安装或手动打开来源。")
    }
    do {
      if let url = item.url {
        try await openLink(url, app)
        return .linkDispatched
      }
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
