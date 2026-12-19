import Foundation

struct OpenAIReplyClassifier: Sendable {
  struct Configuration: Equatable, Sendable {
    let baseURL: String
    let model: String
    let apiKey: String
  }

  private static let sharedSession: URLSession = {
    let config = makeSessionConfiguration()
    return URLSession(configuration: config)
  }()

  private static func makeSessionConfiguration() -> URLSessionConfiguration {
    let sessionConfig = URLSessionConfiguration.ephemeral
    sessionConfig.urlCache = nil
    sessionConfig.httpCookieStorage = nil
    sessionConfig.urlCredentialStorage = nil
    sessionConfig.requestCachePolicy = .reloadIgnoringLocalCacheData
    sessionConfig.timeoutIntervalForRequest = 15
    sessionConfig.timeoutIntervalForResource = 25
    sessionConfig.waitsForConnectivity = false
    return sessionConfig
  }

  private let configuration: Configuration
  private let protocolClasses: [AnyClass]?

  init(configuration: Configuration, protocolClasses: [AnyClass]? = nil) {
    self.configuration = configuration
    self.protocolClasses = protocolClasses
  }

  static func endpointURL(from baseURL: String) -> URL? {
    let trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    let normalized = trimmed.hasSuffix("/") ? String(trimmed.dropLast()) : trimmed
    guard let url = URL(string: normalized),
      let scheme = url.scheme?.lowercased(),
      scheme == "http" || scheme == "https",
      let host = url.host,
      !host.isEmpty
    else {
      return nil
    }
    if url.path.hasSuffix("/chat/completions") {
      return url
    }
    return url.appendingPathComponent("chat/completions")
  }

  func needsReply(_ text: String) async throws -> Bool {
    try Task.checkCancellation()
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return false }
    let content = try await requestCompletion(userContent: trimmed)
    return ReplyClassifier.parseBinaryAnswer(content) ?? false
  }

  func testConnection() async throws -> Bool {
    let content = try await requestCompletion(userContent: "All done, tests passed.")
    return !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  private func requestCompletion(userContent: String) async throws -> String {
    guard let endpoint = Self.endpointURL(from: configuration.baseURL) else {
      throw ReplyClassifier.ClassificationError.openAINotConfigured("Base URL 无效")
    }
    let model = configuration.model.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !model.isEmpty else {
      throw ReplyClassifier.ClassificationError.openAINotConfigured("未填写模型名称")
    }

    let session: URLSession
    let ownsSession: Bool
    if let protocolClasses {
      let sessionConfig = Self.makeSessionConfiguration()
      sessionConfig.protocolClasses = protocolClasses
      session = URLSession(configuration: sessionConfig)
      ownsSession = true
    } else {
      session = Self.sharedSession
      ownsSession = false
    }
    defer {
      if ownsSession { session.invalidateAndCancel() }
    }

    var request = URLRequest(url: endpoint)
    request.httpMethod = "POST"
    request.timeoutInterval = 15
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    let apiKey = configuration.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
    if !apiKey.isEmpty {
      request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
    }
    request.httpBody = try JSONEncoder().encode(
      ChatRequest(
        model: model,
        messages: [
          Message(role: "system", content: ReplyClassifier.binaryInstructions),
          Message(role: "user", content: userContent),
        ]))

    let (data, response) = try await session.data(for: request)
    guard let httpResponse = response as? HTTPURLResponse else {
      throw ReplyClassifier.ClassificationError.openAIInvalidResponse
    }
    guard (200..<300).contains(httpResponse.statusCode) else {
      throw ReplyClassifier.ClassificationError.openAIHTTPStatus(httpResponse.statusCode)
    }
    guard let decoded = try? JSONDecoder().decode(ChatResponse.self, from: data),
      let content = decoded.choices.first?.message.content
    else {
      throw ReplyClassifier.ClassificationError.openAIInvalidResponse
    }
    return content
  }

  private struct ChatRequest: Encodable {
    let model: String
    let messages: [Message]
    let temperature: Double = 0
    let max_tokens: Int = 16
  }

  private struct Message: Codable {
    let role: String
    let content: String
  }

  private struct ChatResponse: Decodable {
    struct Choice: Decodable {
      let message: Message
    }
    let choices: [Choice]
  }
}
