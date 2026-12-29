import CryptoKit
import Foundation

struct ChromeProfile: Equatable, Sendable {
  let name: String
  let directory: URL
}

struct ChromeProfileScan: Equatable {
  let profileName: String
  let primaryCount: Int
  let backupCount: Int
  let usedBackup: Bool
  let sites: [SiteItem]
  let errors: [String]
}

struct ChromeBookmarkScan: Equatable {
  let profiles: [ChromeProfileScan]
  let sites: [SiteItem]
  let errors: [String]
}

enum ChromiumBookmarkBrowser: String, CaseIterable, Identifiable, Hashable, Codable, Sendable {
  case chrome
  case egoLite

  var id: String { rawValue }

  var displayName: String {
    switch self {
    case .chrome: "Google Chrome"
    case .egoLite: "ego lite"
    }
  }

  var expectedDirectoryName: String {
    switch self {
    case .chrome: "Chrome"
    case .egoLite: "ego lite"
    }
  }

  var bundleIdentifier: String {
    switch self {
    case .chrome: "com.google.Chrome"
    case .egoLite: "com.citrolabs.ego.lite"
    }
  }

  var defaultDirectory: URL {
    let appSupport = FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent("Library/Application Support", isDirectory: true)
    switch self {
    case .chrome:
      return appSupport.appendingPathComponent("Google/Chrome", isDirectory: true)
    case .egoLite:
      return appSupport.appendingPathComponent("Citro Labs/ego lite", isDirectory: true)
    }
  }

  func matchesDirectoryName(_ url: URL) -> Bool {
    url.standardizedFileURL.lastPathComponent == expectedDirectoryName
  }
}

final class ChromeBookmarkSource {
  static var defaultChromeDirectory: URL {
    ChromiumBookmarkBrowser.chrome.defaultDirectory
  }

  static func isChromeDataDirectory(_ url: URL) -> Bool {
    let root = url.resolvingSymlinksInPath().standardizedFileURL
    var isDirectory: ObjCBool = false
    guard
      FileManager.default.fileExists(atPath: root.path, isDirectory: &isDirectory),
      isDirectory.boolValue
    else {
      return false
    }
    let localState = root.appendingPathComponent("Local State").resolvingSymlinksInPath()
    return isContained(localState, in: root)
      && FileManager.default.fileExists(atPath: localState.path)
  }

  static func hasChromeDirectoryName(_ url: URL) -> Bool {
    ChromiumBookmarkBrowser.chrome.matchesDirectoryName(url)
  }

  static func hasDirectoryName(_ url: URL, for browser: ChromiumBookmarkBrowser) -> Bool {
    browser.matchesDirectoryName(url)
  }

  private let chromeDirectory: URL
  private let browserName: String

  init(
    chromeDirectory: URL = ChromeBookmarkSource.defaultChromeDirectory,
    browserName: String = "Chrome"
  ) {
    self.chromeDirectory = chromeDirectory.standardizedFileURL
    self.browserName = browserName
  }

  func discoverProfiles() throws -> [ChromeProfile] {
    let root = try stableChromeDirectory()
    let localState = try containedURL(
      chromeDirectory.appendingPathComponent("Local State"), in: root)
    let data = try Data(contentsOf: localState)
    guard let state = try JSONSerialization.jsonObject(with: data) as? [String: Any],
      let profile = state["profile"] as? [String: Any],
      let cache = profile["info_cache"] as? [String: Any]
    else { throw ScanError.invalidProfiles(browserName) }
    return try cache.keys.sorted().compactMap { directoryName in
      guard !directoryName.isEmpty, directoryName != ".", directoryName != "..",
        !directoryName.contains("/")
      else { return nil }
      let information = cache[directoryName] as? [String: Any]
      let name = (information?["name"] as? String).flatMap { $0.isEmpty ? nil : $0 }
      let directory = try containedURL(
        chromeDirectory.appendingPathComponent(directoryName, isDirectory: true), in: root)
      return ChromeProfile(
        name: name ?? directoryName,
        directory: directory
      )
    }
  }

