import Foundation
import QueenCore
import XCTest

@testable import QueenPipeline

/// Rules added to the pipeline, the ledger and History on 2026-12-16.
final class SecondHundredTests: XCTestCase {
  private let queenBox = Box(x: 1500, y: 300, width: 30, height: 85)

  private func rig(settings change: (inout ScanSettings) -> Void = { _ in }) async -> Rig {
    let rig = await Rig(queenMarked: false)
    var settings = ScanSettings(apiKey: Rig.key, model: .opus, queenMarked: false, budget: .none)
    change(&settings)
    await rig.pipeline.apply(settings)
    let photo = Pictures.comb(width: 2000, height: 1500)
    rig.nextCapture.set(CapturedPhoto(data: rig.photoData(photo, name: "photo"), source: .fullPhoto))
    await rig.pipeline.streamStarted()
    return rig
  }

  private func finished(_ rig: Rig, _ count: Int = 1) async throws -> ScanRecord {
    let done = await rig.wait { rig.records.count == count }
    XCTAssertTrue(done)
    return try XCTUnwrap(rig.records.last)
  }

  /// Pass 1 points at a bee it is unsure of and the second look fails. This
  /// used to come out as "No queen seen on this side."
  func testAFailedSecondLookIsNotNoQueenSeen() async throws {
    let rig = await rig()
    let bee = queenBox
    rig.answer.set { request in
      guard case .locate(let tile) = request else { return .timedOut }
      guard tile.box.intersection(bee) == bee else { return Rig.locate(tile) }
      return Rig.message([
        "view": "bees_on_comb", "comb": "brood",
        "candidates": [[
          "x": Int(bee.x) - tile.x, "y": Int(bee.y) - tile.y, "width": 30, "height": 85, "kind": "unsure",
          "confidence": "high", "reason": "Large."]],
      ])
    }
    await rig.pipeline.requestScan()
    let record = try await finished(rig)
    XCTAssertEqual(record.result.verifyFailure, .timedOut)
    XCTAssertEqual(record.assessment.verdict, .cantTell(.tooSlow))
    XCTAssertNil(record.result.failure, "the tiles themselves were all answered")
  }

  func testATileTheModelCouldNotReadNarrowsTheAnswer() async throws {
    let rig = await rig()
    rig.answer.set { request in
      guard case .locate(let tile) = request, tile.x == 0 else { return Rig.message(["view": "too_blurry", "comb": "unclear", "candidates": [Any]()]) }
      return Rig.locate(tile)
    }
    await rig.pipeline.requestScan()
    let record = try await finished(rig)
    XCTAssertEqual(record.result.unclearTiles, 1)
    XCTAssertEqual(rig.spoken.last, "No queen seen in the sharp part of this side.")
  }

  func testBriefSpeechAndTheFoundSound() async throws {
    let rig = await rig { $0.brief = true; $0.hive = " Garden 2 " }
    let bee = queenBox
    rig.answer.set { request in
      if case .locate(let tile) = request { return Rig.locate(tile, bee: bee) }
      return Rig.verify("queen", "high")
    }
    await rig.pipeline.requestScan()
    let record = try await finished(rig)
    XCTAssertEqual(rig.spoken.last, "Queen, likely, upper right.")
    XCTAssertEqual(record.spoken, "Queen, likely. Upper right.", "the record keeps the full sentence")
    XCTAssertEqual(record.hive, "Garden 2")
    XCTAssertEqual(record.side, 1)
    let kinds = rig.events.get().compactMap { event -> String? in
      if case .found = event { return "found" }
      if case .say = event { return "say" }
      return nil
    }
    XCTAssertEqual(kinds, ["found", "say"], "the sound comes ahead of the words")
  }

  func testSearchingASavedPhotoAgainPointsBackAtTheFirstScan() async throws {
    let rig = await rig { $0.hive = "New" }
    rig.answer.set { request in
      if case .locate(let tile) = request { return Rig.locate(tile) }
      return Rig.verify("worker", "high")
    }
    await rig.pipeline.requestScan()
    var first = try await finished(rig)
    first.hive = "Old"
    first.side = 4
    await rig.pipeline.scanLibraryPhoto(Data("photo".utf8), again: first)
    let again = try await finished(rig, 2)
    XCTAssertEqual(again.searchAgainOf, first.id)
    XCTAssertEqual(again.hive, "Old", "the hive it was taken at, not today's")
    XCTAssertEqual(again.side, 4)
    XCTAssertNotEqual(again.id, first.id)
  }

