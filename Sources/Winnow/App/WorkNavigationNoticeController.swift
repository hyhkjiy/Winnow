import AppKit
import SwiftUI

/// Nonactivating, borderless toast HUD that auto-dismisses without stealing focus.
@MainActor
final class WorkNavigationNoticeController {
  private let dismissDelay: Duration
  private var panel: NSPanel?
  private var dismissTask: Task<Void, Never>?
  private var presentationToken = 0
  private var targetOrigin: NSPoint?

  init(dismissDelay: Duration = .seconds(4)) {
    self.dismissDelay = dismissDelay
  }

  var isVisible: Bool { panel?.isVisible == true }
  var styleMask: NSWindow.StyleMask? { panel?.styleMask }

  func close() {
    dismissTask?.cancel()
    dismissTask = nil
    guard let panel, panel.isVisible else { return }
    let token = presentationToken
    if WinnowMotion.reduceMotion {
      panel.orderOut(nil)
      return
    }
    let exitOrigin = targetOrigin.map { NSPoint(x: $0.x, y: $0.y + 6) } ?? panel.frame.origin
    NSAnimationContext.runAnimationGroup { context in
      context.duration = WinnowMotion.appKitToastExit
      context.timingFunction = WinnowMotion.easeOut
      panel.animator().alphaValue = 0
      panel.animator().setFrameOrigin(exitOrigin)
    } completionHandler: { [weak self, weak panel] in
      Task { @MainActor in
        guard let self, let panel, self.presentationToken == token else { return }
        panel.orderOut(nil)
      }
    }
  }

  func show(_ feedback: WorkNavigationFeedback, retry: (() -> Void)? = nil) {
    dismissTask?.cancel()
    dismissTask = nil
    presentationToken += 1
    let token = presentationToken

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

    var finalOrigin = panel.frame.origin
    if let screen = NSScreen.main ?? NSScreen.screens.first {
      let frame = screen.visibleFrame
      finalOrigin = NSPoint(
        x: round(frame.midX - size.width / 2),
        y: round(frame.maxY - size.height - 16))
    }
    targetOrigin = finalOrigin

    if WinnowMotion.reduceMotion {
      panel.setFrameOrigin(finalOrigin)
      panel.alphaValue = 1
      panel.orderFrontRegardless()
    } else {
      panel.setFrameOrigin(NSPoint(x: finalOrigin.x, y: finalOrigin.y + 8))
      panel.alphaValue = 0
      panel.orderFrontRegardless()
      NSAnimationContext.runAnimationGroup { context in
        context.duration = WinnowMotion.appKitToastEnter
        context.timingFunction = WinnowMotion.easeOut
        panel.animator().setFrameOrigin(finalOrigin)
        panel.animator().alphaValue = 1
      }
    }

    let delay = dismissDelay
    dismissTask = Task { [weak self] in
      try? await Task.sleep(for: delay)
      guard !Task.isCancelled, let self, self.presentationToken == token else { return }
      self.close()
    }
  }
}

private struct WorkNavigationNotice: View {
  let feedback: WorkNavigationFeedback
  let retry: (() -> Void)?
  let dismiss: () -> Void

  @State private var isDismissHovered = false
  @Environment(\.colorScheme) private var colorScheme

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
        .symbolEffect(.bounce, value: feedback.title)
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
          .buttonStyle(.bordered)
      }
      Button(action: dismiss) {
        Image(systemName: "xmark")
          .font(.caption2.weight(.semibold))
          .foregroundStyle(isDismissHovered ? Color.primary : Color.secondary)
          .frame(width: 20, height: 20)
          .background(
            isDismissHovered ? Color.primary.opacity(0.08) : Color.clear,
            in: Circle()
          )
      }
      .buttonStyle(TactilePressButtonStyle())
      .onHover { isDismissHovered = $0 }
      .accessibilityLabel("关闭提示")
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 10)
    .frame(maxWidth: 380, alignment: .leading)
    .fixedSize(horizontal: false, vertical: true)
    .background(
      .regularMaterial,
      in: RoundedRectangle(cornerRadius: WinnowMotion.cardCornerRadius, style: .continuous)
    )
    .overlay(
      RoundedRectangle(cornerRadius: WinnowMotion.cardCornerRadius, style: .continuous)
        .strokeBorder(
          colorScheme == .dark ? .white.opacity(0.14) : .black.opacity(0.08),
          lineWidth: 0.75
        ))
  }
}
