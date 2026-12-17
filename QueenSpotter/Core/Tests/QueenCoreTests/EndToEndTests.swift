import Foundation
import XCTest

@testable import QueenCore

/// A whole scan, from stream frames to the spoken sentence, with nothing
/// faked except the camera and the network.
///
/// `Session` below does what the app's `ScanPipeline` does, in the same
/// order and with the same Core calls, on a simulated clock. (The real actor
/// is driven by `Tests/QueenPipelineTests`; this file keeps the long timed
/// sequences, which need a clock that can be stepped.) In `Session`, synthetic frames go through SceneGate
/// and DotFinder into ScanScheduler; when the scheduler asks for a photo, a
/// synthetic photo goes through DotFinder and Tiler; canned Messages API
/// replies go through the ClaudeRequests parsers; Geometry merges; Evidence
/// gives the verdict; Phrases gives the sentence. The tests assert the
/// sentences.
final class EndToEndTests: XCTestCase {

  // MARK: Pictures

  private static let wax = RGB(205, 150, 60)
  private static let beeBrown = RGB(45, 28, 12)
  private static let thoraxBlack = RGB(26, 22, 20)
  private static let bluePaint = RGB(45, 95, 225)
  /// Neither comb-coloured nor a paint colour: a hive stand, a glove, the sky on a dull day.
  private static let grey = RGB(128, 128, 128)

  /// A stream frame of bees on comb, at half stream size to keep a debug
  /// build quick (the bees are drawn at stream scale).
  private static let combFrame: PixelImage = {
    var image = PixelImage.solid(width: 360, height: 640, colour: wax)
    var generator = SeededGenerator(seed: 1)
    for _ in 0..<1400 {
      let x = generator.unit() * 440 - 40
      let y = generator.unit() * 640
      let angle = generator.unit() * Double.pi
      image.fillEllipse(centreX: x, centreY: y, radiusX: 10, radiusY: 3.5, angle: angle, beeBrown)
    }
    image.addNoise(amplitude: 6, seed: 101)
    return image
  }()

  /// The same frame with a blue-marked queen in it.
  private static let combFrameWithDot: PixelImage = {
    var image = combFrame
    image.fillDisc(centreX: 270, centreY: 520, radius: 8, thoraxBlack)
    image.fillDisc(centreX: 270, centreY: 520, radius: 3, bluePaint)
    return image
  }()

  /// A stream frame of grass.
  private static let grassFrame: PixelImage = {
    var image = PixelImage.solid(width: 360, height: 640, colour: RGB(60, 140, 50))
    var generator = SeededGenerator(seed: 7)
    for _ in 0..<1400 {
      let x = generator.unit() * 360
      let y = generator.unit() * 640
      let angle = Double.pi / 2 + (generator.unit() - 0.5) * 0.6
      image.fillEllipse(centreX: x, centreY: y, radiusX: 12, radiusY: 3, angle: angle, RGB(120, 210, 90))
    }
    image.addNoise(amplitude: 6, seed: 8)
    return image
  }()

  /// A photo that is wax-coloured down to row `combRows` and grey below.
  /// Built row by row, which is far quicker in a debug build than `fillRect`.
  private static func photo(width: Int, height: Int, combRows: Int) -> PixelImage {
    func row(_ colour: RGB) -> [UInt8] {
      var bytes: [UInt8] = []
      bytes.reserveCapacity(width * 4)
      for _ in 0..<width { bytes += [colour.r, colour.g, colour.b, 255] }
      return bytes
    }
    let waxRow = row(wax), greyRow = row(grey)
    var bytes: [UInt8] = []
    bytes.reserveCapacity(width * height * 4)
    for y in 0..<height { bytes += y < combRows ? waxRow : greyRow }
    return PixelImage(width: width, height: height, format: .rgba, bytes: bytes)!
  }

  // MARK: Canned replies

  /// Stands in for a JPEG. The request builders only base64 it.
  private static let fakeJPEG = Data([0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3])

  /// What the fake network answers: an HTTP status and a body, or nil for no connection.
  typealias Canned = (status: Int, body: Data)?

