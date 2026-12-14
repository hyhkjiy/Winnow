import AppKit

@main
enum WinnowApp {
  @MainActor
  static func main() {
    if CommandLine.arguments.contains("--diagnose-work") {
      var failed = false
      for source in WorkSource.allCases {
        do {
          let snapshot = try source.loadSnapshot(
            home: FileManager.default.homeDirectoryForCurrentUser, includeReplies: false)
          let items = snapshot.items
          let counts = Dictionary(grouping: items, by: \.status)
          let summary = WorkStatus.allCases.compactMap { status in
            counts[status].map { "\(status.label) \($0.count)" }
          }
          print("\(source.rawValue) \(items.count) · \(summary.joined(separator: " · "))")
          for warning in snapshot.warnings { print("\(source.rawValue) 来源受限 · \(warning)") }
          let legacyCount = items.filter(\.assigneeLegacyFallback).count
          if legacyCount > 0 { print("\(source.rawValue) 旧任务兼容归属 \(legacyCount)") }
        } catch {
          print("\(source.rawValue) 读取失败")
          failed = true
        }
      }
      exit(failed ? EXIT_FAILURE : EXIT_SUCCESS)
    }
    let application = NSApplication.shared
    if let option = CommandLine.arguments.firstIndex(of: "--diagnose-windows"),
      CommandLine.arguments.indices.contains(option + 1)
    {
      application.setActivationPolicy(.prohibited)
      Task { @MainActor in
        do {
          let succeeded = try await WindowDiagnostics.writeReport(
            to: URL(fileURLWithPath: CommandLine.arguments[option + 1])
          )
          exit(succeeded ? EXIT_SUCCESS : EXIT_FAILURE)
        } catch {
          PrivacyLogger.app.error("Could not write window diagnostic report")
          exit(EXIT_FAILURE)
        }
      }
      application.run()
      return
    }
    if let option = CommandLine.arguments.firstIndex(of: "--diagnose-browser-tabs"),
      CommandLine.arguments.indices.contains(option + 1)
    {
      application.setActivationPolicy(.prohibited)
      Task { @MainActor in
        do {
          let succeeded = try await BrowserTabDiagnostics.writeReport(
            to: URL(fileURLWithPath: CommandLine.arguments[option + 1])
          )
          exit(succeeded ? EXIT_SUCCESS : EXIT_FAILURE)
        } catch {
          PrivacyLogger.app.error("Could not write browser tab diagnostic report")
          exit(EXIT_FAILURE)
        }
      }
      application.run()
      return
    }
    application.setActivationPolicy(.accessory)
    let delegate = AppDelegate()
    application.delegate = delegate
    application.mainMenu = makeMainMenu(application: application, settingsTarget: delegate)
    application.run()

    withExtendedLifetime(delegate) {}
  }

  static func makeMainMenu(
    application: NSApplication,
    settingsTarget: AnyObject? = nil
  ) -> NSMenu {
    let mainMenu = NSMenu()
    let applicationMenuItem = NSMenuItem()
    let applicationMenu = NSMenu()
    let settingsItem = NSMenuItem(
      title: "设置…",
      action: #selector(AppDelegate.showSettings(_:)),
      keyEquivalent: ","
    )
    settingsItem.target = settingsTarget
    applicationMenu.addItem(settingsItem)
    applicationMenu.addItem(.separator())
    let quitItem = NSMenuItem(
      title: "退出 Winnow",
      action: #selector(NSApplication.terminate(_:)),
      keyEquivalent: "q"
    )
    quitItem.target = application
    applicationMenu.addItem(quitItem)
    applicationMenuItem.submenu = applicationMenu
    mainMenu.addItem(applicationMenuItem)
    mainMenu.addItem(makeEditMenuItem())
    return mainMenu
  }

  private static func makeEditMenuItem() -> NSMenuItem {
    let editMenuItem = NSMenuItem()
    let editMenu = NSMenu(title: "Edit")
    editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
    let redoItem = editMenu.addItem(
      withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
    redoItem.keyEquivalentModifierMask = [.command, .shift]
    editMenu.addItem(.separator())
    editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
    editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
    editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
    editMenu.addItem(
      withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
    editMenuItem.submenu = editMenu
    return editMenuItem
  }
}
