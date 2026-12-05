import Foundation
import QueenCore
import XCTest

@testable import QueenPipeline

/// Drives the app's real `ScanPipeline` actor (App/ScanPipeline.swift) and
/// `ClaudeClient` on Linux, with a fake camera, codec and network. These are
/// the rules that live only in the app: the photo fallback order's last step,
/// stream frames used for dot detection only, the empty-key path, the offline
/// queue, library scans, scene changes and the running cost.
final class ScanPipelineTests: XCTestCase {

  private let queenBox = Box(x: 1500, y: 300, width: 30, height: 85)
  private let upperRight = "upper right"

  /// A rig whose stream is running and whose glasses will hand over `photo`.
  /// The dot finder is off unless a test is about dots: it is slow on a
  /// full-size photo in a debug build.
  private func rig(photo: PixelImage?, apiKey: String = Rig.key, queenMarked: Bool = false) async -> Rig {
    let rig = await Rig(apiKey: apiKey, queenMarked: queenMarked)
    if let photo {
      rig.nextCapture.set(CapturedPhoto(data: rig.photoData(photo, name: "photo"), source: .fullPhoto))
    }
    await rig.pipeline.streamStarted()
    return rig
  }

  /// Answers pass 1 with the queen and pass 2 with the given label.
  private func answering(_ rig: Rig, verify label: String, _ confidence: String, comb: String = "brood") {
    let bee = queenBox
    rig.answer.set { request in
      switch request {
      case .locate(let tile): return Rig.locate(tile, bee: bee, comb: comb)
      case .verify: return Rig.verify(label, confidence)
      case .confirmDot: return Rig.verify("not_a_bee", "high")
      }
    }
  }

  // MARK: The whole path

  func testSteadyCombIsPhotographedSearchedAndAnnounced() async throws {
    let rig = await rig(photo: Pictures.comb(width: 2000, height: 1500))
    answering(rig, verify: "queen", "high")

    // Grass first: coaching, and no photo.
    await rig.frame(Pictures.grassFrame)
    XCTAssertEqual(rig.spoken, ["I can't see comb"])
    XCTAssertEqual(rig.captures.get(), 0)

    let captured = await rig.framesUntilCapture(Pictures.combFrame)
    XCTAssertTrue(captured, "the gate never held open long enough")
    let finished = await rig.wait { rig.records.count == 1 }
    XCTAssertTrue(finished)

    XCTAssertEqual(rig.spoken.last, "Queen, likely. Upper right.")
    let record = try XCTUnwrap(rig.records.first)
    XCTAssertEqual(record.source, .fullPhoto)
    XCTAssertEqual(record.tiles, 2)
    XCTAssertEqual(record.spoken, "Queen, likely. Upper right.")
    XCTAssertEqual(record.result.candidates.count, 1)
    XCTAssertEqual(record.result.candidates.first?.box, queenBox)
    XCTAssertNotNil(record.result.finishedTime)
    XCTAssertFalse(record.result.dotOnly)

    // Two tiles, then one candidate checked (both tiles saw her; she merged).
    XCTAssertEqual(rig.sent.get().count, 3)
    XCTAssertEqual(rig.requestsAnnounced, 3)
    for request in rig.sent.get() {
      XCTAssertEqual(request.headers["x-api-key"], Rig.key)
      XCTAssertEqual(request.timeout, Tuning.requestTimeout)
    }
    // The session total is reported reply by reply and matches the record.
    XCTAssertEqual(rig.dollarsSpent, record.costDollars, accuracy: 1e-9)
    XCTAssertGreaterThan(record.costDollars, 0)
    XCTAssertEqual(rig.scanning, false)
    let tick = rig.events.get().contains {
      if case .tick = $0 { return true }
      return false
    }
    XCTAssertTrue(tick, "no capture tick")
  }

  // MARK: Stream lifecycle

