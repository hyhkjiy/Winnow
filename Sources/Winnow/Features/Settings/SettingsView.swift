import SwiftUI

struct SettingsView: View {
  @Bindable var settings: SettingsStore
  @Bindable var model: SettingsViewModel
  @State private var pendingSourceColors: [WorkSource: Color] = [:]
  @State private var colorCommitTasks: [WorkSource: Task<Void, Never>] = [:]
  @State private var isConfirmingDeleteLocalModel = false

  var body: some View {
    TabView {
      generalTab
        .tabItem { Label("通用", systemImage: "gearshape") }
      websitesTab
        .tabItem { Label("网站与书签", systemImage: "globe") }
      permissionsTab
        .tabItem { Label("权限", systemImage: "lock.shield") }
      integrationsTab
        .tabItem { Label("工作动态", systemImage: "bolt.horizontal") }
    }
    .frame(minWidth: 640, minHeight: 560)
  }

  private var generalTab: some View {
    Form {
      Section {
        ForEach(HotKeyAction.allCases) { action in
          ShortcutRow(
            action: action,
            shortcut: settings.shortcut(for: action),
            isRecording: model.recordingAction == action,
            state: model.shortcutState(for: action),
            transientError: model.shortcutFeedback[action],
            isCustomized: settings.isShortcutCustomized(for: action),
            onStartRecording: { model.beginRecording(action) },
            onCapture: { model.commitShortcut($0, for: action) },
            onCancelRecording: { model.cancelShortcutRecording() },
            onClear: { model.clearShortcut(for: action) },
            onReset: { model.resetShortcut(for: action) }
          )
        }
        if model.hasCustomizedShortcuts {
          Button("全部恢复默认") {
            model.resetAllShortcuts()
          }
        }
      } header: {
        Text("快捷键")
      } footer: {
        Text(
          "点击录制快捷键时将暂停全局热键（按 Esc 取消）。若与其他应用或系统快捷键冲突将拒绝保存并保留原设置；部分使用事件监听的第三方启动器需实际按下核实。面板内循环切换子筛选固定使用 Tab / Shift+Tab（或 ⌘1–⌘6）。"
        )
      }

      Section {
        Toggle(
          "登录时自动启动",
          isOn: Binding(
            get: { model.launchAtLogin.isEnabled },
            set: { model.setLaunchAtLogin($0) }
          )
        )
        LabeledContent("状态") {
          Text(model.launchAtLogin.statusDescription)
            .foregroundStyle(.secondary)
        }
        if model.launchAtLogin.requiresApproval {
          Button("在系统设置中批准…") {
            model.openLoginItemsSettings()
          }
        }
      } header: {
        Text("启动")
      } footer: {
        Text("登录项由 macOS 管理，首次启用后可能需要在系统设置中批准。")
      }

      Section {
        Toggle("按 Control+Q 关闭前确认", isOn: $settings.requiresCloseConfirmation)
      } header: {
        Text("关闭操作")
      } footer: {
        Text("关闭窗口、标签或退出应用前显示确认，避免误操作。")
      }
    }
    .formStyle(.grouped)
  }