  /// A 200 Messages reply whose text block holds `answer`.
  static func message(_ answer: [String: Any], stopReason: String = "end_turn") -> Canned {
    let text = String(decoding: try! JSONSerialization.data(withJSONObject: answer), as: UTF8.self)
    let object: [String: Any] = [
      "id": "msg_test", "type": "message", "role": "assistant", "model": "claude-opus-5-5",
      "content": [["type": "text", "text": text]],
      "stop_reason": stopReason, "stop_details": NSNull(),
      "usage": ["input_tokens": 4200, "output_tokens": 100],
    ]
    return (200, try! JSONSerialization.data(withJSONObject: object))
  }

  /// An API error reply.
  static func apiError(_ status: Int, type: String, message: String) -> Canned {
    let object: [String: Any] = ["type": "error", "error": ["type": type, "message": message]]
    return (status, try! JSONSerialization.data(withJSONObject: object))
  }

  /// Something on the frame that pass 1 would point at, in photo coordinates.
  struct Bee {
    var box: Box
    var kind: String
    var reason: String
  }

  /// A pass 1 reply for one tile: every bee that lies wholly inside the tile,
  /// in the tile's own coordinates. The first tile to see a bee is sure of
  /// it; a later tile sees it a pixel off and is less sure, as two real
  /// replies about a bee on a seam would differ.
  static func locateReply(
    for tile: Tile, of photo: PixelSize, bees: [Bee], view: String = "bees_on_comb", comb: String = "brood"
  ) -> Canned {
    var candidates: [[String: Any]] = []
    for bee in bees where tile.rect.box.intersection(bee.box) == bee.box {
      let first = !Tiler.tiles(for: photo)
        .prefix(tile.index).contains { $0.rect.box.intersection(bee.box) == bee.box }
      let local = tile.fromPhoto(bee.box).offsetBy(dx: first ? 0 : 1, dy: first ? 0 : 2)
      candidates.append([
        "x": Int(local.x), "y": Int(local.y), "width": Int(local.width), "height": Int(local.height),
        "kind": bee.kind, "confidence": first ? "high" : "medium", "reason": bee.reason,
      ])
    }
    return message(["view": view, "comb": comb, "candidates": candidates])
  }

  static func verifyReply(
    _ label: String, _ confidence: String, markVisible: Bool = false, markColour: String = "none"
  ) -> Canned {
    message([
      "label": label, "confidence": confidence, "mark_visible": markVisible,
      "mark_colour": markColour, "reason": "Seen in the close crop.",
    ])
  }

  // MARK: The simulated app

  /// The fake network for one scan.
  struct Network {
    /// Pass 1, per tile.
    var locate: (Tile) -> Canned = { _ in
      XCTFail("pass 1 was not expected")
      return nil
    }
    /// Pass 2, per merged candidate.
    var verify: (ScanCandidate) -> Canned = { _ in
      XCTFail("pass 2 was not expected")
      return nil
    }
    /// The dot confirmation.
    var confirmDot: () -> Canned = {
      XCTFail("a dot confirmation was not expected")
      return nil
    }
  }

  /// One wearer, one frame side at a time, on a simulated clock.
  final class Session {
    var clock: TimeInterval = 1000
    var scheduler = ScanScheduler()
    var tracker = DotTracker()
    var previousFrame: PixelImage?
    var streamDot: DotCandidate?
    var history: [ScanResult] = []

    /// Everything the announcer was asked to say, in order.
    var spoken: [String] = []
    var ticks = 0
    var progressSounds = 0
    /// The scheduler asked for a photo and has not been given one yet.
    var photoWanted = false
    /// Requests the last scan built, and tiles it sent.
    var lastRequests: [ClaudeRequest] = []
    var lastTiles: [Tile] = []
    var lastResult: ScanResult?
    var lastAssessment: Assessment?
    /// Seconds a scan's analysis takes on the simulated clock.
    var analysisSeconds: TimeInterval = 6.5
    /// Seconds from the tick to the photo arriving.
    var captureSeconds: TimeInterval = 0

    let model = ClaudeModel.opus
    let key = "test-key"

    func perform(_ actions: [ScanScheduler.Action], assessment: Assessment? = nil) {
      for action in actions {
        switch action {
        case .speakCoaching(let reason): spoken.append(Phrases.coaching(for: reason))
        case .playTick: ticks += 1
        case .capturePhoto: photoWanted = true
        case .playProgress: progressSounds += 1
        case .announce(let verdict):
          if let assessment, assessment.verdict == verdict {
            spoken.append(Phrases.sentence(for: assessment))
          } else {
            spoken.append(Phrases.sentence(for: verdict))
          }
        case .goQuiet: break
        case .dropQueuedScan: spoken.append(Phrases.status(.scanDropped))
        case .suggestStopStreaming: spoken.append(Phrases.status(.streamStopped))
        case .refuseForBudget: spoken.append(Phrases.status(.budgetStopped))
        case .pauseForSameScene: spoken.append(Phrases.status(.waitingForNewFrame))
        }
      }
    }

