import AppKit
import Carbon
import Foundation

struct KeyShortcut: Codable, Hashable, Sendable {
  struct Modifiers: OptionSet, Codable, Hashable, Sendable {
    let rawValue: UInt32

    static let control = Modifiers(rawValue: 1 << 0)
    static let option = Modifiers(rawValue: 1 << 1)
    static let shift = Modifiers(rawValue: 1 << 2)
    static let command = Modifiers(rawValue: 1 << 3)

    init(rawValue: UInt32) {
      self.rawValue = rawValue
    }

    init(eventModifierFlags flags: NSEvent.ModifierFlags) {
      var value: Modifiers = []
      if flags.contains(.control) { value.insert(.control) }
      if flags.contains(.option) { value.insert(.option) }
      if flags.contains(.shift) { value.insert(.shift) }
      if flags.contains(.command) { value.insert(.command) }
      self = value
    }

    var carbonFlags: UInt32 {
      var value: UInt32 = 0
      if contains(.control) { value |= UInt32(controlKey) }
      if contains(.option) { value |= UInt32(optionKey) }
      if contains(.shift) { value |= UInt32(shiftKey) }
      if contains(.command) { value |= UInt32(cmdKey) }
      return value
    }

    var eventModifierFlags: NSEvent.ModifierFlags {
      var flags: NSEvent.ModifierFlags = []
      if contains(.control) { flags.insert(.control) }
      if contains(.option) { flags.insert(.option) }
      if contains(.shift) { flags.insert(.shift) }
      if contains(.command) { flags.insert(.command) }
      return flags
    }

    var displayString: String {
      var symbols = ""
      if contains(.control) { symbols += "⌃" }
      if contains(.option) { symbols += "⌥" }
      if contains(.shift) { symbols += "⇧" }
      if contains(.command) { symbols += "⌘" }
      return symbols
    }
  }

  let keyCode: UInt32
  let modifiers: Modifiers

  init(keyCode: UInt32, modifiers: Modifiers) {
    self.keyCode = keyCode
    self.modifiers = modifiers
  }

  init(keyCode: UInt32, eventModifierFlags: NSEvent.ModifierFlags) {
    self.keyCode = keyCode
    self.modifiers = Modifiers(eventModifierFlags: eventModifierFlags)
  }

  var carbonModifiers: UInt32 {
    modifiers.carbonFlags
  }

  var eventModifierFlags: NSEvent.ModifierFlags {
    modifiers.eventModifierFlags
  }

  var isFunctionKey: Bool {
    Self.functionKeyCodes.contains(keyCode)
  }

  var hasPrimaryModifier: Bool {
    modifiers.contains(.command) || modifiers.contains(.option) || modifiers.contains(.control)
  }

  var displayString: String {
    modifiers.displayString + Self.keyLabel(for: keyCode)
  }

  func matches(_ event: NSEvent) -> Bool {
    UInt32(event.keyCode) == keyCode
      && Modifiers(eventModifierFlags: event.modifierFlags) == modifiers
  }

  static let defaultLauncher = KeyShortcut(keyCode: UInt32(kVK_Space), modifiers: .control)
  static let defaultWorkCenter = KeyShortcut(
    keyCode: UInt32(kVK_Space), modifiers: [.control, .option])
  static let defaultNextWork = KeyShortcut(
    keyCode: UInt32(kVK_Space), modifiers: [.control, .shift])
  static let defaultModeSwitch = KeyShortcut(keyCode: UInt32(kVK_Tab), modifiers: .control)

  static let modifierOnlyKeyCodes: Set<UInt32> = [
    UInt32(kVK_Command),
    UInt32(kVK_RightCommand),
    UInt32(kVK_Shift),
    UInt32(kVK_RightShift),
    UInt32(kVK_CapsLock),
    UInt32(kVK_Option),
    UInt32(kVK_RightOption),
    UInt32(kVK_Control),
    UInt32(kVK_RightControl),
    UInt32(kVK_Function),
  ]

  static let functionKeyCodes: Set<UInt32> = [
    UInt32(kVK_F1), UInt32(kVK_F2), UInt32(kVK_F3), UInt32(kVK_F4),
    UInt32(kVK_F5), UInt32(kVK_F6), UInt32(kVK_F7), UInt32(kVK_F8),
    UInt32(kVK_F9), UInt32(kVK_F10), UInt32(kVK_F11), UInt32(kVK_F12),
    UInt32(kVK_F13), UInt32(kVK_F14), UInt32(kVK_F15), UInt32(kVK_F16),
    UInt32(kVK_F17), UInt32(kVK_F18), UInt32(kVK_F19), UInt32(kVK_F20),
  ]

