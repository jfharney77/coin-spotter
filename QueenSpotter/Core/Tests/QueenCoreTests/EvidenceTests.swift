import XCTest

@testable import QueenCore

/// One table per rule in the spec's "Evidence" section, plus the choices made
/// where the spec is silent (each is named in the test that pins it).
final class EvidenceTests: XCTestCase {

  // MARK: - Builders

  private let photo = PixelSize(width: Tuning.assumedPhotoWidth, height: Tuning.assumedPhotoHeight)

  private let upperLeft = GridPosition(row: .upper, column: .left)
  private let upperCentre = GridPosition(row: .upper, column: .centre)
  private let upperRight = GridPosition(row: .upper, column: .right)
  private let centre = GridPosition(row: .middle, column: .centre)
  private let lowerLeft = GridPosition(row: .lower, column: .left)
  private let lowerRight = GridPosition(row: .lower, column: .right)

  private func verify(_ label: VerifyLabel, _ confidence: Confidence, mark: Bool = false) -> VerifyResult {
    VerifyResult(label: label, confidence: confidence, markVisible: mark, markColour: mark ? .blue : nil)
  }

  private func candidate(
    _ kind: CandidateKind = .queen, _ confidence: Confidence = .medium,
    _ verify: VerifyResult? = nil, at position: GridPosition? = nil
  ) -> ScanCandidate {
    ScanCandidate(
      box: Box(x: 100, y: 100, width: 80, height: 40), kind: kind, confidence: confidence,
      reason: "long abdomen", position: position ?? centre, verify: verify)
  }

  private func dot(_ result: VerifyResult?, at position: GridPosition? = nil) -> DotConfirmation {
    let found = DotCandidate(x: 50, y: 60, diameter: 20, colour: .blue, score: 0.9, imageSize: photo)
    return DotConfirmation(dot: found, position: position ?? lowerLeft, result: result)
  }

  private func scan(
    at time: TimeInterval = 0, _ candidates: [ScanCandidate] = [], dot: DotConfirmation? = nil,
    view: ViewKind = .beesOnComb, comb: CombKind = .brood, failure: ClaudeFailure? = nil,
    finished: TimeInterval? = nil, dotOnly: Bool = false
  ) -> ScanResult {
    ScanResult(
      time: time, photoSize: photo, candidates: candidates, dot: dot, view: view, comb: comb, failure: failure,
      finishedTime: finished, dotOnly: dotOnly)
  }

  // MARK: - One scan, one candidate

  /// Spec: pass 2 "queen, high" is Queen, likely. Pass 2 "queen, medium", or
  /// pass 1 "high" with pass 2 "cannot tell", is Possible queen and rescan.
  /// The remaining rows are this package's choices for what the spec leaves out.
  func testSingleCandidate() {
    let p = upperRight
    let rows: [(name: String, kind: CandidateKind, pass1: Confidence, pass2: VerifyResult?, expected: Verdict)] = [
      // The spec's rows.
      ("pass 2 queen high", .queen, .medium, verify(.queen, .high), .queenLikely(p)),
      ("pass 2 queen high, pass 1 high", .queen, .high, verify(.queen, .high), .queenLikely(p)),
      ("pass 2 queen high, pass 1 unsure", .unsure, .medium, verify(.queen, .high), .queenLikely(p)),
      ("pass 2 queen medium", .queen, .medium, verify(.queen, .medium), .possibleQueen(p, marked: false)),
      ("pass 2 queen medium, pass 1 high", .queen, .high, verify(.queen, .medium), .possibleQueen(p, marked: false)),
      ("pass 1 high, pass 2 cannot tell", .queen, .high, verify(.cannotTell, .high), .possibleQueen(p, marked: false)),
      ("pass 1 high, pass 2 cannot tell low", .queen, .high, verify(.cannotTell, .low), .possibleQueen(p, marked: false)),
      // Pass 2 overrules pass 1 when it names something else.
      ("pass 2 worker", .queen, .high, verify(.worker, .high), .notOnThisSide),
      ("pass 2 drone", .queen, .high, verify(.drone, .medium), .notOnThisSide),
      ("pass 2 not a bee", .queen, .high, verify(.notABee, .high), .notOnThisSide),
      // No pass 2 answer (request failed or not sent): pass 1 high stands as possible.
      ("pass 1 high, no pass 2", .queen, .high, nil, .possibleQueen(p, marked: false)),
      // Weak claims are not spoken, but are not a clean "no candidate" either.
      ("pass 2 queen low", .queen, .medium, verify(.queen, .low), .cantTell(.tooClustered)),
      ("pass 1 medium, pass 2 cannot tell", .queen, .medium, verify(.cannotTell, .medium), .cantTell(.tooClustered)),
      ("pass 1 unsure, pass 2 cannot tell", .unsure, .medium, verify(.cannotTell, .medium), .cantTell(.tooClustered)),
      ("pass 1 medium, no pass 2", .queen, .medium, nil, .cantTell(.tooClustered)),
      // Nobody took the second look this bee was due, so she is not ruled out.
      ("pass 1 unsure high, no pass 2", .unsure, .high, nil, .cantTell(.tooClustered)),
      // Not claims at all.
      ("pass 1 low, no pass 2", .queen, .low, nil, .notOnThisSide),
      ("pass 1 drone high, no pass 2", .drone, .high, nil, .notOnThisSide),
      ("pass 1 drone, pass 2 cannot tell", .drone, .high, verify(.cannotTell, .high), .notOnThisSide),
    ]
    for row in rows {
      let result = Evidence.assess([scan([candidate(row.kind, row.pass1, row.pass2, at: p)])])
      XCTAssertEqual(result.verdict, row.expected, row.name)
      // "Possible queen" triggers an automatic rescan; nothing else does.
      XCTAssertEqual(result.rescan, row.expected.wantsRescan, row.name)
      // The candidate is handed back for drawing exactly when it is behind the verdict.
      XCTAssertEqual(result.candidate != nil, row.expected.level > 0, row.name)
    }
  }

