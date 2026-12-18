import AppKit
import Foundation

enum WorkTerminalFocusResult: Equatable, Sendable {
  case focused(String)
  case appFallback(String)
  case failed(String)
}

enum WorkTerminalNavigator {
  private struct TerminalTarget {
    let bundleID: String
    let name: String
  }

  static func focus(_ hint: WorkHookTerminalHint) async -> WorkTerminalFocusResult {
    let clientTTY = await switchTmuxIfNeeded(hint.tmuxPane)
    guard let target = resolveTerminalTarget(hint: hint) else {
      return .failed("无法识别对应的终端应用。")
    }

    let candidateTTYs = [clientTTY, hint.tty].compactMap { $0 }
    let runningApps = NSRunningApplication.runningApplications(withBundleIdentifier: target.bundleID)
    let isRunning = !runningApps.isEmpty

    if isRunning {
      if target.bundleID == "com.googlecode.iterm2" {
        let sessionUUID = normalizedITermSessionUUID(hint.itermSessionID) ?? ""
        for tty in candidateTTYs + [""] {
          if sessionUUID.isEmpty && tty.isEmpty { continue }
          if await runITermFocusScript(sessionUUID: sessionUUID, tty: tty) {
            return .focused(target.name)
          }
          if !sessionUUID.isEmpty && tty.isEmpty { break }
        }
      } else if target.bundleID == "com.apple.Terminal" {
        for tty in candidateTTYs where !tty.isEmpty {
          if await runTerminalFocusScript(tty: tty) {
            return .focused(target.name)
          }
        }
      }

      if let app = runningApps.first, app.activate() {
        return clientTTY != nil && target.bundleID != "com.googlecode.iterm2"
          && target.bundleID != "com.apple.Terminal"
          ? .focused(target.name)
          : .appFallback(target.name)
      }
    }

    if let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: target.bundleID) {
      do {
        _ = try await NSWorkspace.shared.openApplication(at: appURL, configuration: .init())
        return .appFallback(target.name)
      } catch {
        return .failed(error.localizedDescription)
      }
    }