  static func keyLabel(for keyCode: UInt32) -> String {
    keyLabels[keyCode] ?? "Key\(keyCode)"
  }

  private static let keyLabels: [UInt32: String] = [
    UInt32(kVK_ANSI_A): "A",
    UInt32(kVK_ANSI_B): "B",
    UInt32(kVK_ANSI_C): "C",
    UInt32(kVK_ANSI_D): "D",
    UInt32(kVK_ANSI_E): "E",
    UInt32(kVK_ANSI_F): "F",
    UInt32(kVK_ANSI_G): "G",
    UInt32(kVK_ANSI_H): "H",
    UInt32(kVK_ANSI_I): "I",
    UInt32(kVK_ANSI_J): "J",
    UInt32(kVK_ANSI_K): "K",
    UInt32(kVK_ANSI_L): "L",
    UInt32(kVK_ANSI_M): "M",
    UInt32(kVK_ANSI_N): "N",
    UInt32(kVK_ANSI_O): "O",
    UInt32(kVK_ANSI_P): "P",
    UInt32(kVK_ANSI_Q): "Q",
    UInt32(kVK_ANSI_R): "R",
    UInt32(kVK_ANSI_S): "S",
    UInt32(kVK_ANSI_T): "T",
    UInt32(kVK_ANSI_U): "U",
    UInt32(kVK_ANSI_V): "V",
    UInt32(kVK_ANSI_W): "W",
    UInt32(kVK_ANSI_X): "X",
    UInt32(kVK_ANSI_Y): "Y",
    UInt32(kVK_ANSI_Z): "Z",
    UInt32(kVK_ANSI_0): "0",
    UInt32(kVK_ANSI_1): "1",
    UInt32(kVK_ANSI_2): "2",
    UInt32(kVK_ANSI_3): "3",
    UInt32(kVK_ANSI_4): "4",
    UInt32(kVK_ANSI_5): "5",
    UInt32(kVK_ANSI_6): "6",
    UInt32(kVK_ANSI_7): "7",
    UInt32(kVK_ANSI_8): "8",
    UInt32(kVK_ANSI_9): "9",
    UInt32(kVK_ANSI_Minus): "-",
    UInt32(kVK_ANSI_Equal): "=",
    UInt32(kVK_ANSI_LeftBracket): "[",
    UInt32(kVK_ANSI_RightBracket): "]",
    UInt32(kVK_ANSI_Backslash): "\\",
    UInt32(kVK_ANSI_Semicolon): ";",
    UInt32(kVK_ANSI_Quote): "'",
    UInt32(kVK_ANSI_Comma): ",",
    UInt32(kVK_ANSI_Period): ".",
    UInt32(kVK_ANSI_Slash): "/",
    UInt32(kVK_ANSI_Grave): "`",
    UInt32(kVK_Space): "Space",
    UInt32(kVK_Tab): "Tab",
    UInt32(kVK_Return): "↩",
    UInt32(kVK_ANSI_KeypadEnter): "↩",
    UInt32(kVK_Escape): "Esc",
    UInt32(kVK_Delete): "⌫",
    UInt32(kVK_ForwardDelete): "⌦",
    UInt32(kVK_LeftArrow): "←",
    UInt32(kVK_RightArrow): "→",
    UInt32(kVK_DownArrow): "↓",
    UInt32(kVK_UpArrow): "↑",
    UInt32(kVK_Home): "↖",
    UInt32(kVK_End): "↘",
    UInt32(kVK_PageUp): "⇞",
    UInt32(kVK_PageDown): "⇟",
    UInt32(kVK_F1): "F1",
    UInt32(kVK_F2): "F2",
    UInt32(kVK_F3): "F3",
    UInt32(kVK_F4): "F4",
    UInt32(kVK_F5): "F5",
    UInt32(kVK_F6): "F6",
    UInt32(kVK_F7): "F7",
    UInt32(kVK_F8): "F8",
    UInt32(kVK_F9): "F9",
    UInt32(kVK_F10): "F10",
    UInt32(kVK_F11): "F11",
    UInt32(kVK_F12): "F12",
    UInt32(kVK_F13): "F13",
    UInt32(kVK_F14): "F14",
    UInt32(kVK_F15): "F15",
    UInt32(kVK_F16): "F16",
    UInt32(kVK_F17): "F17",
    UInt32(kVK_F18): "F18",
    UInt32(kVK_F19): "F19",
    UInt32(kVK_F20): "F20",
  ]
}