  private var websitesTab: some View {
    Form {
      Section {
        LabeledContent("位置") {
          Text(model.siteLibrary.catalogURL.path)
            .lineLimit(1)
            .truncationMode(.middle)
            .textSelection(.enabled)
        }
        LabeledContent("状态") {
          Text(siteStatusText)
            .foregroundStyle(hasSiteIssue ? Color.orange : Color.secondary)
            .lineLimit(2)
        }
        HStack {
          Button("更改…") { model.chooseSiteCatalog() }
          Button("在 Finder 中显示") { model.revealSiteCatalog() }
          Button("重新载入") { model.reloadSites() }
        }
      } header: {
        Text("网站目录")
      } footer: {
        Text("sites.json 保存网站目录；使用记录单独保存在 site-usage.json，不会改动受版本控制的目录文件。")
      }

      Section {
        ForEach(ChromiumBookmarkBrowser.allCases) { browser in
          VStack(alignment: .leading, spacing: 6) {
            Toggle(
              browser.displayName,
              isOn: Binding(
                get: { model.siteLibrary.isBookmarkBrowserEnabled(browser) },
                set: { model.setBookmarkBrowserEnabled($0, for: browser) }
              )
            )
            .fontWeight(.medium)

            if let path = model.siteLibrary.bookmarkDirectoryURL(for: browser)?.path {
              Text(path)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
            }

            Text(model.siteLibrary.bookmarkStatusText(for: browser))
              .font(.caption)
              .foregroundStyle(bookmarkStatusColor(for: browser))
              .lineLimit(2)

            HStack {
              Button(
                model.siteLibrary.bookmarkDirectoryURL(for: browser) == nil
                  ? "授权目录…"
                  : "更改目录…"
              ) {
                model.changeBookmarkDirectory(for: browser)
              }
              Button {
                model.importBookmarks(for: browser)
              } label: {
                if model.isImporting(browser) {
                  HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("正在导入…")
                  }
                } else {
                  Text("导入书签…")
                }
              }
              .disabled(model.isImporting(browser))
            }
          }
          .padding(.vertical, 2)
        }
      } header: {
        Text("浏览器书签")
      } footer: {
        Text("可同时启用 Google Chrome 和 ego lite 书签。开启后 Winnow 只读取已授权目录中的书签文件，不会修改浏览器数据。")
      }
    }
    .formStyle(.grouped)
  }

  private var permissionsTab: some View {
    Form {
      Section {
        PermissionRow(
          title: "辅助功能",
          detail: "用于读取窗口信息并切换窗口。",
          isGranted: model.permissions.isAccessibilityGranted,
          action: model.requestAccessibility
        )
        PermissionRow(
          title: "屏幕录制",
          detail: "用于发现其他 Space 中的窗口。授权后可能需要重新启动 Winnow。",
          isGranted: model.permissions.isScreenCaptureGranted,
          action: model.requestScreenCapture
        )
      } header: {
        Text("应用权限")
      } footer: {
        Text("窗口数据只在内存中处理。若权限未生效，请前往“系统设置 → 隐私与安全性”检查。")
      }

      Section {
        ForEach(model.permissions.browserAutomationStatuses) { entry in
          BrowserAutomationPermissionRow(
            entry: entry,
            isRequesting: model.permissions.requestingBrowserBundleIdentifiers.contains(
              entry.bundleIdentifier
            ),
            onRequest: { model.requestBrowserAutomation(for: entry.bundleIdentifier) },
            onOpenSettings: model.openBrowserAutomationSettings
          )
        }
        HStack {
          Button("打开“自动化”设置…") {
            model.openBrowserAutomationSettings()
          }
          Button("刷新状态") {
            model.refresh()
          }
        }
      } header: {
        Text("浏览器自动化")
      } footer: {
        Text(
          "用于搜索、切换和关闭 Google Chrome、ego lite 和 Safari 的标签页。macOS 仅在浏览器运行时报告自动化权限状态；Winnow 不会自动启动未运行的浏览器。"
        )
      }
    }
    .formStyle(.grouped)
    .onAppear {
      model.refreshIfStale()
    }
  }

  private var integrationsTab: some View {
    Form {
      Section {
        Toggle(
          "用模型推断是否需要回复",
          isOn: $settings.isReplyClassificationEnabled
        )
        Picker("推断方式", selection: $settings.replyClassifierBackend) {
          ForEach(ReplyClassifierBackend.allCases) { backend in
            Text(backend.displayName).tag(backend)
          }
        }
        switch settings.replyClassifierBackend {
        case .foundationModels:
          HookStatusRow(
            title: "Apple FoundationModels",
            detail: model.replyClassifierAvailability.detail,
            symbol: replyClassifierSymbol,
            symbolColor: replyClassifierColor,
            badge: model.replyClassifierAvailability.badge,
            badgeColor: replyClassifierColor
          )
          if model.replyClassifierAvailability == .appleIntelligenceNotEnabled {
            Button("打开系统设置…") {
              model.openAppleIntelligenceSettings()
            }
          }

        case .openAICompatible:
          TextField(
            "Base URL",
            text: $settings.replyClassifierOpenAIBaseURL,
            prompt: Text("http://127.0.0.1:11434/v1")
          )
          TextField(
            "模型名称",
            text: $settings.replyClassifierOpenAIModel,
            prompt: Text("例如 qwen2.5:0.5b 或 gpt-4o-mini")
          )
          HStack(spacing: 8) {
            SecureField(
              "API Key（可选）",
              text: $model.openAIAPIKeyInput,
              prompt: Text(model.hasStoredOpenAIAPIKey ? "已保存在钥匙串" : "本地服务通常可留空")
            )
            Button("保存") {
              model.saveOpenAIAPIKey()
            }
            if model.hasStoredOpenAIAPIKey {
              Button("清除") {
                model.clearOpenAIAPIKey()
              }
            }
          }
          HStack(spacing: 10) {
            Button("测试连接") {
              model.testOpenAIConnection()
            }
            .disabled(model.isTestingOpenAI)
            if model.isTestingOpenAI {
              ProgressView()
                .controlSize(.small)
            }
            if let feedback = model.openAITestFeedback {
              Text(feedback.message)
                .font(.callout)
                .foregroundStyle(feedback.isError ? .red : .green)
                .lineLimit(2)
            }
          }

        case .localGGUF:
          HookStatusRow(
            title: localModelTitle,
            detail: localModelDetail,
            symbol: localModelSymbol,
            symbolColor: localModelColor,
            badge: localModelBadge,
            badgeColor: localModelColor
          )
          Picker("下载源", selection: $settings.replyClassifierDownloadSource) {
            ForEach(LocalModelDownloadSource.allCases) { source in
              Text(source.displayName).tag(source)
            }
          }
          switch model.localModelState {
          case .downloading(let progress, let received, let total):
            VStack(alignment: .leading, spacing: 6) {
              ProgressView(value: progress)
              HStack {
                Text(model.formatByteProgress(received: received, total: total))
                  .font(.caption)
                  .foregroundStyle(.secondary)
                Spacer()
                Button("取消") {
                  model.cancelLocalModelDownload()
                }
              }
            }
          case .verifying:
            HStack(spacing: 8) {
              ProgressView()
                .controlSize(.small)
              Text("正在校验 SHA-256…")
                .font(.callout)
                .foregroundStyle(.secondary)
            }
          case .notDownloaded, .failed:
            HStack(spacing: 8) {
              Button("下载模型（约 469 MB）") {
                model.downloadLocalModel()
              }
              Button("选择本地 .gguf…") {
                model.chooseLocalModelFile()
              }
              if !settings.replyClassifierLocalModelPath.isEmpty {
                Button("恢复默认模型") {
                  model.resetLocalModelToDefault()
                }
              }
            }
          case .ready(_, _, let isCustom):
            HStack(spacing: 8) {
              Button("选择本地 .gguf…") {
                model.chooseLocalModelFile()
              }
              if isCustom {
                Button("恢复默认模型") {
                  model.resetLocalModelToDefault()
                }
              } else {
                Spacer()
                Button("删除已下载模型", role: .destructive) {
                  isConfirmingDeleteLocalModel = true
                }
                .foregroundStyle(.red)
              }
            }
          }
        }
      } header: {
        Text("回复推断")
      } footer: {
        Text(replyClassifierFooter)
      }

      Section {
        ForEach(WorkSource.allCases, id: \.self) { source in
          HStack(spacing: 12) {
            WorkSourceBadge(
              source: source,
              hex: displayedSourceBadgeHex(for: source))
            Spacer()
            if settings.isSourceBadgeColorCustomized(for: source)
              || pendingSourceColors[source] != nil
            {
              Button("恢复") {
                colorCommitTasks.removeValue(forKey: source)?.cancel()
                pendingSourceColors.removeValue(forKey: source)
                settings.setSourceBadgeHex(nil, for: source)
              }
              .buttonStyle(.borderless)
              .foregroundStyle(.secondary)
            }
            ColorPicker(
              "",
              selection: sourceColorBinding(for: source),
              supportsOpacity: false
            )
            .labelsHidden()
          }
        }
        if !settings.workSourceColorOverrides.isEmpty || !pendingSourceColors.isEmpty {
          Button("全部恢复默认") {
            for task in colorCommitTasks.values { task.cancel() }
            colorCommitTasks.removeAll()
            pendingSourceColors.removeAll()
            settings.resetAllSourceBadgeColors()
          }
        }
      } header: {
        Text("来源标签颜色")
      } footer: {
        Text("用于在搜索浮层和工作中心区分不同工具，支持自定义颜色或恢复默认。")
      }

      ForEach(HookIntegration.allCases) { integration in
        HookIntegrationSection(
          status: model.hookStatus(for: integration),
          onInstall: { model.installHook(integration) },
          onUninstall: { model.uninstallHook(integration) },
          onCopyManual: { model.copyManualHookCommand(integration) },
          onReveal: { model.revealHookConfig(integration) }
        )
      }

      Section {
        HookStatusRow(
          title: "Antigravity",
          detail: model.antigravityDetected
            ? "已检测到本地会话数据库，变更时会自动刷新。"
            : "未检测到 ~/.gemini/antigravity/conversation_summaries.db。",
          symbol: model.antigravityDetected ? "checkmark.circle.fill" : "minus.circle.fill",
          symbolColor: model.antigravityDetected ? .green : .secondary,
          badge: model.antigravityDetected ? "自动监听中（无需配置）" : "未检测到数据",
          badgeColor: model.antigravityDetected ? .green : .secondary
        )
        if !model.permissions.isAccessibilityGranted {
          HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
              .foregroundStyle(.orange)
            Text("直达会话需要辅助功能权限，未授权时会自动退回仅打开应用。")
              .font(.callout)
              .foregroundStyle(.secondary)
            Spacer()
            Button("去授权") {
              model.requestAccessibility()
            }
            .controlSize(.small)
          }
        }
      } header: {
        Text("Antigravity")
      } footer: {
        Text("Winnow 自动监听 Antigravity 本地数据库变更，无需安装插件或修改配置。点击会话时依次尝试已开窗口、侧栏精确链接与会话搜索兜底，遇到同名歧义时停留在搜索弹窗供确认。")
      }

      Section {
        LabeledContent("Hook 入口") {
          Text(model.hookLinkPath)
            .lineLimit(1)
            .truncationMode(.middle)
            .textSelection(.enabled)
        }
        Button("刷新状态") {
          model.refresh()
        }
      } header: {
        Text("公共入口")
      } footer: {
        Text("所有已启用的 Hook 共用此软链入口上报事件；卸载全部集成后自动清理。")
      }
    }
    .formStyle(.grouped)
    .onAppear {
      model.refreshIfStale()
    }
    .onDisappear {
      flushPendingSourceColors()
    }
    .confirmationDialog(
      "确定删除已下载的本地模型？",
      isPresented: $isConfirmingDeleteLocalModel,
      titleVisibility: .visible
    ) {
      Button("删除已下载模型", role: .destructive) {
        model.deleteLocalModel()
      }
      Button("取消", role: .cancel) {}
    } message: {
      Text("删除后如需再次使用本地 GGUF 推断，需要重新下载约 469 MB 的模型文件。")
    }
  }

  private var replyClassifierSymbol: String {
    switch model.replyClassifierAvailability {
    case .available: "checkmark.circle.fill"
    case .unsupportedOS, .deviceNotEligible: "minus.circle.fill"
    case .modelNotReady: "arrow.down.circle.fill"
    case .appleIntelligenceNotEnabled, .unavailable: "exclamationmark.triangle.fill"
    }
  }

  private var replyClassifierColor: Color {
    switch model.replyClassifierAvailability {
    case .available: .green
    case .unsupportedOS, .deviceNotEligible: .secondary
    case .modelNotReady, .appleIntelligenceNotEnabled, .unavailable: .orange
    }
  }

  private var replyClassifierFooter: String {
    switch settings.replyClassifierBackend {
    case .foundationModels:
      "默认关闭。开启后，仅对最近一天内已结束或未读的 Codex、OpenCode 助手末条回复（末尾最多 1500 字符）使用 macOS 内置 Apple FoundationModels 在本机推断，不联网、不保存回复正文。"
    case .openAICompatible:
      "默认关闭。开启后，仅将最近一天内已结束或未读的 Codex、OpenCode 助手末条回复（末尾最多 1500 字符）发送至你配置的 OpenAI 兼容 /chat/completions 接口；API Key 保存在 macOS 钥匙串中，不保存回复正文。"
    case .localGGUF:
      "默认关闭。开启后，使用本机内置 llama.cpp 推理引擎（空闲 3 分钟自动释放内存）离线推断最近一天内 Codex、OpenCode 助手末条回复（末尾最多 1500 字符），不联网、不保存回复正文。"
    }
  }

  private var localModelTitle: String {
    if case .ready(let url, _, true) = model.localModelState {
      return url.lastPathComponent
    }
    return LocalModelSpec.default.name
  }

  private var localModelDetail: String {
    switch model.localModelState {
    case .notDownloaded:
      "尚未下载。点击下方按钮将从所选镜像下载约 469 MB 的 GGUF 模型并校验 SHA-256。"
    case .downloading:
      "正在从 \(settings.replyClassifierDownloadSource.displayName) 下载模型文件…"
    case .verifying:
      "下载完成，正在验证 SHA-256 完整性…"
    case .ready(let url, let fileSize, let isCustom):
      "\(isCustom ? "自定义文件" : "已就绪")（\(ByteCountFormatter.string(fromByteCount: fileSize, countStyle: .file))）：\(url.path)"
    case .failed(let message):
      message
    }
  }

  private var localModelSymbol: String {
    switch model.localModelState {
    case .notDownloaded: "arrow.down.circle"
    case .downloading, .verifying: "arrow.down.circle.fill"
    case .ready: "checkmark.circle.fill"
    case .failed: "exclamationmark.triangle.fill"
    }
  }

  private var localModelColor: Color {
    switch model.localModelState {
    case .notDownloaded: .secondary
    case .downloading, .verifying: .accentColor
    case .ready: .green
    case .failed: .orange
    }
  }

  private var localModelBadge: String {
    switch model.localModelState {
    case .notDownloaded: "未下载"
    case .downloading: "下载中"
    case .verifying: "校验中"
    case .ready(_, _, let isCustom): isCustom ? "自定义" : "已就绪"
    case .failed: "失败"
    }
  }

  private func displayedSourceBadgeHex(for source: WorkSource) -> String {
    if let pending = pendingSourceColors[source],
      let hex = WorkSourceBadgePalette.hex(from: pending)
    {
      return hex
    }
    return settings.sourceBadgeHex(for: source)
  }

  private func sourceColorBinding(for source: WorkSource) -> Binding<Color> {
    Binding(
      get: {
        pendingSourceColors[source]
          ?? WorkSourceBadgePalette.swiftUIColor(hex: settings.sourceBadgeHex(for: source))
      },
      set: { newColor in
        pendingSourceColors[source] = newColor
        colorCommitTasks.removeValue(forKey: source)?.cancel()
        // 拖动 ColorPicker 会每帧回调；本地立即预览，持久化与全局重绘防抖 150ms 提交。
        colorCommitTasks[source] = Task { @MainActor in
          do {
            try await Task.sleep(for: .milliseconds(150))
          } catch {
            return
          }
          guard !Task.isCancelled else { return }
          commitPendingSourceColor(for: source)
        }
      })
  }

  private func commitPendingSourceColor(for source: WorkSource) {
    colorCommitTasks.removeValue(forKey: source)
    guard let pending = pendingSourceColors.removeValue(forKey: source),
      let hex = WorkSourceBadgePalette.hex(from: pending)
    else { return }
    settings.setSourceBadgeHex(hex, for: source)
  }

  private func flushPendingSourceColors() {
    let pendingSources = Array(pendingSourceColors.keys)
    for task in colorCommitTasks.values { task.cancel() }
    colorCommitTasks.removeAll()
    for source in pendingSources {
      commitPendingSourceColor(for: source)
    }
  }

  private var siteStatusText: String {
    if model.siteLibrary.statusMessage.isEmpty {
      return "\(model.siteLibrary.sites.count) 个网站"
    }
    return model.siteLibrary.statusMessage
  }

  private var hasSiteIssue: Bool {
    !model.siteLibrary.statusMessage.isEmpty
  }

  private func bookmarkStatusColor(for browser: ChromiumBookmarkBrowser) -> Color {
    guard model.siteLibrary.isBookmarkBrowserEnabled(browser) else {
      return .secondary
    }
    switch model.siteLibrary.bookmarkAccessState(for: browser) {
    case .available:
      return .secondary
    case .notGranted, .failed:
      return .orange
    }
  }
}

