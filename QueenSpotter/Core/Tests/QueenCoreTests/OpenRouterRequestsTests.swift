import Foundation
import XCTest

@testable import QueenCore

/// OpenRouter request bodies and reply parsing, against canned replies in the
/// shapes its documentation gives. No network.
final class OpenRouterRequestsTests: XCTestCase {
  private let backend = LLMBackend.openRouter(model: "anthropic/claude-opus-5.5")
  private let tile = PixelSize(width: 1000, height: 800)
  private let jpeg = Data([0xFF, 0xD8, 0xFF, 0xD9])

  private func object(_ data: Data) throws -> [String: Any] {
    try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
  }

  private func reply(
    content: String?, finish: String = "stop", refusal: String? = nil, cost: Double? = 0.0123
  ) -> Data {
    var message: [String: Any] = ["role": "assistant"]
    message["content"] = content ?? NSNull()
    message["refusal"] = refusal ?? NSNull()
    var usage: [String: Any] = ["prompt_tokens": 4200, "completion_tokens": 100, "total_tokens": 4300]
    if let cost { usage["cost"] = cost }
    let body: [String: Any] = [
      "id": "gen-1", "object": "chat.completion", "model": "anthropic/claude-opus-5.5",
      "choices": [["index": 0, "finish_reason": finish, "message": message]],
      "usage": usage,
    ]
    return try! JSONSerialization.data(withJSONObject: body)
  }

  private let locateJSON = """
    {"view":"bees_on_comb","comb":"brood","candidates":[{"x":100,"y":200,"width":80,"height":30,\
    "kind":"queen","confidence":"high","reason":"Long tapered abdomen."}]}
    """

  // MARK: Requests

  func testLocateRequestShape() throws {
    let request = LLMRequests.locate(apiKey: "sk-or-test", backend: backend, tileJPEG: jpeg, tileSize: tile)
    XCTAssertEqual(request.url, "https://openrouter.ai/api/v1/chat/completions")
    XCTAssertEqual(request.method, "POST")
    XCTAssertEqual(request.headers["authorization"], "Bearer sk-or-test")
    XCTAssertNil(request.headers["x-api-key"])
    XCTAssertNil(request.headers["anthropic-version"])

    let body = try object(request.body)
    XCTAssertEqual(body["model"] as? String, "anthropic/claude-opus-5.5")
    XCTAssertEqual(body["max_tokens"] as? Int, Tuning.maxTokens)
    XCTAssertNil(body["output_config"])
    XCTAssertNil(body["fallbacks"])
    XCTAssertEqual((body["provider"] as? [String: Any])?["require_parameters"] as? Bool, true)
    XCTAssertEqual((body["reasoning"] as? [String: Any])?["effort"] as? String, Tuning.effort)

    let format = try XCTUnwrap(body["response_format"] as? [String: Any])
    XCTAssertEqual(format["type"] as? String, "json_schema")
    let schema = try XCTUnwrap(format["json_schema"] as? [String: Any])
    XCTAssertEqual(schema["name"] as? String, "locate")
    XCTAssertEqual(schema["strict"] as? Bool, true)
    XCTAssertEqual((schema["schema"] as? [String: Any])?["additionalProperties"] as? Bool, false)

    let messages = try XCTUnwrap(body["messages"] as? [[String: Any]])
    XCTAssertEqual(messages.count, 1)
    let content = try XCTUnwrap(messages[0]["content"] as? [[String: Any]])
    XCTAssertEqual(content.map { $0["type"] as? String }, ["image_url", "text"])
    let url = try XCTUnwrap((content[0]["image_url"] as? [String: Any])?["url"] as? String)
    XCTAssertEqual(url, "data:image/jpeg;base64," + jpeg.base64EncodedString())
    XCTAssertTrue((content[1]["text"] as? String)?.contains("1000") == true)
  }

  func testVerifyRequestLabelsBothImages() throws {
    let request = LLMRequests.verify(apiKey: "k", backend: backend, closeCropJPEG: jpeg, contextCropJPEG: jpeg)
    let body = try object(request.body)
    let content = try XCTUnwrap((body["messages"] as? [[String: Any]])?[0]["content"] as? [[String: Any]])
    XCTAssertEqual(content.map { $0["type"] as? String }, ["text", "image_url", "text", "image_url", "text"])
    let name = ((body["response_format"] as? [String: Any])?["json_schema"] as? [String: Any])?["name"] as? String
    XCTAssertEqual(name, "verify")
  }

  func testEffortIsLeftOutForModelsThatAreNotClaude() throws {
    let other = LLMBackend.openRouter(model: "qwen/some-vision-model")
    let body = try object(LLMRequests.confirmDot(apiKey: "k", backend: other, cropJPEG: jpeg).body)
    XCTAssertNil(body["reasoning"])
    XCTAssertEqual(body["model"] as? String, "qwen/some-vision-model")
  }

  func testAnthropicBackendStillBuildsTheAnthropicRequest() throws {
    let request = LLMRequests.locate(apiKey: "sk-ant", backend: .anthropic(.opus), tileJPEG: jpeg, tileSize: tile)
    XCTAssertEqual(request, ClaudeRequests.locate(apiKey: "sk-ant", model: .opus, tileJPEG: jpeg, tileSize: tile))
    XCTAssertEqual(request.url, Tuning.apiURL)
  }

  // MARK: Replies