  /// Comb nobody looked at is not comb with no queen on it.
  func testATileThatCouldNotBeMadeIsNotSearched() async throws {
    let rig = await Rig(apiKey: Rig.key, queenMarked: false, jpegFails: { $0.x > 0 })
    rig.answer.set { request in
      if case .locate(let tile) = request { return Rig.locate(tile) }
      return Rig.verify("worker", "high")
    }
    await rig.pipeline.scanLibraryPhoto(rig.photoData(Pictures.comb(width: 2000, height: 1500), name: "p"))
    let record = try await finished(rig)
    XCTAssertEqual(record.result.failure, .unreadable("a tile could not be made"))
    XCTAssertEqual(rig.sent.get().count, 1)
    XCTAssertNotEqual(record.assessment.verdict, .notOnThisSide)
  }

  func testScanNowDuringAScanSaysSo() async throws {
    let rig = await rig()
    rig.captureDelay.set(0.3)
    rig.answer.set { _ in Rig.verify("worker", "high") }
    await rig.pipeline.requestScan()
    await rig.pipeline.requestScan()
    XCTAssertTrue(rig.statuses.contains("A scan is already running"))
    _ = try await finished(rig)
    XCTAssertEqual(rig.captures.get(), 1)
  }

  /// With the key turned away every frame would fail the same way, so
  /// nothing more is sent until the settings change.
  func testARejectedKeyHoldsAutomaticScansUntilItIsChanged() async throws {
    let rig = await rig()
    rig.answer.set { _ in Rig.apiError(401, type: "authentication_error") }
    await rig.pipeline.requestScan()
    _ = try await finished(rig)
    for _ in 0..<6 { await rig.frame(Pictures.grassFrame) }
    rig.clock.change { $0 += Tuning.scanInterval }
    let held = await rig.framesUntilCapture(Pictures.combFrame)
    XCTAssertFalse(held)
    let settings = ScanSettings(apiKey: "another-key", model: .opus, queenMarked: false, budget: .none)
    await rig.pipeline.apply(settings)
    let resumed = await rig.framesUntilCapture(Pictures.combFrame)
    XCTAssertTrue(resumed)
  }

  func testAReplyToACancelledRequestIsStillCounted() async {
    let replies = Locked(0)
    let client = ClaudeClient(transport: { _ in
      try? await Task.sleep(nanoseconds: 50_000_000)
      return Rig.verify("worker", "high")
    })
    let task = Task {
      await client.sendTraced(
        ClaudeRequest(
          url: "https://example.invalid", method: "POST", headers: [:], body: Data(), timeout: 5), queueUntil: Date(),
        onReply: { _ in replies.change { $0 += 1 } })
    }
    task.cancel()
    _ = await task.value
    XCTAssertEqual(replies.get(), 1)
  }

  // MARK: History

  private let start = Date(timeIntervalSince1970: 1_800_000_000)

  private func record(
    _ verdict: Verdict = .notOnThisSide, minutesAgo: Double = 0, mark: ScanRecord.Mark? = nil, note: String? = nil,
    hive: String? = nil, side: Int? = nil, model: String = "m"
  ) -> ScanRecord {
    ScanRecord(
      date: start.addingTimeInterval(-minutesAgo * 60), source: .fullPhoto, captureSeconds: 1, totalSeconds: 9,
      photoFile: nil, tiles: 2, result: ScanResult(time: 0, photoSize: PixelSize(width: 10, height: 10)),
      assessment: Assessment(verdict: verdict), spoken: "Queen, likely.", model: model, costDollars: 0.25, mark: mark,
      note: note, hive: hive, side: side)
  }

  private let upperLeft = GridPosition(row: .upper, column: .left, nearEdge: true)

