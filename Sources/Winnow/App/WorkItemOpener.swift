import AppKit

@MainActor
struct WorkItemOpener {
  let applicationURL: (String) -> URL?
  let openLink: (URL, URL) async throws -> Void
  let openApplication: (URL) async throws -> Void

  static var live: WorkItemOpener {
    let workspace = NSWorkspace.shared
    return WorkItemOpener(
      applicationURL: { workspace.urlForApplication(withBundleIdentifier: $0) },
      openLink: { url, app in
        _ = try await workspace.open([url], withApplicationAt: app, configuration: .init())
      },
      openApplication: { app in
        _ = try await workspace.openApplication(at: app, configuration: .init())
      })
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
      return .applicationOpened
    } catch {
      return .failed(error.localizedDescription)
    }
  }
}