    /// One analysed stream frame, `Tuning.analysisInterval` after the last.
    @discardableResult
    func frame(_ image: PixelImage) -> GateState {
      clock += Tuning.analysisInterval
      let state = SceneGate.evaluate(current: image, previous: previousFrame)
      previousFrame = image
      let dots = tracker.update(with: DotFinder.stream().find(in: image))
      if let best = dots.first { streamDot = best }

      let wasQuiet = scheduler.phase == .quiet
      perform(scheduler.handle(.gate(state), at: clock))
      if wasQuiet, scheduler.phase == .watching, !state.isOpen { history = [] }
      return state
    }

    /// Feeds frames until the scheduler asks for a photo. Returns how many it took.
    func framesUntilCapture(_ image: PixelImage, limit: Int = 8) -> Int? {
      for count in 1...limit {
        frame(image)
        if photoWanted { return count }
      }
      return nil
    }

    /// The photo arrived: analyse it, assess, and let the scheduler announce.
    func scan(_ photo: PixelImage, network: Network) {
      XCTAssertTrue(photoWanted, "the scheduler had not asked for a photo")
      photoWanted = false
      // The photo takes a while to transfer; the app sends ticks meanwhile.
      var transferred = 0.0
      while transferred < captureSeconds {
        transferred += 0.5
        clock += 0.5
        perform(scheduler.handle(.tick, at: clock))
      }
      perform(scheduler.handle(.captureFinished, at: clock))

      var result = analyse(photo, network: network)
      // Analysis takes a while; the app sends ticks so the progress sound plays.
      var waited = 0.0
      while waited < analysisSeconds {
        waited += 0.5
        clock += 0.5
        perform(scheduler.handle(.tick, at: clock))
      }
      result.finishedTime = clock

      history.append(result)
      let assessment = Evidence.assess(history)
      lastResult = result
      lastAssessment = assessment
      perform(scheduler.handle(.analysisFinished(assessment.verdict), at: clock), assessment: assessment)
      if assessment.rescan { perform(scheduler.handle(.rescanRequested, at: clock)) }
    }