  func testNoCandidatesOnAGoodPhotoIsNotOnThisSide() {
    let result = Evidence.assess([scan()])
    XCTAssertEqual(result.verdict, .notOnThisSide)
    XCTAssertFalse(result.rescan)
    XCTAssertNil(result.candidate)
  }

  /// Choice: with no scans there is nothing to say; the function stays total.
  func testEmptyHistory() {
    let result = Evidence.assess([])
    XCTAssertEqual(result.verdict, .cantTell(.requestFailed))
    XCTAssertFalse(result.rescan)
    XCTAssertFalse(result.honeyFrameHint)
  }

  func testVerdictMatchesAssess() {
    let history = [scan([candidate(.queen, .medium, verify(.queen, .high), at: lowerRight)])]
    XCTAssertEqual(Evidence.verdict(for: history), Evidence.assess(history).verdict)
    XCTAssertEqual(Evidence.verdict(for: history), .queenLikely(lowerRight))
  }

  // MARK: - Two scans agree

  /// Spec: two scans within 20 seconds with candidates in the same grid cell
  /// or adjacent cells promote one level.
  func testPromotion() {
    let window = Tuning.promotionWindow
    let weak = verify(.queen, .low)
    let possible = verify(.queen, .medium)
    let likely = verify(.queen, .high)
    let rows: [(
      name: String, first: VerifyResult, firstAt: GridPosition, gap: TimeInterval,
      second: VerifyResult, secondAt: GridPosition, expected: Verdict
    )] = [
      ("possible + possible, same cell", possible, centre, 6, possible, centre, .queenLikely(centre)),
      ("possible + possible, side by side", possible, upperCentre, 6, possible, upperRight, .queenLikely(upperRight)),
      ("possible + possible, diagonal", possible, upperLeft, 6, possible, centre, .queenLikely(centre)),
      ("possible + possible, two cells apart", possible, upperLeft, 6, possible, upperRight,
        .possibleQueen(upperRight, marked: false)),
      ("possible + possible, opposite corners", possible, upperLeft, 6, possible, lowerRight,
        .possibleQueen(lowerRight, marked: false)),
      ("exactly at the window", possible, centre, window, possible, centre, .queenLikely(centre)),
      ("just past the window", possible, centre, window + 0.5, possible, centre, .possibleQueen(centre, marked: false)),
      ("weak + weak", weak, centre, 6, weak, centre, .possibleQueen(centre, marked: false)),
      ("weak then possible", weak, centre, 6, possible, centre, .queenLikely(centre)),
      ("possible then weak", possible, centre, 6, weak, centre, .possibleQueen(centre, marked: false)),
      ("weak + weak, too late", weak, centre, window + 1, weak, centre, .cantTell(.tooClustered)),
      ("likely stays likely", possible, centre, 6, likely, centre, .queenLikely(centre)),
      ("likely + likely is still only likely", likely, centre, 6, likely, centre, .queenLikely(centre)),
    ]
    for row in rows {
      let history = [
        scan(at: 100, [candidate(.queen, .medium, row.first, at: row.firstAt)]),
        scan(at: 100 + row.gap, [candidate(.queen, .medium, row.second, at: row.secondAt)]),
      ]
      XCTAssertEqual(Evidence.verdict(for: history), row.expected, row.name)
    }
  }

  /// The position spoken is where she is in the newest photo, because she walks.
  func testPromotionUsesTheNewestPosition() {
    let history = [
      scan(at: 0, [candidate(.queen, .medium, verify(.queen, .medium), at: upperLeft)]),
      scan(at: 8, [candidate(.queen, .medium, verify(.queen, .medium), at: upperCentre)]),
    ]
    let result = Evidence.assess(history)
    XCTAssertEqual(result.verdict, .queenLikely(upperCentre))
    XCTAssertEqual(result.candidate?.position, upperCentre)
    XCTAssertFalse(result.rescan)
  }

