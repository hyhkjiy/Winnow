import Darwin
import Foundation

@MainActor
final class WorkHookWatcher {
  private let directory: URL
  private let debounceInterval: TimeInterval
  private let onEvents: ([WorkHookEvent]) -> Void
  private var directorySource: DispatchSourceFileSystemObject?
  private var debounceWorkItem: DispatchWorkItem?
  private var active = false

  init(
    directory: URL,
    debounceInterval: TimeInterval = 0.15,
    onEvents: @escaping ([WorkHookEvent]) -> Void
  ) {
    self.directory = directory
    self.debounceInterval = debounceInterval
    self.onEvents = onEvents
  }

  func start() {
    guard !active else { return }
    active = true
    let fm = FileManager.default
    try? fm.createDirectory(
      at: directory, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
    drain()
    armDirectoryWatcher()
  }

  func stop() {
    active = false
    debounceWorkItem?.cancel()
    debounceWorkItem = nil
    directorySource?.cancel()
    directorySource = nil
  }

  func drain() {
    let events = WorkHookSpool.drain(from: directory)
    if !events.isEmpty {
      onEvents(events)
    }
  }

  private func armDirectoryWatcher() {
    directorySource?.cancel()
    directorySource = nil
    guard active else { return }

    let fd = Darwin.open(directory.path, O_EVTONLY)
    guard fd >= 0 else { return }

    let source = DispatchSource.makeFileSystemObjectSource(
      fileDescriptor: fd,
      eventMask: [.write, .rename, .delete, .revoke],
      queue: .main)
    source.setEventHandler { [weak self, weak source] in
      guard let self, self.active else { return }
      let flags = source?.data ?? []
      if flags.contains(.rename) || flags.contains(.delete) || flags.contains(.revoke) {
        self.armDirectoryWatcher()
      }
      self.scheduleDrain()
    }
    source.setCancelHandler {
      Darwin.close(fd)
    }
    directorySource = source
    source.resume()
  }

  private func scheduleDrain() {
    debounceWorkItem?.cancel()
    let work = DispatchWorkItem { [weak self] in
      guard let self, self.active else { return }
      self.debounceWorkItem = nil
      self.drain()
    }
    debounceWorkItem = work
    DispatchQueue.main.asyncAfter(deadline: .now() + debounceInterval, execute: work)
  }
}

@MainActor
final class WorkFileWatcher {
  struct Target {
    let source: WorkSource
    let files: [URL]
  }

  private struct FileSignature: Equatable {
    let exists: Bool
    let inode: UInt64
    let size: Int64
    let mtimeSec: Int
    let mtimeNsec: Int

    static func current(at url: URL) -> FileSignature {
      var st = Darwin.stat()
      guard stat(url.path, &st) == 0 else {
        return FileSignature(exists: false, inode: 0, size: 0, mtimeSec: 0, mtimeNsec: 0)
      }
      return FileSignature(
        exists: true,
        inode: UInt64(st.st_ino),
        size: st.st_size,
        mtimeSec: st.st_mtimespec.tv_sec,
        mtimeNsec: st.st_mtimespec.tv_nsec)
    }
  }

  private let targets: [Target]
  private let debounceInterval: TimeInterval
  private let onChange: (WorkSource) -> Void
  private var directorySources: [String: DispatchSourceFileSystemObject] = [:]
  private var fileSources: [String: DispatchSourceFileSystemObject] = [:]
  private var signatures: [String: FileSignature] = [:]
  private var debounceItems: [WorkSource: DispatchWorkItem] = [:]
  private var active = false

  init(
    targets: [Target],
    debounceInterval: TimeInterval = 1.0,
    onChange: @escaping (WorkSource) -> Void
  ) {
    self.targets = targets
    self.debounceInterval = debounceInterval
    self.onChange = onChange
  }

  func start() {
    guard !active else { return }
    active = true
    for target in targets {
      for file in target.files {
        signatures[file.path] = FileSignature.current(at: file)
      }
    }
    armAllDirectories()
    armAllFiles()
  }

