import Foundation

enum AntigravityNavigationMode: String, CaseIterable, Codable, Identifiable, Sendable {
  case fullWithSearch
  case windowAndSidebar
  case appOnly

  var id: String { rawValue }

  var displayName: String {
    switch self {
    case .fullWithSearch: "全等级直达（含搜索兜底）"
    case .windowAndSidebar: "仅精确匹配（已开窗口 + 侧栏）"
    case .appOnly: "仅打开应用（复制标题）"
    }
  }

  var detail: String {
    switch self {
    case .fullWithSearch:
      "依次尝试已开窗口、侧栏精确链接；未命中时自动唤起会话搜索并定位，遇到同名歧义时停留在搜索弹窗供确认。"
    case .windowAndSidebar:
      "仅按会话 ID 匹配已打开窗口或侧栏链接，零键盘模拟、不修改剪贴板；未命中时打开应用并复制标题。"
    case .appOnly:
      "不操作 Antigravity 界面，仅激活应用并复制会话标题到剪贴板。"
    }
  }

  var enablesDirectNavigation: Bool {
    self != .appOnly
  }
}