  /// Promotion is one level, however many scans agree.
  func testPromotionIsOneLevelOnly() {
    let weak = [candidate(.queen, .medium, verify(.queen, .low), at: centre)]
    let history = [scan(at: 0, weak), scan(at: 5, weak), scan(at: 10, weak), scan(at: 15, weak)]
    XCTAssertEqual(Evidence.verdict(for: history), .possibleQueen(centre, marked: false))
  }

  /// A scan with no claim does not promote anything, and neither does one
  /// whose only candidate pass 2 called a worker.
  func testPromotionNeedsAClaimInTheEarlierScan() {
    let possible = [candidate(.queen, .medium, verify(.queen, .medium), at: centre)]
    let rejected = [candidate(.queen, .high, verify(.worker, .high), at: centre)]
    for earlier in [[], rejected] {
      let history = [scan(at: 0, earlier), scan(at: 5, possible)]
      XCTAssertEqual(Evidence.verdict(for: history), .possibleQueen(centre, marked: false))
    }
  }

  /// Any earlier scan inside the window counts, not just the previous one.
  func testPromotionLooksAtEveryScanInTheWindow() {
    let possible = [candidate(.queen, .medium, verify(.queen, .medium), at: centre)]
    let history = [scan(at: 0, possible), scan(at: 6), scan(at: 12, possible)]
    XCTAssertEqual(Evidence.verdict(for: history), .queenLikely(centre))
  }

  // MARK: - More than one queen

  /// Spec: more than one "queen" in a scan: keep the highest confidence and
  /// say "possible" at most.
  func testMoreThanOneQueen() {
    let high = verify(.queen, .high)
    let medium = verify(.queen, .medium)
    let low = verify(.queen, .low)
    let rows: [(name: String, candidates: [ScanCandidate], expected: Verdict)] = [
      ("two high: first kept, possible at most",
        [candidate(.queen, .high, high, at: upperLeft), candidate(.queen, .high, high, at: lowerRight)],
        .possibleQueen(upperLeft, marked: false)),
      ("medium then high: the high one is kept",
        [candidate(.queen, .high, medium, at: upperLeft), candidate(.queen, .medium, high, at: lowerRight)],
        .possibleQueen(lowerRight, marked: false)),
      // A claim too weak to be spoken is not a second queen (see the test below).
      ("high and low: the low one is not a second queen",
        [candidate(.queen, .medium, low, at: upperLeft), candidate(.queen, .medium, high, at: lowerRight)],
        .queenLikely(lowerRight)),
      ("two medium: tie broken by pass 1 confidence",
        [candidate(.queen, .medium, medium, at: upperLeft), candidate(.queen, .high, medium, at: lowerRight)],
        .possibleQueen(lowerRight, marked: false)),
      ("high plus a worker: only one queen, so likely",
        [candidate(.queen, .high, verify(.worker, .high), at: upperLeft), candidate(.queen, .medium, high, at: lowerRight)],
        .queenLikely(lowerRight)),
      ("high plus a drone candidate: only one queen, so likely",
        [candidate(.drone, .high, verify(.drone, .high), at: upperLeft), candidate(.queen, .medium, high, at: lowerRight)],
        .queenLikely(lowerRight)),
      ("high plus an unverified low: only one queen, so likely",
        [candidate(.queen, .low, nil, at: upperLeft), candidate(.queen, .medium, high, at: lowerRight)],
        .queenLikely(lowerRight)),
      ("three queens",
        [candidate(.queen, .high, medium, at: upperLeft), candidate(.queen, .high, high, at: centre),
          candidate(.queen, .high, high, at: lowerRight)],
        .possibleQueen(centre, marked: false)),
    ]
    for row in rows {
      let result = Evidence.assess([scan(row.candidates)])
      XCTAssertEqual(result.verdict, row.expected, row.name)
      XCTAssertEqual(result.candidate?.position, row.expected.position, row.name)
    }
  }

  /// Spec: more than one "queen" caps the verdict at possible. Choice: only
  /// claims that would be spoken count. Pass 1 is told to point at doubtful
  /// bees freely, so a pass 1 "queen, medium" that pass 2 could not judge, or
  /// that was fifth in line and never sent to pass 2, must not take a clear
  /// pass 2 "queen, high" down to "possible".
  func testWeakClaimsDoNotCountAsASecondQueen() {
    let high = candidate(.queen, .medium, verify(.queen, .high), at: lowerRight)
    let rows: [(name: String, other: ScanCandidate)] = [
      ("pass 1 medium, pass 2 cannot tell", candidate(.queen, .medium, verify(.cannotTell, .low), at: upperLeft)),
      ("pass 1 medium, never sent to pass 2", candidate(.queen, .medium, nil, at: upperLeft)),
      ("pass 2 queen low", candidate(.queen, .high, verify(.queen, .low), at: upperLeft)),
    ]
    for row in rows {
      XCTAssertNotNil(Evidence.claim(of: row.other), row.name)
      for candidates in [[high, row.other], [row.other, high]] {
        let result = Evidence.assess([scan(candidates)])
        XCTAssertEqual(result.verdict, .queenLikely(lowerRight), row.name)
        XCTAssertFalse(result.rescan, row.name)
      }
    }
    // A second claim that would itself be spoken still caps it.
    let possible = candidate(.queen, .high, verify(.cannotTell, .low), at: upperLeft)
    XCTAssertEqual(Evidence.verdict(for: [scan([high, possible])]), .possibleQueen(lowerRight, marked: false))
    // Weak claims alone stay unspoken, and can still be promoted by a second scan.
    let weak = candidate(.queen, .medium, nil, at: upperLeft)
    XCTAssertEqual(Evidence.verdict(for: [scan([weak, weak])]), .cantTell(.tooClustered))
    XCTAssertEqual(
      Evidence.verdict(for: [scan(at: 0, [weak]), scan(at: 6, [weak])]), .possibleQueen(upperLeft, marked: false))
  }

