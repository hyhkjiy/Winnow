import AppKit
import Foundation
import Observation

enum SiteStoragePaths {
  static var applicationSupportDirectory: URL {
    FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("Winnow", isDirectory: true)
  }

  static var defaultCatalogURL: URL {
    applicationSupportDirectory.appendingPathComponent("sites.json")
  }

  static var defaultUsageURL: URL {
    applicationSupportDirectory.appendingPathComponent("site-usage.json")
  }
}

struct ChromeImportSummary: Equatable {
  let added: Int
  let updated: Int
  let usedBackups: Int
  let errors: [String]
}

enum SiteLibraryError: Error, LocalizedError {
  case catalogUnreadable
  case chromeDirectoryUnreadable(String)
  case chromeBookmarkImportFailed(String)

  var errorDescription: String? {
    switch self {
    case .catalogUnreadable:
      return "站点目录和备份都无法读取。为避免覆盖现有数据，本次操作已取消。"
    case .chromeDirectoryUnreadable(let detail):
      return
        "无法读取所选浏览器数据目录。请选择包含 Local State 的浏览器数据文件夹。"
        + (detail.isEmpty ? "" : "\n\(detail)")
    case .chromeBookmarkImportFailed(let detail):
      return "浏览器书签导入失败，未写入网站目录。" + (detail.isEmpty ? "" : "\n\(detail)")
    }
  }
}

enum ChromeBookmarkAccessState: Equatable {
  case notGranted
  case available
  case failed(String)
}

enum SiteCatalogMerger {
  static func merge(imported: [SiteItem], into existing: [SiteItem]) -> (
    sites: [SiteItem], added: Int, updated: Int
  ) {
    var sites = existing
    var indexByURL: [String: Int] = [:]
    for (index, site) in sites.enumerated() {
      if let normalized = URLNormalizer.normalized(site.url) {
        indexByURL[normalized] = index
      }
    }

    var added = 0
    var updated = 0
    for candidate in imported {
      guard let normalized = URLNormalizer.normalized(candidate.url),
        indexByURL[normalized] == nil
      else {
        if let normalized = URLNormalizer.normalized(candidate.url),
          let index = indexByURL[normalized]
        {
          var site = sites[index]
          var changed = false
          if site.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            !candidate.title.isEmpty
          {
            site.title = candidate.title
            changed = true
          }
          if site.aliases.isEmpty, !candidate.aliases.isEmpty {
            site.aliases = candidate.aliases
            changed = true
          }
          if site.group?.isEmpty != false, let group = candidate.group, !group.isEmpty {
            site.group = group
            changed = true
          }
          if site.keywords.isEmpty, !candidate.keywords.isEmpty {
            site.keywords = candidate.keywords
            changed = true
          }
          if changed {
            sites[index] = site
            updated += 1
          }
        }
        continue
      }
      indexByURL[normalized] = sites.count
      sites.append(candidate)
      added += 1
    }
    return (sites, added, updated)
  }
}

@MainActor
@Observable
final class SiteLibrary {
  var onSitesChanged: (([SiteItem], [String: SiteUsage]) -> Void)?

  private(set) var sites: [SiteItem] = []
  private(set) var usage: [String: SiteUsage] = [:]
  private(set) var statusMessage = ""
  private(set) var bookmarkDirectoryURLs: [ChromiumBookmarkBrowser: URL] = [:]
  private(set) var enabledBookmarkBrowsers: Set<ChromiumBookmarkBrowser> = []
  private(set) var bookmarkAccessStates: [ChromiumBookmarkBrowser: ChromeBookmarkAccessState] = [:]
  private(set) var bookmarkSiteCounts: [ChromiumBookmarkBrowser: Int] = [:]
  private(set) var catalogURL: URL
  private var store: JSONSiteStore
  private var usageFailed = false
  private var liveBookmarkSitesByBrowser: [ChromiumBookmarkBrowser: [SiteItem]] = [:]
  private let settings: SettingsStore
  /// 上次加载时各来源文件的签名（路径、修改时间、大小）。
  private var loadedSourceSignature: [String]?

  var chromeBookmarkDirectoryURL: URL? {
    bookmarkDirectoryURL(for: .chrome)
  }

  var chromeBookmarkAccessState: ChromeBookmarkAccessState {
    bookmarkAccessState(for: .chrome)
  }

