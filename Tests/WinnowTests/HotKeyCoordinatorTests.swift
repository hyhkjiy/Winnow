import Carbon
import XCTest

@testable import Winnow

final class HotKeyCoordinatorTests: XCTestCase {
  func testKeyShortcutFormattingAndEventMatching() throws {
    let shortcut = KeyShortcut(
      keyCode: UInt32(kVK_Space),
      modifiers: [.control, .option]
    )
    XCTAssertEqual(shortcut.displayString, "⌃⌥Space")
    XCTAssertEqual(shortcut.carbonModifiers, UInt32(controlKey | optionKey))
    XCTAssertEqual(KeyShortcut.defaultLauncher.displayString, "⌥Tab")
    XCTAssertEqual(KeyShortcut.defaultWorkCenter.displayString, "⌥`")
    XCTAssertEqual(KeyShortcut.defaultNextWork.displayString, "⌥⇧Tab")

    let matchingEvent = try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyDown,
        location: .zero,
        modifierFlags: [.control, .option],
        timestamp: 0,
        windowNumber: 0,
        context: nil,
        characters: " ",
        charactersIgnoringModifiers: " ",
        isARepeat: false,
        keyCode: UInt16(kVK_Space)
      ))
    XCTAssertTrue(shortcut.matches(matchingEvent))

    let nonMatchingEvent = try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyDown,
        location: .zero,
        modifierFlags: .control,
        timestamp: 0,
        windowNumber: 0,
        context: nil,
        characters: " ",
        charactersIgnoringModifiers: " ",
        isARepeat: false,
        keyCode: UInt16(kVK_Space)
      ))
    XCTAssertFalse(shortcut.matches(nonMatchingEvent))
  }

  func testShortcutValidatorRulesAndSystemConflictWarning() {
    let existing: [HotKeyAction: KeyShortcut?] = [
      .launcher: .defaultLauncher,
      .workCenter: .defaultWorkCenter,
      .nextWork: nil,
      .modeSwitch: .defaultModeSwitch,
    ]
    let checker = StubSystemHotKeyChecker(conflicts: [
      KeyShortcut(keyCode: UInt32(kVK_Space), modifiers: .option)
    ])

    // Modifier-only rejected
    let modifierOnly = KeyShortcut(keyCode: UInt32(kVK_Command), modifiers: .command)
    if case .invalid = ShortcutValidator.validate(
      modifierOnly, for: .launcher, existing: existing, systemChecker: checker)
    {
    } else {
      XCTFail("Expected modifier-only shortcut to be invalid")
    }

    // Bare non-function key rejected
    let bareKey = KeyShortcut(keyCode: UInt32(kVK_ANSI_A), modifiers: [])
    if case .invalid = ShortcutValidator.validate(
      bareKey, for: .launcher, existing: existing, systemChecker: checker)
    {
    } else {
      XCTFail("Expected bare key without primary modifier to be invalid")
    }

    // Function key without modifier allowed
    let functionKey = KeyShortcut(keyCode: UInt32(kVK_F6), modifiers: [])
    XCTAssertEqual(
      ShortcutValidator.validate(
        functionKey, for: .workCenter, existing: existing, systemChecker: checker),
      .valid)

    // Internal conflict across actions rejected
    if case .invalid = ShortcutValidator.validate(
      .defaultLauncher, for: .workCenter, existing: existing, systemChecker: checker)
    {
    } else {
      XCTFail("Expected internal collision to be invalid")
    }

    // System hard-reserved combo rejected
    let cmdTab = KeyShortcut(keyCode: UInt32(kVK_Tab), modifiers: .command)
    if case .invalid = ShortcutValidator.validate(
      cmdTab, for: .workCenter, existing: existing, systemChecker: checker)
    {
    } else {
      XCTFail("Expected ⌘Tab to be invalid")
    }

    // Panel-reserved key rejected for modeSwitch
    let cmd1 = KeyShortcut(keyCode: UInt32(kVK_ANSI_1), modifiers: .command)
    if case .invalid = ShortcutValidator.validate(
      cmd1, for: .modeSwitch, existing: existing, systemChecker: checker)
    {
    } else {
      XCTFail("Expected ⌘1 to be invalid for modeSwitch")
    }

    // Symbolic hotkey conflict produces soft warning
    let optSpace = KeyShortcut(keyCode: UInt32(kVK_Space), modifiers: .option)
    if case .warning = ShortcutValidator.validate(
      optSpace, for: .workCenter, existing: existing, systemChecker: checker)
    {
    } else {
      XCTFail("Expected symbolic hotkey conflict warning")
    }
  }

  @MainActor
  func testCoordinatorRegistersRollsBackOnFailureAndPausesDuringRecording() throws {
    let suite = "WinnowTests.HotKeyCoordinator.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    let settings = SettingsStore(defaults: defaults)
    var registerers: [HotKeyAction: MockHotKeyRegisterer] = [:]
    let coordinator = HotKeyCoordinator(
      settings: settings,
      makeRegisterer: { action in
        let mock = MockHotKeyRegisterer()
        registerers[action] = mock
        return mock
      },
      systemChecker: StubSystemHotKeyChecker(conflicts: [])
    )

    coordinator.applyAll()
    XCTAssertEqual(coordinator.state(for: .launcher), .active)
    XCTAssertEqual(coordinator.state(for: .workCenter), .active)
    XCTAssertEqual(coordinator.state(for: .nextWork), .disabled)
    XCTAssertEqual(coordinator.state(for: .modeSwitch), .active)
    XCTAssertEqual(
      registerers[.launcher]?.registered,
      .init(keyCode: KeyShortcut.defaultLauncher.keyCode, modifiers: KeyShortcut.defaultLauncher.carbonModifiers))
    XCTAssertEqual(
      registerers[.workCenter]?.registered,
      .init(keyCode: KeyShortcut.defaultWorkCenter.keyCode, modifiers: KeyShortcut.defaultWorkCenter.carbonModifiers))

    // Recording pauses and resumes all global hotkeys
    var triggered: [HotKeyAction] = []
    coordinator.onTrigger = { triggered.append($0) }
    coordinator.setRecording(true)
    XCTAssertNil(registerers[.launcher]?.registered)
    XCTAssertNil(registerers[.workCenter]?.registered)
    registerers[.launcher]?.onPressed?()
    XCTAssertTrue(triggered.isEmpty)

    coordinator.setRecording(false)
    XCTAssertNotNil(registerers[.launcher]?.registered)
    registerers[.workCenter]?.onPressed?()
    XCTAssertEqual(triggered, [.workCenter])

    // Carbon conflict rolls back to previous shortcut without persisting invalid one
    let conflicting = KeyShortcut(keyCode: UInt32(kVK_ANSI_K), modifiers: [.command, .option])
    registerers[.workCenter]?.failingCombos.insert(
      .init(keyCode: conflicting.keyCode, modifiers: conflicting.carbonModifiers))
    let failureState = coordinator.update(.workCenter, to: conflicting)
    if case .failed(let message) = failureState {
      XCTAssertTrue(message.contains("占用"))
    } else {
      XCTFail("Expected Carbon failure state")
    }
    XCTAssertEqual(settings.workCenterShortcut, .defaultWorkCenter)
    XCTAssertEqual(
      registerers[.workCenter]?.registered,
      .init(keyCode: KeyShortcut.defaultWorkCenter.keyCode, modifiers: KeyShortcut.defaultWorkCenter.carbonModifiers))

    // Valid update & resetAll
    let customMode = KeyShortcut(keyCode: UInt32(kVK_ANSI_M), modifiers: .option)
    XCTAssertEqual(coordinator.update(.modeSwitch, to: customMode), .active)
    XCTAssertEqual(settings.modeSwitchShortcut, customMode)

    coordinator.resetAll()
    XCTAssertEqual(settings.modeSwitchShortcut, .defaultModeSwitch)
    XCTAssertEqual(settings.workCenterShortcut, .defaultWorkCenter)
    XCTAssertNil(settings.nextWorkShortcut)
  }
}

private struct StubSystemHotKeyChecker: SystemHotKeyChecking {
  let conflicts: Set<KeyShortcut>

  func hasConflict(with shortcut: KeyShortcut) -> Bool {
    conflicts.contains(shortcut)
  }
}

private final class MockHotKeyRegisterer: GlobalHotKeyRegistering {
  struct Combo: Hashable {
    let keyCode: UInt32
    let modifiers: UInt32
  }

  var onPressed: (() -> Void)?
  var registered: Combo?
  var failingCombos: Set<Combo> = []

  func register(keyCode: UInt32, modifiers: UInt32) -> GlobalHotKeyManager.RegistrationResult {
    let combo = Combo(keyCode: keyCode, modifiers: modifiers)
    if failingCombos.contains(combo) {
      return .failure(OSStatus(eventHotKeyExistsErr))
    }
    registered = combo
    return .success
  }

  func unregister() {
    registered = nil
  }
}