  func testGoodLocateReply() throws {
    let parsed = try LLMRequests.parseLocate(
      backend: backend, status: 200, body: reply(content: locateJSON), tileSize: tile)
    XCTAssertEqual(parsed.result.view, .beesOnComb)
    XCTAssertEqual(parsed.result.candidates.count, 1)
    XCTAssertEqual(parsed.result.candidates[0].kind, .queen)
    XCTAssertEqual(parsed.usage.inputTokens, 4200)
    XCTAssertEqual(parsed.usage.outputTokens, 100)
    XCTAssertEqual(parsed.usage.reportedDollars, 0.0123)
    XCTAssertEqual(parsed.servedBy, "anthropic/claude-opus-5.5")
    XCTAssertEqual(backend.dollars(for: parsed.usage), 0.0123, accuracy: 1e-12)
  }

  func testGoodVerifyReplyInsideACodeFence() throws {
    let fenced = "```json\n{\"label\":\"queen\",\"confidence\":\"medium\",\"mark_visible\":false,"
      + "\"mark_colour\":\"none\",\"reason\":\"Pointed abdomen past the wings.\"}\n```"
    let parsed = try LLMRequests.parseVerify(backend: backend, status: 200, body: reply(content: fenced))
    XCTAssertEqual(parsed.result.label, .queen)
    XCTAssertEqual(parsed.result.confidence, .medium)
    XCTAssertNil(parsed.result.markColour)
  }

  func testRefusalByFinishReasonAndByField() {
    for body in [
      reply(content: nil, finish: "content_filter"),
      reply(content: nil, finish: "stop", refusal: "I can't help with that."),
    ] {
      XCTAssertThrowsError(try LLMRequests.parseVerify(backend: backend, status: 200, body: body)) {
        XCTAssertEqual($0 as? ClaudeFailure, .refused)
      }
    }
  }

  func testLengthIsTruncated() {
    XCTAssertThrowsError(
      try LLMRequests.parseVerify(backend: backend, status: 200, body: reply(content: "", finish: "length"))
    ) { XCTAssertEqual($0 as? ClaudeFailure, .truncated) }
  }

  func testTextThatIsNotTheJSONAskedFor() {
    XCTAssertThrowsError(
      try LLMRequests.parseLocate(
        backend: backend, status: 200, body: reply(content: "I see many bees."), tileSize: tile)
    ) {
      guard case .unreadable = $0 as? ClaudeFailure else { return XCTFail("\($0)") }
    }
  }

  func testErrorInsideA200Reply() {
    let body = Data(#"{"error":{"code":502,"message":"Provider returned error"}}"#.utf8)
    XCTAssertThrowsError(try LLMRequests.parseVerify(backend: backend, status: 200, body: body)) {
      XCTAssertEqual($0 as? ClaudeFailure, .http(status: 502, message: "Provider returned error"))
    }
  }

  func testErrorStatuses() {
    func failure(_ status: Int, _ message: String, retryAfter: String? = nil) -> ClaudeFailure? {
      let body = Data("{\"error\":{\"code\":\(status),\"message\":\"\(message)\"}}".utf8)
      do {
        _ = try LLMRequests.parseVerify(backend: backend, status: status, body: body, retryAfter: retryAfter)
        return nil
      } catch { return error as? ClaudeFailure }
    }
    XCTAssertEqual(failure(401, "No auth credentials found"), .badKey)
    XCTAssertEqual(failure(402, "Insufficient credits"), .http(status: 402, message: "Insufficient credits"))
    // 403 is moderation on OpenRouter, so the message is kept and the key is not blamed.
    XCTAssertEqual(failure(403, "Input flagged"), .http(status: 403, message: "Input flagged"))
    XCTAssertEqual(failure(429, "Rate limited", retryAfter: "7"), .rateLimited(retryAfter: 7))
    XCTAssertEqual(failure(408, "Timed out"), .timedOut)
    XCTAssertEqual(failure(503, "No provider"), .http(status: 503, message: "No provider"))
    let notJSON = try? LLMRequests.parseVerify(backend: backend, status: 500, body: Data("oops".utf8))
    XCTAssertNil(notJSON)
  }

  // MARK: Usage and cost

  func testUsageOfARejectedReplyStillCounts() {
    let usage = LLMRequests.usage(fromReply: reply(content: "", finish: "length"), backend: backend)
    XCTAssertEqual(usage.requests, 1)
    XCTAssertEqual(usage.reportedDollars, 0.0123)
    XCTAssertEqual(LLMRequests.usage(fromReply: Data("oops".utf8), backend: backend), .zero)
  }

  func testCostWithoutAReportedFigureIsZeroOnOpenRouterAndPricedOnAnthropic() {
    let usage = TokenUsage(inputTokens: 1_000_000, outputTokens: 0, requests: 1)
    XCTAssertEqual(backend.dollars(for: usage), 0)
    XCTAssertEqual(LLMBackend.anthropic(.opus).dollars(for: usage), ClaudeModel.opus.dollars(for: usage))
  }

  func testReportedDollarsAddUp() {
    let a = TokenUsage(inputTokens: 1, outputTokens: 1, requests: 1, reportedDollars: 0.01)
    let b = TokenUsage(inputTokens: 2, outputTokens: 2, requests: 1, reportedDollars: 0.02)
    XCTAssertEqual((a + b).reportedDollars ?? 0, 0.03, accuracy: 1e-12)
    XCTAssertNil((TokenUsage(requests: 1) + TokenUsage(requests: 1)).reportedDollars)
    XCTAssertEqual((a + TokenUsage(requests: 1)).reportedDollars, 0.01)
  }

  func testOldSavedUsageWithoutACostStillDecodes() throws {
    let old = Data(#"{"inputTokens":5,"outputTokens":6,"requests":1}"#.utf8)
    let usage = try JSONDecoder().decode(TokenUsage.self, from: old)
    XCTAssertEqual(usage, TokenUsage(inputTokens: 5, outputTokens: 6, requests: 1))
  }
}