  init(settings: SettingsStore = .shared) {
    self.settings = settings
    let catalogURL = settings.siteCatalogURL
    self.catalogURL = catalogURL
    store = JSONSiteStore(
      catalogURL: catalogURL,
      usageURL: SiteStoragePaths.defaultUsageURL)
    for browser in ChromiumBookmarkBrowser.allCases {
      if let url = settings.bookmarkDirectoryURL(for: browser) {
        bookmarkDirectoryURLs[browser] = url
      }
      if settings.isBookmarkBrowserEnabled(browser) {
        enabledBookmarkBrowsers.insert(browser)
      }
      bookmarkAccessStates[browser] = .notGranted
      bookmarkSiteCounts[browser] = 0
    }
  }

  func bookmarkDirectoryURL(for browser: ChromiumBookmarkBrowser) -> URL? {
    bookmarkDirectoryURLs[browser]
  }

  func isBookmarkBrowserEnabled(_ browser: ChromiumBookmarkBrowser) -> Bool {
    enabledBookmarkBrowsers.contains(browser)
  }

  func bookmarkAccessState(for browser: ChromiumBookmarkBrowser) -> ChromeBookmarkAccessState {
    bookmarkAccessStates[browser] ?? .notGranted
  }

  func bookmarkCount(for browser: ChromiumBookmarkBrowser) -> Int {
    bookmarkSiteCounts[browser] ?? 0
  }

  func setBookmarkBrowserEnabled(_ enabled: Bool, for browser: ChromiumBookmarkBrowser) {
    settings.setBookmarkBrowserEnabled(enabled, for: browser)
    if enabled {
      enabledBookmarkBrowsers.insert(browser)
    } else {
      enabledBookmarkBrowsers.remove(browser)
    }
    load()
  }

  func load() {
    load(preloadedScans: [:])
  }

  private func load(preloadedScans: [ChromiumBookmarkBrowser: ChromeBookmarkScan]) {
    loadedSourceSignature = sourceSignature()
    let catalogResult = store.loadCatalog()
    let usageResult = store.loadUsage()
    sites = catalogResult.catalog.sites
    usage = usageResult.usages
    usageFailed = usageResult.failed
    statusMessage = [catalogResult.warning, usageResult.warning]
      .compactMap { $0 }
      .joined(separator: " ")
    mergeLiveBookmarks(preloadedScans: preloadedScans)
    publish()
  }

  /// Chromium browsers keep account bookmarks in `AccountBookmarks`, which never reaches
  /// the persisted catalog unless the user imports manually. After the user grants access
  /// to a browser's data directory and enables it, reading the files again on every load
  /// keeps bookmark search current without writing browser data or overwriting user edits.
  private func mergeLiveBookmarks(
    preloadedScans: [ChromiumBookmarkBrowser: ChromeBookmarkScan]
  ) {
    for browser in ChromiumBookmarkBrowser.allCases {
      guard isBookmarkBrowserEnabled(browser) else {
        liveBookmarkSitesByBrowser[browser] = []
        bookmarkSiteCounts[browser] = 0
        if bookmarkDirectoryURL(for: browser) == nil {
          bookmarkAccessStates[browser] = .notGranted
        }
        continue
      }
      guard let directory = bookmarkDirectoryURL(for: browser) else {
        liveBookmarkSitesByBrowser[browser] = []
        bookmarkSiteCounts[browser] = 0
        bookmarkAccessStates[browser] = .notGranted
        continue
      }
      let scan =
        preloadedScans[browser]
        ?? ChromeBookmarkSource(
          chromeDirectory: directory,
          browserName: browser.displayName
        ).scan(includeBackups: false)
      applyLiveBookmarkScan(scan, for: browser)
    }
  }

  /// 每次唤出面板都会调用；来源文件都没变化时跳过重新解析，
  /// 避免在主线程同步读取并解析 Chrome 书签、延迟面板出现。
  func reload() {
    guard let loadedSourceSignature, loadedSourceSignature == sourceSignature() else {
      load()
      return
    }
  }

