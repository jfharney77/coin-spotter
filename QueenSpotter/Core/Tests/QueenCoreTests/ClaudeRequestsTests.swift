import Foundation
import XCTest

@testable import QueenCore

final class ClaudeRequestsTests: XCTestCase {

  let tile = PixelSize(width: 1792, height: 1792)
  let jpeg = Data([0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3])
  let otherJPEG = Data([0xFF, 0xD8, 0xFF, 0xE0, 9, 8, 7, 6])

  // MARK: Helpers

  /// A request body parsed back into a JSON object.
  func json(_ request: ClaudeRequest) throws -> [String: Any] {
    try XCTUnwrap(try JSONSerialization.jsonObject(with: request.body) as? [String: Any])
  }

  /// The content blocks of the single user message.
  func content(_ body: [String: Any]) throws -> [[String: Any]] {
    let messages = try XCTUnwrap(body["messages"] as? [[String: Any]])
    XCTAssertEqual(messages.count, 1)
    XCTAssertEqual(messages[0]["role"] as? String, "user")
    return try XCTUnwrap(messages[0]["content"] as? [[String: Any]])
  }

  func schema(_ body: [String: Any]) throws -> [String: Any] {
    let config = try XCTUnwrap(body["output_config"] as? [String: Any])
    let format = try XCTUnwrap(config["format"] as? [String: Any])
    XCTAssertEqual(format["type"] as? String, "json_schema")
    XCTAssertEqual(Set(format.keys), ["type", "schema"])
    return try XCTUnwrap(format["schema"] as? [String: Any])
  }

  /// A 200 reply body whose text block holds `answer`.
  func reply(
    _ answer: String, stopReason: String = "end_turn", inputTokens: Int = 4300, outputTokens: Int = 120,
    model: String = "claude-opus-5-5"
  ) -> Data {
    let object: [String: Any] = [
      "id": "msg_test", "type": "message", "role": "assistant", "model": model,
      "content": [["type": "text", "text": answer]],
      "stop_reason": stopReason, "stop_details": NSNull(),
      "usage": ["input_tokens": inputTokens, "output_tokens": outputTokens],
    ]
    return try! JSONSerialization.data(withJSONObject: object)
  }

  func candidate(
    x: Any = 100, y: Any = 200, width: Any = 80, height: Any = 30,
    kind: String = "queen", confidence: String = "medium", reason: String = "Long tapered abdomen."
  ) -> [String: Any] {
    ["x": x, "y": y, "width": width, "height": height,
     "kind": kind, "confidence": confidence, "reason": reason]
  }

  func locateAnswer(
    view: String = "bees_on_comb", comb: String = "brood", candidates: [Any] = []
  ) -> String {
    let object: [String: Any] = ["view": view, "comb": comb, "candidates": candidates]
    return String(decoding: try! JSONSerialization.data(withJSONObject: object), as: UTF8.self)
  }

  func verifyAnswer(
    label: String = "queen", confidence: String = "high", markVisible: Bool = false,
    markColour: String = "none", reason: String = "Abdomen reaches past the wings."
  ) -> String {
    let object: [String: Any] = [
      "label": label, "confidence": confidence, "mark_visible": markVisible,
      "mark_colour": markColour, "reason": reason,
    ]
    return String(decoding: try! JSONSerialization.data(withJSONObject: object), as: UTF8.self)
  }

  func assertFails<T>(
    _ expected: ClaudeFailure, file: StaticString = #filePath, line: UInt = #line,
    _ body: () throws -> T
  ) {
    XCTAssertThrowsError(try body(), file: file, line: line) { error in
      XCTAssertEqual(error as? ClaudeFailure, expected, file: file, line: line)
    }
  }

  func assertUnreadable<T>(
    file: StaticString = #filePath, line: UInt = #line, _ body: () throws -> T
  ) {
    XCTAssertThrowsError(try body(), file: file, line: line) { error in
      guard case .unreadable = error as? ClaudeFailure else {
        return XCTFail("expected unreadable, got \(error)", file: file, line: line)
      }
    }
  }

  /// Checks the rules structured outputs put on every object in a schema.
  func assertStrict(_ schema: [String: Any], path: String = "schema") {
    if schema["type"] as? String == "object" {
      XCTAssertEqual(schema["additionalProperties"] as? Bool, false, "\(path) additionalProperties")
      let properties = schema["properties"] as? [String: Any] ?? [:]
      let required = schema["required"] as? [String] ?? []
      XCTAssertFalse(properties.isEmpty, "\(path) has no properties")
      XCTAssertEqual(Set(required), Set(properties.keys), "\(path) required")
      for (name, value) in properties {
        assertStrict(value as? [String: Any] ?? [:], path: "\(path).\(name)")
      }
    }
    if let items = schema["items"] as? [String: Any] {
      assertStrict(items, path: "\(path)[]")
    }
    for unsupported in ["minimum", "maximum", "minLength", "maxLength", "oneOf", "not"] {
      XCTAssertNil(schema[unsupported], "\(path) uses \(unsupported)")
    }
  }

  // MARK: Headers

  func testHeadersCarryVersionAndKey() {
    for model in ClaudeModel.allCases {
      let headers = ClaudeRequests.headers(apiKey: "sk-test", model: model)
      XCTAssertEqual(headers["x-api-key"], "sk-test")
      XCTAssertEqual(headers["anthropic-version"], "2026-10-21")
      XCTAssertEqual(headers["anthropic-version"], Tuning.apiVersion)
      XCTAssertEqual(headers["content-type"], "application/json")
    }
  }

