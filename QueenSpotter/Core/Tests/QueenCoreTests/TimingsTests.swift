import XCTest

@testable import QueenCore

final class TimingsTests: XCTestCase {

  private var fullSearch: ScanTimings {
    ScanTimings(
      photoArrived: 1.5, photoBytes: 2_400_000, checked: 1.6, tilesReady: 1.9, pass1Done: 9.1, pass2Done: 11.0,
      verdictReady: 11.0,
      requests: [
        RequestTiming(pass: .locate, tile: 1, sent: 1.9, finished: 5.0, status: 200),
        RequestTiming(pass: .locate, tile: 2, sent: 1.9, finished: 9.1, status: 200),
        RequestTiming(pass: .verify, sent: 9.1, finished: 11.0, status: 200),
      ])
  }

  func testStepsRunFromOneStageToTheNextAndAddUp() {
    let steps = fullSearch.steps
    XCTAssertEqual(
      steps.map(\.name),
      ["Getting the photo", "Checking the photo", "Cutting tiles", "Searching the tiles", "Second look", "Deciding"])
    XCTAssertEqual(steps.reduce(0) { $0 + $1.seconds }, 11.0, accuracy: 1e-9)
    XCTAssertEqual(steps[3].seconds, 7.2, accuracy: 1e-9)
  }

  func testSlowestStepNamesTheSlowTile() {
    XCTAssertEqual(fullSearch.slowestStep, "Slowest step: waiting for tile 2, 7.2 s.")
  }

  func testSlowestStepWhenThePhotoIsTheSlowPart() {
    var timings = fullSearch
    timings.photoArrived = 30
    timings.checked = 30.1
    timings.tilesReady = 30.4
    timings.pass1Done = 37.6
    timings.pass2Done = 39.5
    timings.verdictReady = 39.5
    XCTAssertEqual(timings.slowestStep, "Slowest step: getting the photo, 30.0 s.")
  }

  func testDotPathAndEmptyTimings() {
    let dot = ScanTimings(
      photoArrived: 1.2, checked: 1.3, dotDone: 3.1, verdictReady: 3.1,
      requests: [RequestTiming(pass: .confirmDot, sent: 1.3, finished: 3.1, status: 200)])
    XCTAssertEqual(dot.steps.map(\.name), ["Getting the photo", "Checking the photo", "Paint dot check", "Deciding"])
    XCTAssertEqual(dot.slowestStep, "Slowest step: waiting for the paint dot check, 1.8 s.")
    XCTAssertNil(ScanTimings().slowestStep)
  }

  func testMedianAndTargetLine() {
    XCTAssertNil(Timings.median([]))
    XCTAssertEqual(Timings.median([4]), 4)
    XCTAssertEqual(Timings.median([9, 1, 5]), 5)
    XCTAssertEqual(Timings.median([10, 2, 4, 8]), 6)
    XCTAssertEqual(
      Timings.line("Full search", seconds: [12.1, 9.0, 10.4], target: Tuning.fullSearchTarget),
      "Full search: median 10.4 s (target 12).")
    XCTAssertNil(Timings.line("Marked", seconds: [], target: Tuning.fastAnswerTarget))
  }

  func testTimingsSurviveCoding() throws {
    let decoded = try JSONDecoder().decode(ScanTimings.self, from: JSONEncoder().encode(fullSearch))
    XCTAssertEqual(decoded, fullSearch)
  }
}