  /// A frame that was already on its way when the stream stopped is dropped:
  /// it must not refill the cleared state or reach the scheduler.
  func testFramesOutsideARunningStreamAreIgnored() async {
    let rig = await Rig()
    await rig.frame(Pictures.combFrame)
    XCTAssertEqual(rig.frameEvents, 0, "a frame before the stream started was analysed")

    await rig.pipeline.streamStarted()
    await rig.frame(Pictures.combFrame)
    XCTAssertEqual(rig.frameEvents, 1)

    await rig.pipeline.streamStopped()
    for _ in 0..<6 { await rig.frame(Pictures.combFrame) }
    XCTAssertEqual(rig.frameEvents, 1, "a late frame was analysed after the stream stopped")
    XCTAssertEqual(rig.captures.get(), 0, "a late frame started a scan")

    // Scan now with no stream does nothing, and does not use up a scan.
    await rig.pipeline.requestScan()
    try? await Task.sleep(nanoseconds: 50_000_000)
    XCTAssertEqual(rig.captures.get(), 0)
    XCTAssertEqual(rig.statuses.last, "The camera is not running")
  }

  // MARK: Photo fallback

  /// No photo arrived, so the sharpest stream frame stands in. It is good for
  /// dot detection only: nothing is sent, and the reason spoken is the
  /// missing photo, never "no queen seen" or "too far".
  func testStreamFrameFallbackIsDotOnlyAndSaysNoPhoto() async throws {
    let rig = await rig(photo: nil)
    let captured = await rig.framesUntilCapture(Pictures.combFrame)
    XCTAssertTrue(captured)
    let finished = await rig.wait { rig.records.count == 1 }
    XCTAssertTrue(finished)

    XCTAssertEqual(rig.sent.get().count, 0)
    let record = try XCTUnwrap(rig.records.first)
    XCTAssertEqual(record.source, .streamFrame)
    XCTAssertTrue(record.result.dotOnly)
    XCTAssertEqual(record.assessment.verdict, .cantTell(.noPhoto))
    XCTAssertEqual(rig.spoken.last, "I couldn't take a photo.")
  }

  /// No photo and no stream frame either (a manual scan the moment the
  /// stream starts): the scan is abandoned with the same words.
  func testNoPictureAtAllAbandonsTheScan() async {
    let rig = await rig(photo: nil)
    await rig.pipeline.requestScan()
    let said = await rig.wait { rig.spoken.contains("I couldn't take a photo") }
    XCTAssertTrue(said)
    XCTAssertEqual(rig.records.count, 0)
    XCTAssertEqual(rig.scanning, false)
  }

  // MARK: API key and failures

  func testEmptyKeySendsNothingAndSaysSo() async throws {
    let rig = await rig(photo: Pictures.comb(width: 2000, height: 1500), apiKey: "  ")
    await rig.pipeline.requestScan()
    let finished = await rig.wait { rig.records.count == 1 }
    XCTAssertTrue(finished)
    XCTAssertEqual(rig.sent.get().count, 0)
    XCTAssertEqual(rig.spoken.last, "The API key isn't working. Check it in Settings on the phone.")
  }

  /// A dot the phone saw is only announced unconfirmed when there is no
  /// signal. A rejected key, a busy API or an error status is what the wearer
  /// hears, and a refusal lets the full search run.
  func testDotWhoseConfirmationFails() async throws {
    let cases: [(name: String, dot: TransportOutcome, spoken: String, requests: Int)] = [
      ("no signal", .offline, "Possible marked queen, lower right. Move closer and hold still.", 1),
      ("rejected key", Rig.apiError(401), "The API key isn't working. Check it in Settings on the phone.", 1),
      ("rate limited", Rig.apiError(429), "Claude is busy. Try again in a minute.", 1),
      ("bad request", Rig.apiError(400), "I couldn't check that photo.", 1),
      ("timed out", .timedOut, "I couldn't check that photo.", 1),
      // The refusal is one bad answer: the search goes on (one tile), finds
      // nothing, and still does not claim the photo was fully checked.
      ("refused", Rig.message([:], stopReason: "refusal"), "I couldn't check that photo.", 2),
    ]
    for row in cases {
      let rig = await rig(photo: Pictures.combWithDot(), queenMarked: true)
      let dotAnswer = row.dot
      rig.answer.set { request in
        switch request {
        case .confirmDot: return dotAnswer
        case .locate(let tile): return Rig.locate(tile)
        case .verify: return Rig.verify("worker", "high")
        }
      }
      await rig.pipeline.requestScan()
      let finished = await rig.wait { rig.records.count == 1 }
      XCTAssertTrue(finished, row.name)
      XCTAssertEqual(rig.spoken.last, row.spoken, row.name)
      XCTAssertEqual(rig.sent.get().count, row.requests, row.name)
      XCTAssertNotNil(rig.records.first?.result.dot, row.name)
      // The dot check has its own, shorter time limit.
      XCTAssertEqual(rig.sent.get().first?.timeout, Tuning.dotRequestTimeout, row.name)
    }
  }