  func testFallbackBetaHeaderOnlyForModelsWithFallbacks() {
    XCTAssertEqual(
      ClaudeRequests.headers(apiKey: "k", model: .opus)["anthropic-beta"],
      "server-side-fallback-2026-07-01")
    XCTAssertEqual(
      ClaudeRequests.headers(apiKey: "k", model: .sonnet)["anthropic-beta"],
      "server-side-fallback-2026-07-01")
    XCTAssertNil(ClaudeRequests.headers(apiKey: "k", model: .haiku)["anthropic-beta"])
  }

  // MARK: Request bodies

  func testRequestEnvelope() {
    let request = ClaudeRequests.locate(apiKey: "sk-test", model: .opus, tileJPEG: jpeg, tileSize: tile)
    XCTAssertEqual(request.url, "https://api.anthropic.com/v1/messages")
    XCTAssertEqual(request.method, "POST")
    XCTAssertEqual(request.timeout, Tuning.requestTimeout)
    XCTAssertEqual(request.headers, ClaudeRequests.headers(apiKey: "sk-test", model: .opus))
  }

  func testEveryBodyHasTheSharedShape() throws {
    for model in ClaudeModel.allCases {
      let requests = [
        ClaudeRequests.locate(apiKey: "k", model: model, tileJPEG: jpeg, tileSize: tile),
        ClaudeRequests.verify(apiKey: "k", model: model, closeCropJPEG: jpeg, contextCropJPEG: otherJPEG),
        ClaudeRequests.confirmDot(apiKey: "k", model: model, cropJPEG: jpeg),
      ]
      for request in requests {
        let body = try json(request)
        XCTAssertEqual(body["model"] as? String, model.rawValue)
        XCTAssertEqual(body["max_tokens"] as? Int, 8000)
        XCTAssertEqual(body["max_tokens"] as? Int, Tuning.maxTokens)

        let config = try XCTUnwrap(body["output_config"] as? [String: Any])
        XCTAssertEqual(Set(config.keys), ["effort", "format"])
        XCTAssertEqual(config["effort"] as? String, Tuning.effort)
        assertStrict(try schema(body))

        // Fields the spec forbids, and nothing else unexpected.
        for forbidden in ["thinking", "temperature", "tool_choice", "top_p", "top_k", "tools", "system"] {
          XCTAssertNil(body[forbidden], forbidden)
        }
        var expectedKeys: Set<String> = ["model", "max_tokens", "messages", "output_config"]
        if model.supportsFallbacks {
          XCTAssertEqual(body["fallbacks"] as? String, "default")
          expectedKeys.insert("fallbacks")
        } else {
          XCTAssertNil(body["fallbacks"])
        }
        XCTAssertEqual(Set(body.keys), expectedKeys)

        // The fallbacks field and the beta header go together.
        XCTAssertEqual(body["fallbacks"] != nil, request.headers["anthropic-beta"] != nil)
      }
    }
  }

  func testEveryImageBlockIsBase64JPEGAndRefusesResizing() throws {
    let requests = [
      ClaudeRequests.locate(apiKey: "k", model: .opus, tileJPEG: jpeg, tileSize: tile),
      ClaudeRequests.verify(apiKey: "k", model: .opus, closeCropJPEG: jpeg, contextCropJPEG: otherJPEG),
      ClaudeRequests.confirmDot(apiKey: "k", model: .haiku, cropJPEG: jpeg),
    ]
    for request in requests {
      let images = try content(try json(request)).filter { $0["type"] as? String == "image" }
      XCTAssertFalse(images.isEmpty)
      for image in images {
        XCTAssertEqual(Set(image.keys), ["type", "source", "transformations"])
        let source = try XCTUnwrap(image["source"] as? [String: String])
        XCTAssertEqual(source["type"], "base64")
        XCTAssertEqual(source["media_type"], "image/jpeg")
        XCTAssertNotNil(Data(base64Encoded: try XCTUnwrap(source["data"])))
        XCTAssertEqual(image["transformations"] as? [String: String], ["oversized_image": "error"])
      }
    }
  }

  func testLocateContentIsTheTileThenThePromptWithTheTileSize() throws {
    let size = PixelSize(width: 1792, height: 1456)
    let request = ClaudeRequests.locate(apiKey: "k", model: .opus, tileJPEG: jpeg, tileSize: size)
    let blocks = try content(try json(request))
    XCTAssertEqual(blocks.map { $0["type"] as? String }, ["image", "text"])
    let source = try XCTUnwrap(blocks[0]["source"] as? [String: String])
    XCTAssertEqual(source["data"], jpeg.base64EncodedString())
    let text = try XCTUnwrap(blocks[1]["text"] as? String)
    XCTAssertTrue(text.hasPrefix(Prompts.locate))
    XCTAssertTrue(text.contains("1792 pixels wide and 1456 pixels high"))
  }

  func testVerifyContentIsTwoLabelledImagesThenThePrompt() throws {
    let request = ClaudeRequests.verify(
      apiKey: "k", model: .sonnet, closeCropJPEG: jpeg, contextCropJPEG: otherJPEG)
    let blocks = try content(try json(request))
    XCTAssertEqual(blocks.map { $0["type"] as? String }, ["text", "image", "text", "image", "text"])
    XCTAssertEqual(blocks[0]["text"] as? String, "Image 1:")
    XCTAssertEqual(blocks[2]["text"] as? String, "Image 2:")
    XCTAssertEqual((blocks[1]["source"] as? [String: String])?["data"], jpeg.base64EncodedString())
    XCTAssertEqual((blocks[3]["source"] as? [String: String])?["data"], otherJPEG.base64EncodedString())
    XCTAssertEqual(blocks[4]["text"] as? String, Prompts.verify)
  }