    /// The dot check, then pass 1 and pass 2: `ScanPipeline.analysePhoto`.
    func analyse(_ photo: PixelImage, network: Network) -> ScanResult {
      var result = ScanResult(time: clock, photoSize: photo.size)
      lastRequests = []
      lastTiles = []

      func parseFailure(_ error: Error) -> ClaudeFailure {
        (error as? ClaudeFailure) ?? .unreadable(String(describing: error))
      }

      // Fast answer.
      var dot = DotFinder.photo().find(in: photo).first
      if dot == nil, let seen = streamDot, seen.imageSize.width > 0, seen.imageSize.height > 0 {
        let sx = Double(photo.width) / Double(seen.imageSize.width)
        let sy = Double(photo.height) / Double(seen.imageSize.height)
        dot = DotCandidate(
          x: seen.x * sx, y: seen.y * sy, diameter: seen.diameter * max(sx, sy),
          colour: seen.colour, score: seen.score, imageSize: photo.size)
      }
      var dotFailure: ClaudeFailure?
      if let dot {
        var confirmation = DotConfirmation(dot: dot, position: dot.position)
        let crops = Geometry.verifyCrops(for: dot.box, in: photo.size)
        XCTAssertEqual(photo.paddedCrop(crops.close)?.size, crops.close.size, "the dot crop is not full size")
        lastRequests.append(ClaudeRequests.confirmDot(apiKey: key, model: model, cropJPEG: EndToEndTests.fakeJPEG))
        if let reply = network.confirmDot() {
          do {
            let parsed = try ClaudeRequests.parseVerify(status: reply.status, body: reply.body)
            confirmation.result = parsed.result
            result.usage = result.usage + parsed.usage
          } catch {
            dotFailure = parseFailure(error)
            result.usage = result.usage + ClaudeRequests.usage(fromReply: reply.body)
          }
        } else {
          dotFailure = .noConnection
        }
        result.dot = confirmation
        result.failure = dotFailure
        switch dotFailure {
        case nil:
          if Evidence.dotConfirmed(confirmation) { return result }
        case .refused, .truncated, .unreadable:
          break  // the full search still runs
        case .noConnection, .badKey, .rateLimited, .http, .timedOut:
          return result
        }
      }

      // Pass 1.
      let tiles = Tiler.tiles(for: photo.size) { rect in SceneGate.combFraction(of: photo, in: rect) }
      lastTiles = tiles
      guard !tiles.isEmpty else {
        result.view = .notAHive
        return result
      }
      var replies: [Geometry.TileReply] = []
      var firstFailure: ClaudeFailure?
      for tile in tiles {
        XCTAssertLessThanOrEqual(tile.rect.size.longSide, Tuning.tileMaxSide)
        XCTAssertLessThanOrEqual(tile.rect.size.visualTokens, Tuning.maxVisualTokens)
        lastRequests.append(
          ClaudeRequests.locate(
            apiKey: key, model: model, tileJPEG: EndToEndTests.fakeJPEG, tileSize: tile.rect.size))
        guard let reply = network.locate(tile) else {
          firstFailure = firstFailure ?? .noConnection
          continue
        }
        do {
          let parsed = try ClaudeRequests.parseLocate(
            status: reply.status, body: reply.body, tileSize: tile.rect.size)
          replies.append(Geometry.TileReply(tile: tile, result: parsed.result))
          result.usage = result.usage + parsed.usage
        } catch {
          firstFailure = firstFailure ?? parseFailure(error)
          result.usage = result.usage + ClaudeRequests.usage(fromReply: reply.body)
        }
      }
      result.failure = firstFailure ?? dotFailure
      guard !replies.isEmpty else { return result }
      result.view = Geometry.combinedView(replies.map(\.result))
      result.comb = Geometry.combinedComb(replies.map(\.result))
      var candidates = Geometry.mergedCandidates(from: replies, photoSize: photo.size)

      // Pass 2.
      for index in Geometry.indicesToVerify(in: candidates) {
        let crops = Geometry.verifyCrops(for: candidates[index].box, in: photo.size)
        XCTAssertEqual(crops.closeSentSize, PixelSize(width: Tuning.verifyCropSide, height: Tuning.verifyCropSide))
        // Both crops are full size and centred on the candidate, padded where they leave the photo.
        XCTAssertEqual(photo.paddedCrop(crops.context)?.size.width, Tuning.contextCropSide)
        XCTAssertEqual(photo.paddedCrop(crops.close)?.size, crops.close.size)
        XCTAssertEqual(Double(crops.close.x) + Double(crops.close.width) / 2, candidates[index].box.midX, accuracy: 0.5)
        lastRequests.append(
          ClaudeRequests.verify(
            apiKey: key, model: model, closeCropJPEG: EndToEndTests.fakeJPEG,
            contextCropJPEG: EndToEndTests.fakeJPEG))
        guard let reply = network.verify(candidates[index]) else { continue }
        if let parsed = try? ClaudeRequests.parseVerify(status: reply.status, body: reply.body) {
          candidates[index].verify = parsed.result
          result.usage = result.usage + parsed.usage
        } else {
          result.usage = result.usage + ClaudeRequests.usage(fromReply: reply.body)
        }
      }
      result.candidates = candidates
      return result
    }
  }

  /// A session whose scheduler has just asked for a photo of a steady comb frame.
  private func sessionReadyToScan(frame: PixelImage = EndToEndTests.combFrame) -> Session {
    let session = Session()
    XCTAssertNotNil(session.framesUntilCapture(frame), "the gate never opened long enough")
    return session
  }

  /// The queen and a drone on a 3024 x 4032 photo. The queen sits where the
  /// two upper tiles overlap, so both report her.
  private let queen = Bee(
    box: Box(x: 1400, y: 600, width: 30, height: 85), kind: "queen",
    reason: "Long tapered abdomen reaching past the wing tips.")
  private let drone = Bee(
    box: Box(x: 300, y: 1820, width: 40, height: 70), kind: "drone",
    reason: "Large and blunt-ended, with big eyes.")

  // MARK: Tests

