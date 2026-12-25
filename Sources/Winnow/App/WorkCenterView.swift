import AppKit
import Combine
import SwiftUI

enum WorkRelativeTime {
  static func string(from date: Date, now: Date) -> String {
    let seconds = max(0, Int(now.timeIntervalSince(date)))
    if seconds < 60 { return "刚刚" }
    let minutes = seconds / 60
    if minutes < 60 { return "\(minutes) 分钟前" }
    let hours = minutes / 60
    if hours < 24 { return "\(hours) 小时前" }
    let days = hours / 24
    return "\(days) 天前"
  }
}

enum WorkPathFormatter {
  static func abbreviated(
    _ raw: String,
    home: String = FileManager.default.homeDirectoryForCurrentUser.path
  ) -> String {
    let path: String
    if raw.hasPrefix("file://"), let url = URL(string: raw), url.isFileURL {
      path = url.path
    } else {
      path = raw
    }
    if path == home { return "~" }
    if path.hasPrefix(home + "/") {
      return "~" + String(path.dropFirst(home.count))
    }
    return path
  }
}

enum WorkExcerptFormatter {
  private static let fileLinkPattern = try? NSRegularExpression(
    pattern: #"\[([^\[\]]+)\]\(file://[^)\s]*\)"#,
    options: []
  )

  static func simplifyFileLinks(in text: String) -> String {
    guard let regex = fileLinkPattern else { return text }
    let range = NSRange(text.startIndex..<text.endIndex, in: text)
    return regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: "$1")
  }

  static func attributedString(from raw: String) -> AttributedString {
    let simplified = simplifyFileLinks(in: raw)
    if let attributed = try? AttributedString(
      markdown: simplified,
      options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
    ) {
      return attributed
    }
    return AttributedString(simplified)
  }
}

extension View {
  fileprivate func bottomScrollFade(height: CGFloat = 20) -> some View {
    mask(
      VStack(spacing: 0) {
        Color.black
        LinearGradient(
          colors: [.black, .clear],
          startPoint: .top,
          endPoint: .bottom
        )
        .frame(height: height)
      }
    )
  }
}

@MainActor
struct WorkCenterView: View {
  @ObservedObject var model: WorkCenterModel
  let open: (WorkItem) -> Void
  var activateWindow: (WindowItem) -> Void = { _ in }
  var refresh: () -> Void = {}

  @State private var showsDetail = false
  @State private var showsCoverage = false
  @State private var relativeNow = Date()
  @State private var hoveredDestination: WorkCenterDestination?
  @State private var refreshSpinAngle: Double = 0
  @FocusState private var isSearchFocused: Bool
  @Namespace private var sidebarSelectionNS
  @Namespace private var sidebarHoverNS
  @Namespace private var filterChipNS
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    GeometryReader { geometry in
      let wide = geometry.size.width >= 960
      HStack(spacing: 0) {
        if wide {
          sidebar
            .frame(width: 216)
          Divider()
        }
        VStack(spacing: 0) {
          if wide {
            header(wide: true)
            Divider()
            HStack(spacing: 0) {
              workList(wide: true)
                .frame(width: min(390, max(300, geometry.size.width * 0.33)))
              Divider()
              detailPane(compact: false)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
          } else {
            ZStack {
              VStack(spacing: 0) {
                header(wide: false)
                Divider()
                workList(wide: false)
              }
              .offset(x: reduceMotion ? 0 : (showsDetail ? -18 : 0))
              .allowsHitTesting(!showsDetail)
              .accessibilityHidden(showsDetail)

              if showsDetail {
                detailPane(compact: true)
                  .frame(maxWidth: .infinity, maxHeight: .infinity)
                  .background(Color(nsColor: .windowBackgroundColor))
                  .shadow(color: .black.opacity(0.08), radius: 10, x: -3, y: 0)
                  .transition(
                    reduceMotion
                      ? .opacity
                      : .move(edge: .trailing)
                  )
                  .zIndex(2)
              }
            }
            .clipped()
            .animation(WinnowMotion.swiftUI(.fast, reduceMotion: reduceMotion), value: showsDetail)
          }
          Divider()
          coverageFooter
        }
      }
      .background(Color(nsColor: .windowBackgroundColor))
    }
    .task(id: model.isWindowVisible) {
      guard model.isWindowVisible else { return }
      relativeNow = Date()
      while !Task.isCancelled {
        do {
          try await Task.sleep(for: .seconds(30))
        } catch {
          return
        }
        guard !Task.isCancelled else { return }
        relativeNow = Date()
      }
    }
    .onChange(of: model.selection) { _, selection in
      if selection == nil { showsDetail = false }
    }
  }