  func testConfirmDotContentIsOneImageThenThePrompt() throws {
    let request = ClaudeRequests.confirmDot(apiKey: "k", model: .opus, cropJPEG: jpeg)
    let blocks = try content(try json(request))
    XCTAssertEqual(blocks.map { $0["type"] as? String }, ["image", "text"])
    XCTAssertEqual(blocks[1]["text"] as? String, Prompts.confirmDot)
  }

  func testEffortCanBeChosen() throws {
    let body = try json(
      ClaudeRequests.locate(apiKey: "k", model: .opus, tileJPEG: jpeg, tileSize: tile, effort: "low"))
    XCTAssertEqual((body["output_config"] as? [String: Any])?["effort"] as? String, "low")
  }

  func testRequestBytesAreRepeatable() {
    let a = ClaudeRequests.locate(apiKey: "k", model: .opus, tileJPEG: jpeg, tileSize: tile)
    let b = ClaudeRequests.locate(apiKey: "k", model: .opus, tileJPEG: jpeg, tileSize: tile)
    XCTAssertEqual(a, b)
  }

  // MARK: Schemas

  func testLocateSchemaMatchesTheSpec() throws {
    let schema = ClaudeRequests.locateSchema
    assertStrict(schema)
    let properties = try XCTUnwrap(schema["properties"] as? [String: Any])
    XCTAssertEqual(Set(properties.keys), ["view", "comb", "candidates"])
    XCTAssertEqual(
      (properties["view"] as? [String: Any])?["enum"] as? [String],
      ["bees_on_comb", "too_far", "too_blurry", "not_a_hive"])
    XCTAssertEqual(
      (properties["comb"] as? [String: Any])?["enum"] as? [String],
      ["brood", "honey", "pollen", "empty", "mixed", "unclear"])

    let candidates = try XCTUnwrap(properties["candidates"] as? [String: Any])
    XCTAssertEqual(candidates["type"] as? String, "array")
    let item = try XCTUnwrap(candidates["items"] as? [String: Any])
    let fields = try XCTUnwrap(item["properties"] as? [String: Any])
    XCTAssertEqual(Set(fields.keys), ["x", "y", "width", "height", "kind", "confidence", "reason"])
    XCTAssertEqual((fields["kind"] as? [String: Any])?["enum"] as? [String], ["queen", "drone", "unsure"])
    XCTAssertEqual(
      Set((fields["confidence"] as? [String: Any])?["enum"] as? [String] ?? []), ["high", "medium", "low"])
    for number in ["x", "y", "width", "height"] {
      XCTAssertEqual((fields[number] as? [String: Any])?["type"] as? String, "integer")
    }
  }

  func testVerifySchemaMatchesVerifyResult() throws {
    let schema = ClaudeRequests.verifySchema
    assertStrict(schema)
    let properties = try XCTUnwrap(schema["properties"] as? [String: Any])
    XCTAssertEqual(Set(properties.keys), ["label", "confidence", "mark_visible", "mark_colour", "reason"])
    XCTAssertEqual(
      (properties["label"] as? [String: Any])?["enum"] as? [String],
      ["queen", "drone", "worker", "not_a_bee", "cannot_tell"])
    XCTAssertEqual((properties["mark_visible"] as? [String: Any])?["type"] as? String, "boolean")
    // The five paints and "none"; "any" is a setting and must not be offered.
    XCTAssertEqual(
      (properties["mark_colour"] as? [String: Any])?["enum"] as? [String],
      ["white", "yellow", "red", "green", "blue", "none"])
  }

  /// Every value a schema offers must be one the parser accepts.
  func testSchemaEnumsRoundTripThroughTheParser() throws {
    for view in ViewKind.allCases {
      for comb in CombKind.allCases {
        let parsed = try ClaudeRequests.parseLocate(
          status: 200, body: reply(locateAnswer(view: view.rawValue, comb: comb.rawValue)), tileSize: tile)
        XCTAssertEqual(parsed.result.view, view)
        XCTAssertEqual(parsed.result.comb, comb)
      }
    }
    for kind in CandidateKind.allCases {
      for confidence in Confidence.allCases {
        let answer = locateAnswer(candidates: [candidate(kind: kind.rawValue, confidence: confidence.rawValue)])
        let parsed = try ClaudeRequests.parseLocate(status: 200, body: reply(answer), tileSize: tile)
        XCTAssertEqual(parsed.result.candidates.first?.kind, kind)
        XCTAssertEqual(parsed.result.candidates.first?.confidence, confidence)
      }
    }
    for label in VerifyLabel.allCases {
      let parsed = try ClaudeRequests.parseVerify(status: 200, body: reply(verifyAnswer(label: label.rawValue)))
      XCTAssertEqual(parsed.result.label, label)
    }
    for colour in MarkColour.paints {
      let answer = verifyAnswer(markVisible: true, markColour: colour.rawValue)
      let parsed = try ClaudeRequests.parseVerify(status: 200, body: reply(answer))
      XCTAssertEqual(parsed.result.markColour, colour)
    }
  }

  // MARK: Parsing: good replies

