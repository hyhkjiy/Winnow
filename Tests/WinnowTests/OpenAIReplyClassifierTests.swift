import XCTest

@testable import Winnow

final class OpenAIReplyClassifierTests: XCTestCase {
  override func tearDown() {
    OpenAIStubProtocol.handler = nil
    super.tearDown()
  }

  func testEndpointURLNormalization() {
    XCTAssertEqual(
      OpenAIReplyClassifier.endpointURL(from: "http://127.0.0.1:11434/v1/")?.absoluteString,
      "http://127.0.0.1:11434/v1/chat/completions")
    XCTAssertEqual(
      OpenAIReplyClassifier.endpointURL(from: "https://api.example.com/v1/chat/completions")?
        .absoluteString,
      "https://api.example.com/v1/chat/completions")
    XCTAssertNil(OpenAIReplyClassifier.endpointURL(from: ""))
    XCTAssertNil(OpenAIReplyClassifier.endpointURL(from: "ftp://example.com/v1"))
  }

  func testAuthorizationHeaderAndResponseParsing() async throws {
    OpenAIStubProtocol.handler = { request in
      XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer sk-test-123")
      return (200, #"{"choices":[{"message":{"role":"assistant","content":"<think>ok</think>\nYES."}}]}"#)
    }
    let withKey = OpenAIReplyClassifier(
      configuration: .init(baseURL: "https://api.example.com/v1", model: "qwen2.5:0.5b", apiKey: "sk-test-123"),
      protocolClasses: [OpenAIStubProtocol.self])
    let yes = try await withKey.needsReply("需要我选哪一个？")
    XCTAssertTrue(yes)

    OpenAIStubProtocol.handler = { request in
      XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
      return (200, #"{"choices":[{"message":{"role":"assistant","content":"NO"}}]}"#)
    }
    let withoutKey = OpenAIReplyClassifier(
      configuration: .init(baseURL: "http://127.0.0.1:11434/v1", model: "qwen2.5:0.5b", apiKey: "  "),
      protocolClasses: [OpenAIStubProtocol.self])
    let no = try await withoutKey.needsReply("已完成。")
    XCTAssertFalse(no)
    let connected = try await withoutKey.testConnection()
    XCTAssertTrue(connected)
  }

  func testNotConfiguredHTTPStatusAndInvalidResponseErrors() async {
    let missingURL = OpenAIReplyClassifier(
      configuration: .init(baseURL: "", model: "m", apiKey: ""),
      protocolClasses: [OpenAIStubProtocol.self])
    do {
      _ = try await missingURL.needsReply("hello")
      XCTFail("Expected openAINotConfigured")
    } catch let error as ReplyClassifier.ClassificationError {
      if case .openAINotConfigured = error {
      } else {
        XCTFail("Unexpected error: \(error)")
      }
    } catch {
      XCTFail("Unexpected error: \(error)")
    }

    let missingModel = OpenAIReplyClassifier(
      configuration: .init(baseURL: "http://127.0.0.1:11434/v1", model: "  ", apiKey: ""),
      protocolClasses: [OpenAIStubProtocol.self])
    do {
      _ = try await missingModel.needsReply("hello")
      XCTFail("Expected openAINotConfigured")
    } catch let error as ReplyClassifier.ClassificationError {
      if case .openAINotConfigured = error {
      } else {
        XCTFail("Unexpected error: \(error)")
      }
    } catch {
      XCTFail("Unexpected error: \(error)")
    }

    OpenAIStubProtocol.handler = { _ in (401, "unauthorized") }
    let unauthorized = OpenAIReplyClassifier(
      configuration: .init(baseURL: "https://api.example.com/v1", model: "m", apiKey: "bad"),
      protocolClasses: [OpenAIStubProtocol.self])
    do {
      _ = try await unauthorized.needsReply("hello")
      XCTFail("Expected openAIHTTPStatus")
    } catch {
      XCTAssertEqual(error as? ReplyClassifier.ClassificationError, .openAIHTTPStatus(401))
    }

    OpenAIStubProtocol.handler = { _ in (200, "{}") }
    do {
      _ = try await unauthorized.needsReply("hello")
      XCTFail("Expected openAIInvalidResponse")
    } catch {
      XCTAssertEqual(error as? ReplyClassifier.ClassificationError, .openAIInvalidResponse)
    }
  }
}

private final class OpenAIStubProtocol: URLProtocol {
  nonisolated(unsafe) static var handler: ((URLRequest) throws -> (Int, String))?

  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    guard let handler = Self.handler else {
      client?.urlProtocol(self, didFailWithError: URLError(.badURL))
      return
    }
    do {
      let (status, body) = try handler(request)
      let response = HTTPURLResponse(
        url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
      client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
      client?.urlProtocol(self, didLoad: Data(body.utf8))
      client?.urlProtocolDidFinishLoading(self)
    } catch {
      client?.urlProtocol(self, didFailWithError: error)
    }
  }

  override func stopLoading() {}
}