private struct ShortcutRow: View {
  let action: HotKeyAction
  let shortcut: KeyShortcut?
  let isRecording: Bool
  let state: ShortcutRegistrationState
  let transientError: String?
  let isCustomized: Bool
  let onStartRecording: () -> Void
  let onCapture: (KeyShortcut) -> Void
  let onCancelRecording: () -> Void
  let onClear: () -> Void
  let onReset: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(alignment: .center, spacing: 8) {
        VStack(alignment: .leading, spacing: 2) {
          Text(action.title)
          Text(action.subtitle)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        Spacer(minLength: 12)
        if isCustomized {
          Button("恢复") {
            onReset()
          }
          .buttonStyle(.borderless)
          .foregroundStyle(.secondary)
          .help("恢复默认快捷键")
        }
        ShortcutRecorderView(
          shortcut: shortcut,
          isRecording: isRecording,
          onStartRecording: onStartRecording,
          onCapture: onCapture,
          onCancel: onCancelRecording
        )
        .frame(height: 26)
        Button {
          onClear()
        } label: {
          Image(systemName: "xmark.circle.fill")
            .foregroundStyle(.secondary)
            .frame(width: 20, height: 20)
        }
        .buttonStyle(.plain)
        .frame(width: 20, height: 20)
        .opacity(shortcut != nil ? 1 : 0)
        .disabled(shortcut == nil)
        .accessibilityHidden(shortcut == nil)
        .help("清除快捷键")
        .accessibilityLabel("清除\(action.title)快捷键")
      }
      if let transientError {
        Text(transientError)
          .font(.caption)
          .foregroundStyle(.red)
      } else if case .failed(let message) = state {
        Text(message)
          .font(.caption)
          .foregroundStyle(.red)
      } else if case .activeWithWarning(let warning) = state {
        Text(warning)
          .font(.caption)
          .foregroundStyle(.orange)
      }
    }
    .padding(.vertical, 2)
  }
}