  /// "Possible at most" survives a second scan that agrees: agreement does not
  /// say which of the two bees is the queen.
  func testMoreThanOneQueenIsNotPromotedPastPossible() {
    let two = [
      candidate(.queen, .high, verify(.queen, .high), at: upperLeft),
      candidate(.queen, .high, verify(.queen, .high), at: upperCentre),
    ]
    let history = [scan(at: 0, two), scan(at: 6, two)]
    let result = Evidence.assess(history)
    XCTAssertEqual(result.verdict, .possibleQueen(upperLeft, marked: false))
    XCTAssertTrue(result.rescan)
  }

  /// A later scan with a single queen is judged by itself, and the earlier
  /// crowded scan still counts as agreement.
  func testOneQueenAfterACrowdedScanCanBeLikely() {
    let two = [
      candidate(.queen, .high, verify(.queen, .medium), at: upperLeft),
      candidate(.queen, .high, verify(.queen, .medium), at: lowerRight),
    ]
    let one = [candidate(.queen, .high, verify(.queen, .medium), at: upperCentre)]
    XCTAssertEqual(Evidence.verdict(for: [scan(at: 0, two), scan(at: 6, one)]), .queenLikely(upperCentre))
  }

  // MARK: - Dot

  /// Spec: dot confirmed is Marked queen. Without Claude it is "Possible
  /// marked queen". The other rows are this package's reading of "confirmed".
  func testDot() {
    let p = lowerLeft
    let rows: [(name: String, result: VerifyResult?, expected: Verdict)] = [
      ("mark seen on a queen", verify(.queen, .high, mark: true), .markedQueen(p)),
      ("mark seen on a queen, low confidence", verify(.queen, .low, mark: true), .markedQueen(p)),
      ("mark seen, bee unclear", verify(.cannotTell, .medium, mark: true), .markedQueen(p)),
      ("Claude not reached", nil, .possibleQueen(p, marked: true)),
      ("mark seen but called a worker", verify(.worker, .high, mark: true), .possibleQueen(p, marked: true)),
      ("mark seen but called a drone", verify(.drone, .medium, mark: true), .possibleQueen(p, marked: true)),
      ("no mark seen", verify(.worker, .high), .notOnThisSide),
      ("no mark seen on a queen-shaped bee", verify(.queen, .high), .notOnThisSide),
      ("mark on something that is not a bee", verify(.notABee, .high, mark: true), .notOnThisSide),
    ]
    for row in rows {
      let result = Evidence.assess([scan(dot: dot(row.result, at: p))])
      XCTAssertEqual(result.verdict, row.expected, row.name)
      XCTAssertEqual(result.rescan, row.expected.wantsRescan, row.name)
      XCTAssertNil(result.candidate, row.name)
      // The pipeline's "is the fast answer enough" test agrees with the verdict.
      XCTAssertEqual(Evidence.dotConfirmed(dot(row.result, at: p)), row.expected == .markedQueen(p), row.name)
    }
  }

  /// Spec: dot confirmed is Marked queen, regardless of the rest.
  func testConfirmedDotWinsRegardlessOfTheRest() {
    let confirmed = dot(verify(.queen, .high, mark: true), at: lowerLeft)
    let twoQueens = [
      candidate(.queen, .high, verify(.queen, .high), at: upperLeft),
      candidate(.queen, .high, verify(.queen, .high), at: upperRight),
    ]
    let rows: [(name: String, history: [ScanResult])] = [
      ("with a likely candidate elsewhere",
        [scan([candidate(.queen, .high, verify(.queen, .high), at: upperRight)], dot: confirmed)]),
      ("with two queen candidates", [scan(twoQueens, dot: confirmed)]),
      ("with a bad view", [scan(dot: confirmed, view: .tooBlurry)]),
      ("with a failed request", [scan(dot: confirmed, failure: .truncated)]),
      ("with a honey frame", [scan(dot: confirmed, comb: .honey)]),
      ("confirmed in an earlier scan, nothing in the newest", [scan(at: 0, dot: confirmed), scan(at: 8)]),
      ("confirmed a while ago on this side",
        [scan(at: 0, dot: confirmed), scan(at: Tuning.markMemoryTime, view: .tooFar)]),
      ("confirmed earlier, candidate now",
        [scan(at: 0, dot: confirmed), scan(at: 8, [candidate(.queen, .high, verify(.queen, .high), at: upperRight)])]),
    ]
    for row in rows {
      let result = Evidence.assess(row.history)
      XCTAssertEqual(result.verdict, .markedQueen(lowerLeft), row.name)
      XCTAssertFalse(result.rescan, row.name)
      XCTAssertFalse(result.honeyFrameHint, row.name)
    }
  }

