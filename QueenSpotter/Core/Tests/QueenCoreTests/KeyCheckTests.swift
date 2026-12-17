import XCTest

@testable import QueenCore

final class KeyCheckTests: XCTestCase {

  func testPastedKeysAreTidied() {
    for pasted in [
      "sk-ant-abc", "  sk-ant-abc\n", "\"sk-ant-abc\"", "\u{201C}sk-ant-abc\u{201D}", "x-api-key: sk-ant-abc",
      "Authorization: Bearer sk-ant-abc", "Bearer sk-ant-abc", "sk-ant-\n abc",
    ] {
      XCTAssertEqual(KeyText.clean(pasted), "sk-ant-abc", pasted)
    }
    XCTAssertEqual(KeyText.clean(" \n"), "")
  }

  func testAKeyForTheOtherProviderIsCalledOut() {
    XCTAssertNotNil(KeyText.problem(with: " sk-or-v1-abc", for: .anthropic))
    XCTAssertNotNil(KeyText.problem(with: "sk-ant-abc", for: .openRouter))
    for (key, provider) in [("sk-ant-a", LLMProvider.anthropic), ("sk-or-a", .openRouter), ("", .anthropic), ("odd", .openRouter)] {
      XCTAssertNil(KeyText.problem(with: key, for: provider), key)
    }
  }

  func testModelIds() {
    for good in ["", "  ", "anthropic/claude-opus-5.5", " google/gemini:free "] {
      XCTAssertNil(KeyText.problem(withModel: good), good)
    }
    for bad in ["claude-opus-5.5", "/x", "x/", "a/b/c", "a b/c"] {
      XCTAssertNotNil(KeyText.problem(withModel: bad), bad)
    }
  }

  func testRequestsAreFreeLookups() {
    let anthropic = KeyCheck.request(apiKey: " k ", backend: .anthropic(.sonnet))
    XCTAssertEqual(anthropic.url, "https://api.anthropic.com/v1/models/claude-sonnet-5-5")
    XCTAssertEqual(anthropic.method, "GET")
    XCTAssertEqual(anthropic.headers["x-api-key"], "k")
    XCTAssertEqual(anthropic.headers["anthropic-version"], Tuning.apiVersion)
    XCTAssertTrue(anthropic.body.isEmpty)
    let openRouter = KeyCheck.request(apiKey: "k", backend: .openRouter(model: "a/b"))
    XCTAssertEqual(openRouter.url, "https://openrouter.ai/api/v1/key")
    XCTAssertEqual(openRouter.method, "GET")
    XCTAssertEqual(openRouter.headers["authorization"], "Bearer k")
  }