  func testSearchHivesAndTheNextToMark() {
    let records = [
      record(mark: .right, note: "Behind a drône", hive: "Hive 10"), record(hive: "Hive 2"), record(mark: .wrong), record(),
    ]
    XCTAssertTrue(records[0].matches("DRONE queen"))
    XCTAssertTrue(records[0].matches(" "))
    XCTAssertFalse(records[1].matches("drone"))
    XCTAssertEqual(records.filter(ScanFilter.right.includes).count, 1)
    XCTAssertEqual(records.filter(ScanFilter.noted.includes).count, 1)
    XCTAssertEqual(records.filter(ScanFilter.notSearched.includes).count, 0)
    XCTAssertEqual(ScanRecord.hives(records), ["Hive 2", "Hive 10"])
    XCTAssertEqual(ScanRecord.nextUnmarked(after: records[0].id, in: records), records[1].id)
    XCTAssertEqual(ScanRecord.nextUnmarked(after: records[1].id, in: records), records[3].id)
    XCTAssertEqual(ScanRecord.nextUnmarked(after: records[3].id, in: records), records[1].id, "round to the top")
    XCTAssertNil(ScanRecord.nextUnmarked(after: records[1].id, in: Array(records[0...2])))
  }

  func testSummaries() {
    let records = [
      record(side: 3), record(.queenLikely(upperLeft), minutesAgo: 4, side: 2),
      record(.markedQueen(upperLeft), minutesAgo: 9, side: 1), record(minutesAgo: 10, side: 1),
    ]
    XCTAssertEqual(ScanRecord.lastSighting(records)?.id, records[1].id)
    XCTAssertEqual(ScanRecord.daySummary(records), "4 scans, 2 sightings, $1.00")
    XCTAssertEqual(
      ScanRecord.spokenSummary(records, now: start), "3 frame sides scanned. Queen, likely, seen 4 minutes ago, upper left.")
    XCTAssertEqual(ScanRecord.spokenSummary([records[0]], now: start), "1 frame side scanned. No queen seen.")
    XCTAssertNil(ScanRecord.spokenSummary([]))
  }

  func testAccuracyIsCountedOverMarkedScansOnly() {
    let records = [
      record(.queenLikely(upperLeft), mark: .right), record(.queenLikely(upperLeft), mark: .wrong),
      record(.queenLikely(upperLeft)), record(mark: .right, model: "n"), record(.cantTell(.blurry), mark: .wrong),
    ]
    XCTAssertEqual(ScanRecord.accuracy(records), ["Queen, likely: 1 of 2 right", "No queen seen: 1 of 1 right"])
    XCTAssertEqual(ScanRecord.accuracyByModel(records), ["m: 1 of 2 right", "n: 1 of 1 right"])
  }

  func testStrayPhotosAreThoseWithNoRecord() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("stray-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    XCTAssertEqual(ScanStore.strayPhotos(in: folder), [])
    _ = ScanStore.save(record(), photo: Data([0xFF, 0xD8, 0xFF]), in: folder)
    try Data([1]).write(to: folder.appendingPathComponent("alone.jpg"))
    try Data([1]).write(to: folder.appendingPathComponent("notes.txt"))
    XCTAssertEqual(ScanStore.strayPhotos(in: folder).map(\.lastPathComponent), ["alone.jpg"])
  }

  /// The record cannot be written because something is in its place.
  func testAPhotoWhoseRecordCannotBeWrittenIsNotLeftBehind() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("blocked-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let scan = record()
    try FileManager.default.createDirectory(
      at: folder.appendingPathComponent("\(ScanStore.stem(for: scan)).json/x"), withIntermediateDirectories: true)
    XCTAssertNil(ScanStore.save(scan, photo: Data([0xFF, 0xD8, 0xFF]), in: folder).photoFile)
    XCTAssertEqual(ScanStore.strayPhotos(in: folder), [])
  }

  func testModelTotalsCoverThisMonthOnly() {
    let now = Locked(start.addingTimeInterval(-40 * 86_400))
    let ledger = SpendLedger(file: nil, now: { now.get() })
    ledger.add(pass: .locate, backend: "a", dollars: 9)
    now.set(start)
    ledger.add(pass: .locate, backend: "a", dollars: 1)
    ledger.add(pass: .locate, backend: "b", dollars: 2)
    XCTAssertEqual(ledger.modelTotals().map(\.backend), ["b", "a"])
    XCTAssertEqual(ledger.modelTotals().map(\.dollars), [2, 1])
  }
}