private struct PermissionRow: View {
  let title: String
  let detail: String
  let isGranted: Bool
  let action: () -> Void

  var body: some View {
    HStack(alignment: .top, spacing: 12) {
      Image(systemName: isGranted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
        .foregroundStyle(isGranted ? Color.green : Color.orange)
        .font(.title3)
      VStack(alignment: .leading, spacing: 3) {
        Text(title)
        Text(detail)
          .font(.callout)
          .foregroundStyle(.secondary)
      }
      Spacer()
      if isGranted {
        Text("已授权")
          .foregroundStyle(.green)
      } else {
        Button("请求权限", action: action)
      }
    }
    .padding(.vertical, 2)
  }
}

private struct BrowserAutomationPermissionRow: View {
  let entry: BrowserAutomationPermissionEntry
  let isRequesting: Bool
  let onRequest: () -> Void
  let onOpenSettings: () -> Void

  var body: some View {
    HStack(alignment: .top, spacing: 12) {
      Image(systemName: iconName)
        .foregroundStyle(iconColor)
        .font(.title3)
      VStack(alignment: .leading, spacing: 3) {
        Text(entry.name)
        Text(detailText)
          .font(.callout)
          .foregroundStyle(.secondary)
      }
      Spacer()
      trailingControl
    }
    .padding(.vertical, 2)
  }