  func testConfirmedDotIsMarkedQueenWithOneRequest() async throws {
    let rig = await rig(photo: Pictures.combWithDot(), queenMarked: true)
    rig.answer.set { request in
      if case .confirmDot = request { return Rig.verify("queen", "high", markVisible: true, markColour: "blue") }
      XCTFail("only the dot check was expected")
      return .offline
    }
    await rig.pipeline.requestScan()
    let finished = await rig.wait { rig.records.count == 1 }
    XCTAssertTrue(finished)
    XCTAssertEqual(rig.spoken.last, "Marked queen. Lower right.")
    XCTAssertEqual(rig.sent.get().count, 1)
  }

  /// With "queen marked" off the dot finder does not run at all.
  func testUnmarkedQueenSettingSkipsTheDotCheck() async throws {
    let rig = await Rig(queenMarked: false)
    rig.nextCapture.set(
      CapturedPhoto(data: rig.photoData(Pictures.combWithDot(), name: "photo"), source: .streamPhoto))
    await rig.pipeline.streamStarted()
    rig.answer.set { request in
      switch request {
      case .confirmDot:
        XCTFail("the dot check ran with queen marked off")
        return .offline
      case .locate(let tile): return Rig.locate(tile, comb: "honey")
      case .verify: return Rig.verify("worker", "high")
      }
    }
    await rig.pipeline.requestScan()
    let finished = await rig.wait { rig.records.count == 1 }
    XCTAssertTrue(finished)
    XCTAssertNil(rig.records.first?.result.dot)
    XCTAssertEqual(rig.records.first?.source, .streamPhoto)
    XCTAssertEqual(
      rig.spoken.last, "No queen seen on this side. This looks like a honey frame. She is more likely on brood.")
  }

  /// A slow answer is not a missing network: each tile is sent once, "No
  /// signal" is not said, and the scan ends as a failed check.
  func testTimeoutIsNotTreatedAsNoSignal() async throws {
    let rig = await rig(photo: Pictures.comb(width: 2000, height: 1500))
    rig.answer.set { _ in .timedOut }
    await rig.pipeline.requestScan()
    let finished = await rig.wait { rig.records.count == 1 }
    XCTAssertTrue(finished)
    XCTAssertEqual(rig.sent.get().count, 2, "a timed-out tile was sent again")
    XCTAssertFalse(rig.spoken.contains { $0.hasPrefix("No signal") })
    XCTAssertEqual(rig.spoken.last, "I couldn't check that photo.")
    XCTAssertEqual(rig.records.first?.result.failure, .timedOut)
  }

