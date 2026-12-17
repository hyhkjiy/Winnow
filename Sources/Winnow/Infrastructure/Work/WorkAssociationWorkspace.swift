import Foundation

// Compare repository identity as well as exact workspace paths. A linked worktree's
// .git/commondir identifies its repository without running Git or changing either source.
enum WorkAssociationWorkspace {
  static func localURL(_ value: String) -> URL? {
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

  static func repositoryRoot(for value: String) -> URL? {
    guard let url = localURL(value) else { return nil }
    return repositoryRoot(for: url)
  }

  static func repositoryRoot(for url: URL) -> URL {
    let standardized = url.standardizedFileURL.resolvingSymlinksInPath()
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
