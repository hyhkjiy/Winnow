import AppKit
import SwiftUI

/// Nonactivating feedback leaves the source application (or restored window) in focus.
@MainActor
final class WorkNavigationNoticeController {
  private var panel: NSPanel?

  func close() { panel?.orderOut(nil) }

  func show(
    _ feedback: WorkNavigationFeedback,
    openCenter: @escaping () -> Void, retry: @escaping () -> Void
  ) {
    let panel: NSPanel
    if let existing = self.panel {
      panel = existing
    } else {
      panel = NSPanel(
        contentRect: NSRect(x: 0, y: 0, width: 430, height: 320),
        styleMask: [.titled, .closable, .nonactivatingPanel, .utilityWindow],
        backing: .buffered, defer: false)
      panel.title = "Winnow 连续处理"
      panel.isReleasedWhenClosed = false
      panel.hidesOnDeactivate = false
      panel.becomesKeyOnlyIfNeeded = true
      panel.level = .floating
      panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
      self.panel = panel
    }
    panel.contentView = NSHostingView(
      rootView: WorkNavigationNotice(
        feedback: feedback, openCenter: openCenter, retry: retry))
    if let screen = NSScreen.main {
      panel.setFrameTopLeftPoint(
        NSPoint(
          x: screen.visibleFrame.maxX - panel.frame.width - 20,
          y: screen.visibleFrame.maxY - 20))
    }
    panel.orderFrontRegardless()
  }
}

private struct WorkNavigationNotice: View {
  let feedback: WorkNavigationFeedback
  let openCenter: () -> Void
  let retry: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text(feedback.title).font(.headline)
      ScrollView {
        VStack(alignment: .leading, spacing: 12) {
          Text(feedback.message).font(.callout)
          if !feedback.targetClues.isEmpty {
            Text(feedback.targetClues).font(.caption).foregroundStyle(.secondary)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .textSelection(.enabled)
      }
      HStack {
        if !feedback.targetClues.isEmpty {
          Button("复制线索") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(feedback.targetClues, forType: .string)
          }
        }
        Spacer()
        if feedback.canRetry { Button("重试", action: retry) }
        Button("工作中心", action: openCenter)
      }
      .controlSize(.small)
    }
    .padding(18)
    .frame(width: 430, height: 320)
  }
}
