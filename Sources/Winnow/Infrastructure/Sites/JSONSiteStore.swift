import Darwin
import Foundation

enum SiteCatalogLoadSource: Equatable {
  case primary, backup, missing
}

struct SiteCatalogLoadResult {
  let catalog: SiteCatalog
  let source: SiteCatalogLoadSource
  let warning: String?
  let failed: Bool
}

struct SiteUsageLoadResult {
  let usages: [String: SiteUsage]
  let source: SiteCatalogLoadSource
  let warning: String?
  let failed: Bool
}

final class JSONSiteStore {
  let catalogURL: URL
  let usageURL: URL

  private struct UsageDocument: Codable {
    var version = 1
    var usages: [String: SiteUsage]
  }

  init(catalogURL: URL, usageURL: URL) {
    self.catalogURL = catalogURL
    self.usageURL = usageURL
  }

  func loadCatalog() -> SiteCatalogLoadResult {
    let result = load(SiteCatalog.self, from: catalogURL, empty: SiteCatalog())
    return SiteCatalogLoadResult(
      catalog: result.0, source: result.1, warning: result.2, failed: result.3)
  }

  func loadUsage() -> SiteUsageLoadResult {
    let result = load(UsageDocument.self, from: usageURL, empty: UsageDocument(usages: [:]))
    return SiteUsageLoadResult(
      usages: result.0.usages, source: result.1, warning: result.2, failed: result.3)
  }

  func saveCatalog(_ catalog: SiteCatalog) throws {
    try save(catalog, to: catalogURL)
  }

  func saveUsage(_ usages: [String: SiteUsage]) throws {
    try save(UsageDocument(usages: usages), to: usageURL)
  }

  private func load<T: Decodable>(
    _ type: T.Type, from url: URL, empty: T
  ) -> (T, SiteCatalogLoadSource, String?, Bool) {
    let backupURL = url.appendingPathExtension("bak")
    let manager = FileManager.default
    guard manager.fileExists(atPath: url.path) || manager.fileExists(atPath: backupURL.path)
    else { return (empty, .missing, nil, false) }
    do {
      return (try JSONDecoder().decode(type, from: Data(contentsOf: url)), .primary, nil, false)
    } catch {
      let primaryError = error.localizedDescription
      do {
        let value = try JSONDecoder().decode(type, from: Data(contentsOf: backupURL))
        return (value, .backup, "无法读取 \(url.lastPathComponent)，已读取备份：\(primaryError)", false)
      } catch {
        return (
          empty, .missing,
          "无法读取 \(url.lastPathComponent) 及其备份：\(primaryError)；\(error.localizedDescription)", true
        )
      }
    }
  }

  private func save<T: Codable>(_ value: T, to url: URL) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    let data = try encoder.encode(value)
    let manager = FileManager.default
    let directory = url.deletingLastPathComponent()
    try manager.createDirectory(at: directory, withIntermediateDirectories: true)
    let temporaryURL = directory.appendingPathComponent(
      ".\(url.lastPathComponent).\(UUID().uuidString).tmp")
    defer { try? manager.removeItem(at: temporaryURL) }
    try data.write(to: temporaryURL)
    let handle = try FileHandle(forWritingTo: temporaryURL)
    defer { try? handle.close() }
    try handle.synchronize()
    let existingIsReadable =
      manager.fileExists(atPath: url.path)
      && (try? JSONDecoder().decode(T.self, from: Data(contentsOf: url))) != nil
    if existingIsReadable {
      let backupURL = url.appendingPathExtension("bak")
      let backupTemporaryURL = directory.appendingPathComponent(".\(UUID().uuidString).bak.tmp")
      defer { try? manager.removeItem(at: backupTemporaryURL) }
      try manager.copyItem(at: url, to: backupTemporaryURL)
      try renameFile(from: backupTemporaryURL, to: backupURL)
    }
    try renameFile(from: temporaryURL, to: url)
  }

  private func renameFile(from source: URL, to destination: URL) throws {
    guard Darwin.rename(source.path, destination.path) == 0 else {
      throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
    }
  }
}