  func testAnswers() {
    func parse(_ status: Int, _ body: String = "{}", _ provider: LLMProvider = .anthropic) -> KeyCheck {
      KeyCheck.parse(status: status, body: Data(body.utf8), provider: provider)
    }
    XCTAssertEqual(parse(200), .works(dollarsLeft: nil))
    XCTAssertEqual(parse(200, #"{"data":{"limit_remaining":4.2}}"#, .openRouter), .works(dollarsLeft: 4.2))
    XCTAssertEqual(parse(200, #"{"data":{"limit_remaining":null}}"#, .openRouter), .works(dollarsLeft: nil))
    XCTAssertEqual(parse(200, "oops", .openRouter), .works(dollarsLeft: nil))
    XCTAssertEqual(parse(401), .rejected)
    XCTAssertEqual(parse(404), .modelUnavailable)
    if case .failed = parse(503) {} else { XCTFail("503") }
    if case .failed = parse(404, "", .openRouter) {} else { XCTFail("404") }
    XCTAssertEqual(KeyCheck.works(dollarsLeft: 4.2).sentence, "The key works. $4.20 left of its limit.")
  }

  // MARK: Failures that name their cause

  func testNoCreditIsRecognisedHoweverItIsReported() {
    func anthropic(_ status: Int, _ message: String) -> ClaudeFailure {
      ClaudeRequests.failure(
        status: status, body: Data(#"{"type":"error","error":{"type":"x","message":"\#(message)"}}"#.utf8), retryAfter: nil)
    }
    for failure in [anthropic(402, "billing"), anthropic(400, "Your credit balance is too low to access the API.")] {
      XCTAssertEqual(Evidence.reason(for: failure), .noCredit)
    }
    XCTAssertEqual(Evidence.reason(for: anthropic(400, "bad")), .requestFailed)
    XCTAssertEqual(anthropic(504, "timeout"), .timedOut)

    func openRouter(_ status: Int, _ source: String) -> ClaudeFailure {
      OpenRouterRequests.failure(
        status: status,
        body: Data(#"{"error":{"code":\#(status),"message":"m","metadata":{"limit_source":"\#(source)"}}}"#.utf8),
        retryAfter: "3")
    }
    XCTAssertEqual(Evidence.reason(for: openRouter(403, "openrouter_key_limit")), .noCredit)
    XCTAssertEqual(Evidence.reason(for: openRouter(402, "openrouter_credits")), .noCredit)
    XCTAssertEqual(openRouter(402, "openrouter_in_flight_budget"), .rateLimited(retryAfter: 3))
    XCTAssertEqual(openRouter(403, "something else"), .http(status: 403, message: "m"))
    // Metadata of an unexpected shape does not lose the message.
    let odd = OpenRouterRequests.failure(
      status: 400, body: Data(#"{"error":{"code":400,"message":"why","metadata":[1]}}"#.utf8), retryAfter: nil)
    XCTAssertEqual(odd, .http(status: 400, message: "why"))
  }

  func testLongErrorMessagesAreCut() {
    XCTAssertEqual(ClaudeRequests.capped("short"), "short")
    XCTAssertEqual(ClaudeRequests.capped(String(repeating: "x", count: 5000)).count, Tuning.maxErrorMessageLength + 3)
  }
}

final class SupportTests: XCTestCase {

  func testSteadyClockGoesForwardFromItsBase() {
    let clock = SteadyClock(base: 1000)
    let first = clock.now
    Thread.sleep(forTimeInterval: 0.05)
    let second = clock.now
    XCTAssertGreaterThanOrEqual(first, 1000)
    XCTAssertGreaterThanOrEqual(second - first, 0.04)
    XCTAssertLessThan(second, 1060)
  }

  func testCSVQuoting() {
    XCTAssertEqual(CSV.row(["a", nil, "", "b,c", "say \"hi\"", "two\nlines", "cr\rlf\r\n"]),
      "a,,,\"b,c\",\"say \"\"hi\"\"\",\"two\nlines\",\"cr\rlf\r\n\"")
  }

  func testNinetieth() {
    XCTAssertNil(Timings.ninetieth([]))
    XCTAssertEqual(Timings.ninetieth([5]), 5)
    XCTAssertEqual(Timings.ninetieth((1...10).map(Double.init).shuffled()), 9)
  }

  func testPromptVersionIsEightHexDigits() {
    XCTAssertEqual(Prompts.version.count, 8)
    XCTAssertTrue(Prompts.version.allSatisfy(\.isHexDigit))
  }

  func testGlanceGivesTheSameAnswerAsTheFrame() {
    var generator = SeededGenerator(seed: 3)
    func frame() -> PixelImage {
      var image = PixelImage.solid(width: 720, height: 400, colour: RGB(200, 150, 60))
      for _ in 0..<200 {
        image.fillEllipse(
          centreX: generator.unit() * 720, centreY: generator.unit() * 400, radiusX: 10, radiusY: 4, angle: 1,
          RGB(40, 30, 10))
      }
      return image
    }
    let a = frame(), b = frame()
    let first = SceneGate.evaluate(current: a, since: nil)
    XCTAssertEqual(first.state, SceneGate.evaluate(current: a, previous: nil))
    XCTAssertNil(first.state.metrics?.motion)
    let second = SceneGate.evaluate(current: b, since: first.glance)
    XCTAssertEqual(second.state, SceneGate.evaluate(current: b, previous: a))
    XCTAssertGreaterThan(second.state.metrics?.motion ?? 0, 0)
    let other = PixelImage.solid(width: 10, height: 10, colour: RGB(0, 0, 0))
    XCTAssertNil(SceneGate.evaluate(current: other, since: first.glance).state.metrics?.motion)
  }

  func testReadingsAgreeWithTheGate() {
    let good = GateMetrics(combFraction: 0.9, sharpness: 500, motion: nil, beeTexture: 0.5, meanLuma: 120)
    XCTAssertTrue(SceneGate.readings(good).allSatisfy(\.passes))
    let bad = GateMetrics(combFraction: 0.1, sharpness: 10, motion: 30, beeTexture: 0.1, meanLuma: 10)
    XCTAssertTrue(SceneGate.readings(bad).allSatisfy { !$0.passes })
    XCTAssertEqual(SceneGate.readings(bad).map(\.value), ["10%", "10", "30.0", "0.10", "10"])
  }
}
