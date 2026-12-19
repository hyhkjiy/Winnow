import Darwin
import Foundation

enum HookInstallState: Equatable, Sendable {
  case notInstalled
  case installed
  case needsUpdate
  case externalConflict
  case invalidConfig
}

typealias OpenCodeHookState = HookInstallState

enum HookIntegration: String, CaseIterable, Sendable, Identifiable {
  case openCode
  case codex
  case claudeCode
  case geminiCLI

  var id: String { rawValue }

  var displayName: String {
    switch self {
    case .openCode: "OpenCode"
    case .codex: "Codex (Desktop / CLI)"
    case .claudeCode: "Claude Code"
    case .geminiCLI: "Gemini CLI"
    }
  }

  var workSource: WorkSource {
    switch self {
    case .openCode: .openCode
    case .codex: .codex
    case .claudeCode: .claudeCode
    case .geminiCLI: .geminiCLI
    }
  }

  var isSharedConfig: Bool {
    self != .openCode
  }

  func configURL(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
    switch self {
    case .openCode:
      home.appendingPathComponent(".config/opencode/plugins/winnow.ts")
    case .codex:
      home.appendingPathComponent(".codex/hooks.json")
    case .claudeCode:
      home.appendingPathComponent(".claude/settings.json")
    case .geminiCLI:
      home.appendingPathComponent(".gemini/settings.json")
    }
  }

  func backupURL(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
    URL(fileURLWithPath: configURL(home: home).path + ".winnow.bak")
  }
}

enum HookInstallError: LocalizedError, Equatable {
  case missingExecutable
  case unmanagedPluginExists
  case invalidConfigFormat(String)
  case ioFailed(String)

  var errorDescription: String? {
    switch self {
    case .missingExecutable:
      "找不到 Winnow 可执行文件，无法创建 Hook 入口软链。"
    case .unmanagedPluginExists:
      "检测到非 Winnow 管理的 winnow.ts 文件，为避免覆盖现有配置，已停止操作。"
    case .invalidConfigFormat(let detail):
      "配置文件格式异常（\(detail)），为避免损坏现有配置，已停止操作。"
    case .ioFailed(let message):
      "写入或清理配置文件失败：\(message)"
    }
  }
}

enum WorkHookInstaller {
  static let managedMarker = "// winnow-managed-opencode-plugin"
  private static let managedCommandBinMarker = "Library/Application Support/Winnow/bin/winnow-hook"
  private static let managedCommandFlagMarker = "--ingest-hook"

  private struct HookEventSpec {
    let event: String
    let matcher: String?
    let timeout: Int
    let name: String?
  }