  private var iconName: String {
    switch entry.status {
    case .granted:
      return "checkmark.circle.fill"
    case .notDetermined:
      return "exclamationmark.triangle.fill"
    case .denied:
      return "xmark.circle.fill"
    case .notRunning, .notInstalled:
      return "minus.circle.fill"
    case .unavailable:
      return "questionmark.circle.fill"
    }
  }

  private var iconColor: Color {
    switch entry.status {
    case .granted:
      return .green
    case .notDetermined:
      return .orange
    case .denied:
      return .red
    case .notRunning, .notInstalled, .unavailable:
      return .secondary
    }
  }

  private var detailText: String {
    switch entry.status {
    case .granted:
      return "已允许搜索、切换和关闭标签页。"
    case .notDetermined:
      return "尚未授权，请求后系统会弹出确认框。"
    case .denied:
      return "已被系统拒绝，请在系统设置的“自动化”中开启。"
    case .notRunning:
      return "浏览器未运行，启动后可检测状态或请求授权。"
    case .notInstalled:
      return "未检测到此浏览器。"
    case .unavailable:
      return "暂时无法读取授权状态，请刷新或在系统设置中检查。"
    }
  }

  @ViewBuilder
  private var trailingControl: some View {
    switch entry.status {
    case .granted:
      Text("已授权")
        .foregroundStyle(.green)
    case .notDetermined:
      if isRequesting {
        HStack(spacing: 6) {
          ProgressView().controlSize(.small)
          Text("等待确认…")
        }
        .foregroundStyle(.secondary)
      } else {
        Button("请求权限", action: onRequest)
      }
    case .denied, .unavailable:
      Button("前往设置…", action: onOpenSettings)
    case .notRunning:
      Text("未运行")
        .foregroundStyle(.secondary)
    case .notInstalled:
      Text("未安装")
        .foregroundStyle(.secondary)
    }
  }
}

private struct HookIntegrationSection: View {
  let status: HookIntegrationStatus
  let onInstall: () -> Void
  let onUninstall: () -> Void
  let onCopyManual: () -> Void
  let onReveal: () -> Void