enum HotKeyAction: String, CaseIterable, Identifiable, Sendable {
  case launcher
  case workCenter
  case nextWork
  case modeSwitch

  var id: String { rawValue }

  var isGlobal: Bool {
    switch self {
    case .launcher, .workCenter, .nextWork: true
    case .modeSwitch: false
    }
  }

  var carbonID: UInt32 {
    switch self {
    case .launcher: 1
    case .nextWork: 2
    case .workCenter: 3
    case .modeSwitch: 0
    }
  }

  var defaultShortcut: KeyShortcut? {
    switch self {
    case .launcher: .defaultLauncher
    case .workCenter: .defaultWorkCenter
    case .nextWork: nil
    case .modeSwitch: .defaultModeSwitch
    }
  }

  var title: String {
    switch self {
    case .launcher: "唤起切换器"
    case .workCenter: "唤起工作中心"
    case .nextWork: "处理下一个待办"
    case .modeSwitch: "面板内切换模式"
    }
  }

  var subtitle: String {
    switch self {
    case .launcher: "从任意应用全局唤起或收起 Winnow 切换器。"
    case .workCenter: "全局直达浮层内的工作中心；若浮层已打开，在切换器与工作中心间互切。"
    case .nextWork: "全局跳转到下一个明确等你回复或受阻的请求。"
    case .modeSwitch: "在浮层打开时于「切换」与「工作」模式间转换并保留搜索词。"
    }
  }
}

enum ShortcutRegistrationState: Equatable, Sendable {
  case disabled
  case active
  case activeWithWarning(String)
  case failed(String)
}

enum ShortcutValidationResult: Equatable, Sendable {
  case valid
  case warning(String)
  case invalid(String)
}

protocol SystemHotKeyChecking: Sendable {
  func hasConflict(with shortcut: KeyShortcut) -> Bool
}

struct LiveSystemHotKeyChecker: SystemHotKeyChecking {
  func hasConflict(with shortcut: KeyShortcut) -> Bool {
    var hotKeysRef: Unmanaged<CFArray>?
    let status = CopySymbolicHotKeys(&hotKeysRef)
    guard status == noErr, let entries = hotKeysRef?.takeRetainedValue() as? [[String: Any]] else {
      return false
    }

    let relevantMask = UInt32(cmdKey | optionKey | controlKey | shiftKey)
    let targetModifiers = shortcut.carbonModifiers

    for entry in entries {
      guard (entry[kHISymbolicHotKeyEnabled as String] as? Bool) == true,
        let rawCode = entry[kHISymbolicHotKeyCode as String] as? NSNumber,
        let rawModifiers = entry[kHISymbolicHotKeyModifiers as String] as? NSNumber
      else { continue }
      let code = rawCode.uint32Value
      let modifiers = rawModifiers.uint32Value & relevantMask
      if code == shortcut.keyCode && modifiers == targetModifiers {
        return true
      }
    }
    return false
  }
}

enum ShortcutValidator {
  private static let systemReservedCombos: Set<KeyShortcut> = [
    KeyShortcut(keyCode: UInt32(kVK_Tab), modifiers: .command),
    KeyShortcut(keyCode: UInt32(kVK_Tab), modifiers: [.command, .shift]),
    KeyShortcut(keyCode: UInt32(kVK_ANSI_Q), modifiers: .command),
    KeyShortcut(keyCode: UInt32(kVK_ANSI_W), modifiers: .command),
    KeyShortcut(keyCode: UInt32(kVK_ANSI_H), modifiers: .command),
    KeyShortcut(keyCode: UInt32(kVK_ANSI_M), modifiers: .command),
    KeyShortcut(keyCode: UInt32(kVK_Escape), modifiers: [.command, .option]),
    KeyShortcut(keyCode: UInt32(kVK_ANSI_Q), modifiers: [.command, .control]),
  ]

