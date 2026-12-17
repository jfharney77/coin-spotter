import Foundation
import XCTest

@testable import QueenCore

/// Rules added to the core on 2026-12-16.
final class SecondHundredCoreTests: XCTestCase {
  private typealias Action = ScanScheduler.Action
  private let capture: [Action] = [.playTick, .capturePhoto]
  private let left = GridPosition(row: .lower, column: .left)
  private let right = GridPosition(row: .upper, column: .right)
  private let size = PixelSize(width: 900, height: 900)

  private func candidate(
    _ position: GridPosition, _ kind: CandidateKind = .queen, _ confidence: Confidence = .high, _ verify: VerifyResult? = nil
  ) -> ScanCandidate {
    ScanCandidate(
      box: Box(x: 1, y: 1, width: 9, height: 9), kind: kind, confidence: confidence, reason: "", position: position,
      verify: verify)
  }

  private func scan(_ time: TimeInterval, _ candidates: [ScanCandidate] = [], expected: MarkColour? = nil) -> ScanResult {
    var result = ScanResult(time: time, photoSize: size, candidates: candidates, comb: .brood)
    result.expectedMark = expected
    return result
  }

  private func said(_ history: [ScanResult]) -> String { Phrases.sentence(for: Evidence.assess(history)) }

  // MARK: What is said

  func testTheMarkColourIsSaidWhenItTellsTheWearerSomething() {
    let marked = candidate(
      left, .queen, .high, VerifyResult(label: .queen, confidence: .high, markVisible: true, markColour: .yellow))
    XCTAssertEqual(said([scan(0, [marked], expected: .any)]), "Marked queen. Lower left. Yellow mark.")
    XCTAssertEqual(said([scan(0, [marked], expected: .yellow)]), "Marked queen. Lower left.")
    XCTAssertEqual(
      said([scan(0, [marked], expected: .blue)]), "Marked queen. Lower left. The mark looks yellow, not blue.")
    XCTAssertEqual(said([scan(0, [marked])]), "Marked queen. Lower left.", "a scan saved before colours were kept")
    XCTAssertEqual(
      said([scan(0, [marked], expected: .yellow), scan(9, expected: .yellow)]),
      "Marked queen, seen a moment ago. Lower left.")
  }

  func testPossibleQueensSayWhereElseAndWhen() {
    let medium = VerifyResult(label: .queen, confidence: .medium)
    let one = scan(0, [candidate(left, .queen, .high, medium)])
    XCTAssertEqual(said([one]), "Possible queen, lower left. Move closer and hold still.")
    XCTAssertEqual(
      said([scan(0, [candidate(left, .queen, .high, medium), candidate(right, .queen, .medium, medium)])]),
      "Possible queen, lower left, or upper right. Move closer and hold still.")
    XCTAssertNil(
      Evidence.assess([scan(0, [candidate(left, .queen, .high, medium), candidate(left, .queen, .high, medium)])]).alsoAt)
    XCTAssertEqual(
      said([one, scan(9)]), "Possible queen, lower left. That was in an earlier photo. Move closer and hold still.")
    // The automatic photos of this side are used up.
    let many = (0...Tuning.maxAutomaticRescans).map { i in
      scan(Double(i) * 100, [candidate(left, .queen, .high, medium)])
    }
    XCTAssertEqual(said(many), "Possible queen, lower left. Look closely there.")
  }

  func testUncheckedCandidatesAreNotRuledOut() {
    var failed = scan(0, [candidate(left, .unsure, .medium)])
    XCTAssertEqual(Evidence.verdict(for: [failed]), .cantTell(.tooClustered), "more bees than are checked")
    failed.verifyFailure = .rateLimited(retryAfter: nil)
    XCTAssertEqual(Evidence.verdict(for: [failed]), .cantTell(.apiBusy))
    XCTAssertEqual(Evidence.verdict(for: [scan(0, [candidate(left, .unsure, .low)])]), .notOnThisSide)
  }