  var body: some View {
    Section {
      HookStatusRow(
        title: status.cliDetected
          ? status.integration.displayName
          : "\(status.integration.displayName)（未检测到命令）",
        detail: detailText,
        symbol: symbolName,
        symbolColor: symbolColor,
        badge: badgeText,
        badgeColor: badgeColor
      )
      if let summary = status.summary {
        LabeledContent("最近事件") {
          Text(summary)
            .foregroundStyle(.secondary)
        }
      }
      LabeledContent(status.integration == .openCode ? "插件位置" : "配置文件") {
        Text(status.configPath)
          .lineLimit(1)
          .truncationMode(.middle)
          .textSelection(.enabled)
      }
      HStack {
        switch status.state {
        case .notInstalled:
          Button("一键安装", action: onInstall)
            .buttonStyle(.borderedProminent)
          Button("复制手动命令", action: onCopyManual)
          Button("在 Finder 中显示", action: onReveal)
        case .needsUpdate:
          Button("更新配置", action: onInstall)
            .buttonStyle(.borderedProminent)
          Button("卸载", role: .destructive, action: onUninstall)
          Button("在 Finder 中显示", action: onReveal)
        case .installed:
          Button("卸载", role: .destructive, action: onUninstall)
          Button("复制手动命令", action: onCopyManual)
          Button("在 Finder 中显示", action: onReveal)
        case .externalConflict, .invalidConfig:
          Button("在 Finder 中显示", action: onReveal)
        }
      }
      if let message = status.feedbackMessage {
        Text(message)
          .font(.callout)
          .foregroundStyle(.secondary)
      }
    } header: {
      Text(status.integration.displayName)
    } footer: {
      Text(footerText)
    }
  }

