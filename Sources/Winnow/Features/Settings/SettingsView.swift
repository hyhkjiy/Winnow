import SwiftUI

struct SettingsView: View {
  @Bindable var settings: SettingsStore
  var model: SettingsViewModel

  var body: some View {
    TabView {
      generalTab
        .tabItem { Label("通用", systemImage: "gearshape") }
      websitesTab
        .tabItem { Label("网站与书签", systemImage: "globe") }
      permissionsTab
        .tabItem { Label("权限", systemImage: "lock.shield") }
    }
    .frame(width: 640, height: 560)
  }

  private var generalTab: some View {
    Form {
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
        LabeledContent("状态") {
          Text(model.siteLibrary.chromeBookmarkStatusText)
            .foregroundStyle(chromeStatusColor)
            .lineLimit(2)
        }
        LabeledContent("位置") {
          Text(model.siteLibrary.chromeBookmarkDirectoryURL?.path ?? "尚未选择")
            .lineLimit(1)
            .truncationMode(.middle)
            .textSelection(.enabled)
        }
        HStack {
          Button(
            model.siteLibrary.chromeBookmarkDirectoryURL == nil
              ? "授权 Chrome 数据目录…"
              : "更改 Chrome 授权…"
          ) {
            model.changeChromeDirectory()
          }
          Button {
            model.importChromeBookmarks()
          } label: {
            if model.isImporting {
              HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("正在导入…")
              }
            } else {
              Text("导入 Chrome 书签…")
            }
          }
          .disabled(model.isImporting)
        }
      } header: {
        Text("Chrome 书签")
      } footer: {
        Text("Chrome 将书签保存在受保护目录中。授权后 Winnow 只读取书签文件，不会修改 Chrome 数据。")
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
    }
    .formStyle(.grouped)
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

  private var chromeStatusColor: Color {
    switch model.siteLibrary.chromeBookmarkAccessState {
    case .available:
      return .secondary
    case .notGranted, .failed:
      return .orange
    }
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