    return .failed("未找到终端应用 \(target.name)。")
  }

  private static func resolveTerminalTarget(hint: WorkHookTerminalHint) -> TerminalTarget? {
    if let raw = hint.termProgram?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
      !raw.isEmpty
    {
      switch raw {
      case "iterm.app", "iterm2", "iterm":
        return TerminalTarget(bundleID: "com.googlecode.iterm2", name: "iTerm2")
      case "apple_terminal", "terminal", "terminal.app":
        return TerminalTarget(bundleID: "com.apple.Terminal", name: "终端")
      case "ghostty":
        return TerminalTarget(bundleID: "com.mitchellh.ghostty", name: "Ghostty")
      case "wezterm":
        return TerminalTarget(bundleID: "com.github.wez.wezterm", name: "WezTerm")
      case "warpterminal", "warp":
        return TerminalTarget(bundleID: "dev.warp.Warp-Stable", name: "Warp")
      case "vscode":
        return TerminalTarget(bundleID: "com.microsoft.VSCode", name: "VS Code")
      default:
        break
      }
    }

    if hint.itermSessionID != nil {
      return TerminalTarget(bundleID: "com.googlecode.iterm2", name: "iTerm2")
    }
    if hint.termSessionID != nil {
      return TerminalTarget(bundleID: "com.apple.Terminal", name: "终端")
    }
    if hint.tty != nil || hint.tmuxPane != nil {
      if !NSRunningApplication.runningApplications(withBundleIdentifier: "com.googlecode.iterm2")
        .isEmpty
      {
        return TerminalTarget(bundleID: "com.googlecode.iterm2", name: "iTerm2")
      }
      if !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Terminal")
        .isEmpty
      {
        return TerminalTarget(bundleID: "com.apple.Terminal", name: "终端")
      }
      if NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.googlecode.iterm2") != nil {
        return TerminalTarget(bundleID: "com.googlecode.iterm2", name: "iTerm2")
      }
      if NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") != nil {
        return TerminalTarget(bundleID: "com.apple.Terminal", name: "终端")
      }
    }
    return nil
  }

  private static func normalizedITermSessionUUID(_ raw: String?) -> String? {
    guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty
    else { return nil }
    if let colon = trimmed.firstIndex(of: ":") {
      let suffix = String(trimmed[trimmed.index(after: colon)...])
      return suffix.isEmpty ? nil : suffix
    }
    return trimmed
  }

  private static func switchTmuxIfNeeded(_ rawPane: String?) async -> String? {
    guard let pane = rawPane?.trimmingCharacters(in: .whitespacesAndNewlines),
      pane.hasPrefix("%"),
      pane.count > 1,
      pane.dropFirst().allSatisfy({ $0.isASCII && $0.isNumber }),
      let tmuxPath = findTmuxExecutable()
    else { return nil }

    return await Task.detached(priority: .userInitiated) {
      _ = runProcess(executable: tmuxPath, arguments: ["select-window", "-t", pane], timeout: 1.5)
      _ = runProcess(executable: tmuxPath, arguments: ["select-pane", "-t", pane], timeout: 1.5)
      guard
        let output = runProcess(
          executable: tmuxPath,
          arguments: ["display-message", "-p", "-t", pane, "#{client_tty}"],
          timeout: 1.5)
      else { return nil }
      return WorkHookTerminalHint.normalizedTTY(output)
    }.value
  }

  private static func findTmuxExecutable() -> String? {
    let fm = FileManager.default
    let candidates = ["/opt/homebrew/bin/tmux", "/usr/local/bin/tmux", "/usr/bin/tmux"]
    for path in candidates where fm.isExecutableFile(atPath: path) {
      return path
    }
    if let pathEnv = ProcessInfo.processInfo.environment["PATH"] {
      for dir in pathEnv.split(separator: ":") {
        let candidate = URL(fileURLWithPath: String(dir)).appendingPathComponent("tmux").path
        if fm.isExecutableFile(atPath: candidate) { return candidate }
      }
    }
    return nil
  }

  private static func runITermFocusScript(sessionUUID: String, tty: String) async -> Bool {
    let script = #"""
    on run argv
      set targetID to item 1 of argv
      set targetTTY to item 2 of argv
      tell application id "com.googlecode.iterm2"
        repeat with w in windows
          repeat with t in tabs of w
            repeat with s in sessions of t
              set matched to false
              if targetID is not "" then
                try
                  if (unique ID of s as text) is targetID then set matched to true
                end try
              end if
              if not matched and targetTTY is not "" then
                try
                  if (tty of s as text) is targetTTY then set matched to true
                end try
              end if
              if matched then
                select w
                select t
                select s
                activate
                return "matched"
              end if
            end repeat
          end repeat
        end repeat
      end tell
      return "unmatched"
    end run
    """#
    return await runAppleScript(script, arguments: [sessionUUID, tty]) == "matched"
  }

  private static func runTerminalFocusScript(tty: String) async -> Bool {
    let script = #"""
    on run argv
      set targetTTY to item 1 of argv
      if targetTTY is "" then return "unmatched"
      tell application id "com.apple.Terminal"
        repeat with w in windows
          repeat with t in tabs of w
            try
              if (tty of t as text) is targetTTY then
                set selected of t to true
                set index of w to 1
                activate
                return "matched"
              end if
            end try
          end repeat
        end repeat
      end tell
      return "unmatched"
    end run
    """#
    return await runAppleScript(script, arguments: [tty]) == "matched"
  }

  private static func runAppleScript(_ script: String, arguments: [String]) async -> String? {
    await Task.detached(priority: .userInitiated) {
      runProcess(
        executable: "/usr/bin/osascript",
        arguments: ["-e", script] + arguments,
        timeout: 2.0)
    }.value
  }

  private static func runProcess(
    executable: String,
    arguments: [String],
    timeout: TimeInterval
  ) -> String? {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    let stdout = Pipe()
    process.standardOutput = stdout
    process.standardError = FileHandle.nullDevice

    let finished = DispatchSemaphore(value: 0)
    process.terminationHandler = { _ in finished.signal() }
    do {
      try process.run()
    } catch {
      return nil
    }

    if finished.wait(timeout: .now() + timeout) == .timedOut {
      process.terminate()
      return nil
    }
    guard process.terminationStatus == 0 else { return nil }
    let data = stdout.fileHandleForReading.readDataToEndOfFile()
    return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
  }
}
