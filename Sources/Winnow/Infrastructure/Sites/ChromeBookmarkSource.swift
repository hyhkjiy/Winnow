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

final class ChromeBookmarkSource {
  static var defaultChromeDirectory: URL {
    FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent("Library/Application Support/Google/Chrome", isDirectory: true)
  }

  private let chromeDirectory: URL

  init(chromeDirectory: URL = ChromeBookmarkSource.defaultChromeDirectory) {
    self.chromeDirectory = chromeDirectory
  }

  func discoverProfiles() throws -> [ChromeProfile] {
    let data = try Data(contentsOf: chromeDirectory.appendingPathComponent("Local State"))
    guard let state = try JSONSerialization.jsonObject(with: data) as? [String: Any],
      let profile = state["profile"] as? [String: Any],
      let cache = profile["info_cache"] as? [String: Any]
    else { throw ScanError.invalidProfiles }
    return cache.keys.sorted().compactMap { directoryName in
      guard !directoryName.isEmpty, directoryName != ".", directoryName != "..",
        !directoryName.contains("/")
      else { return nil }
      let information = cache[directoryName] as? [String: Any]
      let name = (information?["name"] as? String).flatMap { $0.isEmpty ? nil : $0 }
      return ChromeProfile(
        name: name ?? directoryName,
        directory: chromeDirectory.appendingPathComponent(directoryName, isDirectory: true)
      )
    }
  }

  func scan(includeBackups: Bool) -> ChromeBookmarkScan {
    let profiles: [ChromeProfile]
    do { profiles = try discoverProfiles() } catch {
      return ChromeBookmarkScan(profiles: [], sites: [], errors: [error.localizedDescription])
    }
    let scans = profiles.map { profile in
      var errors: [String] = []
      func read(_ name: String, source: SiteSource) -> [SiteItem] {
        let url = profile.directory.appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        do { return try parse(Data(contentsOf: url), source: source) } catch {
          errors.append("\(profile.name)/\(name)：\(error.localizedDescription)")
          return []
        }
      }
      var seenPrimary: Set<String> = []
      let primary = ["Bookmarks", "AccountBookmarks"]
        .flatMap { read($0, source: .chromeBookmark) }
        .filter { seenPrimary.insert($0.url).inserted }
      let backup = read("Bookmarks.bak", source: .chromeBookmarkBackup)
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

  private func parse(_ data: Data, source: SiteSource) throws -> [SiteItem] {
    guard let document = try JSONSerialization.jsonObject(with: data) as? [String: Any],
      let roots = document["roots"] as? [String: Any]
    else { throw ScanError.invalidBookmarks }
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
    case invalidProfiles, invalidBookmarks

    var errorDescription: String? {
      switch self {
      case .invalidProfiles: return "Chrome Local State 缺少 profile.info_cache"
      case .invalidBookmarks: return "Chrome 书签文件缺少 roots"
      }
    }
  }
}
