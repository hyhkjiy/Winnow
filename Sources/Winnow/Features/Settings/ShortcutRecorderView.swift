import AppKit
import Carbon
import SwiftUI

struct ShortcutRecorderView: NSViewRepresentable {
  let shortcut: KeyShortcut?
  let isRecording: Bool
  let onStartRecording: () -> Void
  let onCapture: (KeyShortcut) -> Void
  let onCancel: () -> Void

  func makeCoordinator() -> Coordinator {
    Coordinator(
      onStartRecording: onStartRecording,
      onCapture: onCapture,
      onCancel: onCancel
    )
  }

  func makeNSView(context: Context) -> ShortcutRecorderButton {
    let button = ShortcutRecorderButton(frame: .zero)
    button.target = context.coordinator
    button.action = #selector(Coordinator.handleClick)
    context.coordinator.button = button
    context.coordinator.update(shortcut: shortcut, isRecording: isRecording)
    return button
  }

  func updateNSView(_ nsView: ShortcutRecorderButton, context: Context) {
    context.coordinator.onStartRecording = onStartRecording
    context.coordinator.onCapture = onCapture
    context.coordinator.onCancel = onCancel
    context.coordinator.button = nsView
    context.coordinator.update(shortcut: shortcut, isRecording: isRecording)
  }

  static func dismantleNSView(_ nsView: ShortcutRecorderButton, coordinator: Coordinator) {
    coordinator.stopMonitoring()
  }

  @MainActor
  final class Coordinator: NSObject {
    var onStartRecording: () -> Void
    var onCapture: (KeyShortcut) -> Void
    var onCancel: () -> Void
    weak var button: ShortcutRecorderButton?

    private var isRecording = false
    private var keyMonitor: Any?
    private var windowCloseObserver: NSObjectProtocol?
    private var resignActiveObserver: NSObjectProtocol?

    init(
      onStartRecording: @escaping () -> Void,
      onCapture: @escaping (KeyShortcut) -> Void,
      onCancel: @escaping () -> Void
    ) {
      self.onStartRecording = onStartRecording
      self.onCapture = onCapture
      self.onCancel = onCancel
    }

    deinit {
      if let keyMonitor {
        NSEvent.removeMonitor(keyMonitor)
      }
      if let windowCloseObserver {
        NotificationCenter.default.removeObserver(windowCloseObserver)
      }
      if let resignActiveObserver {
        NotificationCenter.default.removeObserver(resignActiveObserver)
      }
    }

    func update(shortcut: KeyShortcut?, isRecording: Bool) {
      button?.configure(shortcut: shortcut, isRecording: isRecording)
      if self.isRecording != isRecording {
        self.isRecording = isRecording
        if isRecording {
          startMonitoring()
        } else {
          stopMonitoring()
        }
      }
    }

    @objc func handleClick() {
      if isRecording {
        onCancel()
      } else {
        onStartRecording()
      }
    }

    private func startMonitoring() {
      stopMonitoring()
      keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
        guard let self, self.isRecording else { return event }
        if event.isARepeat { return nil }
        let code = UInt32(event.keyCode)
        let modifiers = KeyShortcut.Modifiers(eventModifierFlags: event.modifierFlags)
        if code == UInt32(kVK_Escape), modifiers.isEmpty {
          self.onCancel()
          return nil
        }
        if KeyShortcut.modifierOnlyKeyCodes.contains(code) {
          return event
        }
        let captured = KeyShortcut(keyCode: code, modifiers: modifiers)
        self.onCapture(captured)
        return nil
      }

      if let window = button?.window {
        windowCloseObserver = NotificationCenter.default.addObserver(
          forName: NSWindow.willCloseNotification,
          object: window,
          queue: .main
        ) { [weak self] _ in
          Task { @MainActor in
            self?.cancelIfRecording()
          }
        }
      }

      resignActiveObserver = NotificationCenter.default.addObserver(
        forName: NSApplication.didResignActiveNotification,
        object: NSApp,
        queue: .main
      ) { [weak self] _ in
        Task { @MainActor in
          self?.cancelIfRecording()
        }
      }
    }

    func stopMonitoring() {
      if let keyMonitor {
        NSEvent.removeMonitor(keyMonitor)
        self.keyMonitor = nil
      }
      if let windowCloseObserver {
        NotificationCenter.default.removeObserver(windowCloseObserver)
        self.windowCloseObserver = nil
      }
      if let resignActiveObserver {
        NotificationCenter.default.removeObserver(resignActiveObserver)
        self.resignActiveObserver = nil
      }
    }

    private func cancelIfRecording() {
      guard isRecording else { return }
      onCancel()
    }
  }
}

final class ShortcutRecorderButton: NSButton {
  private var isRecordingState = false

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    isBordered = false
    setButtonType(.momentaryChange)
    wantsLayer = true
    layer?.cornerRadius = 6
    layer?.borderWidth = 1
    setContentHuggingPriority(.required, for: .horizontal)
    setContentCompressionResistancePriority(.required, for: .horizontal)
    updateAppearance()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override var intrinsicContentSize: NSSize {
    let base = super.intrinsicContentSize
    return NSSize(width: max(112, ceil(base.width) + 20), height: 26)
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    updateAppearance()
  }

  func configure(shortcut: KeyShortcut?, isRecording: Bool) {
    isRecordingState = isRecording
    let text: String
    let color: NSColor
    let font: NSFont
    if isRecording {
      text = "请按下快捷键…"
      color = .controlAccentColor
      font = .systemFont(ofSize: 12, weight: .medium)
    } else if let shortcut {
      text = shortcut.displayString
      color = .labelColor
      font = .monospacedSystemFont(ofSize: 12, weight: .medium)
    } else {
      text = "点击录制"
      color = .secondaryLabelColor
      font = .systemFont(ofSize: 12, weight: .regular)
    }
    attributedTitle = NSAttributedString(
      string: text,
      attributes: [
        .font: font,
        .foregroundColor: color,
      ]
    )
    setAccessibilityLabel(isRecording ? "正在录制快捷键，按 Esc 取消" : (shortcut?.displayString ?? "未设置快捷键"))
    invalidateIntrinsicContentSize()
    updateAppearance()
  }

  private func updateAppearance() {
    if isRecordingState {
      layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.12).cgColor
      layer?.borderColor = NSColor.controlAccentColor.cgColor
    } else {
      layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
      layer?.borderColor = NSColor.separatorColor.cgColor
    }
  }
}
