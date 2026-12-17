import XCTest

@testable import QueenCore

/// The spending rules: what the totals mean, month by month, and the price
/// guessed for a search before it is sent.
final class BudgetTests: XCTestCase {
  private let limits = BudgetLimits(sessionDollars: 3, monthDollars: 20)

  private var utc: Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    return calendar
  }

  private func date(_ text: String) -> Date {
    ISO8601DateFormatter().date(from: text)!
  }

  func testLevelsAgainstTheSessionLimit() {
    func level(_ session: Double) -> BudgetLevel { Budget.level(limits: limits, session: session, month: session) }
    XCTAssertEqual(level(0), .ok)
    // Either side of 80, 100 and 120 percent of 3 dollars.
    XCTAssertEqual(level(2.35), .ok)
    XCTAssertEqual(level(2.45), .warned)
    XCTAssertEqual(level(2.95), .warned)
    XCTAssertEqual(level(3.00), .dotsOnly)
    XCTAssertEqual(level(3.55), .dotsOnly)
    XCTAssertEqual(level(3.65), .stopped)
  }

  func testTheTighterLimitDecides() {
    // A fresh session late in a month that is nearly spent.
    XCTAssertEqual(Budget.level(limits: limits, session: 0.1, month: 16.5), .warned)
    XCTAssertEqual(Budget.level(limits: limits, session: 0.1, month: 20), .dotsOnly)
    XCTAssertEqual(Budget.level(limits: limits, session: 0.1, month: 24), .stopped)
  }

  func testASearchThatWouldCrossTheLimitIsNotStarted() {
    XCTAssertEqual(Budget.level(limits: limits, session: 2.90, month: 2.90, nextSearch: 0.13), .dotsOnly)
    XCTAssertEqual(Budget.level(limits: limits, session: 2.80, month: 2.80, nextSearch: 0.13), .warned)
    XCTAssertTrue(Budget.wouldCross(limits: limits, session: 1, month: 19.95, adding: 0.13))
    XCTAssertFalse(Budget.wouldCross(limits: limits, session: 1, month: 5, adding: 0.13))
  }

  func testZeroMeansNoLimit() {
    XCTAssertEqual(Budget.level(limits: .none, session: 500, month: 5000, nextSearch: 10), .ok)
    let sessionOnly = BudgetLimits(sessionDollars: 1, monthDollars: 0)
    XCTAssertEqual(Budget.level(limits: sessionOnly, session: 0.5, month: 900), .ok)
    XCTAssertEqual(Budget.level(limits: sessionOnly, session: 1, month: 900), .dotsOnly)
  }

  func testMonthTotalRollsOverAtMidnightOnTheFirst() {
    let entries = [
      SpendEntry(date: date("2026-11-30T23:59:59Z"), backend: "a", pass: .locate, dollars: 5),
      SpendEntry(date: date("2026-12-01T00:00:00Z"), backend: "a", pass: .locate, dollars: 1),
      SpendEntry(date: date("2026-12-10T12:00:00Z"), backend: "a", pass: .verify, dollars: 0.25),
    ]
    XCTAssertEqual(Budget.monthTotal(entries, at: date("2026-11-30T23:59:59Z"), calendar: utc), 5)
    XCTAssertEqual(Budget.monthTotal(entries, at: date("2026-12-01T00:00:00Z"), calendar: utc), 1.25)
    XCTAssertEqual(Budget.monthTotal(entries, at: date("2026-12-31T23:00:00Z"), calendar: utc), 1.25)
    XCTAssertEqual(Budget.monthTotal(entries, at: date("2027-01-01T00:00:00Z"), calendar: utc), 0)
    // The same month a year on is a different month.
    XCTAssertEqual(Budget.monthTotal(entries, at: date("2027-12-05T00:00:00Z"), calendar: utc), 0)
  }

  func testDayTotalsNewestFirst() {
    let entries = [
      SpendEntry(date: date("2026-12-09T08:00:00Z"), backend: "a", pass: .locate, dollars: 0.5),
      SpendEntry(date: date("2026-12-10T09:00:00Z"), backend: "a", pass: .locate, dollars: 0.25),
      SpendEntry(date: date("2026-12-10T17:00:00Z"), backend: "a", pass: .verify, dollars: 0.25),
    ]
    let days = Budget.dayTotals(entries, calendar: utc)
    XCTAssertEqual(days.map(\.dollars), [0.5, 0.5])
    XCTAssertEqual(days.map(\.day), [date("2026-12-10T00:00:00Z"), date("2026-12-09T00:00:00Z")])
  }

  /// The spec's own figure for a six-tile search on the largest model is 12
  /// to 15 cents; the estimate should land near it.
  func testEstimateForTheAssumedPhoto() throws {
    let photo = PixelSize(width: Tuning.assumedPhotoWidth, height: Tuning.assumedPhotoHeight)
    let tiles = Tiler.tiles(for: photo).map(\.rect.size)
    let estimate = try XCTUnwrap(Budget.estimatedSearchDollars(tiles: tiles, backend: .anthropic(.opus)))
    XCTAssertGreaterThan(estimate, 0.05)
    XCTAssertLessThan(estimate, 0.40)
    let cheaper = try XCTUnwrap(Budget.estimatedSearchDollars(tiles: tiles, backend: .anthropic(.haiku)))
    XCTAssertLessThan(cheaper, estimate)
    XCTAssertNil(Budget.estimatedSearchDollars(tiles: tiles, backend: .openRouter(model: "anthropic/claude-opus-5.5")))
    XCTAssertNil(Budget.estimatedSearchDollars(tiles: [], backend: .anthropic(.opus)))
  }

  /// The close crop is priced at the size it is sent, not enlarged twice.
  func testEstimateAddsUpForOneTile() throws {
    let tile = PixelSize(width: 280, height: 280)  // 100 visual tokens
    let close = Double(Tuning.verifyCropSide * Tuning.verifyCropSide) / 784
    let context = Double(Tuning.contextCropSide * Tuning.contextCropSide) / 784
    let input = 100 + close + context + 2 * Double(Tuning.estimateTextTokens)
    let expected = (input * 4 + 2 * Double(Tuning.estimateOutputTokens) * 20) / 1e6
    let estimate = try XCTUnwrap(Budget.estimatedSearchDollars(tiles: [tile], backend: .anthropic(.opus)))
    XCTAssertEqual(estimate, expected, accuracy: 1e-5)
  }

  func testNonsenseLimitsMeanNoLimit() {
    XCTAssertEqual(BudgetLimits(sessionDollars: -3, monthDollars: .nan), .none)
    XCTAssertEqual(BudgetLimits(sessionDollars: .infinity, monthDollars: 5).sessionDollars, 0)
  }

  func testSearchesLeft() {
    let limits = BudgetLimits(sessionDollars: 3, monthDollars: 20)
    XCTAssertEqual(Budget.searchesLeft(limits: limits, session: 1, month: 1, perSearch: 0.1), 20)
    XCTAssertEqual(Budget.searchesLeft(limits: limits, session: 1, month: 19.5, perSearch: 0.1), 5, "the tighter limit")
    XCTAssertEqual(Budget.searchesLeft(limits: limits, session: 4, month: 4, perSearch: 0.1), 0)
    XCTAssertNil(Budget.searchesLeft(limits: .none, session: 1, month: 1, perSearch: 0.1))
    XCTAssertNil(Budget.searchesLeft(limits: limits, session: 1, month: 1, perSearch: 0))
  }

  func testMonthTotals() throws {
    var utc = Calendar(identifier: .gregorian)
    utc.timeZone = try XCTUnwrap(TimeZone(identifier: "UTC"))
    let dates = ISO8601DateFormatter()
    let entries = ["2026-11-30T23:59:59Z", "2026-12-01T00:00:00Z", "2026-12-20T00:00:00Z"].map {
      SpendEntry(date: dates.date(from: $0)!, backend: "a", pass: .locate, dollars: 1)
    }
    let months = Budget.monthTotals(entries, calendar: utc)
    XCTAssertEqual(months.map(\.dollars), [2, 1])
    XCTAssertEqual(months.first?.month, dates.date(from: "2026-12-01T00:00:00Z"))
  }

  func testBudgetVerdict() {
    let scan = ScanResult(time: 1, photoSize: PixelSize(width: 100, height: 100), skippedForBudget: true)
    XCTAssertEqual(Evidence.assess([scan]).verdict, .cantTell(.budgetReached))
    XCTAssertFalse(Evidence.assess([scan]).rescan)
  }
}