  private var sidebar: some View {
    VStack(alignment: .leading, spacing: 14) {
      Label("工作中心", systemImage: "rectangle.3.group")
        .font(.headline)
        .padding(.horizontal, 14)
        .padding(.top, 18)

      VStack(alignment: .leading, spacing: 4) {
        sidebarGroupTitle("总览")
        sidebarButton(
          title: "需你介入",
          symbol: "exclamationmark.circle",
          destination: .needsAttention,
          isSelected: model.destination == .needsAttention,
          badge: model.attentionTotalCount > 0 ? cappedBadgeCount(model.attentionTotalCount) : nil,
          badgeColor: model.blockedTotalCount > 0 ? .orange : .accentColor
        ) {
          selectDestination(.needsAttention)
        }
        sidebarButton(
          title: "运行中",
          symbol: "play.circle",
          destination: .running,
          isSelected: model.destination == .running,
          badge: model.runningTotalCount > 0 ? cappedBadgeCount(model.runningTotalCount) : nil,
          badgeColor: model.stalledRunningCount > 0 ? .orange : .green,
          usesOrbIndicator: model.runningTotalCount > 0,
          orbPaused: !model.isWindowVisible || model.stalledRunningCount == model.runningTotalCount
        ) {
          selectDestination(.running)
        }
        sidebarButton(
          title: "全部会话",
          symbol: "square.stack",
          destination: .allSessions,
          isSelected: model.destination == .allSessions
        ) {
          selectDestination(.allSessions)
        }
        sidebarButton(
          title: "稍后处理",
          symbol: "clock",
          destination: .snoozed,
          isSelected: model.destination == .snoozed
        ) {
          selectDestination(.snoozed)
        }
      }
      .padding(.horizontal, 8)

      Divider()
        .padding(.horizontal, 12)

      VStack(alignment: .leading, spacing: 6) {
        sidebarGroupTitle("活跃项目")
          .padding(.horizontal, 8)
        if model.projectSummaries.isEmpty {
          Text("暂无活跃项目")
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 18)
            .padding(.vertical, 6)
        } else {
          ScrollView {
            LazyVStack(spacing: 3) {
              ForEach(model.projectSummaries) { summary in
                projectSidebarRow(summary)
              }
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 20)
          }
          .bottomScrollFade(height: 20)
        }
      }
      Spacer(minLength: 0)
    }
    .background(.bar)
  }

  private func cappedBadgeCount(_ count: Int) -> String {
    count > 99 ? "99+" : "\(count)"
  }

  private func selectDestination(_ destination: WorkCenterDestination) {
    withAnimation(WinnowMotion.swiftUI(.moderate, reduceMotion: reduceMotion)) {
      model.openDestination(destination)
      showsDetail = false
    }
  }

  private func sidebarGroupTitle(_ text: String) -> some View {
    Text(text)
      .font(.caption2.weight(.semibold))
      .foregroundStyle(.secondary)
      .padding(.horizontal, 10)
      .padding(.bottom, 2)
  }

  private func sidebarRowBackground(destination: WorkCenterDestination, isSelected: Bool)
    -> some View
  {
    let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
    return ZStack {
      if isSelected {
        shape
          .fill(Color.accentColor.opacity(0.13))
          .matchedGeometryEffect(id: "sidebar-selected", in: sidebarSelectionNS)
      } else if hoveredDestination == destination {
        shape
          .fill(Color.primary.opacity(0.055))
          .matchedGeometryEffect(id: "sidebar-hover", in: sidebarHoverNS)
      }
    }
  }

  private func sidebarButton(
    title: String,
    symbol: String,
    destination: WorkCenterDestination,
    isSelected: Bool,
    badge: String? = nil,
    badgeColor: Color = .secondary,
    usesOrbIndicator: Bool = false,
    orbPaused: Bool = false,
    action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      HStack(spacing: 8) {
        if usesOrbIndicator {
          AgentThinkingOrbView(
            size: 14,
            tint: badgeColor == .orange ? .orange : (isSelected ? .accentColor : .primary),
            paused: orbPaused
          )
          .frame(width: 16, height: 16)
        } else {
          Image(systemName: symbol)
            .frame(width: 16)
        }
        Text(title)
          .lineLimit(1)
        Spacer(minLength: 4)
        if let badge {
          Text(badge)
            .font(.caption2.weight(.semibold).monospacedDigit())
            .contentTransition(.numericText())
            .animation(WinnowMotion.swiftUI(.moderate, reduceMotion: reduceMotion), value: badge)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .foregroundStyle(badgeColor)
            .background(badgeColor.opacity(0.14), in: Capsule())
        }
      }
      .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
      .padding(.horizontal, 10)
      .padding(.vertical, 7)
      .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
      .background(sidebarRowBackground(destination: destination, isSelected: isSelected))
      .contentShape(Rectangle())
    }
    .buttonStyle(TactilePressButtonStyle())
    .onHover { hovering in
      withAnimation(
        hovering
          ? WinnowMotion.swiftUI(.fast, reduceMotion: reduceMotion)
          : WinnowMotion.swiftUIExit(.fast, reduceMotion: reduceMotion)
      ) {
        if hovering {
          hoveredDestination = destination
        } else if hoveredDestination == destination {
          hoveredDestination = nil
        }
      }
    }
    .accessibilityAddTraits(isSelected ? .isSelected : [])
  }

  private func projectSidebarRow(_ summary: WorkProjectSummary) -> some View {
    let destination = WorkCenterDestination.project(summary.id)
    let selected = model.destination == destination
    return Button {
      selectDestination(destination)
    } label: {
      HStack(spacing: 6) {
        Image(systemName: "folder")
          .font(.caption)
          .foregroundStyle(selected ? Color.accentColor : .secondary)
          .frame(width: 16)
        Text(summary.name)
          .lineLimit(1)
          .truncationMode(.middle)
        Spacer(minLength: 4)
        HStack(spacing: 4) {
          if summary.attentionCount > 0 {
            compactCountBadge(
              cappedBadgeCount(summary.attentionCount),
              color: summary.blockedCount > 0 ? .orange : .accentColor)
          }
          if summary.runningCount > 0 {
            compactCountBadge(
              cappedBadgeCount(summary.runningCount),
              color: summary.stalledCount > 0 ? .orange : .green)
          }
          if summary.attentionCount == 0 && summary.runningCount == 0 {
            Text(cappedBadgeCount(summary.totalCount))
              .font(.caption2.monospacedDigit())
              .contentTransition(.numericText())
              .animation(
                WinnowMotion.swiftUI(.moderate, reduceMotion: reduceMotion),
                value: summary.totalCount
              )
              .foregroundStyle(.secondary)
          }
        }
      }
      .font(.system(size: 12.5, weight: selected ? .semibold : .regular))
      .padding(.horizontal, 10)
      .padding(.vertical, 6)
      .foregroundStyle(selected ? Color.accentColor : Color.primary)
      .background(sidebarRowBackground(destination: destination, isSelected: selected))
      .contentShape(Rectangle())
    }
    .buttonStyle(TactilePressButtonStyle())
    .onHover { hovering in
      withAnimation(
        hovering
          ? WinnowMotion.swiftUI(.fast, reduceMotion: reduceMotion)
          : WinnowMotion.swiftUIExit(.fast, reduceMotion: reduceMotion)
      ) {
        if hovering {
          hoveredDestination = destination
        } else if hoveredDestination == destination {
          hoveredDestination = nil
        }
      }
    }
    .help(summary.canonicalPath ?? summary.name)
    .accessibilityAddTraits(selected ? .isSelected : [])
  }

  private func compactCountBadge(_ text: String, color: Color) -> some View {
    Text(text)
      .font(.caption2.weight(.semibold).monospacedDigit())
      .contentTransition(.numericText())
      .animation(WinnowMotion.swiftUI(.moderate, reduceMotion: reduceMotion), value: text)
      .padding(.horizontal, 5)
      .padding(.vertical, 1)
      .foregroundStyle(color)
      .background(color.opacity(0.14), in: Capsule())
  }

  private func header(wide: Bool) -> some View {
    VStack(alignment: .leading, spacing: 11) {
      HStack(spacing: 10) {
        if wide {
          Text(destinationTitle)
            .font(.title3.weight(.semibold))
            .lineLimit(1)
            .layoutPriority(1)
          if let path = model.activeProjectSummary?.canonicalPath {
            let shortPath = abbreviatedPath(path)
            Text(shortPath)
              .font(.caption)
              .foregroundStyle(.secondary)
              .lineLimit(1)
              .truncationMode(.middle)
              .help(shortPath)
          }
        } else {
          Picker("工作视图", selection: compactDestinationBinding) {
            Text("需你介入 (\(model.attentionTotalCount))").tag(WorkCenterDestination.needsAttention)
            Text("运行中 (\(model.runningTotalCount))").tag(WorkCenterDestination.running)
            Text("全部会话").tag(WorkCenterDestination.allSessions)
            Text("稍后处理").tag(WorkCenterDestination.snoozed)
            if !model.projectSummaries.isEmpty {
              Divider()
              ForEach(model.projectSummaries) { summary in
                Text(compactProjectLabel(summary.name)).tag(
                  WorkCenterDestination.project(summary.id)
                )
              }
            }
          }
          .labelsHidden()
          .frame(maxWidth: 220, alignment: .leading)
        }
        Text("\(model.displayedCount) 条")
          .font(.callout.monospacedDigit())
          .contentTransition(.numericText())
          .animation(
            WinnowMotion.swiftUI(.moderate, reduceMotion: reduceMotion),
            value: model.displayedCount
          )
          .foregroundStyle(.secondary)
          .fixedSize()
        Spacer(minLength: 0)
        Button {
          if !reduceMotion {
            withAnimation(.spring(duration: 0.26, bounce: 0)) {
              refreshSpinAngle += 360
            }
          }
          refresh()
        } label: {
          Image(systemName: "arrow.clockwise")
            .rotationEffect(.degrees(refreshSpinAngle))
        }
        .buttonStyle(.borderless)
        .fixedSize()
        .help("刷新工作动态与窗口")
        .accessibilityLabel("刷新")
      }
      .frame(height: 26)

      HStack(spacing: 8) {
        Image(systemName: "magnifyingglass")
          .foregroundStyle(isSearchFocused ? Color.accentColor : .secondary)
        TextField("搜索标题、项目、分支或原因", text: $model.query)
          .textFieldStyle(.plain)
          .focused($isSearchFocused)
          .accessibilityLabel("搜索工作")
        if hasNonQueryFilters {
          Button("清除筛选", action: clearFilters)
            .font(.caption.weight(.medium))
            .foregroundStyle(Color.accentColor)
            .buttonStyle(.plain)
            .fixedSize()
            .help("清除全部筛选条件")
        }
        if !model.query.isEmpty {
          Button {
            withAnimation(WinnowMotion.swiftUIExit(.fast, reduceMotion: reduceMotion)) {
              model.query = ""
            }
          } label: {
            Image(systemName: "xmark.circle.fill")
              .foregroundStyle(.secondary)
          }
          .buttonStyle(.plain)
          .transition(
            reduceMotion
              ? .opacity
              : .scale(scale: 0.85).combined(with: .opacity)
          )
          .help("清除搜索")
          .accessibilityLabel("清除搜索")
        }
      }
      .frame(height: 18)
      .padding(8)
      .background(
        Color(nsColor: .textBackgroundColor),
        in: RoundedRectangle(cornerRadius: 8, style: .continuous)
      )
      .overlay(
        RoundedRectangle(cornerRadius: 8, style: .continuous)
          .strokeBorder(
            isSearchFocused ? Color.accentColor.opacity(0.50) : .primary.opacity(0.08),
            lineWidth: isSearchFocused ? 1 : 0.75
          )
      )
      .shadow(
        color: isSearchFocused ? Color.accentColor.opacity(0.10) : .clear,
        radius: isSearchFocused ? 3 : 0,
        x: 0,
        y: 0
      )
      .animation(WinnowMotion.swiftUI(.fast, reduceMotion: reduceMotion), value: isSearchFocused)
      .animation(
        WinnowMotion.swiftUI(.fast, reduceMotion: reduceMotion), value: model.query.isEmpty)
    }
    .padding(16)
    .onChange(of: model.destination) { _, _ in showsDetail = false }
    .onChange(of: model.attentionFilter) { _, _ in showsDetail = false }
    .onChange(of: model.source) { _, _ in showsDetail = false }
    .onChange(of: model.query) { _, _ in showsDetail = false }
  }

  private func compactProjectLabel(_ name: String) -> String {
    let maxNameLength = 20
    guard name.count > maxNameLength else { return "项目 · \(name)" }
    let prefixCount = 10
    let suffixCount = maxNameLength - prefixCount - 1
    return "项目 · \(name.prefix(prefixCount))…\(name.suffix(suffixCount))"
  }

  private var compactDestinationBinding: Binding<WorkCenterDestination> {
    Binding(
      get: { model.destination },
      set: { model.openDestination($0) }
    )
  }

  private var destinationTitle: String {
    switch model.destination {
    case .needsAttention: "需你介入"
    case .running: "运行中"
    case .project: model.activeProjectSummary?.name ?? "项目"
    case .allSessions: "全部会话"
    case .snoozed: "稍后处理"
    }
  }

  private var attentionChips: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: 6) {
        filterChip(
          title: "全部",
          count: model.attentionTotalCount,
          selected: model.attentionFilter == nil
        ) {
          model.attentionFilter = nil
        }
        ForEach(
          [
            WorkCenterSection.attention, .possible, .unread, .review,
          ], id: \.rawValue
        ) { sub in
          let count = model.attentionSubcount(sub)
          if count > 0 || model.attentionFilter == sub {
            filterChip(
              title: sub == .attention ? "受阻与等你" : sub.rawValue,
              count: count,
              selected: model.attentionFilter == sub
            ) {
              model.attentionFilter = model.attentionFilter == sub ? nil : sub
            }
          }
        }
      }
    }
  }

  @ViewBuilder
  private var projectContextBars: some View {
    let sources = model.activeProjectSources
    if sources.count > 1 || model.source != nil {
      sourceChips(sources: sources)
    }
    let projectWindows = model.activeProjectWindows
    if !projectWindows.isEmpty {
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: 6) {
          Label("已开窗口", systemImage: "macwindow")
            .font(.caption2.weight(.medium))
            .foregroundStyle(.secondary)
          ForEach(projectWindows) { window in
            Button {
              activateWindow(window)
            } label: {
              HStack(spacing: 4) {
                Text(window.applicationName)
                  .fontWeight(.medium)
                Text(window.title)
                  .lineLimit(1)
                  .truncationMode(.middle)
                  .foregroundStyle(.secondary)
              }
              .font(.caption)
              .padding(.horizontal, 8)
              .padding(.vertical, 4)
              .frame(maxWidth: 220)
              .background(
                Color.primary.opacity(0.045),
                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
              )
              .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                  .strokeBorder(.primary.opacity(0.06), lineWidth: 0.75))
            }
            .buttonStyle(TactilePressButtonStyle())
            .help("切换到 \(window.applicationName) — \(window.title)")
          }
        }
      }
    }
  }

  private func sourceChips(sources: [WorkSource]) -> some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: 6) {
        filterChip(title: "全部来源", count: nil, selected: model.source == nil) {
          model.source = nil
        }
        ForEach(sources, id: \.rawValue) { source in
          filterChip(title: source.rawValue, count: nil, selected: model.source == source) {
            model.source = model.source == source ? nil : source
          }
        }
      }
    }
  }

  private func filterChip(
    title: String, count: Int?, selected: Bool, action: @escaping () -> Void
  ) -> some View {
    Button {
      withAnimation(WinnowMotion.swiftUI(.moderate, reduceMotion: reduceMotion)) {
        action()
      }
    } label: {
      HStack(spacing: 4) {
        Text(title)
        if let count {
          Text("\(count)")
            .font(.caption2.monospacedDigit())
            .contentTransition(.numericText())
            .animation(WinnowMotion.swiftUI(.moderate, reduceMotion: reduceMotion), value: count)
            .foregroundStyle(selected ? Color.accentColor : .secondary)
        }
      }
      .font(.caption.weight(.medium))
      .padding(.horizontal, 9)
      .padding(.vertical, 4)
      .foregroundStyle(selected ? Color.accentColor : Color.primary)
      .background {
        ZStack {
          if selected {
            Capsule()
              .fill(Color.accentColor.opacity(0.14))
              .overlay(Capsule().strokeBorder(Color.accentColor.opacity(0.32), lineWidth: 0.75))
              .matchedGeometryEffect(id: "active-chip", in: filterChipNS)
          } else {
            Capsule()
              .fill(Color.primary.opacity(0.048))
          }
        }
      }
      .contentShape(Capsule())
    }
    .buttonStyle(TactilePressButtonStyle())
  }

  private var hasNonQueryFilters: Bool {
    model.project != nil || model.source != nil || model.period != .all
      || model.attentionFilter != nil
  }

  private var hasActiveFilters: Bool {
    hasNonQueryFilters || !model.query.isEmpty
  }

  private var hasListFilterBar: Bool {
    switch model.destination {
    case .needsAttention, .allSessions:
      true
    case .project:
      model.activeProjectSources.count > 1 || model.source != nil
        || !model.activeProjectWindows.isEmpty
    case .running, .snoozed:
      false
    }
  }

  @ViewBuilder
  private var listFilterBar: some View {
    if model.destination == .needsAttention {
      attentionChips
    } else if case .project = model.destination {
      VStack(alignment: .leading, spacing: 8) {
        projectContextBars
      }
    } else if model.destination == .allSessions {
      sourceChips(sources: WorkSource.allCases.filter { $0 != .bosun })
    }
  }

  private func clearFilters() {
    model.clearFilters()
  }

  @ViewBuilder
  private func workList(wide: Bool) -> some View {
    VStack(spacing: 0) {
      if hasListFilterBar {
        listFilterBar
          .padding(.horizontal, 12)
          .padding(.vertical, 8)
        Divider()
      }
      if model.destination == .snoozed {
        deferredList(wide: wide)
      } else {
        ZStack {
          // Keep this List mounted beneath compact details so returning retains its scroll position.
          List(selection: $model.selection) {
            ForEach(model.groupedItems) { group in
              Section {
                ForEach(group.items, id: \.key) { item in
                  workRow(item)
                    .equatable()
                    .tag(item.key)
                    .modifier(
                      CompactRowTapModifier(enabled: !wide) {
                        model.selection = item.key
                        showsDetail = true
                      }
                    )
                    .listRowInsets(EdgeInsets(top: 8, leading: 14, bottom: 8, trailing: 14))
                }
              } header: {
                HStack {
                  Text(group.title)
                  Spacer()
                  Text("\(group.items.count)")
                    .monospacedDigit()
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
              }
            }
          }
          .listStyle(.inset)
          .transaction { $0.animation = nil }
          .onChange(of: model.selection) { _, key in
            if !wide && key != nil { showsDetail = true }
          }
          if model.items.isEmpty {
            emptyStateView(
              symbol: emptySymbol,
              title: emptyTitle,
              subtitle: emptySubtitle,
              showsClearFilters: hasActiveFilters
            )
          }
        }
      }
    }
  }

  private func emptyStateView(
    symbol: String, title: String, subtitle: String, showsClearFilters: Bool
  ) -> some View {
    VStack(spacing: 12) {
      Image(systemName: symbol)
        .font(.system(size: 30, weight: .light))
        .foregroundStyle(.secondary)
      Text(title)
        .font(.headline)
      Text(subtitle)
        .font(.callout)
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
      if showsClearFilters {
        Button("清除筛选", action: clearFilters)
      }
    }
    .padding(28)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Color(nsColor: .controlBackgroundColor))
  }

  private var emptySymbol: String {
    switch model.destination {
    case .needsAttention: "checkmark.circle"
    case .running: "play.slash"
    case .snoozed: "clock"
    default: "tray"
    }
  }

  private var emptyTitle: String {
    if hasActiveFilters { return "没有符合条件的工作" }
    switch model.destination {
    case .needsAttention: return "目前没有需要你介入的事项"
    case .running: return "当前没有运行中的 Agent"
    default: return "暂无工作记录"
    }
  }

  private var emptySubtitle: String {
    if hasActiveFilters { return "试试清除筛选或切换左侧视图。可用内容也受下方覆盖范围影响。" }
    switch model.destination {
    case .needsAttention: return "可以在左侧查看「运行中」或具体项目。可用内容受下方覆盖范围影响。"
    case .running: return "有新的执行中会话时会自动出现在这里。"
    default: return "请确认相关来源已开启，或查看下方覆盖范围。"
    }
  }

  private func deferredList(wide: Bool) -> some View {
    ZStack {
      List(selection: $model.selection) {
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
          .modifier(
            CompactRowTapModifier(enabled: !wide) {
              model.selection = record.id
              showsDetail = true
            }
          )
        }
      }
      .listStyle(.inset)
      .transaction { $0.animation = nil }
      .onChange(of: model.selection) { _, selection in
        if !wide && selection != nil { showsDetail = true }
      }
      if model.deferred.isEmpty {
        emptyStateView(
          symbol: "clock",
          title: "没有稍后处理的请求",
          subtitle: "在请求详情中选择“稍后处理”，到期后会重新核实来源。",
          showsClearFilters: false
        )
      }
    }
  }

  private func workRow(_ item: WorkItem) -> WorkRowView {
    let inProjectView: Bool =
      if case .project = model.destination { true } else { false }
    let contextText: String = {
      if inProjectView {
        if let branch = item.gitBranch, !branch.isEmpty { return branch }
        if let workspace = item.workspaces.first, !workspace.isEmpty {
          return abbreviatedPath(workspace)
        }
        return ""
      }
      return item.project.isEmpty ? "项目未知" : item.project
    }()

    return WorkRowView(
      source: item.source,
      badgeHex: SettingsStore.shared.sourceBadgeHex(for: item.source),
      contextText: contextText,
      relativeTimeText: WorkRelativeTime.string(from: item.updated, now: relativeNow),
      title: item.title.isEmpty ? "未命名会话" : item.title,
      factStatus: item.factStatus,
      stalledText: stalledLabel(for: item),
      isPossible: item.status == .possible,
      isWindowVisible: model.isWindowVisible,
      personalStateLabel: item.personalState != .none ? item.personalState.label : nil,
      statusReason: item.statusReason
    )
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
        .padding(14)
        Divider()
      }
      if let record = model.selectedDeferred, model.destination == .snoozed {
        deferredDetail(record)
      } else if let item = model.selected {
        WorkDetailView(
          item: item,
          displayPaths: model.selectedDisplayPaths,
          relatedWindows: model.selectedRelatedWindows,
          supportsPersonalActions: model.supportsPersonalActions,
          actionMessage: model.actionMessage,
          stalledText: stalledLabel(for: item),
          isWindowVisible: model.isWindowVisible,
          badgeHex: SettingsStore.shared.sourceBadgeHex(for: item.source),
          open: open,
          activateWindow: activateWindow,
          copyToClipboard: copyToClipboard,
          markViewed: { model.markViewed($0) },
          snooze: { model.snooze($0, until: $1) }
        )
      } else {
        VStack(spacing: 12) {
          Image(
            systemName: model.displayedCount == 0
              ? emptySymbol : "rectangle.and.text.magnifyingglass"
          )
          .font(.system(size: 36, weight: .light))
          .foregroundStyle(.tertiary)
          Text(model.displayedCount == 0 ? "当前没有可查看的工作" : "选择一条工作")
            .font(.headline)
          Text(
            model.displayedCount == 0
              ? "有符合条件的工作或切换其他视图后，这里会显示详情。"
              : "查看最近输出、报错原因、工作区路径和关联窗口。"
          )
          .font(.callout)
          .foregroundStyle(.secondary)
          .multilineTextAlignment(.center)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
  }

  private func abbreviatedPath(_ path: String) -> String {
    WorkPathFormatter.abbreviated(path)
  }

  private func copyToClipboard(_ text: String) {
    let pasteboard = NSPasteboard.general
    pasteboard.clearContents()
    pasteboard.setString(text, forType: .string)
  }

  private func stalledLabel(for item: WorkItem) -> String? {
    guard item.isStalledRunning(at: relativeNow) else { return nil }
    let minutes = max(1, Int(relativeNow.timeIntervalSince(item.updated) / 60))
    if minutes >= 60 {
      return "已静止 \(minutes / 60) 小时+"
    }
    return "已静止 \(minutes) 分钟"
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
          ViewThatFits(in: .vertical) {
            coveragePopoverContent
            ScrollView {
              coveragePopoverContent
            }
          }
          .frame(width: 320)
          .frame(maxHeight: 260)
        }
    }
    .font(.caption)
    .foregroundStyle(.secondary)
    .padding(.horizontal, 16)
    .padding(.vertical, 10)
    .background(.bar)
  }

  private var coveragePopoverContent: some View {
    VStack(alignment: .leading, spacing: 12) {
      Label("覆盖范围", systemImage: "info.circle")
        .font(.headline)
      Text(coverageText)
        .font(.callout)
        .textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
    }
    .foregroundStyle(.primary)
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(20)
  }

  private var coverageText: String {
    model.coverage.isEmpty ? "覆盖范围暂不可用，当前结果可能不完整。" : model.coverage
  }
}