  /// Choice: a confirmed mark is remembered for `Tuning.markMemoryTime` after
  /// the scan that saw it ended. After that its position is stale (she walks,
  /// and the frame may have been turned), so the newest scan speaks for itself.
  func testConfirmedDotIsForgottenAfterAWhile() {
    let confirmed = dot(verify(.queen, .high, mark: true), at: lowerLeft)
    let late = Tuning.markMemoryTime + 1
    XCTAssertEqual(Evidence.verdict(for: [scan(at: 0, dot: confirmed), scan(at: late)]), .notOnThisSide)
    XCTAssertEqual(
      Evidence.verdict(for: [scan(at: 0, dot: confirmed), scan(at: late, view: .tooFar)]), .cantTell(.tooFar))
    // The time runs from the end of the earlier scan, when that is recorded.
    XCTAssertEqual(
      Evidence.verdict(for: [scan(at: 0, dot: confirmed, finished: 10), scan(at: late)]), .markedQueen(lowerLeft))
    // The newest scan's own mark never expires.
    XCTAssertEqual(Evidence.verdict(for: [scan(at: 0), scan(at: 5000, dot: confirmed)]), .markedQueen(lowerLeft))
  }

  /// Spec: with no signal a dot is announced unconfirmed. Only then: when the
  /// confirmation failed for any other reason, the wearer hears that reason,
  /// not a queen claim built on an unchecked blob.
  func testUnansweredDotIsOnlyAClaimWithNoSignal() {
    let p = upperRight
    let rows: [(failure: ClaudeFailure?, expected: Verdict)] = [
      (.noConnection, .possibleQueen(p, marked: true)),
      (nil, .possibleQueen(p, marked: true)),
      (.badKey, .cantTell(.badKey)),
      (.refused, .cantTell(.requestFailed)),
      (.http(status: 400, message: "bad request"), .cantTell(.requestFailed)),
      (.rateLimited(retryAfter: 20), .cantTell(.apiBusy)),
      (.timedOut, .cantTell(.tooSlow)),
      (.http(status: 402, message: "no credit"), .cantTell(.noCredit)),
      (.unreadable("not JSON"), .cantTell(.requestFailed)),
      (.truncated, .cantTell(.requestFailed)),
    ]
    for row in rows {
      let result = Evidence.assess([scan(dot: dot(nil, at: p), failure: row.failure)])
      XCTAssertEqual(result.verdict, row.expected, "\(String(describing: row.failure))")
      XCTAssertEqual(result.rescan, row.expected.wantsRescan, "\(String(describing: row.failure))")
    }
    // A candidate the full search then found is still reported.
    let found = candidate(.queen, .medium, verify(.queen, .high), at: lowerLeft)
    XCTAssertEqual(
      Evidence.verdict(for: [scan([found], dot: dot(nil, at: p), failure: .refused)]), .queenLikely(lowerLeft))
    // And an earlier scan's unchecked blob does not hold a later empty photo at "possible".
    XCTAssertEqual(
      Evidence.verdict(for: [scan(at: 0, dot: dot(nil, at: p), failure: .badKey), scan(at: 6)]), .notOnThisSide)
  }

  /// A stream frame standing in for a photo is searched for a dot only. With
  /// no dot the reason is the missing photo.
  func testDotOnlyScanNeverSaysNoQueenSeen() {
    XCTAssertEqual(Evidence.verdict(for: [scan(dotOnly: true)]), .cantTell(.noPhoto))
    XCTAssertEqual(Evidence.verdict(for: [scan(view: .tooFar, dotOnly: true)]), .cantTell(.noPhoto))
    // Claude turned the dot down: still not searched.
    XCTAssertEqual(
      Evidence.verdict(for: [scan(dot: dot(verify(.worker, .high)), dotOnly: true)]), .cantTell(.noPhoto))
    // A confirmed dot, or an unconfirmed one with no signal, is still reported.
    XCTAssertEqual(
      Evidence.verdict(for: [scan(dot: dot(verify(.queen, .high, mark: true)), dotOnly: true)]),
      .markedQueen(lowerLeft))
    XCTAssertEqual(
      Evidence.verdict(for: [scan(dot: dot(nil), failure: .noConnection, dotOnly: true)]),
      .possibleQueen(lowerLeft, marked: true))
    // A request failure is reported ahead of it.
    XCTAssertEqual(Evidence.verdict(for: [scan(failure: .badKey, dotOnly: true)]), .cantTell(.badKey))
  }