  /// With no connection the scan queues and "No signal" is said once; when
  /// the signal returns inside the queue time the scan completes.
  func testNoSignalQueuesAndRecovers() async throws {
    let rig = await rig(photo: Pictures.comb(width: 2000, height: 1500))
    let online = Locked(false)
    let bee = queenBox
    rig.answer.set { request in
      guard online.get() else { return .offline }
      switch request {
      case .locate(let tile): return Rig.locate(tile, bee: bee)
      default: return Rig.verify("queen", "high")
      }
    }
    await rig.pipeline.requestScan()
    let told = await rig.wait { rig.spoken.contains("No signal.") }
    XCTAssertTrue(told)
    // Retried while offline, and still only one "No signal".
    let retried = await rig.wait { rig.sent.get().count >= 6 }
    XCTAssertTrue(retried)
    online.set(true)
    let finished = await rig.wait { rig.records.count == 1 }
    XCTAssertTrue(finished)
    XCTAssertEqual(rig.spoken.filter { $0 == "No signal." }.count, 1)
    XCTAssertEqual(rig.spoken.last, "Queen, likely. Upper right.")
  }

  /// Still no signal after `Tuning.offlineQueueTime`: the scan is dropped and
  /// the wearer is told. Nothing is recorded as a verdict.
  func testNoSignalForAMinuteDropsTheScan() async throws {
    let rig = await rig(photo: Pictures.comb(width: 2000, height: 1500))
    rig.answer.set { _ in .offline }
    await rig.pipeline.requestScan()
    let told = await rig.wait { rig.spoken.contains("No signal.") }
    XCTAssertTrue(told)
    rig.clock.change { $0 += Tuning.offlineQueueTime + 1 }
    // The pipeline's own half-second clock notices.
    let dropped = await rig.wait { rig.spoken.contains("Still no signal. That scan was dropped") }
    XCTAssertTrue(dropped)
    XCTAssertEqual(rig.records.count, 0)
    XCTAssertEqual(rig.scanning, false)
    // The cancelled requests stop being retried.
    try? await Task.sleep(nanoseconds: 100_000_000)
    let count = rig.sent.get().count
    try? await Task.sleep(nanoseconds: 200_000_000)
    XCTAssertEqual(rig.sent.get().count, count)
  }

  // MARK: Evidence across scans and scenes

  /// "Possible queen" rescans without a scene change, and a second agreeing
  /// scan promotes. A single closed frame in between (a wobble while moving
  /// closer) does not throw the first scan away.
  func testRescanAfterAWobbleStillPromotes() async throws {
    let rig = await rig(photo: Pictures.comb(width: 2000, height: 1500))
    answering(rig, verify: "queen", "medium")
    let first = await rig.framesUntilCapture(Pictures.combFrame)
    XCTAssertTrue(first)
    let one = await rig.wait { rig.records.count == 1 }
    XCTAssertTrue(one)
    XCTAssertEqual(rig.spoken.last, "Possible queen, upper right. Move closer and hold still.")

    rig.clock.change { $0 += Tuning.scanInterval }
    await rig.frame(Pictures.grassFrame)  // the gate closes for a moment, under `sceneChangeTime`
    let second = await rig.framesUntilCapture(Pictures.combFrame)
    XCTAssertTrue(second, "no automatic rescan")
    let two = await rig.wait { rig.records.count == 2 }
    XCTAssertTrue(two)
    XCTAssertEqual(rig.spoken.last, "Queen, likely. Upper right.")
  }

  /// Turning the frame over (the gate closed for `Tuning.sceneChangeTime`)
  /// while the app waits to rescan starts a new scene: the old side's
  /// "possible" must not promote the new side's.
  func testTurningTheFrameBeforeTheRescanClearsTheEvidence() async throws {
    let rig = await rig(photo: Pictures.comb(width: 2000, height: 1500))
    answering(rig, verify: "queen", "medium")
    let first = await rig.framesUntilCapture(Pictures.combFrame)
    XCTAssertTrue(first)
    let one = await rig.wait { rig.records.count == 1 }
    XCTAssertTrue(one)

    let closedFrames = Int(Tuning.sceneChangeTime / Tuning.analysisInterval) + 2
    for _ in 0..<closedFrames { await rig.frame(Pictures.grassFrame) }
    rig.clock.change { $0 += Tuning.scanInterval }
    let second = await rig.framesUntilCapture(Pictures.combFrame)
    XCTAssertTrue(second)
    let two = await rig.wait { rig.records.count == 2 }
    XCTAssertTrue(two)
    XCTAssertEqual(rig.spoken.last, "Possible queen, upper right. Move closer and hold still.")
  }