  func testNewFieldsSurviveSavingAndAreOptional() throws {
    var result = scan(1, expected: .blue)
    result.verifyFailure = .timedOut
    result.unclearTiles = 2
    let data = try JSONEncoder().encode(result)
    XCTAssertEqual(try JSONDecoder().decode(ScanResult.self, from: data), result)
    var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    for key in ["verifyFailure", "unclearTiles", "expectedMark"] { XCTAssertNotNil(object.removeValue(forKey: key)) }
    let old = try JSONDecoder().decode(ScanResult.self, from: JSONSerialization.data(withJSONObject: object))
    XCTAssertEqual(old.unclearTiles, 0)
    XCTAssertNil(old.verifyFailure)
  }

  func testBriefSentencesAreShortAndClaimNoMore() {
    let verdicts: [Verdict] =
      [.markedQueen(left), .queenLikely(left), .possibleQueen(left, marked: true), .notOnThisSide]
      + CantTellReason.allCases.map { .cantTell($0) }
    for verdict in verdicts {
      let text = Phrases.brief(for: Assessment(verdict: verdict))
      XCTAssertLessThanOrEqual(text.count, Phrases.sentence(for: verdict).count)
      XCTAssertTrue(text.hasSuffix("."), text)
      XCTAssertFalse(text.lowercased().contains("no queen"), text)
    }
    XCTAssertEqual(Phrases.brief(for: Assessment(verdict: .queenLikely(left))), "Queen, likely, lower left.")
    XCTAssertEqual(Phrases.brief(for: Assessment(verdict: .cantTell(.tooFar))), "Too far to tell.")
  }

  // MARK: The scheduler

  private func scan(_ s: inout ScanScheduler, at t: TimeInterval, _ verdict: Verdict) {
    XCTAssertEqual(s.handle(.manualTrigger, at: t), capture)
    _ = s.handle(.captureFinished, at: t)
    _ = s.handle(.analysisFinished(verdict), at: t)
  }

  func testTheSameCantTellThreeTimesPausesToo() {
    var s = ScanScheduler()
    for i in 0..<Tuning.maxEmptyScansPerScene { scan(&s, at: Double(i) * 10, .cantTell(.tooClustered)) }
    _ = s.handle(.gate(GateState(failures: [.steady])), at: 40)
    _ = s.handle(.gate(.open), at: 40.5)
    XCTAssertEqual(s.handle(.gate(.open), at: 42), [.pauseForSameScene])
    // Different answers are not the same answer three times.
    var t = ScanScheduler()
    for (i, reason) in [CantTellReason.tooClustered, .tooFar, .tooClustered].enumerated() {
      scan(&t, at: Double(i) * 10, .cantTell(reason))
    }
    _ = t.handle(.gate(GateState(failures: [.steady])), at: 40)
    _ = t.handle(.gate(.open), at: 40.5)
    XCTAssertEqual(t.handle(.gate(.open), at: 42), capture)
  }

  func testAnEmptyAccountHoldsAutomaticScansOnly() {
    var s = ScanScheduler()
    scan(&s, at: 0, .cantTell(.noCredit))
    XCTAssertEqual(s.heldFor, .noCredit)
    _ = s.handle(.gate(GateState(failures: [.steady])), at: 10)
    _ = s.handle(.gate(.open), at: 20)
    XCTAssertEqual(s.handle(.gate(.open), at: 22), [])
    XCTAssertEqual(s.handle(.manualTrigger, at: 23), capture, "the wearer may always ask")
    _ = s.handle(.captureFinished, at: 23)
    _ = s.handle(.analysisFinished(.notOnThisSide), at: 24)
    XCTAssertNil(s.heldFor)
  }

  func testAScanAskedForTooSoonStartsWhenItMay() {
    var s = ScanScheduler()
    scan(&s, at: 0, .notOnThisSide)
    XCTAssertEqual(s.handle(.manualTrigger, at: 2), [])
    XCTAssertEqual(s.handle(.tick, at: Tuning.scanInterval - 0.5), [])
    XCTAssertEqual(s.handle(.tick, at: Tuning.scanInterval), capture)
    _ = s.handle(.captureFinished, at: 6)
    _ = s.handle(.analysisFinished(.notOnThisSide), at: 7)
    XCTAssertEqual(s.handle(.tick, at: 60), [], "once")
  }

