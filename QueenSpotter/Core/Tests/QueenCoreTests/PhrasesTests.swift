import XCTest

@testable import QueenCore

/// One row per row of the spec's "Verdicts and what is spoken" table, every
/// grid cell, every coaching and status phrase, and the two wording promises.
final class PhrasesTests: XCTestCase {

  private func at(_ row: GridPosition.Row, _ column: GridPosition.Column, edge: Bool = false) -> GridPosition {
    GridPosition(row: row, column: column, nearEdge: edge)
  }

  private var everyPosition: [GridPosition] {
    GridPosition.Row.allCases.flatMap { row in
      GridPosition.Column.allCases.flatMap { column in
        [at(row, column), at(row, column, edge: true)]
      }
    }
  }

  private var everyVerdict: [Verdict] {
    var all: [Verdict] = [.notOnThisSide]
    all += CantTellReason.allCases.map { .cantTell($0) }
    for position in everyPosition {
      all += [
        .markedQueen(position), .queenLikely(position),
        .possibleQueen(position, marked: false), .possibleQueen(position, marked: true),
      ]
    }
    return all
  }

  // MARK: - The verdict table

  func testVerdictTable() {
    let rows: [(verdict: Verdict, spoken: String)] = [
      // The spec's own examples, where the grid can express them.
      (.markedQueen(at(.lower, .left)), "Marked queen. Lower left."),
      (.queenLikely(at(.upper, .right, edge: true)), "Queen, likely. Upper right, near the edge."),
      (.possibleQueen(at(.upper, .right), marked: false), "Possible queen, upper right. Move closer and hold still."),
      (.notOnThisSide, "No queen seen on this side."),
      // The spec's "Centre, slightly right" is finer than a 3 x 3 grid; these are the nearest cells.
      (.queenLikely(at(.middle, .centre)), "Queen, likely. Centre."),
      (.queenLikely(at(.middle, .right)), "Queen, likely. Centre right."),
      // Near the edge, in each sentence shape.
      (.markedQueen(at(.lower, .left, edge: true)), "Marked queen. Lower left, near the edge."),
      (.possibleQueen(at(.upper, .right, edge: true), marked: false),
        "Possible queen, upper right, near the edge. Move closer and hold still."),
      // The offline dot.
      (.possibleQueen(at(.lower, .centre), marked: true), "Possible marked queen, lower centre. Move closer and hold still."),
      // Can't tell: the reason, and what to change.
      (.cantTell(.blurry), "The photo was blurred. Hold still."),
      (.cantTell(.tooDark), "The photo was too dark. Turn toward the light."),
      (.cantTell(.tooBright), "The photo was too bright. Tilt the frame."),
      (.cantTell(.tooFar), "Too far to tell. Move closer."),
      (.cantTell(.tooClustered), "The bees are too clustered to tell. Move closer, or wait for them to spread out."),
      (.cantTell(.notAHive), "That doesn't look like a hive frame. Point at the comb."),
      (.cantTell(.noSignal), "No signal."),
      (.cantTell(.requestFailed), "I couldn't check that photo. Try again."),
      (.cantTell(.badKey), "The API key isn't working. Check it in Settings on the phone."),
      (.cantTell(.rateLimited), "Scan limit reached. Wait a few minutes."),
      (.cantTell(.budgetReached), "Budget reached. That photo was not searched."),
      (.cantTell(.apiBusy), "The service is busy. Try again in a minute."),
      (.cantTell(.noCredit), "The account is out of credit. Add some to carry on."),
      (.cantTell(.tooSlow), "The answer took too long. Try again."),
      (.cantTell(.noPhoto), "I couldn't take a photo."),
    ]
    for row in rows {
      XCTAssertEqual(Phrases.sentence(for: row.verdict), row.spoken)
    }
    let covered = Set(rows.compactMap { row -> CantTellReason? in
      if case .cantTell(let reason) = row.verdict { return reason }
      return nil
    })
    XCTAssertEqual(covered, Set(CantTellReason.allCases), "every can't-tell reason has a row")
  }

  // MARK: - Position

  func testEveryGridCell() {
    let rows: [(row: GridPosition.Row, column: GridPosition.Column, words: String)] = [
      (.upper, .left, "upper left"), (.upper, .centre, "upper centre"), (.upper, .right, "upper right"),
      (.middle, .left, "centre left"), (.middle, .centre, "centre"), (.middle, .right, "centre right"),
      (.lower, .left, "lower left"), (.lower, .centre, "lower centre"), (.lower, .right, "lower right"),
    ]
    XCTAssertEqual(rows.count, Tuning.gridSize * Tuning.gridSize)
    XCTAssertEqual(Set(rows.map(\.words)).count, rows.count, "each cell has its own words")
    for row in rows {
      XCTAssertEqual(Phrases.cell(at(row.row, row.column)), row.words)
      XCTAssertEqual(Phrases.place(at(row.row, row.column)), row.words)
      XCTAssertEqual(Phrases.place(at(row.row, row.column, edge: true)), row.words + ", near the edge")
      // The edge flag changes nothing but the added words.
      XCTAssertEqual(Phrases.cell(at(row.row, row.column, edge: true)), row.words)
    }
  }

