import Foundation

/// 共享的 ISO 8601 解析器。`ISO8601DateFormatter` 初始化开销大且线程安全，
/// 会话文件逐行解析时间戳，不应每次调用都新建两个 formatter。
enum ISO8601Timestamp {
  private static let fractional: ISO8601DateFormatter = {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter
  }()
  private static let standard = ISO8601DateFormatter()

  static func date(from raw: String) -> Date? {
    fractional.date(from: raw) ?? standard.date(from: raw)
  }
}