  func testPhotosThatDoNotComeAreAskedForLessAndLess() {
    func wait(failures: Int) -> TimeInterval {
      var s = ScanScheduler()
      _ = s.handle(.gate(.open), at: 0)
      XCTAssertEqual(s.handle(.gate(.open), at: 1), capture)
      _ = s.handle(.captureFailed, at: 1)
      s.photoFailures = failures
      for i in 1..<400 where s.handle(.gate(.open), at: 1 + Double(i) / 2) == capture { return Double(i) / 2 }
      return .infinity
    }
    XCTAssertEqual([0, 1, 2, 3, 4, 5, 50].map(wait(failures:)), [5, 5, 10, 20, 40, 60, 60])
  }

  func testWhenTheHourlyLimitLifts() {
    var s = ScanScheduler()
    XCTAssertNil(s.limitLifts(at: 0))
    for i in 0..<Tuning.maxScansPerHour { scan(&s, at: Double(i) * 10, .cantTell(.blurry)) }
    XCTAssertEqual(s.limitLifts(at: 3000), 600)
    XCTAssertNil(s.limitLifts(at: 3600))
    XCTAssertEqual(Phrases.limitReached(nextIn: 600), "Scan limit reached. Next scan in 10 minutes")
    XCTAssertEqual(Phrases.limitReached(nextIn: 3), "Scan limit reached. Next scan in 1 minute")
  }

  // MARK: The gate

  func testAnOpenGateIsEasierToKeepOpen() {
    let nearly = GateMetrics(
      combFraction: Tuning.combFraction * 0.9, sharpness: Tuning.minSharpness * 0.9, motion: Tuning.maxMotion * 1.1,
      beeTexture: Tuning.minBeeTextureEnergy * 0.9, meanLuma: 120)
    XCTAssertEqual(SceneGate.failures(for: nearly), [.comb, .sharp, .steady, .close])
    XCTAssertEqual(SceneGate.failures(for: nearly, wasOpen: true), [])
    var turned = nearly
    turned.motion = Tuning.maxMotion * 2
    XCTAssertEqual(SceneGate.failures(for: turned, wasOpen: true), [.steady], "a turned frame still closes it")
  }

  func testGateStats() {
    var stats = GateStats()
    XCTAssertNil(stats.summary)
    let good = GateMetrics(combFraction: 0.8, sharpness: 200, motion: nil, beeTexture: 0.5, meanLuma: 120)
    stats.add(GateState(metrics: good))
    XCTAssertEqual(stats.summary, "Ready 100 percent of the time.")
    for _ in 0..<3 { stats.add(GateState(failures: [.sharp, .close], metrics: good)) }
    XCTAssertEqual(stats.summary, "Ready 25 percent of the time. Most often held up by blur (75 percent).")
    XCTAssertEqual(stats.csv().split(separator: "\n").count, 5)
    XCTAssertTrue(stats.csv().contains("\n0.800,200.000,,0.500,120.000,\n"))
    for _ in 0..<4000 { stats.add(GateState(metrics: good)) }
    XCTAssertEqual(stats.csv().split(separator: "\n").count, 3601, "bounded")
  }

  // MARK: Money

  func testTheMonthAhead() throws {
    var utc = Calendar(identifier: .gregorian)
    utc.timeZone = try XCTUnwrap(TimeZone(identifier: "UTC"))
    let tenthOfJune = try XCTUnwrap(utc.date(from: DateComponents(year: 2026, month: 6, day: 11)))
    XCTAssertEqual(try XCTUnwrap(Budget.projectedMonth(5, at: tenthOfJune, calendar: utc)), 15, accuracy: 1e-9)
    XCTAssertNil(Budget.projectedMonth(0, at: tenthOfJune, calendar: utc))
    let second = try XCTUnwrap(utc.date(from: DateComponents(year: 2026, month: 6, day: 2)))
    XCTAssertNil(Budget.projectedMonth(5, at: second, calendar: utc))
    XCTAssertEqual(
      Budget.nextMonth(after: tenthOfJune, calendar: utc), utc.date(from: DateComponents(year: 2026, month: 7, day: 1)))
  }
}