  func stop() {
    active = false
    debounceItems.values.forEach { $0.cancel() }
    debounceItems.removeAll()
    directorySources.values.forEach { $0.cancel() }
    directorySources.removeAll()
    fileSources.values.forEach { $0.cancel() }
    fileSources.removeAll()
    signatures.removeAll()
  }

  private func armAllDirectories() {
    let uniqueDirectories = Set(targets.flatMap { $0.files.map { $0.deletingLastPathComponent().path } })
    for dirPath in uniqueDirectories {
      armDirectory(path: dirPath)
    }
  }

  private func armDirectory(path dirPath: String) {
    directorySources[dirPath]?.cancel()
    directorySources[dirPath] = nil
    guard active else { return }

    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: dirPath, isDirectory: &isDirectory),
      isDirectory.boolValue
    else { return }

    let fd = Darwin.open(dirPath, O_EVTONLY)
    guard fd >= 0 else { return }

    let source = DispatchSource.makeFileSystemObjectSource(
      fileDescriptor: fd,
      eventMask: [.write, .rename, .delete, .revoke],
      queue: .main)
    source.setEventHandler { [weak self, weak source] in
      guard let self, self.active else { return }
      let flags = source?.data ?? []
      if flags.contains(.rename) || flags.contains(.delete) || flags.contains(.revoke) {
        self.armDirectory(path: dirPath)
      }
      self.handleDirectoryChange(dirPath: dirPath)
    }
    source.setCancelHandler {
      Darwin.close(fd)
    }
    directorySources[dirPath] = source
    source.resume()
  }

  private func armAllFiles() {
    for target in targets {
      for file in target.files {
        armFile(url: file, workSource: target.source)
      }
    }
  }

  private func armFile(url: URL, workSource: WorkSource) {
    let path = url.path
    fileSources[path]?.cancel()
    fileSources[path] = nil
    guard active else { return }

    let fd = Darwin.open(path, O_EVTONLY)
    guard fd >= 0 else { return }

    let source = DispatchSource.makeFileSystemObjectSource(
      fileDescriptor: fd,
      eventMask: [.write, .extend, .attrib, .rename, .delete, .revoke],
      queue: .main)
    source.setEventHandler { [weak self, weak source] in
      guard let self, self.active else { return }
      let flags = source?.data ?? []
      if flags.contains(.rename) || flags.contains(.delete) || flags.contains(.revoke) {
        self.armFile(url: url, workSource: workSource)
      }
      self.checkTargetChange(for: workSource)
    }
    source.setCancelHandler {
      Darwin.close(fd)
    }
    fileSources[path] = source
    source.resume()
  }

  private func handleDirectoryChange(dirPath: String) {
    for target in targets {
      let matchesDir = target.files.contains { $0.deletingLastPathComponent().path == dirPath }
      guard matchesDir else { continue }
      for file in target.files where file.deletingLastPathComponent().path == dirPath {
        if fileSources[file.path] == nil && FileManager.default.fileExists(atPath: file.path) {
          armFile(url: file, workSource: target.source)
        }
      }
      checkTargetChange(for: target.source)
    }
  }

  private func checkTargetChange(for workSource: WorkSource) {
    guard let target = targets.first(where: { $0.source == workSource }) else { return }
    var changed = false
    for file in target.files {
      let current = FileSignature.current(at: file)
      if signatures[file.path] != current {
        signatures[file.path] = current
        changed = true
      }
      if current.exists && fileSources[file.path] == nil {
        armFile(url: file, workSource: workSource)
      } else if !current.exists && fileSources[file.path] != nil {
        fileSources[file.path]?.cancel()
        fileSources[file.path] = nil
      }
    }
    if changed {
      scheduleChange(for: workSource)
    }
  }

  private func scheduleChange(for workSource: WorkSource) {
    debounceItems[workSource]?.cancel()
    let work = DispatchWorkItem { [weak self] in
      guard let self, self.active else { return }
      self.debounceItems[workSource] = nil
      self.onChange(workSource)
    }
    debounceItems[workSource] = work
    DispatchQueue.main.asyncAfter(deadline: .now() + debounceInterval, execute: work)
  }
}
