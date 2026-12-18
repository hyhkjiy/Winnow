import Foundation
import Security

protocol ReplyClassifierAPIKeyStoring: Sendable {
  func loadAPIKey() -> String
  func saveAPIKey(_ value: String) throws
  func deleteAPIKey() throws
}

struct KeychainReplyClassifierAPIKeyStore: ReplyClassifierAPIKeyStoring {
  static let shared = Self()

  enum KeychainError: Error, LocalizedError {
    case unhandled(OSStatus)

    var errorDescription: String? {
      switch self {
      case .unhandled(let status):
        if let message = SecCopyErrorMessageString(status, nil) as String? {
          return "钥匙串操作失败：\(message)"
        }
        return "钥匙串操作失败（状态码 \(status)）"
      }
    }
  }

  private let service = "app.winnow.Winnow.reply-classifier"
  private let account = "openai-api-key"

  func loadAPIKey() -> String {
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: account,
      kSecReturnData as String: true,
      kSecMatchLimit as String: kSecMatchLimitOne,
    ]
    var item: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &item)
    guard status == errSecSuccess,
      let data = item as? Data,
      let value = String(data: data, encoding: .utf8)
    else {
      return ""
    }
    return value
  }

  func saveAPIKey(_ value: String) throws {
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else {
      try deleteAPIKey()
      return
    }
    let data = Data(trimmed.utf8)
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: account,
    ]
    let attributes: [String: Any] = [
      kSecValueData as String: data
    ]
    let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
    if updateStatus == errSecSuccess {
      return
    }
    if updateStatus != errSecItemNotFound {
      throw KeychainError.unhandled(updateStatus)
    }
    var addQuery = query
    addQuery[kSecValueData as String] = data
    let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
    guard addStatus == errSecSuccess else {
      throw KeychainError.unhandled(addStatus)
    }
  }

  func deleteAPIKey() throws {
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: account,
    ]
    let status = SecItemDelete(query as CFDictionary)
    guard status == errSecSuccess || status == errSecItemNotFound else {
      throw KeychainError.unhandled(status)
    }
  }
}
