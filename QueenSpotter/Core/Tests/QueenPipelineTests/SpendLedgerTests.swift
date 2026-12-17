import Foundation
import QueenCore
import XCTest

@testable import QueenPipeline

/// The file that keeps the month's spending across launches.
final class SpendLedgerTests: XCTestCase {
  private var file: URL!
  private let now = Locked(Date(timeIntervalSince1970: 0))

  private var utc: Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    return calendar
  }

  override func setUp() {
    file = FileManager.default.temporaryDirectory.appendingPathComponent("spend-\(UUID().uuidString).jsonl")
    now.set(ISO8601DateFormatter().date(from: "2026-12-10T10:00:00Z")!)
  }

  override func tearDown() {
    try? FileManager.default.removeItem(at: file)
  }

  private func ledger() -> SpendLedger {
    let now = self.now
    return SpendLedger(file: file, now: { now.get() }, calendar: utc)
  }

  func testTheMonthSurvivesAClosedAppAndTheSessionDoesNot() {
    let first = ledger()
    first.add(pass: .locate, backend: "Anthropic claude-opus-5-5", dollars: 0.12)
    first.add(pass: .verify, backend: "Anthropic claude-opus-5-5", dollars: 0.03)
    first.add(pass: .locate, backend: "Anthropic claude-opus-5-5", dollars: 0)
    XCTAssertEqual(first.sessionTotal, 0.15, accuracy: 1e-9)
    XCTAssertEqual(first.monthTotal, 0.15, accuracy: 1e-9)

    // The app is closed and opened again.
    let second = ledger()
    XCTAssertEqual(second.sessionTotal, 0)
    XCTAssertEqual(second.monthTotal, 0.15, accuracy: 1e-9)
    second.add(pass: .confirmDot, backend: "OpenRouter anthropic/claude-opus-5.5", dollars: 0.01)
    XCTAssertEqual(second.sessionTotal, 0.01, accuracy: 1e-9)
    XCTAssertEqual(ledger().monthTotal, 0.16, accuracy: 1e-9)
    XCTAssertEqual(SpendLedger.read(file).count, 3, "a reply that cost nothing is not kept")
  }

  func testTheMonthStartsAgainOnTheFirst() {
    let ledger = ledger()
    ledger.add(pass: .locate, backend: "a", dollars: 5)
    now.set(ISO8601DateFormatter().date(from: "2026-12-31T23:59:00Z")!)
    XCTAssertEqual(ledger.monthTotal, 5)
    now.set(ISO8601DateFormatter().date(from: "2027-01-01T00:00:00Z")!)
    XCTAssertEqual(ledger.monthTotal, 0)
    XCTAssertEqual(ledger.sessionTotal, 5, "the session is not the month")
    ledger.add(pass: .locate, backend: "a", dollars: 1)
    XCTAssertEqual(ledger.monthTotal, 1)
    XCTAssertEqual(ledger.dayTotals().map(\.dollars), [1, 5])
  }

  func testADamagedLineLosesOnlyItself() throws {
    let first = ledger()
    first.add(pass: .locate, backend: "a", dollars: 1)
    let handle = try FileHandle(forWritingTo: file)
    _ = try handle.seekToEnd()
    try handle.write(contentsOf: Data("{ not json\n".utf8))
    try handle.close()
    first.add(pass: .locate, backend: "a", dollars: 2)
    XCTAssertEqual(ledger().monthTotal, 3)
  }

  func testNoFileKeepsCountInMemory() {
    let ledger = SpendLedger(file: nil)
    ledger.add(pass: .locate, backend: "a", dollars: 0.5)
    XCTAssertEqual(ledger.sessionTotal, 0.5)
    XCTAssertEqual(ledger.monthTotal, 0.5)
  }

  /// The tiles of one photo are answered side by side.
  func testRepliesArrivingTogetherAreAllWritten() {
    let ledger = ledger()
    DispatchQueue.concurrentPerform(iterations: 200) { _ in ledger.add(pass: .locate, backend: "a", dollars: 0.01) }
    XCTAssertEqual(SpendLedger.read(file).count, 200)
    XCTAssertEqual(ledger.monthTotal, 2, accuracy: 1e-6)
  }

  /// The app was killed half way through a line.
  func testALineAfterABrokenOneIsNotLostWithIt() throws {
    ledger().add(pass: .locate, backend: "a", dollars: 1)
    var data = try Data(contentsOf: file)
    data.append(Data(#"{"backend":"a","dol"#.utf8))
    try data.write(to: file)
    ledger().add(pass: .locate, backend: "a", dollars: 2)
    XCTAssertEqual(SpendLedger.read(file).map(\.dollars), [1, 2])
  }

  /// When the file cannot be opened nothing is lost: what was there stays and
  /// the new lines are written when it can be.
  func testAFileThatCannotBeOpenedIsNeitherReplacedNorForgotten() throws {
    let ledger = ledger()
    ledger.add(pass: .locate, backend: "a", dollars: 1)
    let aside = file.appendingPathExtension("aside")
    try FileManager.default.moveItem(at: file, to: aside)
    try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
    ledger.add(pass: .locate, backend: "a", dollars: 2)
    try FileManager.default.removeItem(at: file)
    try FileManager.default.moveItem(at: aside, to: file)
    ledger.add(pass: .locate, backend: "a", dollars: 3)
    XCTAssertEqual(SpendLedger.read(file).map(\.dollars), [1, 2, 3])
  }

  func testResettingTheSessionLeavesTheMonth() {
    let ledger = ledger()
    ledger.add(pass: .locate, backend: "a", dollars: 1)
    XCTAssertEqual(ledger.monthTotal, 1)
    ledger.resetSession()
    XCTAssertEqual(ledger.sessionTotal, 0)
    XCTAssertTrue(ledger.sessionTotals().isEmpty)
    ledger.add(pass: .verify, backend: "a", dollars: 2)
    XCTAssertEqual(ledger.sessionTotals(), [.verify: 2])
    XCTAssertEqual(ledger.monthTotal, 3)
    XCTAssertEqual(ledger.monthTotals().map(\.dollars), [3])
    XCTAssertEqual(ledger.csv().split(separator: "\n").last, "2026-12-10T10:00:00Z,a,verify,2.000000")
  }
}
