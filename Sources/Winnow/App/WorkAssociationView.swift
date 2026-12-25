import SwiftUI

enum WorkAssociationFormatting {
  static func formatLastSeen(_ raw: String) -> String {
    let withFractional = ISO8601DateFormatter()
    withFractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let date = withFractional.date(from: raw) {
      return date.formatted(date: .abbreviated, time: .shortened)
    }
    let standard = ISO8601DateFormatter()
    standard.formatOptions = [.withInternetDateTime]
    if let date = standard.date(from: raw) {
      return date.formatted(date: .abbreviated, time: .shortened)
    }
    return raw
  }
}

@MainActor
struct WorkAssociationView: View {
  let task: WorkItem
  let open: (WorkItem) -> Void

  @AppStorage("work.disabled.Bosun") private var bosunDisabled = false
  @AppStorage("work.disabled.Codex") private var codexDisabled = false
  @AppStorage("work.disabled.OpenCode") private var openCodeDisabled = false
  @AppStorage("work.disabled.Antigravity") private var antigravityDisabled = false
  @AppStorage("work.disabled.Claude Code") private var claudeCodeDisabled = false
  @AppStorage("work.disabled.Gemini CLI") private var geminiCLIDisabled = false
  @State private var result: WorkAssociationResult?
  @State private var loadedRequest: Request?

  private struct Request: Equatable {
    let task: WorkItem
    let disabled: [WorkSource]
  }

  private var request: Request {
    Request(
      task: task,
      disabled: [
        bosunDisabled ? .bosun : nil, codexDisabled ? .codex : nil,
        openCodeDisabled ? .openCode : nil, antigravityDisabled ? .antigravity : nil,
        claudeCodeDisabled ? .claudeCode : nil, geminiCLIDisabled ? .geminiCLI : nil,
      ].compactMap { $0 })
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Label("关联会话", systemImage: "link")
        .font(.subheadline.weight(.semibold))
      Text("仅按任务记录中的提供方与原生 ID 核实，不代表全部执行会话。")
        .font(.caption)
        .foregroundStyle(.secondary)
      if let result,
        loadedRequest?.task.key == request.task.key,
        loadedRequest?.disabled == request.disabled
      {
        ForEach(result.warnings, id: \.self) { warning in
          Text(warning)
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        if result.associations.isEmpty {
          Text("没有可核实的显式会话线索。")
            .font(.callout)
            .foregroundStyle(.secondary)
        }
        ForEach(result.associations) { association in
          Divider()
          associationRow(association)
        }
      } else {
        HStack(spacing: 8) {
          AgentThinkingOrbView(size: 14, tint: .secondary)
          Text("正在核实关联会话…").font(.callout).foregroundStyle(.secondary)
        }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(16)
    .winnowCard(cornerRadius: WinnowMotion.cardCornerRadius)
    .task(id: request) {
      let current = request
      if loadedRequest?.task.key != current.task.key || loadedRequest?.disabled != current.disabled
      {
        result = nil
        loadedRequest = nil
      }
      let worker = Task.detached(priority: .utility) {
        WorkAssociationSearch.load(
          task: current.task,
          home: FileManager.default.homeDirectoryForCurrentUser, disabled: current.disabled)
      }
      let loaded = await withTaskCancellationHandler {
        await worker.value
      } onCancel: {
        worker.cancel()
      }
      guard !Task.isCancelled, current == request else { return }
      result = loaded
      loadedRequest = current
    }
  }

  private func associationRow(_ association: WorkAssociation) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      if let target = association.target {
        Text(target.title.isEmpty ? "未命名会话" : target.title)
          .font(.callout.weight(.semibold))
          .textSelection(.enabled)
      }
      HStack(spacing: 8) {
        Text(
          association.reference.source?.rawValue
            ?? (association.reference.provider.isEmpty ? "提供方未知" : association.reference.provider)
        )
        .font(.caption.weight(.medium))
        if let target = association.target {
          Text("·")
            .font(.caption)
            .foregroundStyle(.tertiary)
          Text("会话状态：" + target.factStatus.label)
            .font(.caption)
            .foregroundStyle(.secondary)
        }
      }
      if let target = association.target {
        Button {
          guard !request.disabled.contains(.bosun), !request.disabled.contains(target.source) else {
            return
          }
          open(target)
        } label: {
          Label(
            target.url == nil ? "打开 \(target.source.rawValue)" : "进入会话",
            systemImage: "arrow.up.forward")
        }
        .disabled(request.disabled.contains(.bosun) || request.disabled.contains(target.source))
      }
      DisclosureGroup("核实线索详情") {
        VStack(alignment: .leading, spacing: 6) {
          Text(association.reference.nativeID)
            .font(.caption.monospaced())
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
          Text(association.reference.evidence)
            .font(.caption)
            .foregroundStyle(.secondary)
          if let seen = association.reference.lastSeen {
            Text("线索记录时间：" + WorkAssociationFormatting.formatLastSeen(seen))
              .font(.caption)
              .foregroundStyle(.secondary)
          }
          Text(association.limitation)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 4)
      }
      .font(.caption)
      .foregroundStyle(.secondary)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}