  static let openCodePluginSource = #"""
// winnow-managed-opencode-plugin
import { spawn } from "node:child_process"
import { existsSync } from "node:fs"
import { homedir } from "node:os"
import { join } from "node:path"

function resolveHookBinary(): string | null {
  const candidates = [
    process.env.WINNOW_HOOK_BIN,
    join(homedir(), "Library/Application Support/Winnow/bin/winnow-hook"),
    "/Applications/Winnow.app/Contents/MacOS/Winnow",
  ]
  for (const candidate of candidates) {
    if (candidate && existsSync(candidate)) {
      return candidate
    }
  }
  return null
}

function emit(eventName: string, payload: Record<string, unknown>): void {
  try {
    if (typeof payload.sessionID !== "string" || !payload.sessionID.trim()) {
      return
    }
    const bin = resolveHookBinary()
    if (!bin) return

    const child = spawn(
      bin,
      ["--ingest-hook", "--source", "opencode", "--event", eventName],
      { stdio: ["pipe", "ignore", "ignore"] },
    )
    child.on("error", () => {})
    if (child.stdin) {
      child.stdin.on("error", () => {})
      child.stdin.end(JSON.stringify(payload))
    }
    child.unref()
  } catch {
    // Fail-open: never interfere with OpenCode execution.
  }
}

export const WinnowPlugin = async () => {
  return {
    "chat.message": async (input: { sessionID?: string } | undefined) => {
      if (input?.sessionID) {
        emit("chat.message", { sessionID: input.sessionID })
      }
    },
    event: async ({
      event,
    }: {
      event?: { type?: string; properties?: Record<string, any> }
    }) => {
      const type = event?.type
      const props = event?.properties
      if (!type || !props) return

      switch (type) {
        case "permission.asked":
          emit(type, {
            sessionID: props.sessionID,
            id: props.id,
            permission: props.permission,
          })
          break
        case "permission.replied":
          emit(type, {
            sessionID: props.sessionID,
            requestID: props.requestID,
          })
          break
        case "question.asked":
          emit(type, {
            sessionID: props.sessionID,
            id: props.id,
            header: Array.isArray(props.questions)
              ? props.questions[0]?.header
              : undefined,
          })
          break
        case "question.replied":
        case "question.rejected":
          emit(type, {
            sessionID: props.sessionID,
            requestID: props.requestID,
          })
          break
        case "session.status":
          if (props.status?.type === "busy") {
            emit(type, {
              sessionID: props.sessionID,
              statusType: "busy",
            })
          }
          break
        case "session.idle":
          emit(type, {
            sessionID: props.sessionID,
          })
          break
        case "session.error":
          emit(type, {
            sessionID: props.sessionID,
            errorName: props.error?.name,
          })
          break
      }
    },
  }
}

"""#

  static func openCodePluginURL(
    home: URL = FileManager.default.homeDirectoryForCurrentUser
  ) -> URL {
    HookIntegration.openCode.configURL(home: home)
  }

  static func hookLinkURL(
    home: URL = FileManager.default.homeDirectoryForCurrentUser
  ) -> URL {
    home.appendingPathComponent("Library/Application Support/Winnow/bin/winnow-hook")
  }

  static func antigravityDatabaseURL(
    home: URL = FileManager.default.homeDirectoryForCurrentUser
  ) -> URL {
    home.appendingPathComponent(".gemini/antigravity/conversation_summaries.db")
  }

  static func state(
    for integration: HookIntegration,
    home: URL,
    executableURL: URL
  ) -> HookInstallState {
    if integration == .openCode {
      return openCodeState(home: home, executableURL: executableURL)
    }
    return sharedConfigState(for: integration, home: home, executableURL: executableURL)
  }

  static func openCodeState(home: URL, executableURL: URL) -> HookInstallState {
    let pluginURL = openCodePluginURL(home: home)
    guard pathExistsOrSymlink(pluginURL) else {
      return .notInstalled
    }
    guard let contents = try? String(contentsOf: pluginURL, encoding: .utf8),
      isManagedPlugin(contents)
    else {
      return .externalConflict
    }

    if contents == openCodePluginSource,
      isHookLinkCurrent(home: home, executableURL: executableURL)
    {
      return .installed
    }
    return .needsUpdate
  }

  static func isAntigravityDetected(
    home: URL = FileManager.default.homeDirectoryForCurrentUser
  ) -> Bool {
    FileManager.default.fileExists(atPath: antigravityDatabaseURL(home: home).path)
  }

  static func isCLIDetected(
    for integration: HookIntegration,
    home: URL = FileManager.default.homeDirectoryForCurrentUser,
    environment: [String: String] = ProcessInfo.processInfo.environment
  ) -> Bool {
    switch integration {
    case .openCode:
      return hasCommand("opencode", home: home, environment: environment)
        || FileManager.default.fileExists(
          atPath: home.appendingPathComponent(".local/share/opencode/opencode.db").path)
    case .codex:
      return hasCommand("codex", home: home, environment: environment)
        || FileManager.default.fileExists(
          atPath: home.appendingPathComponent(".codex/state_5.sqlite").path)
    case .claudeCode:
      return hasCommand("claude", home: home, environment: environment)
    case .geminiCLI:
      return hasCommand("gemini", home: home, environment: environment)
    }
  }

  static func manualInstallCommand(executableURL: URL) -> String {
    manualInstallCommand(for: .openCode, executableURL: executableURL)
  }

  static func manualInstallCommand(
    for integration: HookIntegration,
    executableURL: URL
  ) -> String {
    let quotedExe = shellQuoted(executableURL.resolvingSymlinksInPath().path)
    let linkSetup = """
      mkdir -p -m 700 "$HOME/Library/Application Support/Winnow/bin"
      ln -sf \(quotedExe) "$HOME/Library/Application Support/Winnow/bin/winnow-hook"
      """
    if integration == .openCode {
      return """
        mkdir -p -m 700 "$HOME/Library/Application Support/Winnow/bin" "$HOME/.config/opencode/plugins"
        ln -sf \(quotedExe) "$HOME/Library/Application Support/Winnow/bin/winnow-hook"
        cp Scripts/opencode-plugin/winnow.ts "$HOME/.config/opencode/plugins/winnow.ts"
        """
    }
    let hooksDict = Dictionary(
      uniqueKeysWithValues: specs(for: integration).map { spec in
        (spec.event, [expectedMatcherGroup(for: spec, integration: integration)])
      })
    let snippetData = try? JSONSerialization.data(
      withJSONObject: ["hooks": hooksDict],
      options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    let snippet = snippetData.map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    let targetPath =
      switch integration {
      case .codex: "~/.codex/hooks.json"
      case .claudeCode: "~/.claude/settings.json"
      case .geminiCLI: "~/.gemini/settings.json"
      case .openCode: "~/.config/opencode/plugins/winnow.ts"
      }
    return """
      \(linkSetup)
      # 将以下 hooks 条目合并写入 \(targetPath)：
      \(snippet)
      """
  }

  static func install(
    _ integration: HookIntegration,
    home: URL,
    executableURL: URL
  ) throws {
    if integration == .openCode {
      try installOpenCode(home: home, executableURL: executableURL)
      return
    }
    try installSharedConfig(integration, home: home, executableURL: executableURL)
  }

  static func uninstall(_ integration: HookIntegration, home: URL) throws {
    if integration == .openCode {
      try uninstallOpenCode(home: home)
      return
    }
    try uninstallSharedConfig(integration, home: home)
  }

  static func installOpenCode(home: URL, executableURL: URL) throws {
    let fm = FileManager.default
    guard fm.fileExists(atPath: executableURL.path) else {
      throw HookInstallError.missingExecutable
    }
    if openCodeState(home: home, executableURL: executableURL) == .externalConflict {
      throw HookInstallError.unmanagedPluginExists
    }

    let pluginURL = openCodePluginURL(home: home)
    do {
      try fm.createDirectory(
        at: pluginURL.deletingLastPathComponent(),
        withIntermediateDirectories: true)
      guard let data = openCodePluginSource.data(using: .utf8) else {
        throw HookInstallError.ioFailed("无法编码插件脚本")
      }
      try data.write(to: pluginURL, options: .atomic)
      try ensureHookLink(home: home, executableURL: executableURL)
    } catch let error as HookInstallError {
      throw error
    } catch {
      throw HookInstallError.ioFailed(error.localizedDescription)
    }
  }

  static func uninstallOpenCode(home: URL) throws {
    let fm = FileManager.default
    let pluginURL = openCodePluginURL(home: home)
    if pathExistsOrSymlink(pluginURL) {
      guard let contents = try? String(contentsOf: pluginURL, encoding: .utf8),
        isManagedPlugin(contents)
      else {
        throw HookInstallError.unmanagedPluginExists
      }
      do {
        try fm.removeItem(at: pluginURL)
      } catch {
        throw HookInstallError.ioFailed(error.localizedDescription)
      }
    }

    try removeHookLinkIfUnused(home: home)
  }

  private static func sharedConfigState(
    for integration: HookIntegration,
    home: URL,
    executableURL: URL
  ) -> HookInstallState {
    let url = integration.configURL(home: home)
    guard pathExistsOrSymlink(url) else {
      return .notInstalled
    }
    guard let data = try? Data(contentsOf: url) else {
      return .invalidConfig
    }
    if data.isEmpty {
      return .notInstalled
    }
    guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
      return .invalidConfig
    }
    guard let rawHooks = root["hooks"] else {
      return .notInstalled
    }
    guard let hooks = rawHooks as? [String: Any] else {
      return .invalidConfig
    }

    var hasAnyManaged = false
    for (_, value) in hooks {
      guard let groups = value as? [[String: Any]] else { continue }
      for group in groups {
        if let hookEntries = group["hooks"] as? [[String: Any]],
          hookEntries.contains(where: isManagedHookObject)
        {
          hasAnyManaged = true
        }
      }
    }
    guard hasAnyManaged else { return .notInstalled }

    let expectedSpecs = specs(for: integration)
    let expectedByEvent = Dictionary(uniqueKeysWithValues: expectedSpecs.map { ($0.event, $0) })

    for (event, value) in hooks {
      guard let groups = value as? [[String: Any]] else { return .needsUpdate }
      let managedGroups = groups.filter { group in
        (group["hooks"] as? [[String: Any]])?.contains(where: isManagedHookObject) == true
      }
      if expectedByEvent[event] == nil, !managedGroups.isEmpty {
        return .needsUpdate
      }
    }

    for spec in expectedSpecs {
      guard let groups = hooks[spec.event] as? [[String: Any]] else {
        return .needsUpdate
      }
      let expectedGroup = expectedMatcherGroup(for: spec, integration: integration)
      let matchingManagedGroups = groups.filter { group in
        (group["hooks"] as? [[String: Any]])?.contains(where: isManagedHookObject) == true
      }
      guard matchingManagedGroups.count == 1,
        let existingGroup = matchingManagedGroups.first,
        NSDictionary(dictionary: existingGroup).isEqual(to: expectedGroup)
      else {
        return .needsUpdate
      }
    }

    return isHookLinkCurrent(home: home, executableURL: executableURL) ? .installed : .needsUpdate
  }

  private static func installSharedConfig(
    _ integration: HookIntegration,
    home: URL,
    executableURL: URL
  ) throws {
    let fm = FileManager.default
    guard fm.fileExists(atPath: executableURL.path) else {
      throw HookInstallError.missingExecutable
    }

    let configURL = integration.configURL(home: home)
    let backupURL = integration.backupURL(home: home)
    var root: [String: Any] = [:]
    var existed = false
    var originalData: Data?

    if pathExistsOrSymlink(configURL) {
      existed = true
      guard let data = try? Data(contentsOf: configURL) else {
        throw HookInstallError.ioFailed("无法读取现有配置文件")
      }
      originalData = data
      if !data.isEmpty {
        guard let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
          throw HookInstallError.invalidConfigFormat("\(configURL.lastPathComponent) 顶层不是 JSON 对象")
        }
        root = parsed
      }
    }

    var hooks: [String: Any] = [:]
    if let rawHooks = root["hooks"] {
      guard let parsedHooks = rawHooks as? [String: Any] else {
        throw HookInstallError.invalidConfigFormat("hooks 字段不是 JSON 对象")
      }
      hooks = parsedHooks
    }

    for (event, value) in hooks {
      guard let groups = value as? [[String: Any]] else {
        throw HookInstallError.invalidConfigFormat("hooks.\(event) 不是数组")
      }
      let cleaned = stripManagedEntries(from: groups)
      if cleaned.isEmpty {
        hooks.removeValue(forKey: event)
      } else {
        hooks[event] = cleaned
      }
    }

    for spec in specs(for: integration) {
      var groups = hooks[spec.event] as? [[String: Any]] ?? []
      groups.append(expectedMatcherGroup(for: spec, integration: integration))
      hooks[spec.event] = groups
    }
    root["hooks"] = hooks

    do {
      try fm.createDirectory(
        at: configURL.deletingLastPathComponent(),
        withIntermediateDirectories: true)
      if existed, let originalData {
        try originalData.write(to: backupURL, options: .atomic)
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: backupURL.path)
      }
      try writeJSONObject(root, to: configURL)
      try ensureHookLink(home: home, executableURL: executableURL)
    } catch let error as HookInstallError {
      throw error
    } catch {
      throw HookInstallError.ioFailed(error.localizedDescription)
    }
  }

  private static func uninstallSharedConfig(
    _ integration: HookIntegration,
    home: URL
  ) throws {
    let fm = FileManager.default
    let configURL = integration.configURL(home: home)
    let backupURL = integration.backupURL(home: home)

    if pathExistsOrSymlink(configURL) {
      guard let data = try? Data(contentsOf: configURL) else {
        throw HookInstallError.ioFailed("无法读取现有配置文件")
      }
      if !data.isEmpty {
        guard var root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
          throw HookInstallError.invalidConfigFormat("\(configURL.lastPathComponent) 顶层不是 JSON 对象")
        }
        if let rawHooks = root["hooks"] {
          guard var hooks = rawHooks as? [String: Any] else {
            throw HookInstallError.invalidConfigFormat("hooks 字段不是 JSON 对象")
          }
          do {
            try data.write(to: backupURL, options: .atomic)
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: backupURL.path)

            for (event, value) in hooks {
              guard let groups = value as? [[String: Any]] else {
                throw HookInstallError.invalidConfigFormat("hooks.\(event) 不是数组")
              }
              let cleaned = stripManagedEntries(from: groups)
              if cleaned.isEmpty {
                hooks.removeValue(forKey: event)
              } else {
                hooks[event] = cleaned
              }
            }

            if hooks.isEmpty {
              root.removeValue(forKey: "hooks")
            } else {
              root["hooks"] = hooks
            }

            if root.isEmpty && integration == .codex {
              try fm.removeItem(at: configURL)
            } else {
              try writeJSONObject(root, to: configURL)
            }
          } catch let error as HookInstallError {
            throw error
          } catch {
            throw HookInstallError.ioFailed(error.localizedDescription)
          }
        }
      }
    }

    try removeHookLinkIfUnused(home: home)
  }

  private static func specs(for integration: HookIntegration) -> [HookEventSpec] {
    switch integration {
    case .openCode:
      return []
    case .codex:
      return [
        HookEventSpec(event: "PermissionRequest", matcher: ".*", timeout: 5, name: nil),
        HookEventSpec(event: "PostToolUse", matcher: ".*", timeout: 5, name: nil),
        HookEventSpec(event: "UserPromptSubmit", matcher: nil, timeout: 5, name: nil),
        HookEventSpec(event: "Stop", matcher: nil, timeout: 5, name: nil),
        HookEventSpec(event: "Interrupt", matcher: nil, timeout: 5, name: nil),
        HookEventSpec(event: "SessionEnd", matcher: nil, timeout: 5, name: nil),
      ]
    case .claudeCode:
      return [
        HookEventSpec(event: "PermissionRequest", matcher: "*", timeout: 5, name: nil),
        HookEventSpec(event: "PostToolUse", matcher: "*", timeout: 5, name: nil),
        HookEventSpec(event: "PostToolUseFailure", matcher: "*", timeout: 5, name: nil),
        HookEventSpec(
          event: "Notification",
          matcher: "permission_prompt|idle_prompt|elicitation_dialog",
          timeout: 5,
          name: nil),
        HookEventSpec(event: "Elicitation", matcher: nil, timeout: 5, name: nil),
        HookEventSpec(event: "ElicitationResult", matcher: nil, timeout: 5, name: nil),
        HookEventSpec(event: "UserPromptSubmit", matcher: nil, timeout: 5, name: nil),
        HookEventSpec(event: "Stop", matcher: nil, timeout: 5, name: nil),
        HookEventSpec(event: "StopFailure", matcher: nil, timeout: 5, name: nil),
        HookEventSpec(event: "SessionEnd", matcher: nil, timeout: 5, name: nil),
      ]
    case .geminiCLI:
      return [
        HookEventSpec(
          event: "BeforeAgent", matcher: nil, timeout: 5000, name: "winnow-beforeagent"),
        HookEventSpec(
          event: "AfterAgent", matcher: nil, timeout: 5000, name: "winnow-afteragent"),
        HookEventSpec(
          event: "BeforeTool", matcher: nil, timeout: 5000, name: "winnow-beforetool"),
        HookEventSpec(
          event: "AfterTool", matcher: nil, timeout: 5000, name: "winnow-aftertool"),
        HookEventSpec(
          event: "Notification", matcher: nil, timeout: 5000, name: "winnow-notification"),
        HookEventSpec(
          event: "SessionEnd", matcher: nil, timeout: 5000, name: "winnow-sessionend"),
      ]
    }
  }

  private static func expectedMatcherGroup(
    for spec: HookEventSpec,
    integration: HookIntegration
  ) -> [String: Any] {
    var hookObj: [String: Any] = [
      "type": "command",
      "command": commandString(for: integration, event: spec.event),
      "timeout": spec.timeout,
    ]
    if let name = spec.name {
      hookObj["name"] = name
    }
    var group: [String: Any] = ["hooks": [hookObj]]
    if let matcher = spec.matcher {
      group["matcher"] = matcher
    }
    return group
  }

  private static func commandString(for integration: HookIntegration, event: String) -> String {
    let sourceArg: String =
      switch integration {
      case .openCode: "opencode"
      case .codex: "codex"
      case .claudeCode: "claude"
      case .geminiCLI: "gemini"
      }
    if integration == .geminiCLI {
      return
        #"if [ -x "$HOME/Library/Application Support/Winnow/bin/winnow-hook" ]; then "$HOME/Library/Application Support/Winnow/bin/winnow-hook" --ingest-hook --source gemini --event \#(event) --emit-empty-json; else printf '{}\n'; fi"#
    }
    return
      #"if [ -x "$HOME/Library/Application Support/Winnow/bin/winnow-hook" ]; then "$HOME/Library/Application Support/Winnow/bin/winnow-hook" --ingest-hook --source \#(sourceArg) --event \#(event); fi"#
  }

  private static func stripManagedEntries(from groups: [[String: Any]]) -> [[String: Any]] {
    groups.compactMap { group in
      guard let hookEntries = group["hooks"] as? [[String: Any]] else {
        return group
      }
      let remaining = hookEntries.filter { !isManagedHookObject($0) }
      if remaining.isEmpty { return nil }
      var updated = group
      updated["hooks"] = remaining
      return updated
    }
  }

  private static func isManagedHookObject(_ obj: [String: Any]) -> Bool {
    guard let command = obj["command"] as? String else { return false }
    return command.contains(managedCommandBinMarker) && command.contains(managedCommandFlagMarker)
  }

  private static func writeJSONObject(_ object: [String: Any], to url: URL) throws {
    var data = try JSONSerialization.data(
      withJSONObject: object,
      options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    data.append(0x0A)
    // 原子写入会用新文件替换路径本身；配置若是软链（例如 dotfiles 管理），
    // 要写到软链指向的真实文件，避免把软链替换成普通文件。
    let target = url.resolvingSymlinksInPath()
    try data.write(to: target, options: .atomic)
    try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
  }

  private static func ensureHookLink(home: URL, executableURL: URL) throws {
    let fm = FileManager.default
    let linkURL = hookLinkURL(home: home)
    let resolvedExecutable = executableURL.resolvingSymlinksInPath()
    try fm.createDirectory(
      at: linkURL.deletingLastPathComponent(),
      withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    try? fm.setAttributes(
      [.posixPermissions: 0o700],
      ofItemAtPath: linkURL.deletingLastPathComponent().path)

    if pathExistsOrSymlink(linkURL) {
      try fm.removeItem(at: linkURL)
    }
    try fm.createSymbolicLink(at: linkURL, withDestinationURL: resolvedExecutable)
  }

  private static func removeHookLinkIfUnused(home: URL) throws {
    let anyActive = HookIntegration.allCases.contains { integration in
      let st = state(
        for: integration,
        home: home,
        executableURL: URL(fileURLWithPath: "/Applications/Winnow.app/Contents/MacOS/Winnow"))
      return st == .installed || st == .needsUpdate
    }
    guard !anyActive else { return }
    let linkURL = hookLinkURL(home: home)
    if pathExistsOrSymlink(linkURL) {
      do {
        try FileManager.default.removeItem(at: linkURL)
      } catch {
        throw HookInstallError.ioFailed(error.localizedDescription)
      }
    }
  }

  private static func isHookLinkCurrent(home: URL, executableURL: URL) -> Bool {
    let fm = FileManager.default
    let linkURL = hookLinkURL(home: home)
    let expectedTarget = executableURL.resolvingSymlinksInPath().path
    guard let rawDest = try? fm.destinationOfSymbolicLink(atPath: linkURL.path) else {
      return false
    }
    let destURL = URL(
      fileURLWithPath: rawDest,
      relativeTo: linkURL.deletingLastPathComponent())
    return destURL.standardizedFileURL.resolvingSymlinksInPath().path == expectedTarget
      && fm.fileExists(atPath: executableURL.path)
  }

  private static func hasCommand(
    _ name: String,
    home: URL,
    environment: [String: String]
  ) -> Bool {
    let fm = FileManager.default
    var candidates = [
      "/opt/homebrew/bin/\(name)",
      "/usr/local/bin/\(name)",
      home.appendingPathComponent(".local/bin/\(name)").path,
      home.appendingPathComponent("Library/pnpm/bin/\(name)").path,
    ]
    if let pathEnv = environment["PATH"] {
      for dir in pathEnv.split(separator: ":") {
        candidates.append(URL(fileURLWithPath: String(dir)).appendingPathComponent(name).path)
      }
    }
    return candidates.contains { fm.isExecutableFile(atPath: $0) }
  }

  private static func isManagedPlugin(_ contents: String) -> Bool {
    contents.hasPrefix(managedMarker)
  }

  private static func pathExistsOrSymlink(_ url: URL) -> Bool {
    var st = Darwin.stat()
    return lstat(url.path, &st) == 0
  }

  private static func shellQuoted(_ path: String) -> String {
    "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
  }
}