  /// End to end with the contract's grid maths: a box in the photo to its words.
  func testPlaceFromABoxInThePhoto() {
    let photo = PixelSize(width: 3000, height: 4000)
    let edge = Tuning.edgeFraction
    let rows: [(x: Double, y: Double, words: String)] = [
      (0.5, 0.5, "centre"),
      (0.2, 0.2, "upper left"),
      (0.9, 0.8, "lower right"),
      (0.5, edge / 2, "upper centre, near the edge"),
      (1 - edge / 2, 0.5, "centre right, near the edge"),
      (edge / 2, 1 - edge / 2, "lower left, near the edge"),
      (edge * 1.5, edge * 1.5, "upper left"),
    ]
    for row in rows {
      let box = Box(centreX: row.x * 3000, centreY: row.y * 4000, width: 80, height: 40)
      XCTAssertEqual(Phrases.place(GridPosition(of: box, in: photo)), row.words, "\(row.x), \(row.y)")
    }
  }

  // MARK: - Honey frame hint

  func testHoneyFrameHint() {
    let hint = "This looks like a honey frame. She is more likely on brood."
    let rows: [(comb: CombKind, hint: String?)] = [
      (.honey, hint), (.empty, hint), (.brood, nil), (.pollen, nil), (.mixed, nil), (.unclear, nil),
    ]
    XCTAssertEqual(Set(rows.map(\.comb)), Set(CombKind.allCases), "every comb kind has a row")
    for row in rows {
      XCTAssertEqual(Phrases.honeyFrameHint(for: row.comb), row.hint, "\(row.comb)")
    }
  }

  func testAssessmentSentence() {
    XCTAssertEqual(
      Phrases.sentence(for: Assessment(verdict: .notOnThisSide, honeyFrameHint: true)),
      "No queen seen on this side. This looks like a honey frame. She is more likely on brood.")
    XCTAssertEqual(
      Phrases.sentence(for: Assessment(verdict: .notOnThisSide, honeyFrameHint: false)),
      "No queen seen on this side.")
    XCTAssertEqual(
      Phrases.sentence(for: Assessment(verdict: .cantTell(.tooFar), honeyFrameHint: true)),
      "Too far to tell. Move closer. This looks like a honey frame. She is more likely on brood.")
    XCTAssertEqual(
      Phrases.sentence(for: Assessment(verdict: .markedQueen(at(.lower, .left)), rescan: false)),
      "Marked queen. Lower left.")
  }

  // MARK: - Coaching

  func testCoaching() {
    let rows: [(reason: GateReason, spoken: String)] = [
      (.comb, "I can't see comb"),
      (.sharp, "Hold still"),
      (.steady, "Hold still"),
      (.close, "Move closer"),
      (.dark, "Too dark"),
      (.bright, "Too bright, tilt the frame"),
    ]
    XCTAssertEqual(Set(rows.map(\.reason)), Set(GateReason.allCases), "every gate reason has a row")
    for row in rows {
      XCTAssertEqual(Phrases.coaching(for: row.reason), row.spoken)
    }
  }

  func testCoachingForAGateState() {
    XCTAssertNil(Phrases.coaching(for: GateState.open))
    // The first failure is the one spoken.
    XCTAssertEqual(Phrases.coaching(for: GateState(failures: [.dark, .sharp, .close])), "Too dark")
    XCTAssertEqual(Phrases.coaching(for: GateState(failures: [.close])), "Move closer")
  }

  // MARK: - Status

  func testStatus() {
    let rows: [(status: SpokenStatus, spoken: String)] = [
      (.noSignal, "No signal"),
      (.scanDropped, "Still no signal. That scan was dropped"),
      (.streamStopped, "No comb seen for 3 minutes. Streaming stopped"),
      (.glassesHot, "The glasses are too hot. Streaming stopped"),
      (.batteryLow, "Glasses battery low"),
      (.scanLimitReached, "Scan limit reached for this hour"),
      (.noPhoto, "I couldn't take a photo"),
      (.gettingPhoto, "Getting the photo"),
      (.budgetNearlyUsed, "Eighty percent of the budget used"),
      (.budgetMarkedOnly, "Budget reached. Marked queens only"),
      (.budgetStopped, "Budget reached. Scanning stopped"),
      (.waitingForNewFrame, "Same answer 3 times. Waiting for a new frame"),
      (.watching, "Watching for comb"),
      (.stoppedByProblem, "Streaming stopped. Check the phone"),
      (.photoNotSaved, "That photo could not be saved"),
      (.noKey, "No API key. Photos will not be searched"),
      (.phoneBatteryLow, "Phone battery low"),
      (.storageLow, "The phone is nearly full. Photos may not be saved"),
      (.testAnnouncement, "Queen Spotter test. Queen, likely. Upper right, near the edge."),
    ]
    XCTAssertEqual(Set(rows.map(\.status)), Set(SpokenStatus.allCases), "every status has a row")
    for row in rows {
      XCTAssertEqual(Phrases.status(row.status), row.spoken)
    }
  }

