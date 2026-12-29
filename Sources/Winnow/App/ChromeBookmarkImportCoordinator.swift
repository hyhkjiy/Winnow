import Foundation

enum ChromeBookmarkImportOutcome: Equatable {
  case imported(ChromeImportSummary)
  case failed(String)
}

struct ChromeBookmarkImportPrompts {
  var selectDirectory: (_ currentDirectory: URL?) -> URL?
  var confirmBackupUse: (_ backupCount: Int, _ details: [String]) -> Bool
  var report: (ChromeBookmarkImportOutcome) -> Void
}

@MainActor
final class ChromeBookmarkImportCoordinator {
  private let siteLibrary: SiteLibrary

  init(siteLibrary: SiteLibrary) {
    self.siteLibrary = siteLibrary
  }

  func run(
    for browser: ChromiumBookmarkBrowser = .chrome,
    using prompts: ChromeBookmarkImportPrompts
  ) {
    if siteLibrary.bookmarkDirectoryURL(for: browser) == nil {
      guard let directory = prompts.selectDirectory(nil) else {
        return
      }
      do {
        try siteLibrary.setBookmarkDirectory(directory, for: browser)
      } catch {
        prompts.report(.failed(error.localizedDescription))
        return
      }
    }

    var scan = siteLibrary.scanBookmarks(
      for: browser,
      includeBackups: false,
      previewBackups: true
    )
    let backupProfiles = scan.profiles.filter {
      $0.primaryCount == 0 && $0.backupCount > 0
    }
    if !backupProfiles.isEmpty {
      let backupCount = backupProfiles.reduce(0) { $0 + $1.backupCount }
      let details = backupProfiles.map {
        "\($0.profileName)：Bookmarks.bak 有 \($0.backupCount) 条"
      }
      if prompts.confirmBackupUse(backupCount, details) {
        scan = siteLibrary.scanBookmarks(
          for: browser,
          includeBackups: true,
          previewBackups: true
        )
      }
    }

    guard !scan.profiles.isEmpty else {
      let detail =
        scan.errors.isEmpty
        ? "未找到 \(browser.displayName) profile。请确认 \(browser.displayName) 已安装并至少启动过一次。"
        : scan.errors.joined(separator: "；")
      prompts.report(.failed(detail))
      return
    }

    do {
      let summary = try siteLibrary.importBookmarks(scan, from: browser)
      prompts.report(.imported(summary))
    } catch {
      prompts.report(.failed(error.localizedDescription))
    }
  }
}