  private var detailText: String {
    switch status.state {
    case .installed:
      "已配置 Hook 与入口软链，等待授权、问答或回合结束时会实时推送到 Winnow。"
    case .needsUpdate:
      "Hook 配置或 Winnow 路径已变更，建议更新配置。"
    case .notInstalled:
      status.integration == .openCode
        ? "尚未安装插件，目前仅每 30 秒或数据库变更时刷新快照。"
        : "尚未配置 Hook，点击一键安装将增量合并进现有配置并自动备份。"
    case .externalConflict:
      "检测到非 Winnow 管理的 winnow.ts 文件，请检查后再操作。"
    case .invalidConfig:
      "现有配置文件无法解析为合法 JSON 对象，请检查后再操作。"
    }
  }

  private var symbolName: String {
    switch status.state {
    case .installed: "checkmark.circle.fill"
    case .needsUpdate, .externalConflict, .invalidConfig: "exclamationmark.triangle.fill"
    case .notInstalled: "minus.circle.fill"
    }
  }

  private var symbolColor: Color {
    switch status.state {
    case .installed: .green
    case .needsUpdate, .externalConflict, .invalidConfig: .orange
    case .notInstalled: .secondary
    }
  }

  private var badgeText: String {
    switch status.state {
    case .installed: "已安装"
    case .needsUpdate: "需要更新"
    case .notInstalled: "未安装"
    case .externalConflict: "存在同名文件"
    case .invalidConfig: "配置格式异常"
    }
  }

