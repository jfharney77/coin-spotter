import Foundation
import QueenCore
import XCTest

@testable import QueenPipeline

/// Scans on disk and the History list's rules.
final class ScanHistoryTests: XCTestCase {
  private var folder: URL!
  private let start = Date(timeIntervalSince1970: 1_800_000_000)

  override func setUp() {
    folder = FileManager.default.temporaryDirectory.appendingPathComponent("scans-\(UUID().uuidString)")
  }

  override func tearDown() { try? FileManager.default.removeItem(at: folder) }

  private func record(
    daysAgo: Double = 0, verdict: Verdict = .notOnThisSide, mark: ScanRecord.Mark? = nil, note: String? = nil
  ) -> ScanRecord {
    ScanRecord(
      date: start.addingTimeInterval(-daysAgo * 86_400), source: .fullPhoto, captureSeconds: 1, totalSeconds: 9,
      photoFile: nil, tiles: 2, result: ScanResult(time: 0, photoSize: PixelSize(width: 10, height: 10)),
      assessment: Assessment(verdict: verdict), spoken: "x, y", model: "m", costDollars: 0.1, mark: mark, note: note)
  }

  private var names: [String] { (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] }

  func testScansComeBackNewestFirstAndADamagedOneIsCounted() throws {
    XCTAssertTrue(ScanStore.load(from: folder).records.isEmpty, "no folder yet")
    let old = ScanStore.save(record(daysAgo: 2), photo: Data([0xFF, 0xD8, 0xFF]), in: folder)
    let new = ScanStore.save(record(), photo: nil, in: folder)
    try Data("{".utf8).write(to: folder.appendingPathComponent("broken.json"))
    let loaded = ScanStore.load(from: folder)
    XCTAssertEqual(loaded.records.map(\.id), [new.id, old.id])
    XCTAssertEqual(loaded.unreadable, 1)
    XCTAssertTrue(loaded.records.last?.photoFile?.hasSuffix(".jpg") ?? false)
    XCTAssertGreaterThan(ScanStore.bytes(in: folder), 3)
  }

  /// The phone crossed a time zone between the scan and the mark.
  func testMarkingAfterTheFileNameWouldChangeRewritesTheSameFile() throws {
    var saved = ScanStore.save(record(), photo: nil, in: folder)
    let name = try XCTUnwrap(names.first)
    try FileManager.default.moveItem(
      at: folder.appendingPathComponent(name),
      to: folder.appendingPathComponent("20200101-000000-\(saved.id.uuidString.prefix(8)).json"))
    saved.mark = .right
    ScanStore.saveRecord(saved, in: folder)
    XCTAssertEqual(names.count, 1)
    XCTAssertEqual(ScanStore.load(from: folder).records.first?.mark, .right)
  }

  func testDeletingRemovesThePhotoAndTheRecordOnly() throws {
    let a = ScanStore.save(record(), photo: Data([1, 2, 3]), in: folder)
    let b = ScanStore.save(record(daysAgo: 1), photo: Data([1, 2, 3]), in: folder)
    ScanStore.delete(a, in: folder)
    XCTAssertEqual(ScanStore.load(from: folder).records.map(\.id), [b.id])
    XCTAssertEqual(names.count, 2)

    // A record cannot name a file outside the folder.
    let outside = folder.deletingLastPathComponent().appendingPathComponent("outside-\(UUID().uuidString)")
    try Data([1]).write(to: outside)
    defer { try? FileManager.default.removeItem(at: outside) }
    var bad = b
    bad.photoFile = "../\(outside.lastPathComponent)"
    ScanStore.delete(bad, in: folder)
    XCTAssertTrue(FileManager.default.fileExists(atPath: outside.path))
  }

  func testRetentionKeepsWhatTheWearerWorkedOn() {
    let records = [
      record(daysAgo: 100), record(daysAgo: 100, mark: .wrong), record(daysAgo: 100, note: "behind a drone"),
      record(daysAgo: 40), record(daysAgo: 1),
    ]
    XCTAssertTrue(ScanRetention.forever.expired(records, now: start).isEmpty)
    XCTAssertEqual(ScanRetention.quarter.expired(records, now: start).map(\.id), [records[0].id])
    XCTAssertEqual(ScanRetention.month.expired(records, now: start).map(\.id), [records[0].id, records[3].id])
  }

  func testFiltersDaysAndSummary() throws {
    let queen = Verdict.queenLikely(GridPosition(row: .upper, column: .left))
    let records = [
      record(verdict: queen, mark: .right), record(mark: .wrong), record(daysAgo: 1), record(daysAgo: 3),
    ]
    XCTAssertEqual(ScanFilter.allCases.map { filter in records.filter(filter.includes).count }, [4, 1, 2, 1, 1, 0, 0])
    var utc = Calendar(identifier: .gregorian)
    utc.timeZone = try XCTUnwrap(TimeZone(identifier: "UTC"))
    XCTAssertEqual(ScanRecord.byDay(records, calendar: utc).map(\.records.count), [2, 1, 1])
    XCTAssertEqual(ScanRecord.markSummary(records), "4 scans. 2 marked, 1 of them right.")
    XCTAssertEqual(ScanRecord.markSummary([records[2]]), "1 scan. None marked.")
    XCTAssertNil(ScanRecord.markSummary([]))
  }

  func testScanCSV() {
    let csv = ScanRecord.scanCSV([
      record(verdict: .queenLikely(GridPosition(row: .upper, column: .left)), mark: .right, note: "she, again")
    ])
    let lines = csv.split(separator: "\n").map(String.init)
    XCTAssertEqual(lines.count, 2)
    XCTAssertEqual(lines[0].split(separator: ",").count, 25)
    XCTAssertTrue(
      lines[1].contains(",fullPhoto,queen_likely,upper left,\"x, y\",right,\"she, again\",unclear,bees_on_comb,2,0,"),
      lines[1])
  }
}
