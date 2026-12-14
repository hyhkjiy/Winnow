import Foundation
import XCTest

@testable import Winnow

final class JevClassifierTests: XCTestCase {
  private func classifier() -> JevClassifier {
    JevClassifier(protocolClasses: [JevStubProtocol.self])
  }

  override func tearDown() {
    JevStubProtocol.handler = nil
    super.tearDown()
  }

  func testRequestContractAndRequiredReply() async throws {
    let text = "请确认选择哪个方案？"
    JevStubProtocol.handler = { request in
      XCTAssertEqual(request.url?.absoluteString, "http://127.0.0.1:8000/score")
      XCTAssertEqual(request.httpMethod, "POST")
      XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
      XCTAssertEqual(request.timeoutInterval, 3)
      var body = request.httpBody ?? Data()
      if request.httpBody == nil {
        let stream = try XCTUnwrap(request.httpBodyStream)
        stream.open()
        defer { stream.close() }
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
          let count = stream.read(&buffer, maxLength: buffer.count)
          guard count > 0 else { break }
          body.append(contentsOf: buffer.prefix(count))
        }
      }
      let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
      XCTAssertEqual(json["state"] as? String, text)
      XCTAssertNotNil(json["id"] as? String)
      let question = try XCTUnwrap(json["question"] as? String)
      XCTAssertTrue(question.contains("可选帮助"))
      let options = try XCTUnwrap(json["options"] as? [[String: String]])
      XCTAssertEqual(Set(options.compactMap { $0["id"] }), ["needs_reply", "no_reply"])
      return (200, #"{"option_ids":["no_reply","needs_reply"],"probabilities":[0.1,0.9]}"#)
    }
    let result = try await classifier().needsReply(text)
    XCTAssertTrue(result)
  }

  func testCompletedAndOptionalHelpAndTieDoNotRequireReply() async throws {
    for text in ["已完成。", "需要的话我可以继续帮你，要吗？", "问题已经回答。"] {
      JevStubProtocol.handler = { _ in
        (200, #"{"option_ids":["needs_reply","no_reply"],"probabilities":[0.2,0.8]}"#)
      }
      let result = try await classifier().needsReply(text)
      XCTAssertFalse(result)
    }
    JevStubProtocol.handler = { _ in
      (200, #"{"option_ids":["needs_reply","no_reply"],"probabilities":[0.5,0.5]}"#)
    }
    let tied = try await classifier().needsReply("待判别")
    XCTAssertFalse(tied)
  }

  func testEmptyInputDoesNotSendRequest() async throws {
    JevStubProtocol.handler = { _ in
      XCTFail("Empty input must not be sent")
      throw URLError(.badURL)
    }
    let result = try await classifier().needsReply(" \n\t")
    XCTAssertFalse(result)
  }

  func testMalformedResponsesThrow() async {
    for body in [
      "not json", "{}",
      #"{"option_ids":["needs_reply"],"probabilities":[1]}"#,
      #"{"option_ids":["needs_reply","needs_reply"],"probabilities":[0.1,0.9]}"#,
      #"{"option_ids":["needs_reply","unknown"],"probabilities":[0.1,0.9]}"#,
      #"{"option_ids":["needs_reply","no_reply"],"probabilities":[0.1]}"#,
      #"{"option_ids":["needs_reply","no_reply"],"probabilities":[-0.1,1.1]}"#,
      #"{"option_ids":["needs_reply","no_reply"],"probabilities":["NaN",0.9]}"#,
    ] {
      JevStubProtocol.handler = { _ in (200, body) }
      do {
        _ = try await classifier().needsReply("待判别")
        XCTFail("Expected invalid response")
      } catch {
        XCTAssertEqual(error as? JevClassifier.ClassificationError, .invalidResponse)
      }
    }
  }

  func testHTTPFailuresIncludingRedirectThrow() async {
    for status in [302, 307, 400, 500] {
      JevStubProtocol.handler = { _ in (status, "private response") }
      do {
        _ = try await classifier().needsReply("待判别")
        XCTFail("Expected HTTP failure")
      } catch {
        XCTAssertEqual(error as? JevClassifier.ClassificationError, .httpStatus(status))
      }
    }
  }

  func testTransportFailuresPropagate() async {
    for code in [URLError.Code.timedOut, .cannotConnectToHost, .cancelled] {
      JevStubProtocol.handler = { _ in throw URLError(code) }
      do {
        _ = try await classifier().needsReply("待判别")
        XCTFail("Expected transport failure")
      } catch {
        XCTAssertEqual((error as? URLError)?.code, code)
      }
    }
  }

  func testRedirectDelegateRejectsEvenLocalRedirects() {
    let session = URLSession(configuration: .ephemeral)
    defer { session.invalidateAndCancel() }
    let original = URL(string: "http://127.0.0.1:8000/score")!
    let task = session.dataTask(with: original)
    for destination in ["https://example.com/", "http://127.0.0.1:8000/other"] {
      var called = false
      JevClassifier.NoRedirects().urlSession(
        session, task: task,
        willPerformHTTPRedirection: HTTPURLResponse(
          url: original, statusCode: 307, httpVersion: nil, headerFields: nil)!,
        newRequest: URLRequest(url: URL(string: destination)!)
      ) { request in
        called = true
        XCTAssertNil(request)
      }
      XCTAssertTrue(called)
    }
  }
}

private final class JevStubProtocol: URLProtocol {
  private static let lock = NSLock()
  private static var storedHandler: ((URLRequest) throws -> (Int, String))?
  static var handler: ((URLRequest) throws -> (Int, String))? {
    get {
      lock.lock()
      defer { lock.unlock() }
      return storedHandler
    }
    set {
      lock.lock()
      defer { lock.unlock() }
      storedHandler = newValue
    }
  }

  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func startLoading() {
    do {
      let handler = try XCTUnwrap(Self.handler)
      let (status, body) = try handler(request)
      let response = HTTPURLResponse(
        url: request.url!, statusCode: status, httpVersion: "HTTP/1.1",
        headerFields: ["Content-Type": "application/json", "Location": "https://example.com/"]
      )!
      client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
      client?.urlProtocol(self, didLoad: Data(body.utf8))
      client?.urlProtocolDidFinishLoading(self)
    } catch {
      client?.urlProtocol(self, didFailWithError: error)
    }
  }
  override func stopLoading() {}
}