  /// Coaching on grass, then comb held still, a photo, a full search over
  /// tiles with one bee on a seam, and "Queen, likely" at the right place.
  func testFullSearchFromGrassToQueenLikely() throws {
    let session = Session()

    // Grass: the gate is closed and the wearer is told why, once.
    let grass = session.frame(Self.grassFrame)
    XCTAssertEqual(grass.reason, .comb)
    session.frame(Self.grassFrame)
    XCTAssertEqual(session.spoken, ["I can't see comb"])
    XCTAssertFalse(session.photoWanted)

    // Comb, held still. The first comb frame differs from the grass before
    // it, so the gate needs a frame to settle and then `gateOpenTime` open.
    let needed = try XCTUnwrap(session.framesUntilCapture(Self.combFrame))
    XCTAssertGreaterThanOrEqual(needed, 3)
    XCTAssertEqual(session.ticks, 1)
    XCTAssertEqual(session.scheduler.phase, .capturing)
    XCTAssertNil(session.streamDot)

    // The photo: comb in the upper part, something grey below it.
    let photo = Self.photo(width: Tuning.assumedPhotoWidth, height: Tuning.assumedPhotoHeight, combRows: 2400)
    var network = Network()
    network.locate = { tile in Self.locateReply(for: tile, of: photo.size, bees: [self.queen, self.drone]) }
    network.verify = { candidate in
      candidate.kind == .queen ? Self.verifyReply("queen", "high") : Self.verifyReply("drone", "high")
    }
    session.scan(photo, network: network)

    // Six tiles cover the photo; the two that are nearly all grey are dropped.
    XCTAssertEqual(Tiler.tiles(for: photo.size).count, 6)
    XCTAssertEqual(session.lastTiles.map(\.index), [0, 1, 2, 3])

    // Four pass 1 requests and two pass 2 requests, all to the Messages API.
    XCTAssertEqual(session.lastRequests.count, 6)
    for request in session.lastRequests {
      XCTAssertEqual(request.url, Tuning.apiURL)
      XCTAssertEqual(request.headers["x-api-key"], "test-key")
      XCTAssertEqual(request.headers["anthropic-version"], Tuning.apiVersion)
      let body = try XCTUnwrap(try JSONSerialization.jsonObject(with: request.body) as? [String: Any])
      XCTAssertEqual(body["model"] as? String, "claude-opus-5-5")
    }

    // The queen was reported by two tiles and is one candidate, at her place
    // in the photo, with the surer tile's confidence.
    let result = try XCTUnwrap(session.lastResult)
    XCTAssertEqual(result.candidates.count, 2)
    XCTAssertEqual(result.candidates[0].box, queen.box)
    XCTAssertEqual(result.candidates[0].kind, .queen)
    XCTAssertEqual(result.candidates[0].confidence, .high)
    XCTAssertEqual(result.candidates[0].verify?.label, .queen)
    XCTAssertEqual(result.candidates[1].kind, .drone)
    XCTAssertEqual(result.candidates[1].verify?.label, .drone)
    XCTAssertEqual(result.view, .beesOnComb)
    XCTAssertEqual(result.comb, .brood)
    XCTAssertNil(result.failure)
    XCTAssertEqual(result.usage, TokenUsage(inputTokens: 6 * 4200, outputTokens: 6 * 100, requests: 6))
    XCTAssertGreaterThan(session.model.dollars(for: result.usage), 0)

    // The verdict, and the sentence.
    let assessment = try XCTUnwrap(session.lastAssessment)
    XCTAssertEqual(assessment.verdict, .queenLikely(GridPosition(row: .upper, column: .centre)))
    XCTAssertEqual(assessment.candidate?.box, queen.box)
    XCTAssertFalse(assessment.rescan)
    XCTAssertEqual(session.spoken, ["I can't see comb", "Queen, likely. Upper centre."])
    XCTAssertEqual(session.progressSounds, 2)

    // Quiet until the scene changes: more of the same frame says and does nothing.
    XCTAssertEqual(session.scheduler.phase, .quiet)
    XCTAssertNil(session.framesUntilCapture(Self.combFrame, limit: 4))
    XCTAssertEqual(session.spoken.count, 2)

    // The wearer turns the frame (the gate closes), then holds the other side still.
    session.frame(Self.grassFrame)
    XCTAssertEqual(session.history, [])
    XCTAssertNotNil(session.framesUntilCapture(Self.combFrame))
    XCTAssertEqual(session.ticks, 2)
  }

