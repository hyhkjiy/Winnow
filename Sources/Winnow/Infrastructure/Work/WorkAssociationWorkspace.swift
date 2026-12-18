import Foundation

// Compare repository identity as well as exact workspace paths. A linked worktree's
// .git/commondir identifies its repository without running Git or changing either source.
enum WorkAssociationWorkspace {
  private struct CacheEntry<Value> {
    let value: Value
    let expiresAt: TimeInterval
  }

  private final class Cache: @unchecked Sendable {
    private let lock = NSLock()
    private let ttl: TimeInterval = 60
    private let maxEntries = 512
    private var localURLs: [String: CacheEntry<URL?>] = [:]
    private var gitDirectories: [String: CacheEntry<URL?>] = [:]

    func localURL(for key: String, compute: () -> URL?) -> URL? {
      let now = ProcessInfo.processInfo.systemUptime
      lock.lock()
      if let entry = localURLs[key], entry.expiresAt > now {
        let value = entry.value
        lock.unlock()
        return value
      }
      lock.unlock()

      let value = compute()
      let expiresAt = ProcessInfo.processInfo.systemUptime + ttl
      lock.lock()
      if localURLs.count >= maxEntries {
        localURLs = localURLs.filter { $0.value.expiresAt > expiresAt - ttl }
        if localURLs.count >= maxEntries {
          localURLs.removeAll(keepingCapacity: true)
        }
      }
      localURLs[key] = CacheEntry(value: value, expiresAt: expiresAt)
      lock.unlock()
      return value
    }

    func gitDirectory(for path: String, compute: () -> URL?) -> URL? {
      let now = ProcessInfo.processInfo.systemUptime
      lock.lock()
      if let entry = gitDirectories[path], entry.expiresAt > now {
        let value = entry.value
        lock.unlock()
        return value
      }
      lock.unlock()

      let value = compute()
      let expiresAt = ProcessInfo.processInfo.systemUptime + ttl
      lock.lock()
      if gitDirectories.count >= maxEntries {
        gitDirectories = gitDirectories.filter { $0.value.expiresAt > expiresAt - ttl }
        if gitDirectories.count >= maxEntries {
          gitDirectories.removeAll(keepingCapacity: true)
        }
      }
      gitDirectories[path] = CacheEntry(value: value, expiresAt: expiresAt)
      lock.unlock()
      return value
    }

    func clear() {
      lock.lock()
      localURLs.removeAll()
      gitDirectories.removeAll()
      lock.unlock()
    }
  }

  private static let cache = Cache()

  static func clearCache() {
    cache.clear()
  }

  static func localURL(_ value: String) -> URL? {
    cache.localURL(for: value) {
      let url: URL
      if value.hasPrefix("/") {
        url = URL(fileURLWithPath: value)
      } else if let file = URL(string: value), file.isFileURL,
        file.host == nil || file.host == "" || file.host == "localhost"
      {
        url = file
      } else {
        return nil
      }
      return url.standardizedFileURL.resolvingSymlinksInPath()
    }
  }

  static func repositoryRoot(for value: String) -> URL? {
    guard let url = localURL(value) else { return nil }
    return repositoryRoot(forResolved: url)
  }

  static func repositoryRoot(for url: URL) -> URL {
    let standardized = url.standardizedFileURL.resolvingSymlinksInPath()
    return repositoryRoot(forResolved: standardized)
  }

  private static func repositoryRoot(forResolved standardized: URL) -> URL {
    if let git = gitDirectory(standardized) {
      return git.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath()
    }
    return standardized
  }

  static func matches(task: WorkItem, session: WorkItem) -> Bool {
    let expected = task.workspaces.compactMap(localURL)
    let actual = session.workspaces.compactMap(localURL)
    return expected.contains { root in
      actual.contains { candidate in
        if root == candidate { return true }
        guard let common = gitDirectory(root), let other = gitDirectory(candidate) else {
          return false
        }
        return common == other
      }
    }
  }

  private static func resolve(_ path: String, relativeTo directory: URL) -> URL {
    (path.hasPrefix("/") ? URL(fileURLWithPath: path) : directory.appendingPathComponent(path))
      .standardizedFileURL.resolvingSymlinksInPath()
  }

  private static func gitDirectory(_ directory: URL) -> URL? {
    cache.gitDirectory(for: directory.path) {
      uncachedGitDirectory(directory)
    }
  }

  private static func uncachedGitDirectory(_ directory: URL) -> URL? {
    var current = directory
    while current.path != "/" {
      let marker = current.appendingPathComponent(".git")
      var isDirectory: ObjCBool = false
      if FileManager.default.fileExists(atPath: marker.path, isDirectory: &isDirectory) {
        let git: URL
        if isDirectory.boolValue {
          git = marker
        } else {
          guard let line = try? String(contentsOf: marker, encoding: .utf8),
            line.hasPrefix("gitdir: ")
          else { return nil }
          let path = String(line.dropFirst(8)).trimmingCharacters(in: .whitespacesAndNewlines)
          guard !path.isEmpty else { return nil }
          git = resolve(path, relativeTo: current)
        }
        if let common = try? String(
          contentsOf: git.appendingPathComponent("commondir"), encoding: .utf8)
        {
          let path = common.trimmingCharacters(in: .whitespacesAndNewlines)
          guard !path.isEmpty else { return nil }
          return resolve(path, relativeTo: git)
        }
        return git.standardizedFileURL.resolvingSymlinksInPath()
      }
      current.deleteLastPathComponent()
    }
    return nil
  }
}