  /// The frame is turned while a photo is still being analysed. Its verdict
  /// is spoken but stands alone, and it is not kept as evidence for the new side.
  func testAScanThatOutlivesItsSceneStandsAlone() async throws {
    let rig = await rig(photo: Pictures.comb(width: 2000, height: 1500))
    answering(rig, verify: "queen", "medium")
    let first = await rig.framesUntilCapture(Pictures.combFrame)
    XCTAssertTrue(first)
    let one = await rig.wait { rig.records.count == 1 }
    XCTAssertTrue(one)

    // The rescan: hold its pass 1 replies back while the wearer turns the frame.
    let release = Locked(false)
    let bee = queenBox
    rig.answer.set { request in
      while !release.get() { try? await Task.sleep(nanoseconds: 5_000_000) }
      if case .locate(let tile) = request { return Rig.locate(tile, bee: bee) }
      return Rig.verify("queen", "medium")
    }
    rig.clock.change { $0 += Tuning.scanInterval }
    let second = await rig.framesUntilCapture(Pictures.combFrame)
    XCTAssertTrue(second)
    let asked = await rig.wait { rig.sent.get().count >= 5 }
    XCTAssertTrue(asked)
    let closedFrames = Int(Tuning.sceneChangeTime / Tuning.analysisInterval) + 2
    for _ in 0..<closedFrames { await rig.frame(Pictures.grassFrame) }
    release.set(true)
    let two = await rig.wait { rig.records.count == 2 }
    XCTAssertTrue(two)
    // Not promoted by the first scan, which was of the side now turned away.
    XCTAssertEqual(rig.records.last?.assessment.verdict.level, 1)
    XCTAssertEqual(rig.records.last?.assessment.rescan, false)

    // And the new side is photographed without waiting for the gate to close again.
    answering(rig, verify: "queen", "medium")
    rig.clock.change { $0 += Tuning.scanInterval }
    let third = await rig.framesUntilCapture(Pictures.combFrame)
    XCTAssertTrue(third, "the new side was never photographed")
    let three = await rig.wait { rig.records.count == 3 }
    XCTAssertTrue(three)
    XCTAssertEqual(rig.spoken.last, "Possible queen, upper right. Move closer and hold still.")
  }

  // MARK: Library scans

  /// A library scan is not discarded by a glasses scan that starts while it
  /// runs, nor by the stream stopping, and it has its own limits.
  func testLibraryScanSurvivesGlassesScansAndStreamStop() async throws {
    let rig = await rig(photo: Pictures.comb(width: 1000, height: 1000))
    let library = rig.photoData(Pictures.comb(width: 2000, height: 1500), name: "library")
    let release = Locked(false)
    let bee = queenBox
    rig.answer.set { request in
      switch request {
      case .locate(let tile):
        // The library picture's tiles are 1792 wide; hold those back.
        if tile.width > 1000 {
          while !release.get() { try? await Task.sleep(nanoseconds: 5_000_000) }
          return Rig.locate(tile, bee: bee)
        }
        return Rig.locate(tile)
      default: return Rig.verify("queen", "high")
      }
    }
    let pipeline = rig.pipeline!
    let scan = Task { await pipeline.scanLibraryPhoto(library) }
    let started = await rig.wait { rig.sent.get().count == 2 }
    XCTAssertTrue(started)
    XCTAssertEqual(rig.scanning, true)

    // A second library scan is refused while the first runs.
    await rig.pipeline.scanLibraryPhoto(library)
    XCTAssertEqual(rig.statuses.last, "A scan is already running")

    // A whole glasses scan runs meanwhile, then the stream stops.
    await rig.pipeline.requestScan()
    let glasses = await rig.wait { rig.records.count == 1 }
    XCTAssertTrue(glasses)
    XCTAssertEqual(rig.records.first?.source, .fullPhoto)
    XCTAssertEqual(rig.scanning, true, "the library scan is still running")
    await rig.pipeline.streamStopped()

    release.set(true)
    await scan.value
    XCTAssertEqual(rig.records.count, 2)
    XCTAssertEqual(rig.records.last?.source, .library)
    XCTAssertEqual(rig.spoken.last, "Queen, likely. Upper right.")
    XCTAssertEqual(rig.scanning, false)

    // The scan interval applies to library scans too.
    let before = rig.sent.get().count
    await rig.pipeline.scanLibraryPhoto(library)
    XCTAssertEqual(rig.statuses.last, "Wait a few seconds between scans")
    XCTAssertEqual(rig.sent.get().count, before)
    rig.clock.change { $0 += Tuning.scanInterval }
    await rig.pipeline.scanLibraryPhoto(library)
    XCTAssertEqual(rig.records.count, 3)
  }