  /// The automatic rescan still promotes at realistic speeds: a 5 s photo
  /// transfer and a 12 s full search put the two captures well over
  /// `Tuning.promotionWindow` apart, but the window runs from the first
  /// verdict to the second capture.
  func testSlowRescanStillPromotes() throws {
    let session = sessionReadyToScan()
    session.captureSeconds = 5
    session.analysisSeconds = Tuning.fullSearchTarget
    let photo = Self.photo(width: 2000, height: 1500, combRows: 1500)
    let bee = Bee(box: Box(x: 1500, y: 300, width: 30, height: 85), kind: "queen", reason: "Long abdomen.")
    var network = Network()
    network.locate = { tile in Self.locateReply(for: tile, of: photo.size, bees: [bee]) }
    network.verify = { _ in Self.verifyReply("queen", "medium") }

    session.scan(photo, network: network)
    XCTAssertEqual(session.spoken, ["Possible queen, upper right. Move closer and hold still."])
    // The wearer takes a few seconds to act on "move closer".
    session.clock += 4
    XCTAssertNotNil(session.framesUntilCapture(Self.combFrame))
    session.scan(photo, network: network)

    let first = try XCTUnwrap(session.history.first), second = try XCTUnwrap(session.history.last)
    XCTAssertGreaterThan(second.time - first.time, Tuning.promotionWindow, "start to start is outside the window")
    XCTAssertLessThanOrEqual(Evidence.gap(from: first, to: second), Tuning.promotionWindow)
    XCTAssertEqual(session.spoken.last, "Queen, likely. Upper right.")
  }

  /// "Possible queen" asks for another photo by itself, and a second scan
  /// that agrees promotes it to "Queen, likely".
  func testPossibleQueenRescansAndSecondScanPromotes() throws {
    let session = sessionReadyToScan()
    let photo = Self.photo(width: 2000, height: 1500, combRows: 1500)
    let bee = Bee(box: Box(x: 1500, y: 300, width: 30, height: 85), kind: "queen", reason: "Long abdomen.")
    var network = Network()
    network.locate = { tile in Self.locateReply(for: tile, of: photo.size, bees: [bee]) }
    network.verify = { _ in Self.verifyReply("queen", "medium") }

    session.scan(photo, network: network)
    XCTAssertEqual(session.lastTiles.count, 2)
    XCTAssertEqual(session.spoken, ["Possible queen, upper right. Move closer and hold still."])
    XCTAssertEqual(session.lastAssessment?.rescan, true)
    // No scene change is needed for the rescan: the scheduler is watching again.
    XCTAssertEqual(session.scheduler.phase, .watching)

    XCTAssertNotNil(session.framesUntilCapture(Self.combFrame))
    session.scan(photo, network: network)
    XCTAssertEqual(session.history.count, 2)
    XCTAssertEqual(
      session.spoken,
      ["Possible queen, upper right. Move closer and hold still.", "Queen, likely. Upper right."])
    XCTAssertEqual(session.lastAssessment?.rescan, false)
    XCTAssertEqual(session.scheduler.phase, .quiet)
  }

  /// A paint dot seen in two stream frames and again in the photo goes to
  /// Claude as one crop; confirmed, it is "Marked queen" with no full search.
  func testDotSeenInStreamAndPhotoIsMarkedQueen() throws {
    let session = sessionReadyToScan(frame: Self.combFrameWithDot)
    let streamDot = try XCTUnwrap(session.streamDot, "the stream dot was not found in two consecutive frames")
    XCTAssertEqual(streamDot.colour, .blue)
    XCTAssertEqual(streamDot.x, 270, accuracy: 1.5)
    XCTAssertEqual(streamDot.y, 520, accuracy: 1.5)

    var photo = Self.photo(width: 1200, height: 1600, combRows: 1600)
    photo.fillDisc(centreX: 900, centreY: 1300, radius: 24, Self.thoraxBlack)
    photo.fillDisc(centreX: 900, centreY: 1300, radius: 9, Self.bluePaint)

    var network = Network()  // Pass 1 and pass 2 fail the test if they are called.
    network.confirmDot = { Self.verifyReply("cannot_tell", "medium", markVisible: true, markColour: "blue") }
    session.scan(photo, network: network)

    XCTAssertEqual(session.lastRequests.count, 1)
    let result = try XCTUnwrap(session.lastResult)
    XCTAssertEqual(result.dot?.dot.colour, .blue)
    XCTAssertEqual(result.dot?.result?.markColour, .blue)
    XCTAssertEqual(result.usage.requests, 1)
    XCTAssertEqual(session.spoken, ["Marked queen. Lower right."])
    XCTAssertEqual(session.scheduler.phase, .quiet)
  }