  /// The promotion window runs from the end of the earlier scan to the capture
  /// of the later one. A full search takes about 12 s and the rescan's photo
  /// several more, so measured start to start an honest rescan would miss it.
  func testPromotionWindowRunsFromTheEndOfTheEarlierScan() {
    let possible = [candidate(.queen, .high, verify(.queen, .medium), at: centre)]
    let window = Tuning.promotionWindow
    // Captured at 0, analysed for 12 s; the rescan is captured 18 s after that.
    let slow = [scan(at: 0, possible, finished: 12), scan(at: 30, possible)]
    XCTAssertGreaterThan(30, window)
    XCTAssertEqual(Evidence.verdict(for: slow), .queenLikely(centre))
    // Just inside and just outside, measured from the end.
    XCTAssertEqual(
      Evidence.verdict(for: [scan(at: 0, possible, finished: 12), scan(at: 12 + window, possible)]),
      .queenLikely(centre))
    XCTAssertEqual(
      Evidence.verdict(for: [scan(at: 0, possible, finished: 12), scan(at: 12 + window + 1, possible)]),
      .possibleQueen(centre, marked: false))
    // Without a recorded end the capture time is used.
    XCTAssertEqual(
      Evidence.verdict(for: [scan(at: 0, possible), scan(at: window + 1, possible)]),
      .possibleQueen(centre, marked: false))
  }

  /// When the dot is confirmed in several scans the newest position is spoken.
  func testNewestConfirmedDotGivesThePosition() {
    let history = [
      scan(at: 0, dot: dot(verify(.queen, .high, mark: true), at: lowerLeft)),
      scan(at: 8, dot: dot(verify(.queen, .high, mark: true), at: centre)),
    ]
    XCTAssertEqual(Evidence.verdict(for: history), .markedQueen(centre))
  }

  /// Pass 2 also reports paint marks. A mark it sees on a candidate counts
  /// the same as a confirmed dot, and beats the more-than-one rule.
  func testMarkSeenInPassTwo() {
    let marked = candidate(.queen, .medium, verify(.queen, .medium, mark: true), at: upperRight)
    let other = candidate(.queen, .high, verify(.queen, .high), at: lowerLeft)
    let result = Evidence.assess([scan([other, marked])])
    XCTAssertEqual(result.verdict, .markedQueen(upperRight))
    XCTAssertEqual(result.candidate, marked)

    // A mark on a bee pass 2 calls a worker is only a possibility.
    let odd = candidate(.queen, .medium, verify(.worker, .high, mark: true), at: upperRight)
    XCTAssertEqual(Evidence.verdict(for: [scan([odd])]), .possibleQueen(upperRight, marked: true))
  }

  /// An unconfirmed dot never becomes "Marked queen" by repetition: that
  /// needs Claude. Two sightings in the same place promote it one level only.
  func testUnconfirmedDotIsNeverMarkedQueen() {
    let offline = { (time: TimeInterval) in
      self.scan(at: time, dot: self.dot(nil, at: self.lowerLeft), failure: .noConnection)
    }
    XCTAssertEqual(Evidence.verdict(for: [offline(0)]), .possibleQueen(lowerLeft, marked: true))
    XCTAssertEqual(Evidence.verdict(for: [offline(0), offline(6)]), .queenLikely(lowerLeft))
    XCTAssertEqual(Evidence.verdict(for: [offline(0), offline(6), offline(12)]), .queenLikely(lowerLeft))
  }

  /// An unconfirmed dot and a candidate in one scan: the stronger is spoken,
  /// and the dot wins a tie.
  func testUnconfirmedDotAgainstCandidates() {
    let unconfirmed = dot(nil, at: lowerLeft)
    let likely = candidate(.queen, .high, verify(.queen, .high), at: upperRight)
    let possible = candidate(.queen, .high, verify(.queen, .medium), at: upperRight)
    XCTAssertEqual(Evidence.verdict(for: [scan([likely], dot: unconfirmed)]), .queenLikely(upperRight))
    XCTAssertEqual(Evidence.verdict(for: [scan([possible], dot: unconfirmed)]), .possibleQueen(lowerLeft, marked: true))
  }

  // MARK: - Can't tell

  /// The view Claude reports for the photo decides the reason.
  func testCantTellFromView() {
    let rows: [(view: ViewKind, expected: Verdict)] = [
      (.beesOnComb, .notOnThisSide),
      (.tooBlurry, .cantTell(.blurry)),
      (.tooFar, .cantTell(.tooFar)),
      (.notAHive, .cantTell(.notAHive)),
    ]
    XCTAssertEqual(Set(rows.map(\.view)), Set(ViewKind.allCases), "every view kind has a row")
    for row in rows {
      let result = Evidence.assess([scan(view: row.view)])
      XCTAssertEqual(result.verdict, row.expected, "\(row.view)")
      XCTAssertFalse(result.rescan, "\(row.view)")
    }
  }