  func testSessionSummary() {
    XCTAssertEqual(Phrases.sessionSummary(scans: 0, dollars: 0), "No scans")
    XCTAssertEqual(Phrases.sessionSummary(scans: 1, dollars: 0.04), "1 scan, $0.04")
    XCTAssertEqual(Phrases.sessionSummary(scans: 12, dollars: 1.2), "12 scans, $1.20")
  }

  func testDurationWords() {
    XCTAssertEqual(Phrases.duration(Tuning.gateClosedStreamStopTime), "3 minutes")
    XCTAssertEqual(Phrases.duration(60), "1 minute")
    XCTAssertEqual(Phrases.duration(45), "45 seconds")
    XCTAssertEqual(Phrases.duration(90), "90 seconds")
    XCTAssertEqual(Phrases.duration(1), "1 second")
  }

  // MARK: - The two promises

  /// Wording never goes beyond "likely" for an unmarked queen.
  func testUnmarkedQueenIsNeverMoreThanLikely() {
    let tooStrong = [
      "found", "definitely", "certain", "sure", "confirmed", "there she is", "queen spotted", "this is the queen",
      "i see the queen", "queen at", "queen is",
    ]
    for verdict in everyVerdict {
      let spoken = Phrases.sentence(for: verdict)
      let lower = spoken.lowercased()
      for phrase in tooStrong {
        XCTAssertFalse(lower.contains(phrase), "\"\(spoken)\" contains \"\(phrase)\"")
      }
      switch verdict {
      case .queenLikely:
        XCTAssertTrue(spoken.hasPrefix("Queen, likely. "), spoken)
        XCTAssertFalse(lower.contains("marked"), spoken)
      case .possibleQueen(_, let marked):
        XCTAssertTrue(spoken.hasPrefix(marked ? "Possible marked queen, " : "Possible queen, "), spoken)
        XCTAssertTrue(spoken.hasSuffix(" Move closer and hold still."), spoken)
      case .markedQueen:
        // Only a confirmed dot may be stated flatly.
        XCTAssertTrue(spoken.hasPrefix("Marked queen. "), spoken)
      case .notOnThisSide, .cantTell:
        // No verdict without a position mentions a queen being anywhere.
        XCTAssertFalse(lower.contains("likely") || lower.contains("possible"), spoken)
      }
      // Every unmarked mention of a queen is hedged in the same sentence.
      if lower.contains("queen"), verdict.level == 1 || verdict.level == 2 {
        XCTAssertTrue(lower.contains("likely") || lower.contains("possible"), spoken)
      }
    }
  }

  /// "Not on this side" is never stated as absence, and nothing else states it either.
  func testAbsenceIsNeverStated() {
    let absence = [
      "there is no queen", "there's no queen", "no queen here", "no queen on", "no queen in", "queenless",
      "not here", "isn't here", "is not here", "not on this", "not present", "not in this", "no queen.",
      "she is not", "she isn't", "missing", "gone",
    ]
    var everything = everyVerdict.map { Phrases.sentence(for: $0) }
    everything += everyVerdict.map { Phrases.sentence(for: Assessment(verdict: $0, honeyFrameHint: true)) }
    everything += GateReason.allCases.map { Phrases.coaching(for: $0) }
    everything += SpokenStatus.allCases.map { Phrases.status($0) }
    everything.append(Phrases.sentence(for: Assessment(verdict: .notOnThisSide, sharpPartOnly: true)))
    for spoken in everything {
      let lower = spoken.lowercased()
      for phrase in absence {
        XCTAssertFalse(lower.contains(phrase), "\"\(spoken)\" contains \"\(phrase)\"")
      }
      // The only sentences that say "no queen" say she was not seen, on this
      // side or on the part of it that could be searched.
      if lower.contains("no queen") {
        XCTAssertTrue(
          spoken.hasPrefix("No queen seen on this side.")
            || spoken.hasPrefix("No queen seen in the sharp part of this side."), spoken)
      }
    }
    XCTAssertEqual(Phrases.sentence(for: .notOnThisSide), "No queen seen on this side.")
  }

  /// Nothing spoken is empty, and every verdict sentence ends as a sentence.
  func testEverySentenceIsWellFormed() {
    for verdict in everyVerdict {
      let spoken = Phrases.sentence(for: verdict)
      XCTAssertFalse(spoken.isEmpty)
      XCTAssertTrue(spoken.hasSuffix("."), spoken)
      XCTAssertEqual(spoken.first?.isUppercase, true, spoken)
      XCTAssertFalse(spoken.contains("  ") || spoken.contains(" ."), spoken)
    }
    // Distinct can't-tell reasons are told apart by ear.
    let reasons = CantTellReason.allCases.map { Phrases.sentence(for: $0) }
    XCTAssertEqual(Set(reasons).count, reasons.count)
  }
}
