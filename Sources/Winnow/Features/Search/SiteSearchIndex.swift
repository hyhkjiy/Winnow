import Foundation

struct RankedSite {
  let site: SiteItem
  let score: Int
}

enum SiteSearchIndex {
  static func ranked(
    _ sites: [SiteItem],
    query: String,
    usage: [String: SiteUsage],
    transliterationCache: WindowSearchTransliterationCache,
    now: Date = Date()
  ) -> [RankedSite] {
    let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
    let lowercaseQuery = trimmed.lowercased()
    return sites.compactMap { site in
      guard
        let score = score(
          site, query: trimmed, lowercaseQuery: lowercaseQuery, usage: usage[site.id],
          transliterationCache: transliterationCache, now: now)
      else { return nil }
      return RankedSite(site: site, score: score)
    }.sorted { lhs, rhs in
      if lhs.score != rhs.score { return lhs.score > rhs.score }
      let leftDate = usage[lhs.site.id]?.lastOpenedAt ?? .distantPast
      let rightDate = usage[rhs.site.id]?.lastOpenedAt ?? .distantPast
      if leftDate != rightDate { return leftDate > rightDate }
      return lhs.site.title.localizedCaseInsensitiveCompare(rhs.site.title) == .orderedAscending
    }
  }

  static func recent(
    _ sites: [SiteItem],
    usage: [String: SiteUsage],
    limit: Int,
    now: Date = Date()
  ) -> [SiteItem] {
    guard limit > 0 else { return [] }
    return
      sites
      .filter { usage[$0.id] != nil }
      .sorted { lhs, rhs in
        let left = usage[lhs.id] ?? SiteUsage()
        let right = usage[rhs.id] ?? SiteUsage()
        if left.lastOpenedAt != right.lastOpenedAt {
          return left.lastOpenedAt > right.lastOpenedAt
        }
        if left.openCount != right.openCount { return left.openCount > right.openCount }
        return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
      }
      .prefix(limit)
      .map { $0 }
  }

  private static func score(
    _ site: SiteItem,
    query: String,
    lowercaseQuery: String,
    usage: SiteUsage?,
    transliterationCache: WindowSearchTransliterationCache,
    now: Date
  ) -> Int? {
    var score = 0
    if query.isEmpty {
      score = 1
    } else {
      let title = site.title.lowercased()
      let host = URLNormalizer.host(site.url)?.lowercased() ?? ""
      if title == lowercaseQuery {
        score += 1_000
      } else if title.hasPrefix(lowercaseQuery) {
        score += 800
      } else if title.contains(lowercaseQuery) {
        score += 500
      } else if WindowFilter.matches(
        site.title, query: query, lowercaseQuery: lowercaseQuery,
        transliterationCache: transliterationCache)
      {
        score += 250
      }

      if host == lowercaseQuery {
        score += 700
      } else if host.hasPrefix(lowercaseQuery) {
        score += 600
      } else if host.contains(lowercaseQuery) {
        score += 400
      }
      if site.url.lowercased().contains(lowercaseQuery) {
        score += 300
      }
      if site.aliases.contains(where: { $0.localizedCaseInsensitiveContains(query) }) {
        score += 350
      }
      if site.keywords.contains(where: { $0.localizedCaseInsensitiveContains(query) }) {
        score += 200
      }
      if let group = site.group, group.localizedCaseInsensitiveContains(query) {
        score += 100
      }
      guard score > 0 else { return nil }
    }

    if let usage {
      score += min(100, usage.openCount * 5)
      let age = max(0, now.timeIntervalSince(usage.lastOpenedAt))
      if age < 86_400 {
        score += 40
      } else if age < 7 * 86_400 {
        score += 20
      } else if age < 30 * 86_400 {
        score += 8
      }
    }
    return score
  }
}

enum WebURLDetector {
  private static let domainPattern = try! NSRegularExpression(
    pattern:
      #"^[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?(?:\.[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?)+(?::[0-9]+)?(?:[/?#].*)?$"#
  )

  static func url(from raw: String) -> URL? {
    let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !value.isEmpty, !value.contains(where: \.isWhitespace) else { return nil }

    let lowercased = value.lowercased()
    if lowercased.hasPrefix("http://") || lowercased.hasPrefix("https://") {
      guard let url = URLNormalizer.normalizedURL(value),
        let scheme = url.scheme?.lowercased(),
        scheme == "http" || scheme == "https"
      else { return nil }
      return url
    }

    let range = NSRange(value.startIndex..<value.endIndex, in: value)
    guard domainPattern.firstMatch(in: value, range: range) != nil else { return nil }
    return URLNormalizer.normalizedURL("https://\(value)")
  }
}