  func testParsesAGoodLocateReply() throws {
    let answer = locateAnswer(
      view: "bees_on_comb", comb: "brood",
      candidates: [
        candidate(x: 100, y: 200, width: 80, height: 30, kind: "queen", confidence: "high",
                  reason: "Long tapered abdomen."),
        candidate(x: 900, y: 40, width: 60, height: 32, kind: "drone", confidence: "medium",
                  reason: "Stocky, large eyes."),
      ])
    let parsed = try ClaudeRequests.parseLocate(
      status: 200, body: reply(answer, inputTokens: 4300, outputTokens: 120), tileSize: tile)

    XCTAssertEqual(parsed.result.view, .beesOnComb)
    XCTAssertEqual(parsed.result.comb, .brood)
    XCTAssertEqual(parsed.result.candidates, [
      LocateCandidate(x: 100, y: 200, width: 80, height: 30, kind: .queen, confidence: .high,
                      reason: "Long tapered abdomen."),
      LocateCandidate(x: 900, y: 40, width: 60, height: 32, kind: .drone, confidence: .medium,
                      reason: "Stocky, large eyes."),
    ])
    XCTAssertEqual(parsed.droppedCandidates, 0)
    XCTAssertEqual(parsed.usage, TokenUsage(inputTokens: 4300, outputTokens: 120, requests: 1))
    XCTAssertEqual(parsed.servedBy, "claude-opus-5-5")
  }

  func testParsesALocateReplyWithNoCandidates() throws {
    let parsed = try ClaudeRequests.parseLocate(
      status: 200, body: reply(locateAnswer(view: "too_far", comb: "unclear")), tileSize: tile)
    XCTAssertEqual(parsed.result, LocateResult(view: .tooFar, comb: .unclear, candidates: []))
  }

  func testParsesAGoodVerifyReply() throws {
    let answer = verifyAnswer(
      label: "queen", confidence: "high", markVisible: true, markColour: "blue", reason: "Blue dot on thorax.")
    let parsed = try ClaudeRequests.parseVerify(
      status: 200, body: reply(answer, inputTokens: 1700, outputTokens: 60))
    XCTAssertEqual(
      parsed.result,
      VerifyResult(label: .queen, confidence: .high, markVisible: true, markColour: .blue,
                   reason: "Blue dot on thorax."))
    XCTAssertEqual(parsed.usage, TokenUsage(inputTokens: 1700, outputTokens: 60, requests: 1))
  }

  func testVerifyNoneColourBecomesNil() throws {
    let unmarked = try ClaudeRequests.parseVerify(
      status: 200, body: reply(verifyAnswer(label: "worker", markVisible: false, markColour: "none")))
    XCTAssertFalse(unmarked.result.markVisible)
    XCTAssertNil(unmarked.result.markColour)

    // A dot whose colour cannot be named: still a mark.
    let unnamed = try ClaudeRequests.parseVerify(
      status: 200, body: reply(verifyAnswer(markVisible: true, markColour: "none")))
    XCTAssertTrue(unnamed.result.markVisible)
    XCTAssertNil(unnamed.result.markColour)
  }

  func testVerifyColourWithoutAVisibleMarkIsDropped() throws {
    let parsed = try ClaudeRequests.parseVerify(
      status: 200, body: reply(verifyAnswer(markVisible: false, markColour: "yellow")))
    XCTAssertNil(parsed.result.markColour)
  }

  /// The answer is read from the text block even when thinking and fallback
  /// blocks come before it, and the serving model is reported.
  func testReadsTheTextBlockAfterThinkingAndFallbackBlocks() throws {
    let object: [String: Any] = [
      "type": "message", "role": "assistant", "model": "claude-opus-4-8",
      "content": [
        ["type": "fallback", "from": ["model": "claude-opus-5-5"], "to": ["model": "claude-opus-4-8"],
         "trigger": ["type": "refusal", "category": NSNull()]],
        ["type": "thinking", "thinking": "", "signature": "abc"],
        ["type": "text", "text": verifyAnswer(label: "drone", confidence: "medium")],
      ],
      "stop_reason": "end_turn",
      "usage": [
        "input_tokens": 412, "output_tokens": 64,
        "iterations": [
          ["type": "message", "model": "claude-opus-5-5", "input_tokens": 535, "output_tokens": 0],
          ["type": "fallback_message", "model": "claude-opus-4-8", "input_tokens": 412, "output_tokens": 64],
        ],
      ],
    ]
    let parsed = try ClaudeRequests.parseVerify(
      status: 200, body: try JSONSerialization.data(withJSONObject: object))
    XCTAssertEqual(parsed.result.label, .drone)
    XCTAssertEqual(parsed.servedBy, "claude-opus-4-8")
    XCTAssertEqual(parsed.usage, TokenUsage(inputTokens: 412, outputTokens: 64, requests: 1))
  }

  // MARK: Parsing: stop reasons

  /// The body of a refusal, as shown in the API documentation.
  let refusalBody = Data(
    """
    {"id":"msg_1","type":"message","role":"assistant","model":"claude-opus-5-5","content":[],
     "stop_reason":"refusal",
     "stop_details":{"type":"refusal","category":null,"explanation":null},
     "usage":{"input_tokens":412,"output_tokens":0}}
    """.utf8)

  func testRefusalIsATypedFailure() {
    assertFails(.refused) { try ClaudeRequests.parseLocate(status: 200, body: refusalBody, tileSize: tile) }
    assertFails(.refused) { try ClaudeRequests.parseVerify(status: 200, body: refusalBody) }
  }

  /// A refusal that arrives with partial text must not be read as an answer.
  func testRefusalWithPartialTextIsStillARefusal() {
    let body = reply(verifyAnswer(), stopReason: "refusal")
    assertFails(.refused) { try ClaudeRequests.parseVerify(status: 200, body: body) }
  }

