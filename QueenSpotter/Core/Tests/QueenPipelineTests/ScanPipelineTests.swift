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

  // MARK: Timings

  func testTimingsCoverEveryStageAndRequest() async throws {
    let rig = await rig(photo: Pictures.comb(width: 2000, height: 1500))
    let bee = queenBox
    // The only thing that moves the clock after the tick is the network:
    // three seconds a tile, two for the second look. No tile is
    // answered until both are out, or the second could start late.
    rig.answer.set { request in
      switch request {
      case .locate(let tile):
        await rig.wait { rig.sent.get().count == 2 }
        rig.clock.change { $0 += 3 }
        return Rig.locate(tile, bee: bee)
      case .verify:
        rig.clock.change { $0 += 2 }
        return Rig.verify("queen", "high")
      case .confirmDot:
        return Rig.verify("not_a_bee", "high")
      }
    }
    let captured = await rig.framesUntilCapture(Pictures.combFrame)
    XCTAssertTrue(captured)
    let finished = await rig.wait { rig.records.count == 1 }
    XCTAssertTrue(finished)

    let timings = try XCTUnwrap(rig.records.first?.timings)
    XCTAssertEqual(timings.photoArrived, 0)
    XCTAssertEqual(timings.photoBytes, 5, "the fake photo is the five bytes of its name")
    XCTAssertEqual(timings.checked, 0)
    XCTAssertNil(timings.dotDone)
    XCTAssertEqual(timings.tilesReady, 0)
    XCTAssertEqual(timings.pass1Done, 6)
    XCTAssertEqual(timings.pass2Done, 8)
    XCTAssertEqual(timings.verdictReady, 8)

    XCTAssertEqual(timings.requests.map(\.pass), [.locate, .locate, .verify])
    XCTAssertEqual(timings.requests.map(\.tile), [1, 2, nil])
    for request in timings.requests {
      XCTAssertEqual(request.status, 200)
      XCTAssertEqual(request.tries, 1)
      XCTAssertEqual(request.inputTokens, 4200)
      XCTAssertEqual(request.outputTokens, 100)
      XCTAssertEqual(request.servedBy, "claude-opus-5-5")
      XCTAssertNil(request.failure)
    }
    // Both tiles went out at the tick. The last finished 6 seconds on; the
    // other at 3, or at 6 when both answers had moved the clock before it was read.
    XCTAssertEqual(timings.requests.prefix(2).map(\.sent), [0, 0])
    let finishes = timings.requests.prefix(2).map(\.finished)
    XCTAssertEqual(finishes.max(), 6)
    XCTAssertTrue(finishes.allSatisfy { $0 == 3 || $0 == 6 }, "\(finishes)")
    XCTAssertEqual(timings.requests[2].sent, 6)
    XCTAssertEqual(timings.requests[2].finished, 8)
    XCTAssertEqual(timings.steps.reduce(0) { $0 + $1.seconds }, 8, accuracy: 1e-9)
    XCTAssertTrue(timings.slowestStep?.hasPrefix("Slowest step: waiting for tile ") ?? false)
  }

  func testARetriedRequestAndAFailedOneShowInTheTimings() async throws {
    let rig = await rig(photo: Pictures.comb(width: 2000, height: 1500))
    let calls = Locked(0)
    rig.answer.set { request in
      guard case .locate(let tile) = request else { return Rig.apiError(529, type: "overloaded_error") }
      // The first try of the first tile finds no connection.
      if tile.x == 0, calls.change({ $0 += 1; return $0 }) == 1 { return .offline }
      return Rig.locate(tile, bee: Box(x: 1500, y: 300, width: 30, height: 85))
    }
    await rig.pipeline.requestScan()
    let finished = await rig.wait { rig.records.count == 1 }
    XCTAssertTrue(finished)
    let timings = try XCTUnwrap(rig.records.first?.timings)
    XCTAssertEqual(timings.requests.filter { $0.pass == .locate }.map(\.tries).sorted(), [1, 2])
    let verify = try XCTUnwrap(timings.requests.first { $0.pass == .verify })
    XCTAssertEqual(verify.status, 529)
    XCTAssertEqual(verify.tries, 1 + Tuning.maxBusyRetries)
    XCTAssertNotNil(verify.failure)
  }

  func testGettingThePhotoIsSaidOnceWhenTheTransferIsSlow() async throws {
    let rig = await rig(photo: Pictures.comb(width: 2000, height: 1500))
    answering(rig, verify: "queen", "high")
    rig.captureDelay.set(1.3)
    await rig.pipeline.requestScan()
    // The glasses are taking their time: four seconds pass on the clock.
    rig.clock.change { $0 += Tuning.slowPhotoTime + 1 }
    let finished = await rig.wait { rig.records.count == 1 }
    XCTAssertTrue(finished)
    XCTAssertEqual(rig.spoken.filter { $0 == "Getting the photo" }.count, 1)
    XCTAssertEqual(rig.spoken.last, "Queen, likely. Upper right.")
    let timings = try XCTUnwrap(rig.records.first?.timings)
    XCTAssertEqual(timings.photoArrived, Tuning.slowPhotoTime + 1)
  }

  func testAQuickPhotoIsNotAnnounced() async throws {
    let rig = await rig(photo: Pictures.comb(width: 2000, height: 1500))
    answering(rig, verify: "queen", "high")
    await rig.pipeline.requestScan()
    let finished = await rig.wait { rig.records.count == 1 }
    XCTAssertTrue(finished)
    XCTAssertFalse(rig.spoken.contains("Getting the photo"))
  }

  func testTimingSummaryAndCSV() throws {
    func record(seconds: Double, tiles: Int, dot: Bool = false, failure: ClaudeFailure? = nil) -> ScanRecord {
      var result = ScanResult(time: 0, photoSize: PixelSize(width: 100, height: 100), failure: failure)
      if dot {
        let found = DotCandidate(
          x: 5, y: 5, diameter: 10, colour: .blue, score: 1, imageSize: PixelSize(width: 100, height: 100))
        result.dot = DotConfirmation(dot: found, position: found.position)
      }
      return ScanRecord(
        date: Date(timeIntervalSince1970: 1_800_000_000), source: .fullPhoto, captureSeconds: 1,
        totalSeconds: seconds, photoFile: nil, tiles: tiles, result: result,
        assessment: Assessment(verdict: .notOnThisSide), spoken: "", model: "claude-opus-5-5", costDollars: 0,
        mark: nil,
        timings: ScanTimings(
          photoArrived: 1, photoBytes: 1000, verdictReady: seconds,
          requests: tiles == 0
            ? []
            : [RequestTiming(pass: .locate, tile: 1, sent: 1, finished: seconds, status: 200, servedBy: "a, b")]))
    }
    let records = [
      record(seconds: 12.1, tiles: 6), record(seconds: 9.0, tiles: 6), record(seconds: 10.4, tiles: 4),
      record(seconds: 3.1, tiles: 0, dot: true), record(seconds: 2.5, tiles: 0, dot: true),
      // Left out of both: a failed search, and a scan that sent nothing and found no dot.
      record(seconds: 90, tiles: 6, failure: .timedOut), record(seconds: 0.4, tiles: 0),
    ]
    let seconds = ScanRecord.verdictSeconds(records)
    XCTAssertEqual(seconds.fullSearch, [12.1, 9.0, 10.4])
    XCTAssertEqual(seconds.marked, [3.1, 2.5])
    XCTAssertEqual(
      Timings.line("Full search", seconds: seconds.fullSearch, target: Tuning.fullSearchTarget),
      "Full search: median 10.4 s (target 12).")
    XCTAssertEqual(
      Timings.line("Marked queen", seconds: seconds.marked, target: Tuning.fastAnswerTarget),
      "Marked queen: median 2.8 s (target 4).")

    let csv = ScanRecord.timingCSV(records).split(separator: "\n").map(String.init)
    XCTAssertEqual(csv.count, 1 + records.count, "a header, then a row per request or per scan with none")
    let columns = csv[0].split(separator: ",").count
    XCTAssertEqual(columns, 18)
    XCTAssertTrue(csv[1].hasSuffix(",locate,1,1.00,12.10,11.10,200,1,0,0,\"a, b\",,"))
    XCTAssertTrue(csv[4].contains(",3.10,1.00,1000,,,"), csv[4])
  }

  /// A scan saved before timings were recorded still loads.
  func testOldRecordWithoutTimingsDecodes() throws {
    let record = ScanRecord(
      date: Date(timeIntervalSince1970: 1_800_000_000), source: .library, captureSeconds: 0, totalSeconds: 4,
      photoFile: nil, tiles: 2, result: ScanResult(time: 0, photoSize: PixelSize(width: 10, height: 10)),
      assessment: Assessment(verdict: .notOnThisSide), spoken: "x", model: "m", costDollars: 0.1, mark: .right)
    var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(record)) as? [String: Any])
    object.removeValue(forKey: "timings")
    var assessment = try XCTUnwrap(object["assessment"] as? [String: Any])
    assessment.removeValue(forKey: "sharpPartOnly")
    object["assessment"] = assessment
    let decoded = try JSONDecoder().decode(ScanRecord.self, from: JSONSerialization.data(withJSONObject: object))
    XCTAssertNil(decoded.timings)
    XCTAssertEqual(decoded.mark, .right)
    XCTAssertEqual(decoded.id, record.id)
  }

  // MARK: The spending limit

  /// What one reply from the fake network costs.
  private var replyCost: Double {
    ClaudeModel.opus.dollars(for: TokenUsage(inputTokens: 4200, outputTokens: 100, requests: 1))
  }

  /// A rig with a session limit of 100 fake replies, `spent` of them already used.
  private func budgetRig(spent: Double, photo: PixelImage, queenMarked: Bool) async -> Rig {
    let ledger = SpendLedger(file: nil)
    ledger.add(pass: .locate, backend: "test", dollars: spent * replyCost)
    let rig = await Rig(
      queenMarked: queenMarked, budget: BudgetLimits(sessionDollars: 100 * replyCost, monthDollars: 0), ledger: ledger)
    rig.nextCapture.set(CapturedPhoto(data: rig.photoData(photo, name: "photo"), source: .fullPhoto))
    await rig.pipeline.streamStarted()
    return rig
  }

  func testEightyPercentIsSaidOnceAfterTheVerdict() async throws {
    let rig = await budgetRig(spent: 78, photo: Pictures.comb(width: 2000, height: 1500), queenMarked: false)
    answering(rig, verify: "queen", "high")
    await rig.pipeline.requestScan()
    var finished = await rig.wait { rig.records.count == 1 }
    XCTAssertTrue(finished)
    // Three replies took it from 78 to 81 percent.
    XCTAssertEqual(rig.spoken, ["Queen, likely. Upper right.", "Eighty percent of the budget used"])
    XCTAssertEqual(rig.ledger.sessionTotal, 81 * replyCost, accuracy: 1e-9)

    rig.clock.change { $0 += Tuning.scanInterval + 1 }
    await rig.pipeline.requestScan()
    finished = await rig.wait { rig.records.count == 2 }
    XCTAssertTrue(finished)
    XCTAssertEqual(rig.spoken.filter { $0 == "Eighty percent of the budget used" }.count, 1)
  }

  func testAtTheLimitOnlyPaintDotsAreChecked() async throws {
    let rig = await budgetRig(spent: 99, photo: Pictures.combWithDot(), queenMarked: true)
    rig.answer.set { request in
      switch request {
      case .confirmDot: return Rig.verify("queen", "high", markVisible: true, markColour: "blue")
      case .locate(let tile): return Rig.locate(tile)
      case .verify: return Rig.verify("worker", "high")
      }
    }
    // A marked queen is still found: one cheap request.
    await rig.pipeline.requestScan()
    var finished = await rig.wait { rig.records.count == 1 }
    XCTAssertTrue(finished)
    XCTAssertEqual(rig.sentKinds.count, 1)
    XCTAssertTrue(rig.spoken.first?.hasPrefix("Marked queen.") ?? false, "\(rig.spoken)")
    XCTAssertEqual(rig.spoken.dropFirst().first, "Budget reached. Marked queens only")

    // A photo with no dot is not searched, and says why.
    rig.nextCapture.set(
      CapturedPhoto(data: rig.photoData(Pictures.comb(width: 1200, height: 1600), name: "plain"), source: .fullPhoto))
    await rig.pipeline.streamStopped()
    await rig.pipeline.streamStarted()
    rig.clock.change { $0 += Tuning.markMemoryTime + Tuning.scanInterval }
    await rig.pipeline.requestScan()
    finished = await rig.wait { rig.records.count == 2 }
    XCTAssertTrue(finished)
    XCTAssertEqual(rig.sentKinds.count, 1, "nothing more was sent")
    let second = try XCTUnwrap(rig.records.last)
    XCTAssertTrue(second.result.skippedForBudget)
    XCTAssertEqual(second.spoken, "Budget reached. That photo was not searched.")
    XCTAssertEqual(second.tiles, 0)
  }

  func testPastTheLimitNothingStartsAndTheWearerIsTold() async throws {
    let rig = await budgetRig(spent: 125, photo: Pictures.comb(width: 2000, height: 1500), queenMarked: true)
    answering(rig, verify: "queen", "high")
    // The gate holds open: no photo, and the refusal is said once.
    for _ in 0..<8 { await rig.frame(Pictures.combFrame) }
    XCTAssertEqual(rig.captures.get(), 0)
    XCTAssertEqual(rig.spoken, ["Budget reached. Scanning stopped"])
    // Asked by hand: refused aloud again, not silently.
    await rig.pipeline.requestScan()
    XCTAssertEqual(rig.spoken, ["Budget reached. Scanning stopped", "Budget reached. Scanning stopped"])
    // A library picture is refused too.
    await rig.pipeline.scanLibraryPhoto(rig.photoData(Pictures.comb(width: 1200, height: 900), name: "library"))
    XCTAssertEqual(rig.spoken.count, 3)
    XCTAssertEqual(rig.sent.get().count, 0)
    XCTAssertEqual(rig.records.count, 0)
  }

  func testWithAnUnmarkedQueenTheLimitStopsEverything() async throws {
    let rig = await budgetRig(spent: 99, photo: Pictures.comb(width: 2000, height: 1500), queenMarked: false)
    answering(rig, verify: "queen", "high")
    await rig.pipeline.requestScan()
    XCTAssertEqual(rig.captures.get(), 0)
    XCTAssertEqual(rig.spoken, ["Budget reached. Scanning stopped"])
  }

  func testRaisingTheLimitLetsScansStartAgain() async throws {
    let rig = await budgetRig(spent: 125, photo: Pictures.comb(width: 2000, height: 1500), queenMarked: false)
    answering(rig, verify: "queen", "high")
    await rig.pipeline.requestScan()
    XCTAssertEqual(rig.captures.get(), 0)
    await rig.pipeline.apply(
      ScanSettings(apiKey: Rig.key, model: .opus, queenMarked: false, budget: .none))
    await rig.pipeline.requestScan()
    let finished = await rig.wait { rig.records.count == 1 }
    XCTAssertTrue(finished)
    XCTAssertEqual(rig.spoken.last, "Queen, likely. Upper right.")
  }

  func testEveryReplyGoesInTheLedgerByPass() async throws {
    let rig = await rig(photo: Pictures.comb(width: 2000, height: 1500))
    answering(rig, verify: "queen", "high")
    await rig.pipeline.requestScan()
    let finished = await rig.wait { rig.records.count == 1 }
    XCTAssertTrue(finished)
    let totals = rig.ledger.sessionTotals()
    XCTAssertEqual(totals[.locate] ?? 0, 2 * replyCost, accuracy: 1e-9)
    XCTAssertEqual(totals[.verify] ?? 0, replyCost, accuracy: 1e-9)
    XCTAssertNil(totals[.confirmDot])
    XCTAssertEqual(rig.ledger.sessionTotal, rig.dollarsSpent, accuracy: 1e-9)
  }

  // MARK: The photo check

  func testBlurredPhotoSpendsNothingAndIsRetaken() async throws {
    let rig = await rig(photo: Pictures.blurredComb(width: 2000, height: 1500))
    answering(rig, verify: "queen", "high")

    let captured = await rig.framesUntilCapture(Pictures.combFrame)
    XCTAssertTrue(captured)
    let finished = await rig.wait { rig.records.count == 1 }
    XCTAssertTrue(finished)

    let record = try XCTUnwrap(rig.records.first)
    XCTAssertEqual(record.spoken, "The photo was blurred. Hold still.")
    XCTAssertEqual(record.result.photoCheck?.quality, .blurred)
    XCTAssertEqual(record.tiles, 0)
    XCTAssertEqual(rig.sent.get().count, 0, "a blurred photo is never sent")
    XCTAssertEqual(rig.requestsAnnounced, 0)
    XCTAssertEqual(rig.dollarsSpent, 0)
    XCTAssertTrue(record.assessment.rescan)

    // The gate is still open: the retake comes after `retakeInterval`, well
    // inside the usual wait, and this time the photo is sharp.
    rig.nextCapture.set(
      CapturedPhoto(data: rig.photoData(Pictures.comb(width: 2000, height: 1500), name: "sharp"), source: .fullPhoto))
    let framesAllowed = Int((Tuning.retakeInterval / Tuning.analysisInterval).rounded(.up)) + 1
    let retaken = await rig.framesUntilCapture(Pictures.combFrame, limit: framesAllowed)
    XCTAssertTrue(retaken, "the retake waited longer than retakeInterval")
    let second = await rig.wait { rig.records.count == 2 }
    XCTAssertTrue(second)
    XCTAssertEqual(rig.records.last?.spoken, "Queen, likely. Upper right.")
  }

  func testPhotoCheckCanBeSwitchedOff() async throws {
    let rig = await rig(photo: Pictures.blurredComb(width: 2000, height: 1500))
    await rig.pipeline.apply(
      ScanSettings(apiKey: Rig.key, model: .opus, queenMarked: false, checkPhotoQuality: false))
    answering(rig, verify: "queen", "high")
    let captured = await rig.framesUntilCapture(Pictures.combFrame)
    XCTAssertTrue(captured)
    let finished = await rig.wait { rig.records.count == 1 }
    XCTAssertTrue(finished)
    XCTAssertNil(rig.records.first?.result.photoCheck)
    XCTAssertEqual(rig.records.first?.spoken, "Queen, likely. Upper right.")
  }

  func testTilesInBlurredCombAreLeftOutAndTheVerdictSaysSo() async throws {
    // Sharp on the left, plain wax (nothing to focus on) in the right-hand
    // strip: wide enough to hold a whole tile.
    var photo = Pictures.comb(width: 4000, height: 1500)
    photo.fillRect(PixelRect(x: 2000, y: 0, width: 2000, height: 1500), Pictures.wax)
    let rig = await rig(photo: photo)
    rig.answer.set { request in
      if case .locate(let tile) = request { return Rig.locate(tile) }
      return Rig.verify("worker", "high")
    }
    let captured = await rig.framesUntilCapture(Pictures.combFrame)
    XCTAssertTrue(captured)
    let finished = await rig.wait { rig.records.count == 1 }
    XCTAssertTrue(finished)

    let record = try XCTUnwrap(rig.records.first)
    XCTAssertEqual(record.result.photoCheck?.quality, .good)
    XCTAssertGreaterThan(record.result.softTilesDropped, 0)
    XCTAssertEqual(record.spoken, "No queen seen in the sharp part of this side.")
    // No tile that was sent lies wholly in the blurred strip.
    for case .locate(let tile) in rig.sentKinds {
      XCTAssertLessThan(tile.x, 2000 + 500, "tile at \(tile.x) is in the blurred strip")
    }
    XCTAssertEqual(rig.sentKinds.count, record.tiles)
  }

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
      ("rate limited", Rig.apiError(429), "The service is busy. Try again in a minute.", 1),
      ("bad request", Rig.apiError(400), "I couldn't check that photo. Try again.", 1),
      ("timed out", .timedOut, "The answer took too long. Try again.", 1),
      // The refusal is one bad answer: the search goes on (one tile), finds
      // nothing, and still does not claim the photo was fully checked.
      ("refused", Rig.message([:], stopReason: "refusal"), "I couldn't check that photo. Try again.", 2),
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
    XCTAssertEqual(rig.spoken.last, "Marked queen. Lower right. Blue mark.")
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
    XCTAssertEqual(rig.spoken.last, "The answer took too long. Try again.")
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
  /// the wearer is told. Its photo is kept, as not searched, to be searched
  /// from History later.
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
    let kept = try XCTUnwrap(rig.records.first)
    XCTAssertEqual(rig.records.count, 1)
    XCTAssertEqual(kept.result.failure, .noConnection)
    XCTAssertEqual(kept.photoFile, "saved")
    XCTAssertEqual(kept.costDollars, 0)
    XCTAssertTrue(ScanFilter.notSearched.includes(kept))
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
      // A cancelled request brings no reply, so nothing to pay for.
      do { try await Task.sleep(nanoseconds: 2_000_000_000) } catch { return .timedOut }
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

  // MARK: What is kept about a scan

  func testOneBusyTileDoesNotSpoilTheScan() async throws {
    let rig = await rig(photo: Pictures.comb(width: 2000, height: 1500))
    let bee = queenBox
    let turnedAway = Locked(false)
    rig.answer.set { request in
      guard case .locate(let tile) = request else { return Rig.verify("queen", "high") }
      if tile.x == 0, !turnedAway.change({ let was = $0; $0 = true; return was }) { return Rig.apiError(529) }
      return Rig.locate(tile, bee: bee)
    }
    await rig.pipeline.requestScan()
    let finished = await rig.wait { rig.records.count == 1 }
    XCTAssertTrue(finished)
    XCTAssertNil(rig.records.first?.result.failure)
    XCTAssertEqual(rig.spoken.last, "Queen, likely. Upper right.")
  }

  func testTheRecordNamesTheWordingAndCountsUnusableBoxes() async throws {
    let rig = await rig(photo: Pictures.comb(width: 1000, height: 1000))
    rig.answer.set { _ in
      Rig.message([
        "view": "bees_on_comb", "comb": "brood",
        "candidates": [[
          "x": 5000, "y": 5000, "width": 10, "height": 10, "kind": "queen", "confidence": "high", "reason": "",
        ]],
      ])
    }
    await rig.pipeline.requestScan()
    let finished = await rig.wait { rig.records.count == 1 }
    XCTAssertTrue(finished)
    let record = try XCTUnwrap(rig.records.first)
    XCTAssertEqual(record.result.droppedCandidates, 1)
    XCTAssertEqual(record.promptVersion, Prompts.version)
    XCTAssertEqual(record.totalSeconds, record.timings?.verdictReady)
  }

  func testAPhotoThatCannotBeSavedIsSaidOnce() async throws {
    let rig = await rig(photo: Pictures.comb(width: 1000, height: 1000))
    answering(rig, verify: "queen", "high")
    rig.saveFails.set(true)
    for count in 1...2 {
      rig.clock.change { $0 += Tuning.scanInterval }
      await rig.pipeline.requestScan()
      let finished = await rig.wait { rig.records.count == count }
      XCTAssertTrue(finished)
    }
    // The second scan's events are all in once the pipeline takes another call.
    await rig.pipeline.setWantsPreview(false)
    XCTAssertEqual(rig.spoken.filter { $0 == Phrases.status(.photoNotSaved) }.count, 1)
  }

  // MARK: What a search is expected to cost

  func testAFailedSearchDoesNotLowerTheExpectedCost() async throws {
    let rig = await rig(photo: Pictures.comb(width: 2000, height: 1500))
    answering(rig, verify: "queen", "high")
    let before = await rig.pipeline.typicalSearchDollars()
    XCTAssertGreaterThan(before, 0, "from the price table")
    await rig.pipeline.requestScan()
    var finished = await rig.wait { rig.records.count == 1 }
    XCTAssertTrue(finished)
    let typical = await rig.pipeline.typicalSearchDollars()
    XCTAssertEqual(typical, 3 * replyCost, accuracy: 1e-9)

    rig.answer.set { _ in .timedOut }
    rig.clock.change { $0 += Tuning.scanInterval }
    await rig.pipeline.requestScan()
    finished = await rig.wait { rig.records.count == 2 }
    XCTAssertTrue(finished)
    let after = await rig.pipeline.typicalSearchDollars()
    XCTAssertEqual(after, typical)

    // Another model has other prices: back to its own table.
    await rig.pipeline.apply(ScanSettings(apiKey: Rig.key, model: .haiku, queenMarked: false, budget: .none))
    let haiku = await rig.pipeline.typicalSearchDollars()
    XCTAssertLessThan(haiku, typical)
    XCTAssertGreaterThan(haiku, 0)
  }
}