private struct CompactRowTapModifier: ViewModifier {
  let enabled: Bool
  let action: () -> Void

  func body(content: Content) -> some View {
    if enabled {
      content
        .contentShape(Rectangle())
        .onTapGesture(perform: action)
    } else {
      content
    }
  }
}

private struct WorkRowView: View, Equatable {
  let source: WorkSource
  let badgeHex: String
  let contextText: String
  let relativeTimeText: String
  let title: String
  let factStatus: WorkStatus
  let stalledText: String?
  let isPossible: Bool
  var isWindowVisible: Bool = true
  let personalStateLabel: String?
  let statusReason: String?

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(alignment: .firstTextBaseline, spacing: 6) {
        WorkSourceBadge(source: source, hex: badgeHex)
        if !contextText.isEmpty {
          Text(contextText)
            .font(.caption.weight(.medium))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.middle)
        }
        Spacer(minLength: 8)
        Text(relativeTimeText)
          .font(.caption.monospacedDigit())
          .foregroundStyle(.secondary)
          .lineLimit(1)
      }
      Text(title)
        .font(.system(size: 13, weight: .semibold))
        .lineLimit(2)
        .frame(maxWidth: .infinity, alignment: .leading)
      HStack(spacing: 6) {
        WorkStatusBadge(
          status: factStatus,
          isStalled: stalledText != nil,
          isWindowVisible: isWindowVisible
        )
        if let stalledText {
          Text(stalledText)
            .font(.caption2.weight(.medium))
            .foregroundStyle(.orange)
            .lineLimit(1)
        }
        if isPossible {
          Text("模型推断")
            .font(.caption2)
            .foregroundStyle(.orange)
            .lineLimit(1)
        }
        if let personalStateLabel {
          Text(personalStateLabel)
            .font(.caption2)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
        if let statusReason, !statusReason.isEmpty {
          Text("· " + statusReason)
            .font(.caption2)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
        Spacer(minLength: 0)
      }
    }
    .padding(.vertical, 4)
    .accessibilityElement(children: .combine)
  }
}