  func scan(includeBackups: Bool, previewBackups: Bool = false) -> ChromeBookmarkScan {
    let profiles: [ChromeProfile]
    do { profiles = try discoverProfiles() } catch {
      return ChromeBookmarkScan(profiles: [], sites: [], errors: [error.localizedDescription])
    }
    let scans = profiles.map { profile in
      var errors: [String] = []
      func read(
        _ name: String,
        source: SiteSource,
        reportsErrors: Bool = true
      ) -> [SiteItem] {
        let url = profile.directory.appendingPathComponent(name)
        do {
          return try parse(
            Data(contentsOf: try containedURL(url, in: chromeDirectory)), source: source)
        } catch {
          guard !Self.isMissingFile(error) else { return [] }
          if reportsErrors {
            errors.append("\(profile.name)/\(name)：\(error.localizedDescription)")
          }
          return []
        }
      }
      var seenPrimary: Set<String> = []
      let primary = ["Bookmarks", "AccountBookmarks"]
        .flatMap { read($0, source: .chromeBookmark) }
        .filter { seenPrimary.insert($0.url).inserted }
      let backup =
        includeBackups || previewBackups
        ? read(
          "Bookmarks.bak",
          source: .chromeBookmarkBackup,
          reportsErrors: includeBackups && primary.isEmpty
        )
        : []
      let usedBackup = primary.isEmpty && includeBackups && !backup.isEmpty
      return ChromeProfileScan(
        profileName: profile.name, primaryCount: primary.count, backupCount: backup.count,
        usedBackup: usedBackup, sites: usedBackup ? backup : primary, errors: errors
      )
    }
    var seen: Set<String> = []
    let sites = scans.flatMap(\.sites).filter { seen.insert($0.url).inserted }
    return ChromeBookmarkScan(profiles: scans, sites: sites, errors: scans.flatMap(\.errors))
  }

  private func stableChromeDirectory() throws -> URL {
    let resolved = chromeDirectory.resolvingSymlinksInPath().standardizedFileURL
    guard resolved == chromeDirectory else {
      throw ScanError.dataDirectoryChanged(browserName)
    }
    return resolved
  }

  private func containedURL(_ url: URL, in root: URL) throws -> URL {
    let resolved = url.resolvingSymlinksInPath().standardizedFileURL
    guard Self.isContained(resolved, in: root) else {
      throw ScanError.unsafeDataPath(browserName)
    }
    return resolved
  }

  private static func isContained(_ candidate: URL, in root: URL) -> Bool {
    candidate.standardizedFileURL.pathComponents.starts(
      with: root.standardizedFileURL.pathComponents)
  }

  private static func isMissingFile(_ error: Error) -> Bool {
    let error = error as NSError
    return error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError
  }

  private func parse(_ data: Data, source: SiteSource) throws -> [SiteItem] {
    guard let document = try JSONSerialization.jsonObject(with: data) as? [String: Any],
      let roots = document["roots"] as? [String: Any]
    else { throw ScanError.invalidBookmarks(browserName) }
    var sites: [SiteItem] = []
    var seen: Set<String> = []
    func visit(_ node: [String: Any], path: [String]) {
      let name = (node["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      switch node["type"] as? String {
      case "folder":
        let folderPath = name.isEmpty ? path : path + [name]
        for child in node["children"] as? [[String: Any]] ?? [] {
          visit(child, path: folderPath)
        }
      case "url":
        guard let raw = node["url"] as? String, let url = URLNormalizer.normalized(raw),
          seen.insert(url).inserted
        else { return }
        let identifier = SHA256.hash(data: Data(url.utf8)).map { String(format: "%02x", $0) }
          .joined()
        let chromeTime = (node["date_added"] as? String).flatMap(Double.init)
        let createdAt =
          chromeTime.map { Date(timeIntervalSince1970: $0 / 1_000_000 - 11_644_473_600) }
          ?? Date(timeIntervalSince1970: 0)
        sites.append(
          SiteItem(
            id: identifier, title: name.isEmpty ? (URLNormalizer.host(url) ?? url) : name,
            url: url, group: path.isEmpty ? nil : path.joined(separator: " / "),
            createdAt: createdAt, source: source
          ))
      default:
        break
      }
    }
    for key in ["bookmark_bar", "other", "synced"] {
      if let root = roots[key] as? [String: Any] { visit(root, path: []) }
    }
    return sites
  }

  private enum ScanError: LocalizedError {
    case invalidProfiles(String)
    case invalidBookmarks(String)
    case unsafeDataPath(String)
    case dataDirectoryChanged(String)

    var errorDescription: String? {
      switch self {
      case .invalidProfiles(let name): return "\(name) Local State 缺少 profile.info_cache"
      case .invalidBookmarks(let name): return "\(name) 书签文件缺少 roots"
      case .unsafeDataPath(let name): return "\(name) 数据路径超出所选目录"
      case .dataDirectoryChanged(let name): return "\(name) 数据目录在校验后发生变化，请重新授权"
      }
    }
  }
}