  private func sourceSignature() -> [String] {
    let fileManager = FileManager.default
    func stamp(_ url: URL) -> String {
      let attributes = try? fileManager.attributesOfItem(atPath: url.path)
      let modified = (attributes?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? -1
      let size = (attributes?[.size] as? NSNumber)?.int64Value ?? -1
      return "\(url.path)|\(modified)|\(size)"
    }
    var stamps = [stamp(store.catalogURL), stamp(store.usageURL)]
    for browser in ChromiumBookmarkBrowser.allCases {
      let enabled = isBookmarkBrowserEnabled(browser)
      let directory = bookmarkDirectoryURL(for: browser)
      stamps.append("browser|\(browser.rawValue)|\(enabled)|\(directory?.path ?? "")")
      guard enabled, let directory else { continue }
      stamps.append(stamp(directory.appendingPathComponent("Local State")))
      let profiles =
        (try? fileManager.contentsOfDirectory(
          at: directory, includingPropertiesForKeys: nil,
          options: [.skipsHiddenFiles])) ?? []
      for profile in profiles.sorted(by: { $0.path < $1.path }) {
        for name in ["Bookmarks", "AccountBookmarks"] {
          let file = profile.appendingPathComponent(name)
          if fileManager.fileExists(atPath: file.path) { stamps.append(stamp(file)) }
        }
      }
    }
    return stamps
  }

  func setCatalogURL(_ url: URL) throws {
    let previousURL = catalogURL
    let previousStore = store
    let newStore = JSONSiteStore(
      catalogURL: url,
      usageURL: SiteStoragePaths.defaultUsageURL)
    do {
      if !FileManager.default.fileExists(atPath: url.path) {
        try newStore.saveCatalog(SiteCatalog())
      } else if newStore.loadCatalog().failed {
        throw SiteLibraryError.catalogUnreadable
      }
    } catch {
      catalogURL = previousURL
      store = previousStore
      throw error
    }
    settings.siteCatalogURL = url
    catalogURL = url
    store = newStore
    load()
  }

  func revealCatalog() {
    if FileManager.default.fileExists(atPath: catalogURL.path) {
      NSWorkspace.shared.activateFileViewerSelecting([catalogURL])
    } else {
      NSWorkspace.shared.open(catalogURL.deletingLastPathComponent())
    }
  }

  func scanBookmarks(
    for browser: ChromiumBookmarkBrowser,
    includeBackups: Bool,
    previewBackups: Bool = false
  ) -> ChromeBookmarkScan {
    guard let directory = bookmarkDirectoryURL(for: browser) else {
      bookmarkAccessStates[browser] = .notGranted
      return ChromeBookmarkScan(
        profiles: [],
        sites: [],
        errors: ["尚未授权 \(browser.displayName) 数据目录。"])
    }
    let scan = ChromeBookmarkSource(
      chromeDirectory: directory,
      browserName: browser.displayName
    ).scan(includeBackups: includeBackups, previewBackups: previewBackups)
    if !includeBackups && isBookmarkBrowserEnabled(browser) {
      liveBookmarkSitesByBrowser[browser] = scan.sites
      bookmarkSiteCounts[browser] = scan.sites.count
    }
    if scan.errors.isEmpty {
      bookmarkAccessStates[browser] = .available
    } else {
      bookmarkAccessStates[browser] = .failed(scan.errors.joined(separator: "；"))
    }
    return scan
  }

  func scanChromeBookmarks(
    includeBackups: Bool,
    previewBackups: Bool = false
  ) -> ChromeBookmarkScan {
    scanBookmarks(for: .chrome, includeBackups: includeBackups, previewBackups: previewBackups)
  }

  func setBookmarkDirectory(_ url: URL, for browser: ChromiumBookmarkBrowser) throws {
    let directory = url.resolvingSymlinksInPath().standardizedFileURL
    guard ChromeBookmarkSource.isChromeDataDirectory(directory) else {
      throw SiteLibraryError.chromeDirectoryUnreadable(
        "所选路径不是 \(browser.displayName) 数据目录，或缺少 Local State。")
    }

    let scan = ChromeBookmarkSource(
      chromeDirectory: directory,
      browserName: browser.displayName
    ).scan(includeBackups: false)
    guard !scan.profiles.isEmpty else {
      throw SiteLibraryError.chromeDirectoryUnreadable(scan.errors.joined(separator: "；"))
    }
    guard !(scan.sites.isEmpty && !scan.errors.isEmpty) else {
      throw SiteLibraryError.chromeDirectoryUnreadable(scan.errors.joined(separator: "；"))
    }

    settings.setBookmarkDirectoryURL(directory, for: browser)
    settings.setBookmarkBrowserEnabled(true, for: browser)
    bookmarkDirectoryURLs[browser] = directory
    enabledBookmarkBrowsers.insert(browser)
    load(preloadedScans: [browser: scan])
  }

  func setChromeBookmarkDirectory(_ url: URL) throws {
    try setBookmarkDirectory(url, for: .chrome)
  }

  func importBookmarks(
    _ scan: ChromeBookmarkScan,
    from browser: ChromiumBookmarkBrowser = .chrome
  ) throws -> ChromeImportSummary {
    guard !(scan.sites.isEmpty && !scan.errors.isEmpty) else {
      throw SiteLibraryError.chromeBookmarkImportFailed(
        scan.errors.joined(separator: "；"))
    }
    let catalogResult = store.loadCatalog()
    guard !catalogResult.failed else { throw SiteLibraryError.catalogUnreadable }
    let merged = SiteCatalogMerger.merge(
      imported: scan.sites, into: catalogResult.catalog.sites)
    let catalog = SiteCatalog(sites: merged.sites)
    try store.saveCatalog(catalog)
    var visibleSites = merged.sites
    for enabledBrowser in ChromiumBookmarkBrowser.allCases
    where isBookmarkBrowserEnabled(enabledBrowser) {
      let liveSites = liveBookmarkSitesByBrowser[enabledBrowser] ?? []
      if !liveSites.isEmpty {
        visibleSites = SiteCatalogMerger.merge(imported: liveSites, into: visibleSites).sites
      }
    }
    sites = visibleSites
    loadedSourceSignature = sourceSignature()
    statusMessage =
      "已导入 \(scan.sites.count) 个 \(browser.displayName) 书签：新增 \(merged.added)，补充 \(merged.updated)。"
    publish()
    return ChromeImportSummary(
      added: merged.added,
      updated: merged.updated,
      usedBackups: scan.profiles.filter(\.usedBackup).count,
      errors: scan.errors)
  }

  func importChromeBookmarks(_ scan: ChromeBookmarkScan) throws -> ChromeImportSummary {
    try importBookmarks(scan, from: .chrome)
  }

  func recordOpen(_ site: SiteItem) {
    let current = usage[site.id] ?? SiteUsage(openCount: 0, lastOpenedAt: .distantPast)
    usage[site.id] = SiteUsage(
      openCount: current.openCount + 1,
      lastOpenedAt: Date())
    guard !usageFailed else {
      statusMessage = "网站使用记录无法读取，本次记录仅保存在内存中。"
      publish()
      return
    }
    do {
      try store.saveUsage(usage)
    } catch {
      statusMessage = "无法保存网站使用记录：\(error.localizedDescription)"
    }
    publish()
  }

  private func publish() {
    onSitesChanged?(sites, usage)
  }

  private func applyLiveBookmarkScan(
    _ scan: ChromeBookmarkScan,
    for browser: ChromiumBookmarkBrowser
  ) {
    liveBookmarkSitesByBrowser[browser] = scan.sites
    bookmarkSiteCounts[browser] = scan.sites.count
    if scan.errors.isEmpty {
      bookmarkAccessStates[browser] = .available
    } else {
      bookmarkAccessStates[browser] = .failed(scan.errors.joined(separator: "；"))
    }
    guard !scan.sites.isEmpty else { return }
    sites = SiteCatalogMerger.merge(imported: scan.sites, into: sites).sites
  }

  func bookmarkStatusText(for browser: ChromiumBookmarkBrowser) -> String {
    guard bookmarkDirectoryURL(for: browser) != nil else {
      return "尚未授权 \(browser.displayName) 数据目录。"
    }
    guard isBookmarkBrowserEnabled(browser) else {
      return "已停用（已授权，开启后生效）。"
    }
    switch bookmarkAccessState(for: browser) {
    case .notGranted:
      return "尚未授权 \(browser.displayName) 数据目录。"
    case .available:
      return "已授权，当前读取到 \(bookmarkCount(for: browser)) 个书签。"
    case .failed(let detail):
      return "无法读取 \(browser.displayName) 书签：\(detail)"
    }
  }

  var chromeBookmarkStatusText: String {
    bookmarkStatusText(for: .chrome)
  }
}