  func testLibraryScansAreLimitedPerHour() async {
    let rig = await Rig(apiKey: "", queenMarked: false)
    let library = rig.photoData(Pictures.comb(width: 64, height: 64), name: "library")
    for _ in 0..<Tuning.maxScansPerHour {
      rig.clock.change { $0 += Tuning.scanInterval }
      await rig.pipeline.scanLibraryPhoto(library)
    }
    XCTAssertEqual(rig.records.count, Tuning.maxScansPerHour)
    rig.clock.change { $0 += Tuning.scanInterval }
    await rig.pipeline.scanLibraryPhoto(library)
    XCTAssertEqual(rig.records.count, Tuning.maxScansPerHour)
    XCTAssertEqual(rig.statuses.last, "Scan limit reached for this hour")
  }

  /// A picture far larger than the glasses' photo is shrunk so it makes at
  /// most `Tuning.maxTiles` pass 1 requests.
  func testVeryLargeLibraryPictureIsShrunkBeforeTiling() async throws {
    let rig = await Rig(queenMarked: false)
    let size = PixelSize(width: 5400, height: 3600)
    XCTAssertGreaterThan(Tiler.tiles(for: size).count, Tuning.maxTiles)
    let library = rig.photoData(Pictures.comb(width: size.width, height: size.height), name: "big")
    rig.answer.set { request in
      if case .locate(let tile) = request { return Rig.locate(tile) }
      return Rig.verify("worker", "high")
    }
    await rig.pipeline.scanLibraryPhoto(library)
    let record = try XCTUnwrap(rig.records.first)
    XCTAssertLessThanOrEqual(rig.sent.get().count, Tuning.maxTiles)
    XCTAssertEqual(record.tiles, rig.sent.get().count)
    XCTAssertEqual(record.result.photoSize, PixelSize(width: 2700, height: 1800))
    XCTAssertEqual(rig.spoken.last, "No queen seen on this side.")
  }

  /// A scan that is abandoned has still spent money, and the total shows it.
  func testAbandonedScanStillCountsTowardsTheCost() async throws {
    let rig = await rig(photo: Pictures.comb(width: 2000, height: 1500))
    let bee = queenBox
    rig.answer.set { request in
      if case .locate(let tile) = request { return Rig.locate(tile, bee: bee) }
      // Pass 2 never answers in time: the stream stops first.
      try? await Task.sleep(nanoseconds: 2_000_000_000)
      return Rig.verify("queen", "high")
    }
    await rig.pipeline.requestScan()
    let asked = await rig.wait { rig.sent.get().count == 3 }
    XCTAssertTrue(asked)
    await rig.pipeline.streamStopped()
    XCTAssertEqual(rig.records.count, 0)
    XCTAssertEqual(rig.scanning, false)
    let twoTiles = ClaudeModel.opus.dollars(for: TokenUsage(inputTokens: 8400, outputTokens: 200, requests: 2))
    XCTAssertEqual(rig.dollarsSpent, twoTiles, accuracy: 1e-9)
  }
}