  private var badgeColor: Color {
    switch status.state {
    case .installed: .green
    case .needsUpdate, .externalConflict, .invalidConfig: .orange
    case .notInstalled: .secondary
    }
  }

  private var footerText: String {
    switch status.integration {
    case .openCode:
      "仅写入独立插件文件 winnow.ts，不会修改你的 opencode.json。安装或卸载后需重启 OpenCode 生效。"
    case .codex:
      "仅增量合并 ~/.codex/hooks.json，不会修改 config.toml。首次触发新 Hook 时需在 Codex TUI 中确认一次信任。"
    case .claudeCode:
      "仅增量合并 ~/.claude/settings.json，保留已有 Hook 并自动备份至 .winnow.bak。"
    case .geminiCLI:
      "仅增量合并 ~/.gemini/settings.json，保留已有 Hook 并自动备份至 .winnow.bak。Hook 会输出 {} 以满足 Gemini CLI 的 JSON 协议要求。"
    }
  }
}

private struct HookStatusRow: View {
  let title: String
  let detail: String
  let symbol: String
  let symbolColor: Color
  let badge: String
  let badgeColor: Color

  var body: some View {
    HStack(alignment: .top, spacing: 12) {
      Image(systemName: symbol)
        .foregroundStyle(symbolColor)
        .font(.title3)
      VStack(alignment: .leading, spacing: 3) {
        Text(title)
        Text(detail)
          .font(.callout)
          .foregroundStyle(.secondary)
      }
      Spacer()
      Text(badge)
        .foregroundStyle(badgeColor)
    }
    .padding(.vertical, 2)
  }
}