  private static let panelReservedCombos: Set<KeyShortcut> = [
    KeyShortcut(keyCode: UInt32(kVK_Tab), modifiers: []),
    KeyShortcut(keyCode: UInt32(kVK_Tab), modifiers: .shift),
    KeyShortcut(keyCode: UInt32(kVK_Escape), modifiers: []),
    KeyShortcut(keyCode: UInt32(kVK_Return), modifiers: []),
    KeyShortcut(keyCode: UInt32(kVK_ANSI_KeypadEnter), modifiers: []),
    KeyShortcut(keyCode: UInt32(kVK_Return), modifiers: .command),
    KeyShortcut(keyCode: UInt32(kVK_ANSI_KeypadEnter), modifiers: .command),
    KeyShortcut(keyCode: UInt32(kVK_Return), modifiers: .shift),
    KeyShortcut(keyCode: UInt32(kVK_ANSI_KeypadEnter), modifiers: .shift),
    KeyShortcut(keyCode: UInt32(kVK_Delete), modifiers: []),
    KeyShortcut(keyCode: UInt32(kVK_Delete), modifiers: .command),
    KeyShortcut(keyCode: UInt32(kVK_LeftArrow), modifiers: []),
    KeyShortcut(keyCode: UInt32(kVK_RightArrow), modifiers: []),
    KeyShortcut(keyCode: UInt32(kVK_DownArrow), modifiers: []),
    KeyShortcut(keyCode: UInt32(kVK_UpArrow), modifiers: []),
    KeyShortcut(keyCode: UInt32(kVK_ANSI_1), modifiers: .command),
    KeyShortcut(keyCode: UInt32(kVK_ANSI_2), modifiers: .command),
    KeyShortcut(keyCode: UInt32(kVK_ANSI_3), modifiers: .command),
    KeyShortcut(keyCode: UInt32(kVK_ANSI_4), modifiers: .command),
    KeyShortcut(keyCode: UInt32(kVK_ANSI_5), modifiers: .command),
    KeyShortcut(keyCode: UInt32(kVK_ANSI_6), modifiers: .command),
    KeyShortcut(keyCode: UInt32(kVK_ANSI_A), modifiers: .command),
    KeyShortcut(keyCode: UInt32(kVK_ANSI_C), modifiers: .command),
    KeyShortcut(keyCode: UInt32(kVK_ANSI_V), modifiers: .command),
    KeyShortcut(keyCode: UInt32(kVK_ANSI_X), modifiers: .command),
    KeyShortcut(keyCode: UInt32(kVK_ANSI_Z), modifiers: .command),
    KeyShortcut(keyCode: UInt32(kVK_ANSI_N), modifiers: .control),
    KeyShortcut(keyCode: UInt32(kVK_ANSI_P), modifiers: .control),
    KeyShortcut(keyCode: UInt32(kVK_ANSI_Q), modifiers: .control),
  ]

  static let systemConflictWarning =
    "可能与已启用的 macOS 系统快捷键冲突，请在“系统设置 → 键盘 → 键盘快捷键”中核对。"

  static func validate(
    _ shortcut: KeyShortcut?,
    for action: HotKeyAction,
    existing: [HotKeyAction: KeyShortcut?],
    systemChecker: any SystemHotKeyChecking = LiveSystemHotKeyChecker()
  ) -> ShortcutValidationResult {
    guard let shortcut else {
      return .valid
    }

    if KeyShortcut.modifierOnlyKeyCodes.contains(shortcut.keyCode) {
      return .invalid("请按下修饰键与普通按键的组合。")
    }

    if !shortcut.isFunctionKey && !shortcut.hasPrimaryModifier {
      return .invalid("请至少包含 ⌘、⌥ 或 ⌃ 中的一个修饰键（功能键除外）。")
    }

    if systemReservedCombos.contains(shortcut) {
      return .invalid("该快捷键为 macOS 系统保留组合，不能绑定。")
    }

    for otherAction in HotKeyAction.allCases where otherAction != action {
      if let otherShortcut = existing[otherAction] ?? nil, otherShortcut == shortcut {
        return .invalid("与「\(otherAction.title)」快捷键冲突。")
      }
    }

    if !action.isGlobal && panelReservedCombos.contains(shortcut) {
      return .invalid("该按键在浮层中已用于列表导航或基础操作。")
    }

    if action.isGlobal && systemChecker.hasConflict(with: shortcut) {
      return .warning(systemConflictWarning)
    }

    return .valid
  }
}
