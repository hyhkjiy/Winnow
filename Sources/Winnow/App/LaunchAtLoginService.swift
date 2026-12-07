import Foundation
import Observation
import ServiceManagement

@MainActor
@Observable
final class LaunchAtLoginService {
  private(set) var status: SMAppService.Status

  init(status: SMAppService.Status = SMAppService.mainApp.status) {
    self.status = status
  }

  var isEnabled: Bool {
    status == .enabled || status == .requiresApproval
  }

  var requiresApproval: Bool {
    status == .requiresApproval
  }

  var statusDescription: String {
    switch status {
    case .enabled:
      return "已启用"
    case .requiresApproval:
      return "等待在系统设置中批准"
    case .notRegistered:
      return "未启用"
    case .notFound:
      return "当前不可用"
    @unknown default:
      return "状态未知"
    }
  }

  func refresh() {
    status = SMAppService.mainApp.status
  }

  /// Returns true when the system requires the user to approve the login item.
  @discardableResult
  func setEnabled(_ enabled: Bool) throws -> Bool {
    let service = SMAppService.mainApp
    if enabled {
      if service.status == .notFound {
        throw LaunchAtLoginServiceError.unavailable
      }
      if service.status == .notRegistered || service.status == .notFound {
        try service.register()
      }
    } else {
      if service.status == .enabled || service.status == .requiresApproval {
        try service.unregister()
      }
    }
    refresh()
    return status == .requiresApproval
  }

  func openSystemSettings() {
    SMAppService.openSystemSettingsLoginItems()
  }
}

enum LaunchAtLoginServiceError: LocalizedError {
  case unavailable

  var errorDescription: String? {
    "当前构建无法注册为登录项，请通过安装后的 Winnow.app 启用登录时启动。"
  }
}
