import AppKit
import SwiftUI

/// Nonactivating, borderless toast HUD that auto-dismisses without stealing focus.
@MainActor
final class WorkNavigationNoticeController {
  private let dismissDelay: Duration
  private var panel: NSPanel?
  private var dismissTask: Task<Void, Never>?

  init(dismissDelay: Duration = .seconds(4)) {
    self.dismissDelay = dismissDelay
  }

  var isVisible: Bool { panel?.isVisible == true }
  var styleMask: NSWindow.StyleMask? { panel?.styleMask }

  func close() {
    dismissTask?.cancel()
    dismissTask = nil
    panel?.orderOut(nil)
  }

  func show(_ feedback: WorkNavigationFeedback, retry: (() -> Void)? = nil) {
    dismissTask?.cancel()
    dismissTask = nil

    let panel: NSPanel
    if let existing = self.panel {
      panel = existing
    } else {
      panel = NSPanel(
        contentRect: .zero,
        styleMask: [.borderless, .nonactivatingPanel],
        backing: .buffered, defer: false)
      panel.isOpaque = false
      panel.backgroundColor = .clear
      panel.hasShadow = true
      panel.isReleasedWhenClosed = false
      panel.hidesOnDeactivate = false
      panel.becomesKeyOnlyIfNeeded = true
      panel.level = .floating
      panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
      self.panel = panel
    }

    let hosting = NSHostingView(
      rootView: WorkNavigationNotice(
        feedback: feedback,
        retry: retry.map { action in
          { [weak self] in
            self?.close()
            action()
          }
        },
        dismiss: { [weak self] in self?.close() }))
    hosting.layoutSubtreeIfNeeded()
    let fitting = hosting.fittingSize
    let size = NSSize(width: max(220, fitting.width), height: max(44, fitting.height))
    panel.contentView = hosting
    panel.setContentSize(size)

    if let screen = NSScreen.main ?? NSScreen.screens.first {
      let frame = screen.visibleFrame
      panel.setFrameOrigin(
        NSPoint(
          x: round(frame.midX - size.width / 2),
          y: round(frame.maxY - size.height - 16)))
    }
    panel.orderFrontRegardless()

    let delay = dismissDelay
    dismissTask = Task { [weak self] in
      try? await Task.sleep(for: delay)
      guard !Task.isCancelled else { return }
      self?.close()
    }
  }
}

private struct WorkNavigationNotice: View {
  let feedback: WorkNavigationFeedback
  let retry: (() -> Void)?
  let dismiss: () -> Void

  private var isError: Bool {
    feedback.canRetry
      || feedback.title.contains("失败")
      || feedback.title.contains("未能")
      || feedback.title.contains("未确认")
      || feedback.title.contains("退出")
  }

  var body: some View {
    HStack(alignment: .center, spacing: 10) {
      Image(systemName: isError ? "exclamationmark.triangle.fill" : "info.circle.fill")
        .foregroundStyle(isError ? Color.orange : Color.accentColor)
        .font(.system(size: 15, weight: .semibold))
      VStack(alignment: .leading, spacing: 2) {
        Text(feedback.title)
          .font(.subheadline.weight(.semibold))
          .lineLimit(1)
        if !feedback.message.isEmpty {
          Text(feedback.message)
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(3)
        }
      }
      if feedback.canRetry, let retry {
        Button("重试", action: retry)
          .controlSize(.small)
      }
      Button(action: dismiss) {
        Image(systemName: "xmark")
          .font(.caption2.weight(.semibold))
          .foregroundStyle(.secondary)
      }
      .buttonStyle(.plain)
      .accessibilityLabel("关闭提示")
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 10)
    .frame(maxWidth: 380, alignment: .leading)
    .fixedSize(horizontal: false, vertical: true)
    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: 12, style: .continuous)
        .strokeBorder(.primary.opacity(0.12), lineWidth: 0.5))
  }
}