  /// A failed request means the photo was not searched, so the app never says
  /// "no queen seen" for it.
  func testCantTellFromFailure() {
    let rows: [(failure: ClaudeFailure, expected: CantTellReason)] = [
      (.noConnection, .noSignal),
      (.badKey, .badKey),
      // The API's limit, which is not the app's own hourly one.
      (.rateLimited(retryAfter: 30), .apiBusy),
      (.rateLimited(retryAfter: nil), .apiBusy),
      (.timedOut, .tooSlow),
      (.http(status: 402, message: "no credit"), .noCredit),
      (.http(status: 0, message: "TLS"), .requestFailed),
      (.http(status: 500, message: "server error"), .apiBusy),
      (.refused, .requestFailed),
      (.truncated, .requestFailed),
      (.unreadable("not JSON"), .requestFailed),
    ]
    for row in rows {
      XCTAssertEqual(Evidence.verdict(for: [scan(failure: row.failure)]), .cantTell(row.expected), "\(row.failure)")
      // The failure is reported ahead of a bad view.
      XCTAssertEqual(
        Evidence.verdict(for: [scan(view: .tooFar, failure: row.failure)]), .cantTell(row.expected), "\(row.failure)")
    }
  }

  /// A claim worth speaking is spoken even if the scan also failed part way
  /// or the view was poor: pass 2 looked at that bee and answered.
  func testAClaimBeatsCantTell() {
    let likely = [candidate(.queen, .high, verify(.queen, .high), at: centre)]
    XCTAssertEqual(Evidence.verdict(for: [scan(likely, view: .tooFar)]), .queenLikely(centre))
    XCTAssertEqual(Evidence.verdict(for: [scan(likely, failure: .truncated)]), .queenLikely(centre))
    // Pass 2 failed after pass 1 said "queen, high": possible, from pass 1 alone.
    let pass1Only = [candidate(.queen, .high, nil, at: centre)]
    XCTAssertEqual(
      Evidence.verdict(for: [scan(pass1Only, failure: .noConnection)]), .possibleQueen(centre, marked: false))
  }

  /// A weak claim does not hide a failure or a bad view.
  func testWeakClaimDoesNotHideTheReason() {
    let weak = [candidate(.queen, .medium, verify(.queen, .low), at: centre)]
    XCTAssertEqual(Evidence.verdict(for: [scan(weak, view: .tooBlurry)]), .cantTell(.blurry))
    XCTAssertEqual(Evidence.verdict(for: [scan(weak, failure: .refused)]), .cantTell(.requestFailed))
    XCTAssertEqual(Evidence.verdict(for: [scan(weak)]), .cantTell(.tooClustered))
  }

  // MARK: - Never a clean negative after a sighting

  /// Choice: "no queen seen" is withheld while a scan of this side inside the
  /// window saw a possible queen. It stays possible, where she was seen.
  func testEmptyScanAfterAPossibleStaysPossible() {
    let possible = [candidate(.queen, .high, verify(.queen, .medium), at: upperRight)]
    let likely = [candidate(.queen, .high, verify(.queen, .high), at: upperRight)]
    let weak = [candidate(.queen, .high, verify(.queen, .low), at: upperRight)]
    let late = Tuning.promotionWindow + 1
    let rows: [(name: String, history: [ScanResult], expected: Verdict)] = [
      ("possible then empty", [scan(at: 0, possible), scan(at: 6)], .possibleQueen(upperRight, marked: false)),
      ("likely then empty is only possible", [scan(at: 0, likely), scan(at: 6)], .possibleQueen(upperRight, marked: false)),
      ("possible then empty, too late", [scan(at: 0, possible), scan(at: late)], .notOnThisSide),
      ("weak then empty", [scan(at: 0, weak), scan(at: 6)], .notOnThisSide),
      ("possible then blurred: the reason is more use", [scan(at: 0, possible), scan(at: 6, view: .tooBlurry)],
        .cantTell(.blurry)),
      ("unconfirmed dot then empty", [scan(at: 0, dot: dot(nil, at: lowerLeft)), scan(at: 6)],
        .possibleQueen(lowerLeft, marked: true)),
    ]
    for row in rows {
      XCTAssertEqual(Evidence.verdict(for: row.history), row.expected, row.name)
    }
  }

  // MARK: - Rescan limit

  /// "Possible queen" asks for another photo, at most `Tuning.maxAutomaticRescans` times a side.
  func testRescanStopsAtTheLimit() {
    // Far enough apart, and in cells far enough apart, that nothing is promoted.
    let cells = [upperLeft, lowerRight]
    var history: [ScanResult] = []
    for n in 0...(Tuning.maxAutomaticRescans + 1) {
      let possible = [candidate(.queen, .high, verify(.queen, .medium), at: cells[n % 2])]
      history.append(scan(at: Double(n) * (Tuning.promotionWindow + 1), possible))
      let result = Evidence.assess(history)
      XCTAssertEqual(result.verdict, .possibleQueen(cells[n % 2], marked: false), "scan \(n)")
      XCTAssertEqual(result.rescan, n < Tuning.maxAutomaticRescans, "scan \(n)")
    }
  }

