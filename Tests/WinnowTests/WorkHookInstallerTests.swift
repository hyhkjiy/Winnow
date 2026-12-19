import Darwin
import Foundation
import XCTest

@testable import Winnow

final class WorkHookInstallerTests: XCTestCase {
  private func makeTempDir() throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
  }

  private func makeExecutable(in dir: URL, name: String = "Winnow") throws -> URL {
    let exe = dir.appendingPathComponent(name)
    try Data("#!/bin/sh\n".utf8).write(to: exe)
    return exe
  }

  func testEmptyHomeAndInstallUpdateUninstallLifecycle() throws {
    let root = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: root) }
    let home = root.appendingPathComponent("home")
    let exe1 = try makeExecutable(in: root, name: "Winnow1")
    let exe2 = try makeExecutable(in: root, name: "Winnow2")

    // 1. Empty home
    XCTAssertEqual(
      WorkHookInstaller.openCodeState(home: home, executableURL: exe1),
      .notInstalled)
    XCTAssertFalse(WorkHookInstaller.isAntigravityDetected(home: home))

    // 2. Install creates managed plugin & symlink with 0700 bin dir
    try WorkHookInstaller.installOpenCode(home: home, executableURL: exe1)
    XCTAssertEqual(
      WorkHookInstaller.openCodeState(home: home, executableURL: exe1),
      .installed)

    let pluginURL = WorkHookInstaller.openCodePluginURL(home: home)
    let pluginText = try String(contentsOf: pluginURL, encoding: .utf8)
    XCTAssertTrue(pluginText.hasPrefix(WorkHookInstaller.managedMarker))
    XCTAssertEqual(pluginText, WorkHookInstaller.openCodePluginSource)

    let linkURL = WorkHookInstaller.hookLinkURL(home: home)
    let binAttrs = try FileManager.default.attributesOfItem(
      atPath: linkURL.deletingLastPathComponent().path)
    XCTAssertEqual((binAttrs[.posixPermissions] as? NSNumber)?.intValue, 0o700)

    // 3a. Different executableURL -> needsUpdate; reinstalling restores .installed
    XCTAssertEqual(
      WorkHookInstaller.openCodeState(home: home, executableURL: exe2),
      .needsUpdate)
    try WorkHookInstaller.installOpenCode(home: home, executableURL: exe2)
    XCTAssertEqual(
      WorkHookInstaller.openCodeState(home: home, executableURL: exe2),
      .installed)

    // 3b. Modified managed plugin content -> needsUpdate; reinstalling restores .installed
    try Data((WorkHookInstaller.managedMarker + "\n// older\n").utf8).write(to: pluginURL)
    XCTAssertEqual(
      WorkHookInstaller.openCodeState(home: home, executableURL: exe2),
      .needsUpdate)
    try WorkHookInstaller.installOpenCode(home: home, executableURL: exe2)
    XCTAssertEqual(
      WorkHookInstaller.openCodeState(home: home, executableURL: exe2),
      .installed)

    // 4. Dangling symlink at hookLinkURL -> needsUpdate; reinstalling replaces it cleanly
    try FileManager.default.removeItem(at: linkURL)
    try FileManager.default.createSymbolicLink(
      at: linkURL,
      withDestinationURL: root.appendingPathComponent("missing-binary"))
    XCTAssertEqual(
      WorkHookInstaller.openCodeState(home: home, executableURL: exe2),
      .needsUpdate)
    try WorkHookInstaller.installOpenCode(home: home, executableURL: exe2)
    XCTAssertEqual(
      WorkHookInstaller.openCodeState(home: home, executableURL: exe2),
      .installed)

    // 6. Uninstall removes managed plugin and symlink
    try WorkHookInstaller.uninstallOpenCode(home: home)
    XCTAssertEqual(
      WorkHookInstaller.openCodeState(home: home, executableURL: exe2),
      .notInstalled)
    XCTAssertFalse(FileManager.default.fileExists(atPath: pluginURL.path))
    var st = Darwin.stat()
    XCTAssertNotEqual(lstat(linkURL.path, &st), 0)
  }

  func testUnmanagedPluginConflictIsNeverClobbered() throws {
    let root = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: root) }
    let home = root.appendingPathComponent("home")
    let exe = try makeExecutable(in: root)
    let pluginURL = WorkHookInstaller.openCodePluginURL(home: home)
    try FileManager.default.createDirectory(
      at: pluginURL.deletingLastPathComponent(), withIntermediateDirectories: true)

    let customContent = "export const CustomPlugin = async () => ({})\n"
    try Data(customContent.utf8).write(to: pluginURL)

    XCTAssertEqual(
      WorkHookInstaller.openCodeState(home: home, executableURL: exe),
      .externalConflict)

    XCTAssertThrowsError(try WorkHookInstaller.installOpenCode(home: home, executableURL: exe)) {
      error in
      XCTAssertEqual(error as? HookInstallError, .unmanagedPluginExists)
    }
    XCTAssertThrowsError(try WorkHookInstaller.uninstallOpenCode(home: home)) { error in
      XCTAssertEqual(error as? HookInstallError, .unmanagedPluginExists)
    }
    XCTAssertEqual(try String(contentsOf: pluginURL, encoding: .utf8), customContent)
  }

  func testAntigravityDetection() throws {
    let root = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: root) }
    let home = root.appendingPathComponent("home")
    let dbURL = WorkHookInstaller.antigravityDatabaseURL(home: home)
    XCTAssertFalse(WorkHookInstaller.isAntigravityDetected(home: home))

    try FileManager.default.createDirectory(
      at: dbURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data().write(to: dbURL)
    XCTAssertTrue(WorkHookInstaller.isAntigravityDetected(home: home))
  }

  func testEmbeddedPluginMatchesRepositoryScript() throws {
    let testFile = URL(fileURLWithPath: #filePath)
    let repoRoot = testFile.deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent()
    let scriptURL = repoRoot.appendingPathComponent("Scripts/opencode-plugin/winnow.ts")
    let repoScript = try String(contentsOf: scriptURL, encoding: .utf8)
    XCTAssertEqual(WorkHookInstaller.openCodePluginSource, repoScript)
  }

  func testSharedConfigIncrementalMergeBackupValidationAndUninstallLifecycle() throws {
    let root = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: root) }
    let home = root.appendingPathComponent("home")
    let exe1 = try makeExecutable(in: root, name: "Winnow1")
    let exe2 = try makeExecutable(in: root, name: "Winnow2")

    // Seed existing Codex hooks.json with rtk
    let codexURL = HookIntegration.codex.configURL(home: home)
    try FileManager.default.createDirectory(
      at: codexURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    let codexOriginal = """
      {
        "hooks": {
          "PreToolUse": [
            {
              "matcher": "Bash",
              "hooks": [{"type": "command", "command": "rtk hook codex"}]
            }
          ]
        }
      }
      """
    try Data(codexOriginal.utf8).write(to: codexURL)

    // Seed Claude settings.json with orca + unrelated settings
    let claudeURL = HookIntegration.claudeCode.configURL(home: home)
    try FileManager.default.createDirectory(
      at: claudeURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    let claudeOriginal = """
      {
        "model": "opus",
        "hooks": {
          "Stop": [
            {
              "hooks": [{"type": "command", "command": "/Users/james/.orca/agent-hooks/claude-hook.sh", "timeout": 10}]
            }
          ]
        }
      }
      """
    try Data(claudeOriginal.utf8).write(to: claudeURL)

    // Seed Gemini settings.json with orca + mcpServers
    let geminiURL = HookIntegration.geminiCLI.configURL(home: home)
    try FileManager.default.createDirectory(
      at: geminiURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    let geminiOriginal = """
      {
        "mcpServers": {"pm": {"httpUrl": "https://example.test"}},
        "hooks": {
          "AfterAgent": [
            {
              "hooks": [{"type": "command", "command": "/Users/james/.orca/agent-hooks/gemini-hook.sh", "timeout": 10000}]
            }
          ]
        }
      }
      """
    try Data(geminiOriginal.utf8).write(to: geminiURL)

    for integration in [HookIntegration.codex, .claudeCode, .geminiCLI] {
      XCTAssertEqual(
        WorkHookInstaller.state(for: integration, home: home, executableURL: exe1),
        .notInstalled)
      try WorkHookInstaller.install(integration, home: home, executableURL: exe1)
      XCTAssertEqual(
        WorkHookInstaller.state(for: integration, home: home, executableURL: exe1),
        .installed)
      XCTAssertTrue(
        FileManager.default.fileExists(atPath: integration.backupURL(home: home).path))
    }

    // Verify existing hooks & keys preserved
    let claudeText = try String(contentsOf: claudeURL, encoding: .utf8)
    XCTAssertTrue(claudeText.contains("claude-hook.sh"))
    XCTAssertTrue(claudeText.contains("\"model\" : \"opus\""))
    XCTAssertTrue(claudeText.contains("--source claude --event PermissionRequest"))

    let geminiText = try String(contentsOf: geminiURL, encoding: .utf8)
    XCTAssertTrue(geminiText.contains("gemini-hook.sh"))
    XCTAssertTrue(geminiText.contains("mcpServers"))
    XCTAssertTrue(geminiText.contains("--emit-empty-json"))
    XCTAssertTrue(geminiText.contains(#"printf '{}\\n'"#))

    // Executable change triggers needsUpdate across shared configs
    XCTAssertEqual(
      WorkHookInstaller.state(for: .codex, home: home, executableURL: exe2),
      .needsUpdate)
    try WorkHookInstaller.install(.codex, home: home, executableURL: exe2)
    XCTAssertEqual(
      WorkHookInstaller.state(for: .codex, home: home, executableURL: exe2),
      .installed)

    // Uninstalling Codex keeps winnow-hook symlink because Claude & Gemini remain installed
    try WorkHookInstaller.uninstall(.codex, home: home)
    XCTAssertEqual(
      WorkHookInstaller.state(for: .codex, home: home, executableURL: exe2),
      .notInstalled)
    let codexAfter = try String(contentsOf: codexURL, encoding: .utf8)
    XCTAssertTrue(codexAfter.contains("rtk hook codex"))
    XCTAssertFalse(codexAfter.contains("winnow-hook"))
    var st = Darwin.stat()
    XCTAssertEqual(lstat(WorkHookInstaller.hookLinkURL(home: home).path, &st), 0)

    // Uninstalling Claude & Gemini removes symlink once zero integrations remain
    try WorkHookInstaller.uninstall(.claudeCode, home: home)
    try WorkHookInstaller.uninstall(.geminiCLI, home: home)
    XCTAssertNotEqual(lstat(WorkHookInstaller.hookLinkURL(home: home).path, &st), 0)
    let claudeAfter = try String(contentsOf: claudeURL, encoding: .utf8)
    XCTAssertTrue(claudeAfter.contains("claude-hook.sh"))
    XCTAssertFalse(claudeAfter.contains("winnow-hook"))
  }

  func testInvalidJSONAbortsInstallAndLeavesFileUntouched() throws {
    let root = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: root) }
    let home = root.appendingPathComponent("home")
    let exe = try makeExecutable(in: root)
    let claudeURL = HookIntegration.claudeCode.configURL(home: home)
    try FileManager.default.createDirectory(
      at: claudeURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    let corrupt = "{ not valid json"
    try Data(corrupt.utf8).write(to: claudeURL)

    XCTAssertEqual(
      WorkHookInstaller.state(for: .claudeCode, home: home, executableURL: exe),
      .invalidConfig)
    XCTAssertThrowsError(
      try WorkHookInstaller.install(.claudeCode, home: home, executableURL: exe)
    ) { error in
      guard case HookInstallError.invalidConfigFormat = error else {
        return XCTFail("Expected invalidConfigFormat, got \(error)")
      }
    }
    XCTAssertEqual(try String(contentsOf: claudeURL, encoding: .utf8), corrupt)
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: HookIntegration.claudeCode.backupURL(home: home).path))
  }

  func testInstallPreservesSymlinkedConfig() throws {
    let root = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: root) }
    let home = root.appendingPathComponent("home")
    let exe = try makeExecutable(in: root)
    let dotfiles = root.appendingPathComponent("dotfiles", isDirectory: true)
    try FileManager.default.createDirectory(at: dotfiles, withIntermediateDirectories: true)
    let realConfig = dotfiles.appendingPathComponent("claude-settings.json")
    try Data(#"{"model": "opus"}"#.utf8).write(to: realConfig)

    let claudeURL = HookIntegration.claudeCode.configURL(home: home)
    try FileManager.default.createDirectory(
      at: claudeURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(at: claudeURL, withDestinationURL: realConfig)

    try WorkHookInstaller.install(.claudeCode, home: home, executableURL: exe)

    let attributes = try FileManager.default.attributesOfItem(atPath: claudeURL.path)
    XCTAssertEqual(attributes[.type] as? FileAttributeType, .typeSymbolicLink)
    let realText = try String(contentsOf: realConfig, encoding: .utf8)
    XCTAssertTrue(realText.contains("winnow-hook"))
    XCTAssertTrue(realText.contains("opus"))
    XCTAssertEqual(
      WorkHookInstaller.state(for: .claudeCode, home: home, executableURL: exe), .installed)
  }
}