  func testMaxTokensIsTruncated() {
    let cut = #"{"view":"bees_on_comb","comb":"brood","candidates":[{"x":10,"y":20,"wid"#
    assertFails(.truncated) {
      try ClaudeRequests.parseLocate(status: 200, body: reply(cut, stopReason: "max_tokens"), tileSize: tile)
    }
    assertFails(.truncated) {
      try ClaudeRequests.parseVerify(status: 200, body: reply(#"{"label":"que"#, stopReason: "max_tokens"))
    }
  }

  /// Truncation is reported even when the cut text happens to be valid JSON,
  /// because candidates may be missing from it.
  func testMaxTokensWithCompleteLookingJSONIsStillTruncated() {
    assertFails(.truncated) {
      try ClaudeRequests.parseLocate(
        status: 200, body: reply(locateAnswer(), stopReason: "max_tokens"), tileSize: tile)
    }
  }

  // MARK: Parsing: malformed replies

  func testMalformedAnswerTextIsUnreadable() {
    for text in ["", "I could not find a queen.", "{\"view\": \"bees_on_comb\", ", "[1, 2, 3]", "null"] {
      assertUnreadable { try ClaudeRequests.parseLocate(status: 200, body: reply(text), tileSize: tile) }
      assertUnreadable { try ClaudeRequests.parseVerify(status: 200, body: reply(text)) }
    }
  }

  func testAnswerMissingRequiredKeysIsUnreadable() {
    assertUnreadable {
      try ClaudeRequests.parseLocate(
        status: 200, body: reply(#"{"comb":"brood","candidates":[]}"#), tileSize: tile)
    }
    assertUnreadable {
      try ClaudeRequests.parseLocate(
        status: 200, body: reply(#"{"view":"bees_on_comb","comb":"brood"}"#), tileSize: tile)
    }
    assertUnreadable {
      try ClaudeRequests.parseVerify(status: 200, body: reply(#"{"confidence":"high"}"#))
    }
  }

  func testBodyThatIsNotAMessageIsUnreadable() {
    for body in [Data(), Data("<html>gateway</html>".utf8), Data("[]".utf8)] {
      assertUnreadable { try ClaudeRequests.parseLocate(status: 200, body: body, tileSize: tile) }
      assertUnreadable { try ClaudeRequests.parseVerify(status: 200, body: body) }
    }
  }

  func testReplyWithNoTextBlockIsUnreadable() {
    let body = Data(
      #"{"type":"message","content":[{"type":"thinking","thinking":""}],"stop_reason":"end_turn"}"#.utf8)
    assertUnreadable { try ClaudeRequests.parseVerify(status: 200, body: body) }
    let empty = Data(#"{"type":"message","content":[],"stop_reason":"end_turn"}"#.utf8)
    assertUnreadable { try ClaudeRequests.parseLocate(status: 200, body: empty, tileSize: tile) }
  }

  // MARK: Parsing: boxes

  func testBoxPartlyOutsideTheTileIsTrimmed() throws {
    let answer = locateAnswer(candidates: [
      candidate(x: 1760, y: 1780, width: 80, height: 30),  // over the right and bottom edges
      candidate(x: -10, y: -5, width: 50, height: 25),  // over the left and top edges
    ])
    let parsed = try ClaudeRequests.parseLocate(status: 200, body: reply(answer), tileSize: tile)
    XCTAssertEqual(parsed.droppedCandidates, 0)
    XCTAssertEqual(parsed.result.candidates.map(\.box), [
      Box(x: 1760, y: 1780, width: 32, height: 12),
      Box(x: 0, y: 0, width: 40, height: 20),
    ])
  }

  func testBoxWhollyOutsideTheTileIsDropped() throws {
    let answer = locateAnswer(candidates: [
      candidate(x: 1800, y: 100, width: 60, height: 30),  // right of the tile
      candidate(x: 100, y: 2000, width: 60, height: 30),  // below it
      candidate(x: -200, y: 100, width: 60, height: 30),  // left of it
      candidate(x: 1792, y: 0, width: 10, height: 10),  // touching the edge from outside
      candidate(x: 500, y: 600, width: 70, height: 28),  // fine
    ])
    let parsed = try ClaudeRequests.parseLocate(status: 200, body: reply(answer), tileSize: tile)
    XCTAssertEqual(parsed.droppedCandidates, 4)
    XCTAssertEqual(parsed.result.candidates.map(\.box), [Box(x: 500, y: 600, width: 70, height: 28)])
  }

  func testBoxWithNoSizeIsDropped() throws {
    let answer = locateAnswer(candidates: [
      candidate(width: 0, height: 30),
      candidate(width: 40, height: -5),
    ])
    let parsed = try ClaudeRequests.parseLocate(status: 200, body: reply(answer), tileSize: tile)
    XCTAssertEqual(parsed.droppedCandidates, 2)
    XCTAssertTrue(parsed.result.candidates.isEmpty)
  }

  /// Every candidate that comes out lies inside a tile that is not square.
  func testAllParsedBoxesLieInsideTheTile() throws {
    let size = PixelSize(width: 1232, height: 1792)
    var generator = SeededGenerator(seed: 7)
    var candidates: [Any] = []
    for _ in 0..<200 {
      candidates.append(candidate(
        x: Int.random(in: -300...1600, using: &generator), y: Int.random(in: -300...2100, using: &generator),
        width: Int.random(in: -20...400, using: &generator), height: Int.random(in: -20...400, using: &generator)))
    }
    let parsed = try ClaudeRequests.parseLocate(
      status: 200, body: reply(locateAnswer(candidates: candidates)), tileSize: size)
    XCTAssertEqual(parsed.result.candidates.count + parsed.droppedCandidates, 200)
    XCTAssertFalse(parsed.result.candidates.isEmpty)
    for candidate in parsed.result.candidates {
      let box = candidate.box
      XCTAssertFalse(box.isEmpty)
      XCTAssertGreaterThanOrEqual(box.minX, 0)
      XCTAssertGreaterThanOrEqual(box.minY, 0)
      XCTAssertLessThanOrEqual(box.maxX, Double(size.width))
      XCTAssertLessThanOrEqual(box.maxY, Double(size.height))
    }
  }

  func testCandidateWithBadNumbersIsDroppedAndTheRestKept() throws {
    var noWidth = candidate()
    noWidth["width"] = nil
    let answer = locateAnswer(candidates: [
      candidate(x: "100"),  // a string where a number belongs
      noWidth,
      "not an object",
      candidate(x: 300.5, y: 40.25, width: 81.5, height: 30),  // fractions are accepted
    ])
    let parsed = try ClaudeRequests.parseLocate(status: 200, body: reply(answer), tileSize: tile)
    XCTAssertEqual(parsed.droppedCandidates, 3)
    XCTAssertEqual(parsed.result.candidates.map(\.box), [Box(x: 300.5, y: 40.25, width: 81.5, height: 30)])
  }

  // MARK: Parsing: unknown enum values

  func testUnknownViewIsUnreadable() {
    assertFails(.unreadable("unknown view \"upside_down\"")) {
      try ClaudeRequests.parseLocate(
        status: 200, body: reply(locateAnswer(view: "upside_down")), tileSize: tile)
    }
  }

  func testUnknownCombBecomesUnclear() throws {
    let answer = locateAnswer(comb: "propolis", candidates: [candidate()])
    let parsed = try ClaudeRequests.parseLocate(status: 200, body: reply(answer), tileSize: tile)
    XCTAssertEqual(parsed.result.comb, .unclear)
    XCTAssertEqual(parsed.result.candidates.count, 1)
  }

  func testUnknownCandidateKindAndConfidenceTakeTheCautiousValue() throws {
    let answer = locateAnswer(candidates: [candidate(kind: "wasp", confidence: "certain")])
    let parsed = try ClaudeRequests.parseLocate(status: 200, body: reply(answer), tileSize: tile)
    XCTAssertEqual(parsed.droppedCandidates, 0)
    XCTAssertEqual(parsed.result.candidates.first?.kind, .unsure)
    XCTAssertEqual(parsed.result.candidates.first?.confidence, .low)
  }

  func testUnknownVerifyValuesTakeTheCautiousValue() throws {
    let answer = verifyAnswer(label: "bumblebee", confidence: "very high", markVisible: true, markColour: "pink")
    let parsed = try ClaudeRequests.parseVerify(status: 200, body: reply(answer))
    XCTAssertEqual(parsed.result.label, .cannotTell)
    XCTAssertEqual(parsed.result.confidence, .low)
    XCTAssertTrue(parsed.result.markVisible)
    XCTAssertNil(parsed.result.markColour)
  }

  /// "any" is a setting in `MarkColour`, never the colour of a real mark.
  func testMarkColourAnyIsNotAccepted() throws {
    let parsed = try ClaudeRequests.parseVerify(
      status: 200, body: reply(verifyAnswer(markVisible: true, markColour: "any")))
    XCTAssertNil(parsed.result.markColour)
  }

  /// Structured outputs do not guarantee the capitalisation of enum values.
  func testEnumValuesMatchWhateverTheirCapitalisation() throws {
    let locate = try ClaudeRequests.parseLocate(
      status: 200,
      body: reply(locateAnswer(view: "Bees_On_Comb", comb: "Honey",
                               candidates: [candidate(kind: "Queen", confidence: "HIGH")])),
      tileSize: tile)
    XCTAssertEqual(locate.result.view, .beesOnComb)
    XCTAssertEqual(locate.result.comb, .honey)
    XCTAssertEqual(locate.result.candidates.first?.kind, .queen)
    XCTAssertEqual(locate.result.candidates.first?.confidence, .high)

    let verify = try ClaudeRequests.parseVerify(
      status: 200,
      body: reply(verifyAnswer(label: "Not a bee", confidence: " Medium ", markVisible: true, markColour: "White")))
    XCTAssertEqual(verify.result.label, .notABee)
    XCTAssertEqual(verify.result.confidence, .medium)
    XCTAssertEqual(verify.result.markColour, .white)
  }

  // MARK: Parsing: HTTP errors

  func errorBody(_ type: String, _ message: String) -> Data {
    Data(
      #"{"type":"error","error":{"type":"\#(type)","message":"\#(message)"},"request_id":"req_1"}"#.utf8)
  }

  func testUnauthorisedIsBadKey() {
    let body = errorBody("authentication_error", "invalid x-api-key")
    assertFails(.badKey) { try ClaudeRequests.parseLocate(status: 401, body: body, tileSize: tile) }
    assertFails(.badKey) { try ClaudeRequests.parseVerify(status: 401, body: body) }
    assertFails(.badKey) {
      try ClaudeRequests.parseVerify(status: 403, body: errorBody("permission_error", "not permitted"))
    }
  }

  func testRateLimitCarriesRetryAfter() {
    let body = errorBody("rate_limit_error", "slow down")
    assertFails(.rateLimited(retryAfter: 12)) {
      try ClaudeRequests.parseLocate(status: 429, body: body, tileSize: tile, retryAfter: "12")
    }
    assertFails(.rateLimited(retryAfter: nil)) { try ClaudeRequests.parseVerify(status: 429, body: body) }
    // A header that is not a number of seconds is ignored, not guessed at.
    assertFails(.rateLimited(retryAfter: nil)) {
      try ClaudeRequests.parseVerify(status: 429, body: body, retryAfter: "Fri, 04 Dec 2026 10:00:00 GMT")
    }
  }

  func testOverloadedCountsAsRateLimited() {
    assertFails(.rateLimited(retryAfter: 3)) {
      try ClaudeRequests.parseVerify(
        status: 529, body: errorBody("overloaded_error", "Overloaded"), retryAfter: " 3 ")
    }
  }

  func testOtherStatusesCarryTheAPIMessage() {
    let oversized =
      "messages.0.content.0: image dimensions 3024x4032 exceed the maximum image size of a model named on this request"
    assertFails(.http(status: 400, message: oversized)) {
      try ClaudeRequests.parseLocate(
        status: 400, body: errorBody("invalid_request_error", oversized), tileSize: tile)
    }
    assertFails(.http(status: 500, message: "Internal server error")) {
      try ClaudeRequests.parseVerify(status: 500, body: errorBody("api_error", "Internal server error"))
    }
  }

  func testErrorBodyThatIsNotJSONStillGivesATypedFailure() {
    assertFails(.http(status: 413, message: "no details")) {
      try ClaudeRequests.parseVerify(status: 413, body: Data("<html>Request Entity Too Large</html>".utf8))
    }
    assertFails(.http(status: 502, message: "no details")) {
      try ClaudeRequests.parseLocate(status: 502, body: Data(), tileSize: tile)
    }
  }

  /// A good-looking body under an error status is not read as an answer.
  func testErrorStatusWinsOverBodyContent() {
    assertFails(.http(status: 500, message: "no details")) {
      try ClaudeRequests.parseVerify(status: 500, body: reply(verifyAnswer()))
    }
  }

  // MARK: Usage and cost

  func testUsageCanBeReadFromRepliesThatFailToParse() {
    XCTAssertEqual(
      ClaudeRequests.usage(fromReply: reply("{", stopReason: "max_tokens", inputTokens: 5000, outputTokens: 8000)),
      TokenUsage(inputTokens: 5000, outputTokens: 8000, requests: 1))
    XCTAssertEqual(
      ClaudeRequests.usage(fromReply: refusalBody), TokenUsage(inputTokens: 412, outputTokens: 0, requests: 1))
    XCTAssertEqual(ClaudeRequests.usage(fromReply: errorBody("api_error", "x")), .zero)
    XCTAssertEqual(ClaudeRequests.usage(fromReply: Data("nonsense".utf8)), .zero)
  }

  /// With a refusal fallback the top-level counts cover only the attempt that
  /// answered; `usage.iterations` lists them all. A declined attempt is
  /// counted when it is billed: it wrote output, or its category is billed.
  func testDeclinedAttemptsAreCountedWhenTheyAreBilled() throws {
    func body(category: Any, declinedOutput: Int) throws -> Data {
      let object: [String: Any] = [
        "type": "message", "role": "assistant", "model": "claude-opus-4-8",
        "content": [
          ["type": "fallback", "from": ["model": "claude-opus-5-5"], "to": ["model": "claude-opus-4-8"],
           "trigger": ["type": "refusal", "category": category]],
          ["type": "text", "text": verifyAnswer()],
        ],
        "stop_reason": "end_turn",
        "usage": [
          "input_tokens": 412, "output_tokens": 64,
          "iterations": [
            ["type": "message", "model": "claude-opus-5-5", "input_tokens": 535, "output_tokens": declinedOutput],
            ["type": "fallback_message", "model": "claude-opus-4-8", "input_tokens": 412, "output_tokens": 64,
             "cache_read_input_tokens": 8],
          ],
        ],
      ]
      return try JSONSerialization.data(withJSONObject: object)
    }
    // Declined before any output, in a category that is not billed: only the answer counts.
    XCTAssertEqual(
      ClaudeRequests.usage(fromReply: try body(category: "general_harms", declinedOutput: 0)),
      TokenUsage(inputTokens: 420, outputTokens: 64, requests: 1))
    // A billed category.
    XCTAssertEqual(
      ClaudeRequests.usage(fromReply: try body(category: "bio", declinedOutput: 0)),
      TokenUsage(inputTokens: 955, outputTokens: 64, requests: 1))
    // Declined part way through its answer: billed whatever the category.
    XCTAssertEqual(
      try ClaudeRequests.parseVerify(status: 200, body: try body(category: NSNull(), declinedOutput: 30)).usage,
      TokenUsage(inputTokens: 955, outputTokens: 94, requests: 1))
    // An entry that cannot be read does not lose the rest.
    let odd = Data(
      """
      {"type":"message","content":[],"stop_reason":"end_turn",
       "usage":{"input_tokens":10,"output_tokens":2,"iterations":["x",{"type":"fallback_message","input_tokens":10,"output_tokens":2}]}}
      """.utf8)
    XCTAssertEqual(ClaudeRequests.usage(fromReply: odd), TokenUsage(inputTokens: 10, outputTokens: 2, requests: 1))
  }

  func testCachedInputTokensAreCountedAsInput() {
    let body = Data(
      """
      {"type":"message","content":[],"stop_reason":"end_turn",
       "usage":{"input_tokens":100,"cache_creation_input_tokens":20,"cache_read_input_tokens":3,"output_tokens":7}}
      """.utf8)
    XCTAssertEqual(
      ClaudeRequests.usage(fromReply: body), TokenUsage(inputTokens: 123, outputTokens: 7, requests: 1))
  }

  func testUsageTotalsAcrossReplies() throws {
    let a = try ClaudeRequests.parseVerify(
      status: 200, body: reply(verifyAnswer(), inputTokens: 1000, outputTokens: 50))
    let b = try ClaudeRequests.parseLocate(
      status: 200, body: reply(locateAnswer(), inputTokens: 4200, outputTokens: 30), tileSize: tile)
    XCTAssertEqual(a.usage + b.usage, TokenUsage(inputTokens: 5200, outputTokens: 80, requests: 2))
  }

  func testPriceTable() {
    let million = TokenUsage(inputTokens: 1_000_000, outputTokens: 1_000_000, requests: 1)
    XCTAssertEqual(ClaudeModel.opus.dollars(for: million), 24, accuracy: 1e-9)
    XCTAssertEqual(ClaudeModel.sonnet.dollars(for: million), 12, accuracy: 1e-9)
    XCTAssertEqual(ClaudeModel.haiku.dollars(for: million), 0.60, accuracy: 1e-9)

    let inputOnly = TokenUsage(inputTokens: 1_000_000, outputTokens: 0, requests: 1)
    XCTAssertEqual(ClaudeModel.opus.dollars(for: inputOnly), 4, accuracy: 1e-9)
    XCTAssertEqual(ClaudeModel.sonnet.dollars(for: inputOnly), 2, accuracy: 1e-9)
    XCTAssertEqual(ClaudeModel.haiku.dollars(for: inputOnly), 0.10, accuracy: 1e-9)

    XCTAssertEqual(ClaudeModel.opus.dollars(for: .zero), 0)
    for model in ClaudeModel.allCases {
      XCTAssertNotNil(Tuning.inputDollarsPerMillion[model])
      XCTAssertNotNil(Tuning.outputDollarsPerMillion[model])
    }
  }

  /// The spec's estimate: a full search on Opus is roughly 12 to 15 cents.
  func testFullSearchCostIsNearTheSpecEstimate() {
    let search = TokenUsage(inputTokens: 30_000, outputTokens: 1_000, requests: 10)
    XCTAssertEqual(ClaudeModel.opus.dollars(for: search), 0.14, accuracy: 1e-9)
  }

  func testRetryAfterSeconds() {
    XCTAssertEqual(ClaudeRequests.retryAfterSeconds("30"), 30)
    XCTAssertEqual(ClaudeRequests.retryAfterSeconds("1.5"), 1.5)
    XCTAssertNil(ClaudeRequests.retryAfterSeconds(nil))
    XCTAssertNil(ClaudeRequests.retryAfterSeconds(""))
    XCTAssertNil(ClaudeRequests.retryAfterSeconds("-4"))
    XCTAssertNil(ClaudeRequests.retryAfterSeconds("soon"))
  }

  // MARK: Prompts

  func testPromptsCoverWhatTheSpecAsksFor() {
    for prompt in [Prompts.locate, Prompts.verify] {
      let text = prompt.lowercased()
      XCTAssertTrue(text.contains("glasses"), "says how the photo was taken")
      XCTAssertTrue(text.contains("drone"), "names the lookalike")
      XCTAssertTrue(text.contains("abdomen"), "says what a queen looks like")
      XCTAssertTrue(text.contains("pixels"), "gives sizes in pixels")
      XCTAssertTrue(text.contains("cost"), "says what mistakes cost")
    }
    XCTAssertTrue(Prompts.locate.contains("absolute pixels"))
    XCTAssertTrue(Prompts.verify.contains("cannot_tell"))
    XCTAssertTrue(Prompts.confirmDot.contains("cannot_tell"))
    XCTAssertTrue(Prompts.locate.contains("empty list"))
  }

  /// Every enum value a prompt names must be one the schema offers, spelled the same.
  func testPromptsNameOnlyValuesTheSchemasOffer() {
    for view in ViewKind.allCases {
      XCTAssertTrue(Prompts.locate.contains(view.rawValue), view.rawValue)
    }
    for comb in CombKind.allCases {
      XCTAssertTrue(Prompts.locate.contains(comb.rawValue), comb.rawValue)
    }
    for label in VerifyLabel.allCases {
      XCTAssertTrue(Prompts.verify.contains(label.rawValue), label.rawValue)
    }
    for prompt in [Prompts.verify, Prompts.confirmDot] {
      XCTAssertTrue(prompt.contains("mark_visible"))
      XCTAssertTrue(prompt.contains("mark_colour"))
      XCTAssertTrue(prompt.contains(ClaudeRequests.noMarkColour))
    }
  }

  func testPromptBeeSizesComeFromTuning() {
    XCTAssertEqual(Prompts.pixelRange(12...15), "48 to 60")
    XCTAssertEqual(Prompts.pixelRange(18...22, scale: 2), "144 to 176")
    XCTAssertTrue(Prompts.locate.contains("roughly \(Prompts.pixelRange(Tuning.workerLengthMm)) pixels"))
    XCTAssertTrue(Prompts.locate.contains("roughly \(Prompts.pixelRange(Tuning.queenLengthMm)),"))
    XCTAssertTrue(Prompts.verify.contains(Prompts.pixelRange(Tuning.queenLengthMm, scale: 2)))
  }

  /// The multi-line literals use trailing backslashes to join lines. A missing
  /// one would leave a hard line break in the middle of a sentence.
  func testPromptParagraphsAreSingleLines() {
    for prompt in [Prompts.locate, Prompts.verify, Prompts.confirmDot] {
      for paragraph in prompt.components(separatedBy: "\n\n") {
        XCTAssertFalse(paragraph.contains("\n"), "line break inside: \(paragraph.prefix(60))")
        XCTAssertFalse(paragraph.contains("  "), "double space inside: \(paragraph.prefix(60))")
        XCTAssertFalse(paragraph.isEmpty)
      }
    }
  }
}