  // MARK: - Honey frame hint

  /// Spec: if the comb is capped honey or empty foundation the app adds the
  /// hint. Choice: with every verdict short of "likely", so not straight after
  /// the app has said where she is.
  func testHoneyFrameHint() {
    for comb in CombKind.allCases {
      let empty = Evidence.assess([scan(comb: comb)])
      XCTAssertEqual(empty.verdict, .notOnThisSide, "\(comb)")
      XCTAssertEqual(empty.honeyFrameHint, comb == .honey || comb == .empty, "\(comb)")

      let unclear = Evidence.assess([scan([candidate(.queen, .medium, verify(.queen, .low))], comb: comb)])
      XCTAssertEqual(unclear.honeyFrameHint, comb == .honey || comb == .empty, "\(comb)")

      let likely = Evidence.assess([scan([candidate(.queen, .high, verify(.queen, .high))], comb: comb)])
      XCTAssertFalse(likely.honeyFrameHint, "\(comb)")

      let possible = Evidence.assess([scan([candidate(.queen, .high, verify(.queen, .medium))], comb: comb)])
      XCTAssertEqual(possible.verdict, .possibleQueen(centre, marked: false), "\(comb)")
      XCTAssertEqual(possible.honeyFrameHint, comb == .honey || comb == .empty, "\(comb)")
    }
    // The newest scan's comb is the one that counts.
    XCTAssertTrue(Evidence.assess([scan(at: 0, comb: .brood), scan(at: 6, comb: .honey)]).honeyFrameHint)
    XCTAssertFalse(Evidence.assess([scan(at: 0, comb: .honey), scan(at: 6, comb: .brood)]).honeyFrameHint)
  }

  // MARK: - Properties

  /// Whatever the history, an unmarked queen is never reported above
  /// "likely", "marked" needs a mark Claude saw, and the function is pure.
  func testVerdictNeverOverclaims() {
    var generator = SeededGenerator(seed: 2026)
    let labels = VerifyLabel.allCases
    let confidences = Confidence.allCases
    let kinds = CandidateKind.allCases
    let cells = [upperLeft, upperCentre, upperRight, centre, lowerLeft, lowerRight]
    for _ in 0..<2000 {
      var history: [ScanResult] = []
      var time = 0.0
      var claudeSawAMark = false
      for _ in 0..<Int.random(in: 1...4, using: &generator) {
        time += Double.random(in: 1...30, using: &generator)
        var candidates: [ScanCandidate] = []
        for _ in 0..<Int.random(in: 0...3, using: &generator) {
          var answer: VerifyResult?
          if Bool.random(using: &generator) {
            answer = verify(
              labels.randomElement(using: &generator)!, confidences.randomElement(using: &generator)!,
              mark: Int.random(in: 0..<5, using: &generator) == 0)
          }
          claudeSawAMark = claudeSawAMark || (answer?.markVisible ?? false)
          candidates.append(
            candidate(
              kinds.randomElement(using: &generator)!, confidences.randomElement(using: &generator)!, answer,
              at: cells.randomElement(using: &generator)!))
        }
        var seen: DotConfirmation?
        if Int.random(in: 0..<4, using: &generator) == 0 {
          let answer: VerifyResult? =
            Bool.random(using: &generator)
            ? verify(labels.randomElement(using: &generator)!, .medium, mark: Bool.random(using: &generator)) : nil
          claudeSawAMark = claudeSawAMark || (answer?.markVisible ?? false)
          seen = dot(answer, at: cells.randomElement(using: &generator)!)
        }
        history.append(
          scan(
            at: time, candidates, dot: seen, view: ViewKind.allCases.randomElement(using: &generator)!,
            comb: CombKind.allCases.randomElement(using: &generator)!,
            failure: Int.random(in: 0..<6, using: &generator) == 0 ? .noConnection : nil))
      }

      let result = Evidence.assess(history)
      XCTAssertEqual(result, Evidence.assess(history), "same history, same answer")
      if case .markedQueen = result.verdict {
        XCTAssertTrue(claudeSawAMark, "marked queen without Claude seeing a mark")
      }
      if result.rescan {
        XCTAssertTrue(result.verdict.wantsRescan, "rescan only for possible queen")
      }
      if result.honeyFrameHint {
        XCTAssertLessThanOrEqual(result.verdict.level, 1, "no hint once a queen is reported as likely or marked")
      }
      if case .notOnThisSide = result.verdict {
        // A clean negative needs a completed search of a good photo.
        XCTAssertNil(history.last?.failure)
        XCTAssertEqual(history.last?.view, .beesOnComb)
      }
    }
  }
}
