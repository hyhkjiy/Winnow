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
        "无法读取所选 Chrome 数据目录。请选择包含 Local State 的 Google Chrome 文件夹。"
        + (detail.isEmpty ? "" : "\n\(detail)")
    case .chromeBookmarkImportFailed(let detail):
      return "Chrome 书签导入失败，未写入网站目录。" + (detail.isEmpty ? "" : "\n\(detail)")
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
  private(set) var chromeBookmarkDirectoryURL: URL?
  private(set) var chromeBookmarkAccessState: ChromeBookmarkAccessState = .notGranted
  private(set) var catalogURL: URL
  private var store: JSONSiteStore
  private var usageFailed = false
  private var chromeBookmarkSites: [SiteItem] = []
  private let settings: SettingsStore
  /// 上次加载时各来源文件的签名（路径、修改时间、大小）。
  private var loadedSourceSignature: [String]?

  init(settings: SettingsStore = .shared) {
    self.settings = settings
    chromeBookmarkDirectoryURL = settings.chromeBookmarkDirectoryURL
    let catalogURL = settings.siteCatalogURL
    self.catalogURL = catalogURL
    store = JSONSiteStore(
      catalogURL: catalogURL,
      usageURL: SiteStoragePaths.defaultUsageURL)
  }

  func load() {
    load(liveChromeScan: nil)
  }

  private func load(liveChromeScan: ChromeBookmarkScan?) {
    loadedSourceSignature = sourceSignature()
    let catalogResult = store.loadCatalog()
    let usageResult = store.loadUsage()
    sites = catalogResult.catalog.sites
    usage = usageResult.usages
    usageFailed = usageResult.failed
    statusMessage = [catalogResult.warning, usageResult.warning]
      .compactMap { $0 }
      .joined(separator: " ")
    if let liveChromeScan {
      applyLiveChromeBookmarkScan(liveChromeScan)
    } else {
      mergeLiveChromeBookmarks()
    }
    publish()
  }

  /// Chrome keeps account bookmarks in `AccountBookmarks`, which never reaches the
  /// persisted catalog unless the user imports manually. After the user grants access
  /// to Chrome's data directory, reading the files again on every load keeps bookmark
  /// search current without writing Chrome data or overwriting user edits.
  private func mergeLiveChromeBookmarks() {
    chromeBookmarkSites = []
    guard let chromeBookmarkDirectoryURL else {
      chromeBookmarkAccessState = .notGranted
      return
    }
    let scan = ChromeBookmarkSource(
      chromeDirectory: chromeBookmarkDirectoryURL
    ).scan(includeBackups: false)
    applyLiveChromeBookmarkScan(scan)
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
    guard let chromeBookmarkDirectoryURL else { return stamps }
    stamps.append(stamp(chromeBookmarkDirectoryURL.appendingPathComponent("Local State")))
    let profiles =
      (try? fileManager.contentsOfDirectory(
        at: chromeBookmarkDirectoryURL, includingPropertiesForKeys: nil,
        options: [.skipsHiddenFiles])) ?? []
    for profile in profiles.sorted(by: { $0.path < $1.path }) {
      for name in ["Bookmarks", "AccountBookmarks"] {
        let file = profile.appendingPathComponent(name)
        if fileManager.fileExists(atPath: file.path) { stamps.append(stamp(file)) }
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

  func scanChromeBookmarks(
    includeBackups: Bool,
    previewBackups: Bool = false
  ) -> ChromeBookmarkScan {
    guard let chromeBookmarkDirectoryURL else {
      chromeBookmarkAccessState = .notGranted
      return ChromeBookmarkScan(
        profiles: [],
        sites: [],
        errors: ["尚未授权 Chrome 数据目录。"])
    }
    let scan = ChromeBookmarkSource(
      chromeDirectory: chromeBookmarkDirectoryURL
    ).scan(includeBackups: includeBackups, previewBackups: previewBackups)
    if !includeBackups {
      chromeBookmarkSites = scan.sites
    }
    if scan.errors.isEmpty {
      chromeBookmarkAccessState = .available
    } else {
      chromeBookmarkAccessState = .failed(scan.errors.joined(separator: "；"))
    }
    return scan
  }

  func setChromeBookmarkDirectory(_ url: URL) throws {
    let directory = url.resolvingSymlinksInPath().standardizedFileURL
    guard ChromeBookmarkSource.isChromeDataDirectory(directory) else {
      throw SiteLibraryError.chromeDirectoryUnreadable(
        "所选路径不是 Chrome 数据目录，或缺少 Local State。")
    }

    let scan = ChromeBookmarkSource(chromeDirectory: directory).scan(includeBackups: false)
    guard !scan.profiles.isEmpty else {
      throw SiteLibraryError.chromeDirectoryUnreadable(scan.errors.joined(separator: "；"))
    }
    guard !(scan.sites.isEmpty && !scan.errors.isEmpty) else {
      throw SiteLibraryError.chromeDirectoryUnreadable(scan.errors.joined(separator: "；"))
    }

    settings.chromeBookmarkDirectoryURL = directory
    chromeBookmarkDirectoryURL = directory
    load(liveChromeScan: scan)
  }

  func importChromeBookmarks(_ scan: ChromeBookmarkScan) throws -> ChromeImportSummary {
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
    sites = merged.sites
    statusMessage =
      "已导入 \(scan.sites.count) 个 Chrome 书签：新增 \(merged.added)，补充 \(merged.updated)。"
    publish()
    return ChromeImportSummary(
      added: merged.added,
      updated: merged.updated,
      usedBackups: scan.profiles.filter(\.usedBackup).count,
      errors: scan.errors)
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

  private func applyLiveChromeBookmarkScan(_ scan: ChromeBookmarkScan) {
    chromeBookmarkSites = scan.sites
    if scan.errors.isEmpty {
      chromeBookmarkAccessState = .available
    } else {
      chromeBookmarkAccessState = .failed(scan.errors.joined(separator: "；"))
    }
    guard !scan.sites.isEmpty else { return }
    sites = SiteCatalogMerger.merge(imported: scan.sites, into: sites).sites
  }

  var chromeBookmarkStatusText: String {
    switch chromeBookmarkAccessState {
    case .notGranted:
      return "尚未授权 Chrome 数据目录。"
    case .available:
      return "已授权，当前读取到 \(chromeBookmarkSites.count) 个书签。"
    case .failed(let detail):
      return "无法读取 Chrome 书签：\(detail)"
    }
  }
}
