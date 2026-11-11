import Foundation

enum SiteSource: String, Codable, Sendable {
  case user, chromeBookmark, chromeBookmarkBackup
}

struct SiteItem: Codable, Identifiable, Equatable, Sendable {
  var id: String
  var title: String
  var url: String
  var aliases: [String]
  var group: String?
  var keywords: [String]
  var createdAt: Date
  var source: SiteSource

  init(
    id: String = UUID().uuidString, title: String, url: String, aliases: [String] = [],
    group: String? = nil, keywords: [String] = [], createdAt: Date = Date(),
    source: SiteSource = .user
  ) {
    self.id = id
    self.title = title
    self.url = url
    self.aliases = aliases
    self.group = group
    self.keywords = keywords
    self.createdAt = createdAt
    self.source = source
  }
}

struct SiteUsage: Codable, Equatable, Sendable {
  var openCount: Int
  var lastOpenedAt: Date

  init(openCount: Int = 1, lastOpenedAt: Date = Date()) {
    self.openCount = openCount
    self.lastOpenedAt = lastOpenedAt
  }
}

struct SiteCatalog: Codable, Equatable, Sendable {
  var version: Int
  var sites: [SiteItem]

  init(version: Int = 1, sites: [SiteItem] = []) {
    self.version = version
    self.sites = sites
  }
}

enum URLNormalizer {
  static func normalized(_ raw: String) -> String? {
    guard
      var components = URLComponents(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
      let scheme = components.scheme?.lowercased(), ["http", "https"].contains(scheme),
      let host = components.host?.lowercased(), !host.isEmpty
    else { return nil }
    components.scheme = scheme
    components.host = host
    if let fragment = components.fragment,
      !fragment.hasPrefix("/"), !fragment.hasPrefix("!")
    {
      components.fragment = nil
    }
    if (scheme == "http" && components.port == 80)
      || (scheme == "https" && components.port == 443)
    {
      components.port = nil
    }
    if components.path.isEmpty { components.path = "/" }
    return components.url?.absoluteString
  }

  static func normalizedURL(_ raw: String) -> URL? {
    normalized(raw).flatMap(URL.init(string:))
  }

  static func host(_ raw: String) -> String? {
    normalizedURL(raw)?.host
  }
}
