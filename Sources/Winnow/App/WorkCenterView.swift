import SwiftUI

@MainActor
struct WorkCenterView: View {
  @ObservedObject var model: WorkCenterModel
  let open: (WorkItem) -> Void

  @State private var showsDetail = false
  @State private var showsCoverage = false

  var body: some View {
    GeometryReader { geometry in
      let wide = geometry.size.width >= 1000
      HStack(spacing: 0) {
        if wide {
          sidebar
            .frame(width: 176)
          Divider()
        }
        VStack(spacing: 0) {
          if wide || !showsDetail {
            header(wide: wide)
            Divider()
          }
          ZStack {
            HStack(spacing: 0) {
              workList(wide: wide)
                .frame(width: wide ? min(390, max(300, geometry.size.width * 0.32)) : nil)
                .opacity(!wide && showsDetail ? 0 : 1)
                .allowsHitTesting(wide || !showsDetail)
                .accessibilityHidden(!wide && showsDetail)
              if wide {
                Divider()
                detailPane(compact: false)
                  .frame(maxWidth: .infinity, maxHeight: .infinity)
              }
            }
            if !wide && showsDetail {
              detailPane(compact: true)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: .windowBackgroundColor))
            }
          }
          Divider()
          coverageFooter
        }
      }
      .background(Color(nsColor: .windowBackgroundColor))
    }
    .onChange(of: model.selection) { _, selection in
      if selection == nil { showsDetail = false }
    }
  }

  private var sidebar: some View {
    VStack(alignment: .leading, spacing: 18) {
      Label("工作中心", systemImage: "rectangle.3.group")
        .font(.headline)
        .padding(.horizontal, 16)
        .padding(.top, 22)
      VStack(spacing: 4) {
        ForEach(Array(WorkCenterSection.allCases), id: \.rawValue) { section in
          Button {
            model.section = section
            showsDetail = false
          } label: {
            HStack(spacing: 9) {
              Image(systemName: sectionSymbol(section))
                .frame(width: 18)
              Text(section.rawValue)
              Spacer(minLength: 0)
            }
            .font(.system(size: 13, weight: model.section == section ? .semibold : .regular))
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .foregroundStyle(model.section == section ? Color.accentColor : Color.primary)
            .background(
              model.section == section ? Color.accentColor.opacity(0.12) : Color.clear,
              in: RoundedRectangle(cornerRadius: 7)
            )
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .accessibilityAddTraits(model.section == section ? .isSelected : [])
        }
      }
      .padding(.horizontal, 8)
      Spacer(minLength: 16)
    }
    .background(.bar)
  }

  private func header(wide: Bool) -> some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack(spacing: 12) {
        if wide {
          Text(model.section.rawValue)
            .font(.title2.weight(.semibold))
        } else {
          Picker("工作视图", selection: $model.section) {
            ForEach(Array(WorkCenterSection.allCases), id: \.rawValue) { section in
              Text(section.rawValue).tag(section)
            }
          }
          .labelsHidden()
          .fixedSize()
        }
        Text("\(model.displayedCount) 条")
          .font(.callout.monospacedDigit())
          .foregroundStyle(.secondary)
        Spacer(minLength: 0)
      }
      HStack(spacing: 8) {
        Image(systemName: "magnifyingglass")
          .foregroundStyle(.secondary)
        TextField("搜索工作", text: $model.query)
          .textFieldStyle(.plain)
          .accessibilityLabel("搜索工作")
        if !model.query.isEmpty {
          Button {
            model.query = ""
          } label: {
            Image(systemName: "xmark.circle.fill")
              .foregroundStyle(.secondary)
          }
          .buttonStyle(.plain)
          .help("清除搜索")
          .accessibilityLabel("清除搜索")
        }
      }
      .padding(9)
      .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
      .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.primary.opacity(0.08)))
      ViewThatFits(in: .horizontal) {
        HStack(spacing: 10) { filters }
        VStack(alignment: .leading, spacing: 8) {
          projectFilter
          HStack(spacing: 12) {
            sourceFilter
            periodFilter
          }
        }
      }
      if hasFilters {
        HStack(spacing: 6) {
          Image(systemName: "line.3.horizontal.decrease.circle")
          Text("已应用筛选")
          Spacer()
          Button("清除筛选", action: clearFilters)
            .buttonStyle(.link)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
      }
    }
    .padding(18)
    .onChange(of: model.section) { _, _ in showsDetail = false }
    .onChange(of: model.project) { _, _ in showsDetail = false }
    .onChange(of: model.source) { _, _ in showsDetail = false }
    .onChange(of: model.period) { _, _ in showsDetail = false }
    .onChange(of: model.query) { _, _ in showsDetail = false }
  }

  @ViewBuilder
  private var filters: some View {
    projectFilter
    sourceFilter
    periodFilter
  }

  private var projectFilter: some View {
    Picker("项目", selection: $model.project) {
      Text("全部项目").tag(nil as String?)
      ForEach(model.projects, id: \.self) { project in
        Text(project.isEmpty ? "项目未知" : project).tag(Optional(project))
      }
    }
  }

  private var sourceFilter: some View {
    Picker("来源", selection: $model.source) {
      Text("全部来源").tag(nil as WorkSource?)
      ForEach(WorkSource.allCases, id: \.rawValue) { source in
        Text(source.rawValue).tag(Optional(source))
      }
    }
  }

  private var periodFilter: some View {
    Picker("时间", selection: $model.period) {
      ForEach(Array(WorkPeriod.allCases), id: \.rawValue) { period in
        Text(period.rawValue).tag(period)
      }
    }
  }

  private var hasFilters: Bool {
    model.project != nil || model.source != nil || !model.query.isEmpty
      || model.period != .all
  }

  private func clearFilters() {
    model.project = nil
    model.source = nil
    model.query = ""
    model.period = .all
  }

  @ViewBuilder
  private func workList(wide: Bool) -> some View {
    if model.section == .snoozed {
      deferredList(wide: wide)
    } else {
      ZStack {
        // Keep this List mounted beneath compact details so returning retains its scroll position.
        List(selection: $model.selection) {
          ForEach(model.items, id: \.key) { item in
            workRow(item)
              .tag(item.key)
              .contentShape(Rectangle())
              .onTapGesture {
                model.selection = item.key
                if !wide { showsDetail = true }
              }
              .listRowInsets(EdgeInsets(top: 10, leading: 14, bottom: 10, trailing: 14))
          }
        }
        .listStyle(.inset)
        .onChange(of: model.selection) { _, key in
          if !wide && key != nil { showsDetail = true }
        }
        if model.items.isEmpty {
          VStack(spacing: 12) {
            Image(systemName: "tray")
              .font(.system(size: 30, weight: .light))
              .foregroundStyle(.secondary)
            Text("没有符合条件的工作")
              .font(.headline)
            Text("试试其他视图或调整筛选。可用内容也受下方覆盖范围影响。")
              .font(.callout)
              .foregroundStyle(.secondary)
              .multilineTextAlignment(.center)
            if hasFilters {
              Button("清除筛选", action: clearFilters)
            }
          }
          .padding(28)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .background(Color(nsColor: .controlBackgroundColor))
        }
      }
    }

  }

  private func deferredList(wide: Bool) -> some View {
    List(selection: $model.selection) {
      if model.deferred.isEmpty {
        VStack(alignment: .leading, spacing: 8) {
          Label("没有稍后处理的请求", systemImage: "clock")
            .font(.headline)
          Text("在请求详情中选择“稍后处理”，到期后会重新核实来源。")
            .foregroundStyle(.secondary)
        }.padding(.vertical, 16)
      }
      ForEach(model.deferred) { record in
        VStack(alignment: .leading, spacing: 7) {
          Text(model.item(for: record)?.title ?? record.identity.resourceID)
            .font(.system(size: 13, weight: .semibold)).lineLimit(2)
          Text(record.identity.source.rawValue + " · " + record.state(at: Date()).label)
            .font(.caption).foregroundStyle(.secondary)
          if let until = record.snoozedUntil {
            Text(until, format: .dateTime.month().day().hour().minute())
              .font(.caption).foregroundStyle(.secondary)
          }
        }
        .padding(.vertical, 6)
        .tag(record.id)
        .contentShape(Rectangle())
        .onTapGesture {
          model.selection = record.id
          if !wide { showsDetail = true }
        }
      }
    }
    .listStyle(.inset)
    .onChange(of: model.selection) { _, selection in
      if !wide && selection != nil { showsDetail = true }
    }
  }

  private func workRow(_ item: WorkItem) -> some View {
    VStack(alignment: .leading, spacing: 7) {
      HStack(alignment: .firstTextBaseline, spacing: 8) {
        Text(item.project.isEmpty ? "项目未知" : item.project)
          .font(.caption.weight(.medium))
          .lineLimit(1)
          .truncationMode(.middle)
        Spacer(minLength: 8)
        Text(item.updated, style: .relative)
          .font(.caption)
          .foregroundStyle(.secondary)
          .lineLimit(1)
      }
      Text(item.title.isEmpty ? "未命名会话" : item.title)
        .font(.system(size: 13, weight: .semibold))
        .lineLimit(2)
        .frame(maxWidth: .infinity, alignment: .leading)
      HStack(spacing: 6) {
        statusBadge(item.factStatus)
        if item.personalState != .none {
          Text(item.personalState.label).font(.caption2).foregroundStyle(.secondary)
        }
        if item.status == .possible {
          Text("Jev 推断")
            .font(.caption2)
            .foregroundStyle(.orange)
        }
        Spacer(minLength: 4)
        Text(item.source.rawValue)
          .font(.caption)
          .foregroundStyle(.secondary)
      }
    }
    .padding(.vertical, 2)
    .help(item.title)
    .accessibilityElement(children: .combine)
  }

  @ViewBuilder
  private func detailPane(compact: Bool) -> some View {
    VStack(spacing: 0) {
      if compact {
        HStack {
          Button {
            showsDetail = false
          } label: {
            Label("返回列表", systemImage: "chevron.left")
          }
          .buttonStyle(.borderless)
          .keyboardShortcut(.escape, modifiers: [])
          Spacer()
        }
        .padding(16)
        Divider()
      }
      if let record = model.selectedDeferred, model.section == .snoozed {
        deferredDetail(record)
      } else if let item = model.selected {
        ScrollView {
          VStack(alignment: .leading, spacing: 24) {
            VStack(alignment: .leading, spacing: 12) {
              Text(item.source.rawValue)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
              Text(item.title.isEmpty ? "未命名会话" : item.title)
                .font(.title2.weight(.semibold))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
              HStack(spacing: 8) {
                statusBadge(item.factStatus)
                if item.status == .possible {
                  Label("Jev · 可能需回复", systemImage: "sparkles")
                    .font(.caption)
                    .foregroundStyle(.orange)
                }
              }
            }
            detailCard("关注原因", symbol: "scope") {
              Text(attentionReason(item))
                .font(.callout)
                .textSelection(.enabled)
              if item.status == .possible {
                Text("Jev 的推断独立于来源事实，需结合会话确认。")
                  .font(.caption)
                  .foregroundStyle(.secondary)
              }
            }
            detailCard("个人处置", symbol: "clock") {
              personalActions(item)
            }
            detailCard("来源与依据", symbol: "doc.text.magnifyingglass") {
              metadata("事实状态", value: factLabel(item.factStatus))
              metadata("项目", value: item.project.isEmpty ? "项目未知" : item.project)
              metadata("来源", value: item.source.rawValue)
              metadata("更新时间", value: item.updated.formatted(date: .abbreviated, time: .standard))
              metadata("会话标识", value: item.id)
              if let reply = item.reply,
                !reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
              {
                Divider().padding(.vertical, 4)
                Text("可用回复摘录")
                  .font(.caption.weight(.semibold))
                  .foregroundStyle(.secondary)
                Text(reply)
                  .font(.callout)
                  .textSelection(.enabled)
              }
            }
            if item.source == .bosun {
              WorkAssociationView(task: item, open: open)
            }
            detailCard("定位能力", symbol: "arrow.up.forward.app") {
              Text(
                item.url == nil
                  ? "仅可打开来源应用，无法直接定位这条会话。"
                  : "可通过来源提供的链接进入；实际定位由来源应用处理。"
              )
              .font(.callout)
              .foregroundStyle(.secondary)
            }
            detailCard("覆盖范围", symbol: "info.circle") {
              Text(coverageText)
                .font(.callout)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
            }
          }
          .frame(maxWidth: 680, alignment: .leading)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(24)
        }
        .id(item.key)
        Divider()
        HStack {
          Text(item.url == nil ? "仅打开应用（自动复制会话标题）" : "通过来源链接进入")
            .font(.caption)
            .foregroundStyle(.secondary)
          Spacer(minLength: 12)
          Button {
            open(item)
          } label: {
            Label(
              item.url == nil ? "打开 \(item.source.rawValue)" : "进入来源",
              systemImage: "arrow.up.forward")
          }
          .buttonStyle(.borderedProminent)
        }
        .padding(16)
      } else {
        VStack(spacing: 12) {
          Image(systemName: "rectangle.and.text.magnifyingglass")
            .font(.system(size: 36, weight: .light))
            .foregroundStyle(.tertiary)
          Text("选择一条工作")
            .font(.headline)
          Text("查看关注原因、来源事实和可用定位操作。")
            .font(.callout)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
  }

  private func deferredDetail(_ record: WorkPersonalRecord) -> some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 20) {
        Text(model.item(for: record)?.title ?? record.identity.resourceID)
          .font(.title2.weight(.semibold)).textSelection(.enabled)
        Text(record.state(at: Date()).label).font(.headline)
        Text(deferredExplanation(record)).foregroundStyle(.secondary)
        metadata("来源", value: record.identity.source.rawValue)
        metadata("资源标识", value: record.identity.resourceID)
        if let until = record.snoozedUntil {
          metadata("原定处理时间", value: until.formatted(date: .abbreviated, time: .shortened))
        }
        if record.resolution == .active || record.resolution == .pendingVerification {
          Button("恢复并重查来源") { model.restore(record) }
            .buttonStyle(.borderedProminent)
        }
        if !model.actionMessage.isEmpty {
          Text(model.actionMessage).foregroundStyle(.red).font(.callout)
        }
        Text("仅保存本机标识与时间，不发送答复，也不改变来源的已读、授权或任务状态。")
          .font(.caption).foregroundStyle(.secondary)
      }
      .frame(maxWidth: .infinity, alignment: .leading).padding(24)
    }
  }

  private func deferredExplanation(_ record: WorkPersonalRecord) -> String {
    switch record.state(at: Date()) {
    case .snoozed: "这次请求暂时移出当前待办。到期或提前恢复后会重新核实来源。"
    case .pendingVerification: "已到核实时间。来源离线、关闭或请求不在当前索引范围内时，无法确认它是否仍需处理；不会直接恢复旧请求。"
    case .resolved: "来源已报告这次请求不再需要处理，因此没有恢复到当前待办。"
    case .superseded: "同一资源已有新的请求版本。旧请求不会复活，新请求独立进入当前集合。"
    default: "这次请求已恢复。来源事实状态保持独立。"
    }
  }

  private func personalActions(_ item: WorkItem) -> some View {
    VStack(alignment: .leading, spacing: 12) {
      if item.personalState != .none {
        Text(item.personalState.label).font(.callout)
      }
      if item.needsPersonalAttention {
        HStack(spacing: 12) {
          Button("标记已查看") { model.markViewed(item) }
          Menu("稍后处理") {
            Button("15 分钟后") { model.snooze(item, until: Date().addingTimeInterval(900)) }
            Button("1 小时后") { model.snooze(item, until: Date().addingTimeInterval(3600)) }
            Button("明天此时") { model.snooze(item, until: Date().addingTimeInterval(86400)) }
          }
        }
        .disabled(item.requestKey == nil || !model.supportsPersonalActions)
        if item.requestKey == nil {
          Text("来源未提供稳定请求版本，暂不能保存这次请求的个人状态。")
            .font(.caption).foregroundStyle(.secondary)
        }
      }
      Text("已查看仍保留待答复事实；稍后处理只影响本机当前待办。")
        .font(.caption).foregroundStyle(.secondary)
      if !model.actionMessage.isEmpty {
        Text(model.actionMessage).font(.callout).foregroundStyle(.red)
      }
    }
  }

  private func detailCard<Content: View>(
    _ title: String, symbol: String, @ViewBuilder content: () -> Content
  ) -> some View {
    VStack(alignment: .leading, spacing: 12) {
      Label(title, systemImage: symbol)
        .font(.subheadline.weight(.semibold))
      content()
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(16)
    .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.primary.opacity(0.05)))
  }

  private func metadata(_ label: String, value: String) -> some View {
    VStack(alignment: .leading, spacing: 3) {
      Text(label)
        .font(.caption)
        .foregroundStyle(.secondary)
      Text(value)
        .font(.callout)
        .textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
    }
  }

  private var coverageFooter: some View {
    HStack(alignment: .top, spacing: 8) {
      Image(systemName: "info.circle")
      Text(coverageText)
        .lineLimit(2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .help(coverageText)
      Button("范围详情") { showsCoverage = true }
        .buttonStyle(.link)
        .fixedSize()
        .popover(isPresented: $showsCoverage) {
          ScrollView {
            VStack(alignment: .leading, spacing: 12) {
              Label("覆盖范围", systemImage: "info.circle")
                .font(.headline)
              Text(coverageText)
                .font(.callout)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(20)
          }
          .frame(width: 340, height: 240)
        }
    }
    .font(.caption)
    .foregroundStyle(.secondary)
    .padding(.horizontal, 16)
    .padding(.vertical, 10)
    .background(.bar)
  }

  private var coverageText: String {
    model.coverage.isEmpty ? "覆盖范围暂不可用，当前结果可能不完整。" : model.coverage
  }

  private func factLabel(_ status: WorkStatus) -> String {
    status == .unread ? "已结束 · 未读" : status.label
  }

  private func statusBadge(_ status: WorkStatus) -> some View {
    Text(factLabel(status))
      .font(.caption2.weight(.medium))
      .padding(.horizontal, 7)
      .padding(.vertical, 3)
      .foregroundStyle(statusColor(status))
      .background(statusColor(status).opacity(0.1), in: Capsule())
  }

  private func statusColor(_ status: WorkStatus) -> Color {
    switch status {
    case .waiting, .blocked, .possible: .orange
    case .review, .unread: .accentColor
    case .running: .green
    case .ended, .unknown: .secondary
    }
  }

  private func attentionReason(_ item: WorkItem) -> String {
    if item.status == .possible {
      return "Jev 推断这条会话可能需要你回复。来源事实状态为“\(factLabel(item.factStatus))”。"
    }
    switch item.factStatus {
    case .waiting: return "来源报告正在等待你回答。"
    case .blocked: return "来源报告工作受阻，需要你介入。"
    case .review: return "来源报告这项工作待验收。"
    case .unread: return "工作已结束，结果尚未阅读。"
    case .running: return "来源报告工作仍在运行。"
    case .ended: return "来源报告工作已结束。"
    case .unknown: return "来源未提供可确认的状态，请进入来源核实。"
    case .possible: return "这条会话可能需要回复，请进入来源核实。"
    }
  }

  private func sectionSymbol(_ section: WorkCenterSection) -> String {
    switch section {
    case .attention: "person.crop.circle.badge.exclamationmark"
    case .possible: "bubble.left.and.bubble.right"
    case .review: "checkmark.seal"
    case .unread: "envelope.badge"
    case .running: "play.circle"
    case .sessions: "square.stack"
    case .snoozed: "clock"
    }
  }
}