  /// With no signal the dot is still announced, unconfirmed, and the app
  /// asks for another look.
  func testDotWithNoSignalIsPossibleMarkedQueen() throws {
    let session = sessionReadyToScan(frame: Self.combFrameWithDot)
    // The photo misses the dot (she turned); the stream's sighting is carried
    // over, scaled to the photo: (270, 520) of 360 x 640 is the lower right.
    let photo = Self.photo(width: 1200, height: 1600, combRows: 1600)
    var network = Network()
    network.confirmDot = { nil }
    session.scan(photo, network: network)

    XCTAssertEqual(session.lastRequests.count, 1)
    XCTAssertEqual(session.lastResult?.failure, .noConnection)
    XCTAssertEqual(session.spoken, ["Possible marked queen, lower right. Move closer and hold still."])
    XCTAssertEqual(session.lastAssessment?.rescan, true)
  }

  /// A dot Claude does not back is not the end of the scan: the full search
  /// runs, so "no queen seen" is only said about a photo that was searched.
  func testRejectedDotFallsThroughToFullSearch() throws {
    let session = sessionReadyToScan(frame: Self.combFrameWithDot)
    let photo = Self.photo(width: 1200, height: 1600, combRows: 1600)
    var located = 0
    var network = Network()
    network.confirmDot = { Self.verifyReply("not_a_bee", "high") }
    network.locate = { tile in
      located += 1
      return Self.locateReply(for: tile, of: photo.size, bees: [], comb: "honey")
    }
    session.scan(photo, network: network)

    XCTAssertEqual(located, 1)
    XCTAssertEqual(session.lastRequests.count, 2)
    XCTAssertEqual(
      session.spoken,
      ["No queen seen on this side. This looks like a honey frame. She is more likely on brood."])
  }

  /// When Claude cannot be used the app says so, and never "no queen seen".
  func testFailuresAndBadPhotosAreSpokenAsCantTell() throws {
    let photo = Self.photo(width: 2000, height: 1500, combRows: 1500)
    let cases: [(name: String, locate: (Tile) -> Canned, expected: String)] = [
      (
        "one tile refused",
        { tile in
          tile.index == 1
            ? Self.message(["view": "bees_on_comb"], stopReason: "refusal")
            : Self.locateReply(for: tile, of: photo.size, bees: [])
        },
        "I couldn't check that photo. Try again."
      ),
      (
        "bad key",
        { _ in Self.apiError(401, type: "authentication_error", message: "invalid x-api-key") },
        "The API key isn't working. Check it in Settings on the phone."
      ),
      (
        "no connection",
        { _ in nil },
        "No signal."
      ),
      (
        "blurred photo",
        { tile in Self.locateReply(for: tile, of: photo.size, bees: [], view: "too_blurry", comb: "unclear") },
        "The photo was blurred. Hold still."
      ),
      (
        "malformed answer",
        { _ in (200, Data("not json".utf8)) },
        "I couldn't check that photo. Try again."
      ),
    ]
    // One gate run serves every case: the scheduler is a value, so each case
    // starts from a copy of the moment the photo was asked for.
    let ready = sessionReadyToScan()
    for item in cases {
      let session = Session()
      session.clock = ready.clock
      session.scheduler = ready.scheduler
      session.photoWanted = true
      var network = Network()
      network.locate = item.locate
      session.scan(photo, network: network)
      XCTAssertEqual(session.spoken, [item.expected], item.name)
      XCTAssertFalse(session.spoken.contains(Phrases.notOnThisSide), item.name)
      XCTAssertEqual(session.lastAssessment?.rescan, false, item.name)
    }
  }

  /// A photo with no comb colour in it is not sent anywhere.
  func testPhotoWithNoCombSendsNothing() {
    let session = sessionReadyToScan()
    let photo = Self.photo(width: 2000, height: 1500, combRows: 0)
    session.scan(photo, network: Network())
    XCTAssertEqual(session.lastRequests.count, 0)
    XCTAssertEqual(session.spoken, ["That doesn't look like a hive frame. Point at the comb."])
  }
}