@MainActor
private struct WorkDetailView: View {
  let item: WorkItem
  let displayPaths: [String]
  let relatedWindows: [WindowItem]
  let supportsPersonalActions: Bool
  let actionMessage: String
  let stalledText: String?
  var isWindowVisible: Bool = true
  let badgeHex: String
  let open: (WorkItem) -> Void
  let activateWindow: (WindowItem) -> Void
  let copyToClipboard: (String) -> Void
  let markViewed: (WorkItem) -> Void
  let snooze: (WorkItem, Date) -> Void

  @State private var detail: WorkDetailSnapshot?
  @State private var loadedDetailKey: String?
  @State private var detailItemKey: String?

  private var taskKey: String {
    "\(item.key)|\(item.updated.timeIntervalSince1970)|\(item.factStatus.rawValue)"
  }

  var body: some View {
    VStack(spacing: 0) {
      ScrollView {
        VStack(alignment: .leading, spacing: 18) {
          VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
              WorkSourceBadge(source: item.source, hex: badgeHex)
              if !item.project.isEmpty {
                Text("·")
                  .foregroundStyle(.tertiary)
                Text(item.project)
                  .font(.caption.weight(.medium))
                  .foregroundStyle(.secondary)
              }
              if let branch = item.gitBranch, !branch.isEmpty {
                Text(branch)
                  .font(.caption2.monospaced())
                  .padding(.horizontal, 6)
                  .padding(.vertical, 2)
                  .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 4))
                  .foregroundStyle(.secondary)
              }
            }
            Text(item.title.isEmpty ? "未命名会话" : item.title)
              .font(.title3.weight(.semibold))
              .textSelection(.enabled)
              .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
              WorkStatusBadge(
                status: item.factStatus,
                isStalled: stalledText != nil,
                isWindowVisible: isWindowVisible
              )
              if let stalledText {
                Label(stalledText, systemImage: "hourglass")
                  .font(.caption.weight(.medium))
                  .foregroundStyle(.orange)
              }
              if item.status == .possible {
                Label("模型 · 可能需回复", systemImage: "sparkles")
                  .font(.caption)
                  .foregroundStyle(.orange)
              }
              if item.personalState != .none {
                Text(item.personalState.label)
                  .font(.caption)
                  .foregroundStyle(.secondary)
              }
            }
          }

          inlineActionBar

          if let blocker = currentBlocker {
            detailCard("阻塞 / 报错原因", symbol: "exclamationmark.triangle", accent: .orange) {
              Text(blocker)
                .font(.callout)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            }
          }

          recentOutputCard

          if item.source == .bosun {
            WorkAssociationView(task: item, open: open)
          }

          locationAndWindowsCard
        }
        .frame(maxWidth: 700, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(22)
        .padding(.bottom, 20)
      }
      .bottomScrollFade(height: 20)
      .id(item.key)
    }
    .task(id: taskKey) {
      let currentKey = taskKey
      if detailItemKey != item.key {
        detailItemKey = item.key
        detail = nil
        loadedDetailKey = nil
      }
      let snapshotItem = item
      let worker = Task.detached(priority: .utility) {
        WorkDetailLoader.load(for: snapshotItem)
      }
      let loaded = await withTaskCancellationHandler {
        await worker.value
      } onCancel: {
        worker.cancel()
      }
      guard !Task.isCancelled else { return }
      if detail != loaded {
        detail = loaded
      }
      loadedDetailKey = currentKey
    }
  }

  private var currentBlocker: String? {
    if let err = detail?.errorMessage, !err.isEmpty { return err }
    if let reason = item.statusReason, !reason.isEmpty { return reason }
    return nil
  }

  @ViewBuilder
  private var recentOutputCard: some View {
    let isLoadingInitial =
      detailItemKey != item.key || (detail == nil && loadedDetailKey != taskKey)
    if isLoadingInitial {
      detailCard("最近输出", symbol: "text.bubble") {
        HStack(spacing: 8) {
          AgentThinkingOrbView(size: 14, tint: .secondary, paused: !isWindowVisible)
          Text("正在读取最近输出…")
            .font(.callout)
            .foregroundStyle(.secondary)
        }
      }
    } else if let excerpt = detail?.excerpt, !excerpt.isEmpty {
      detailCard(detail?.excerptLabel ?? "最近输出", symbol: "text.bubble") {
        Text(WorkExcerptFormatter.attributedString(from: excerpt))
          .font(.callout)
          .textSelection(.enabled)
          .fixedSize(horizontal: false, vertical: true)
      }
    } else if currentBlocker == nil, item.source != .bosun {
      detailCard("最近输出", symbol: "text.bubble") {
        Text(detail?.note ?? "暂无可读的最近输出。")
          .font(.callout)
          .foregroundStyle(.secondary)
      }
    }
  }

  private var inlineActionBar: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 8) {
        Button {
          open(item)
        } label: {
          Label(primaryOpenLabel, systemImage: "arrow.up.forward")
        }
        .buttonStyle(.borderedProminent)
        .help(navigationHint)

        if let clue = WorkItemOpener.clipboardClueDetail(for: item) {
          switch clue {
          case .title(let value):
            CopyFeedbackButton(title: "复制标题", help: "复制标题线索") {
              copyToClipboard(value)
            }
          case .identifier(let id):
            CopyFeedbackButton(title: "复制 ID", help: "复制会话 ID") {
              copyToClipboard(id)
            }
          }
        }

        if item.needsPersonalAttention {
          Button("标记已查看") { markViewed(item) }
            .disabled(item.requestKey == nil || !supportsPersonalActions)
          Menu("稍后处理") {
            Button("15 分钟后") { snooze(item, Date().addingTimeInterval(900)) }
            Button("1 小时后") { snooze(item, Date().addingTimeInterval(3600)) }
            Button("明天此时") { snooze(item, Date().addingTimeInterval(86400)) }
          }
          .disabled(item.requestKey == nil || !supportsPersonalActions)
        }
      }
      if item.needsPersonalAttention, item.requestKey == nil {
        Text("来源未提供稳定请求版本，暂不能保存“已查看”或“稍后处理”。")
          .font(.caption)
          .foregroundStyle(.secondary)
      }
      if !actionMessage.isEmpty {
        Text(actionMessage)
          .font(.callout)
          .foregroundStyle(.red)
      }
    }
  }

  private var locationAndWindowsCard: some View {
    detailCard("位置与关联窗口", symbol: "folder") {
      if !displayPaths.isEmpty {
        VStack(alignment: .leading, spacing: 6) {
          Text("工作区路径")
            .font(.caption)
            .foregroundStyle(.secondary)
          ForEach(displayPaths, id: \.self) { path in
            HStack(spacing: 8) {
              Text(abbreviatedPath(path))
                .font(.caption.monospaced())
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
              Spacer(minLength: 4)
              CopyFeedbackButton(help: "复制完整路径") {
                copyToClipboard(path)
              }
            }
          }
        }
      }

      HStack(spacing: 18) {
        detailMetadata("更新时间", value: item.updated.formatted(date: .abbreviated, time: .standard))
        detailMetadata("标识", value: item.nativeID)
      }

      Text(navigationHint)
        .font(.caption)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)

      if !relatedWindows.isEmpty {
        Divider().padding(.vertical, 2)
        Text("同项目已开窗口")
          .font(.caption)
          .foregroundStyle(.secondary)
        VStack(spacing: 6) {
          ForEach(relatedWindows) { window in
            Button {
              activateWindow(window)
            } label: {
              HStack(spacing: 8) {
                Image(systemName: "macwindow")
                  .foregroundStyle(.secondary)
                Text(window.applicationName)
                  .font(.caption.weight(.medium))
                Text(window.title)
                  .font(.caption)
                  .foregroundStyle(.secondary)
                  .lineLimit(1)
                  .truncationMode(.middle)
                Spacer(minLength: 8)
                Text("切换")
                  .font(.caption2)
                  .foregroundStyle(Color.accentColor)
              }
              .padding(.horizontal, 10)
              .padding(.vertical, 7)
              .background(
                Color.primary.opacity(0.045),
                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
              )
              .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                  .strokeBorder(.primary.opacity(0.06), lineWidth: 0.75))
            }
            .buttonStyle(TactilePressButtonStyle())
          }
        }
      }
    }
  }

  private var primaryOpenLabel: String {
    if item.url != nil {
      return item.source == .bosun ? "进入任务" : "直达会话"
    }
    if item.terminalHint != nil {
      return "直达终端"
    }
    if item.isCLI {
      return "复制恢复命令"
    }
    if item.source == .antigravity {
      return "直达会话"
    }
    return "打开 \(item.source.rawValue)"
  }

  private var navigationHint: String {
    if let url = item.url, let scheme = url.scheme, !scheme.isEmpty {
      return "支持直达链接定位（\(scheme)://）"
    }
    if item.terminalHint != nil {
      return "已绑定活动终端，点击将尝试直达原终端标签页"
    }
    if item.isCLI {
      if let command = item.resumeCommand {
        return "CLI 会话暂无活动终端绑定，点击将复制恢复命令（\(command)）"
      }
      return "CLI 会话暂无活动终端绑定，请在终端中恢复"
    }
    if item.source == .antigravity {
      return "支持直达会话（已开窗口 → 侧栏链接 → 会话搜索兜底）"
    }
    return "未提供会话直达链接，点击将打开 \(item.source.rawValue) 并复制标题"
  }

  private func abbreviatedPath(_ path: String) -> String {
    WorkPathFormatter.abbreviated(path)
  }

  private func detailCard<Content: View>(
    _ title: String, symbol: String, accent: Color? = nil, @ViewBuilder content: () -> Content
  ) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      Label(title, systemImage: symbol)
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(accent ?? .primary)
      content()
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(15)
    .winnowCard(accent: accent, cornerRadius: WinnowMotion.cardCornerRadius)
  }

  private func detailMetadata(_ label: String, value: String) -> some View {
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
}

private struct WorkStatusBadge: View, Equatable {
  let status: WorkStatus
  var isStalled: Bool = false
  var isWindowVisible: Bool = true

  var body: some View {
    HStack(spacing: 4) {
      if status == .running {
        AgentThinkingOrbView(
          size: 11,
          tint: isStalled ? .orange : .green,
          paused: !isWindowVisible || isStalled
        )
      }
      Text(status == .unread ? "已结束 · 未读" : status.label)
        .font(.caption2.weight(.medium))
        .lineLimit(1)
    }
    .padding(.horizontal, 7)
    .padding(.vertical, 3)
    .foregroundStyle(color)
    .background(color.opacity(0.11), in: Capsule())
  }

  private var color: Color {
    switch status {
    case .waiting, .blocked, .possible: .orange
    case .review, .unread: .accentColor
    case .running: isStalled ? .orange : .green
    case .ended, .unknown: .secondary
    }
  }
}
