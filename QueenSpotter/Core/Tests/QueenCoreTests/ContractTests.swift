import XCTest

@testable import QueenCore

/// Checks on the contract files (Tuning, PixelImage, Types). Each later
/// package adds its own test file beside this one.
final class ContractTests: XCTestCase {

  func testTuningMatchesSpec() {
    XCTAssertEqual(Tuning.streamFrameRate, 7)
    XCTAssertEqual(Tuning.analysisInterval, 0.5)
    XCTAssertEqual(Tuning.gateOpenTime, 0.7)
    XCTAssertEqual(Tuning.coachingInterval, 6)
    XCTAssertEqual(Tuning.scanInterval, 5)
    XCTAssertEqual(Tuning.maxScansPerHour, 120)
    XCTAssertEqual(Tuning.tileMaxSide, 1792)
    XCTAssertEqual(Tuning.maxVisualTokens, 4784)
    XCTAssertEqual(Tuning.tileOverlap, 0.15)
    XCTAssertEqual(Tuning.maxVerifyCandidates, 4)
    XCTAssertEqual(Tuning.dotDiameterRange, 3...12)
    XCTAssertEqual(Tuning.combFraction, 0.4)
    XCTAssertEqual(Tuning.promotionWindow, 20)
    XCTAssertEqual(Tuning.offlineQueueTime, 60)
    // A full tile is 4096 tokens and fits under the limit.
    let tile = PixelSize(width: Tuning.tileMaxSide, height: Tuning.tileMaxSide)
    XCTAssertEqual(tile.visualTokens, 4096)
    XCTAssertLessThanOrEqual(tile.visualTokens, Tuning.maxVisualTokens)
  }

  func testBoxIntersectionOverUnion() {
    let a = Box(x: 0, y: 0, width: 10, height: 10)
    XCTAssertEqual(a.iou(a), 1)
    XCTAssertEqual(a.iou(Box(x: 10, y: 0, width: 10, height: 10)), 0)
    XCTAssertEqual(a.iou(Box(x: 5, y: 0, width: 10, height: 10)), 50.0 / 150.0, accuracy: 1e-12)
    XCTAssertEqual(a.iou(Box(x: 0, y: 0, width: 0, height: 10)), 0)
    XCTAssertEqual(Box(x: 1.2, y: 2.7, width: 3, height: 3).pixelRect, PixelRect(x: 1, y: 2, width: 4, height: 4))
  }

  func testTileCoordinateRoundTrip() {
    let tile = Tile(index: 3, rect: PixelRect(x: 1523, y: 3046, width: 1501, height: 986))
    let box = Box(x: 17, y: 230, width: 41, height: 88)
    XCTAssertEqual(tile.fromPhoto(tile.toPhoto(box)), box)
    XCTAssertEqual(tile.toPhoto(box).x, 1540)
  }

  func testGridPosition() {
    let size = PixelSize(width: 3000, height: 4000)
    let upperRight = GridPosition(x: 2900, y: 100, in: size)
    XCTAssertEqual(upperRight, GridPosition(row: .upper, column: .right, nearEdge: true))
    let centre = GridPosition(x: 1500, y: 2000, in: size)
    XCTAssertEqual(centre, GridPosition(row: .middle, column: .centre, nearEdge: false))
    XCTAssertTrue(centre.isSameOrAdjacent(to: upperRight))
    let lowerLeft = GridPosition(row: .lower, column: .left)
    XCTAssertFalse(lowerLeft.isSameOrAdjacent(to: upperRight))
  }

  func testMarkColourYears() {
    XCTAssertEqual(MarkColour.forBirthYear(2021), .white)
    XCTAssertEqual(MarkColour.forBirthYear(2026), .white)
    XCTAssertEqual(MarkColour.forBirthYear(2027), .yellow)
    XCTAssertEqual(MarkColour.forBirthYear(2023), .red)
    XCTAssertEqual(MarkColour.forBirthYear(2024), .green)
    XCTAssertEqual(MarkColour.forBirthYear(2025), .blue)
    XCTAssertEqual(MarkColour.forBirthYear(2030), .blue)
    XCTAssertTrue(MarkColour.any.accepts(.red))
    XCTAssertFalse(MarkColour.blue.accepts(.red))
  }

  func testLocateResultDecodesSpecJSON() throws {
    let json = """
      {"view":"bees_on_comb","comb":"brood","candidates":[
        {"x":120,"y":340,"width":80,"height":36,"kind":"queen","confidence":"medium","reason":"Long tapered abdomen."}]}
      """
    let result = try JSONDecoder().decode(LocateResult.self, from: Data(json.utf8))
    XCTAssertEqual(result.view, .beesOnComb)
    XCTAssertEqual(result.comb, .brood)
    XCTAssertEqual(result.candidates.first?.box, Box(x: 120, y: 340, width: 80, height: 36))
    XCTAssertEqual(result.candidates.first?.confidence, .medium)
    let again = try JSONDecoder().decode(LocateResult.self, from: JSONEncoder().encode(result))
    XCTAssertEqual(again, result)
  }

  func testVerifyResultDecodes() throws {
    let json = #"{"label":"not_a_bee","confidence":"high","mark_visible":true,"mark_colour":"blue","reason":"A blue pin."}"#
    let result = try JSONDecoder().decode(VerifyResult.self, from: Data(json.utf8))
    XCTAssertEqual(result, VerifyResult(label: .notABee, confidence: .high, markVisible: true, markColour: .blue, reason: "A blue pin."))
    let bare = try JSONDecoder().decode(VerifyResult.self, from: Data(#"{"label":"queen","confidence":"low","mark_colour":null}"#.utf8))
    XCTAssertEqual(bare, VerifyResult(label: .queen, confidence: .low))
  }

  func testVerdictAndScanResultRoundTripThroughJSON() throws {
    let position = GridPosition(row: .lower, column: .left)
    let scan = ScanResult(
      time: 12.5, photoSize: PixelSize(width: 3024, height: 4032),
      candidates: [
        ScanCandidate(
          box: Box(x: 1, y: 2, width: 3, height: 4), kind: .queen, confidence: .high, reason: "r",
          position: position, verify: VerifyResult(label: .queen, confidence: .medium))
      ],
      view: .beesOnComb, comb: .honey, failure: .rateLimited(retryAfter: 3),
      usage: TokenUsage(inputTokens: 10, outputTokens: 2, requests: 1))
    XCTAssertEqual(try JSONDecoder().decode(ScanResult.self, from: JSONEncoder().encode(scan)), scan)
    var later = scan
    later.finishedTime = 20
    later.dotOnly = true
    later.failure = .timedOut
    XCTAssertEqual(try JSONDecoder().decode(ScanResult.self, from: JSONEncoder().encode(later)), later)
    XCTAssertEqual(later.endTime, 20)
    XCTAssertEqual(scan.endTime, 12.5)
    // A record saved before `finishedTime` and `dotOnly` existed still decodes.
    let old = #"{"time":3,"photoSize":{"width":4,"height":5},"candidates":[],"view":"bees_on_comb","comb":"brood","usage":{"inputTokens":1,"outputTokens":2,"requests":1}}"#
    let decoded = try JSONDecoder().decode(ScanResult.self, from: Data(old.utf8))
    XCTAssertNil(decoded.finishedTime)
    XCTAssertFalse(decoded.dotOnly)
    XCTAssertEqual(decoded.usage.inputTokens, 1)
    let verdicts: [Verdict] = [
      .markedQueen(position), .queenLikely(position), .possibleQueen(position, marked: true),
      .notOnThisSide, .cantTell(.tooFar),
    ]
    XCTAssertEqual(try JSONDecoder().decode([Verdict].self, from: JSONEncoder().encode(verdicts)), verdicts)
    XCTAssertEqual(verdicts.map(\.level), [3, 2, 1, 0, 0])
    XCTAssertEqual(verdicts.map(\.wantsRescan), [false, false, true, false, false])
    XCTAssertTrue(Confidence.low < .medium && Confidence.medium < .high)
    XCTAssertEqual(Confidence.medium.promoted, .high)
  }

  func testClaudeModels() {
    XCTAssertEqual(ClaudeModel.opus.id, "claude-opus-5-5")
    XCTAssertEqual(ClaudeModel.sonnet.id, "claude-sonnet-5-5")
    XCTAssertEqual(ClaudeModel.haiku.id, "claude-haiku-5-5")
    XCTAssertEqual(ClaudeModel.allCases.map(\.supportsFallbacks), [true, true, false])
    XCTAssertEqual(Tuning.defaultModel, .opus)
  }

  func testPixelImageAccessAndFormats() throws {
    XCTAssertNil(PixelImage(width: 2, height: 2, bytes: [0, 0, 0]))
    XCTAssertNil(PixelImage(width: 2, height: 2, bytesPerRow: 4, bytes: [UInt8](repeating: 0, count: 16)))
    // 2 x 1, padded rows, BGRA: first pixel is pure red, second pure blue.
    let padded = try XCTUnwrap(
      PixelImage(width: 2, height: 1, bytesPerRow: 12, format: .bgra, bytes: [0, 0, 255, 255, 255, 0, 0, 255, 9, 9, 9, 9]))
    XCTAssertEqual(padded.pixel(x: 0, y: 0), RGB(255, 0, 0))
    XCTAssertEqual(padded.pixel(x: 1, y: 0), RGB(0, 0, 255))
    XCTAssertNil(padded.pixel(x: 2, y: 0))
    XCTAssertEqual(padded.rgb(x: 7, y: -3), RGB(0, 0, 255))
    let rgba = padded.converted(to: .rgba)
    XCTAssertEqual(rgba.bytes, [255, 0, 0, 255, 0, 0, 255, 255])
    XCTAssertEqual(RGB.white.luma, 255)
    XCTAssertEqual(RGB.black.luma, 0)
    XCTAssertEqual(padded.lumaPlane(), [RGB(255, 0, 0).luma, RGB(0, 0, 255).luma])
  }

  func testHSV() {
    XCTAssertEqual(RGB(255, 0, 0).hsv, HSV(h: 0, s: 1, v: 1))
    XCTAssertEqual(RGB(0, 255, 0).hsv.h, 120, accuracy: 1e-9)
    XCTAssertEqual(RGB(0, 0, 255).hsv.h, 240, accuracy: 1e-9)
    XCTAssertEqual(RGB(128, 128, 128).hsv.s, 0)
    for colour in [RGB(200, 150, 40), RGB(10, 200, 90), RGB(77, 3, 250), RGB(255, 255, 255), RGB(0, 0, 0)] {
      XCTAssertEqual(colour.hsv.rgb, colour)
    }
  }

  func testCropAndResize() throws {
    var image = PixelImage.solid(width: 8, height: 6, colour: .black)
    image.fillRect(PixelRect(x: 4, y: 0, width: 4, height: 6), .white)
    let crop = try XCTUnwrap(image.crop(PixelRect(x: 3, y: 4, width: 10, height: 10)))
    XCTAssertEqual(crop.size, PixelSize(width: 5, height: 2))
    XCTAssertEqual(crop.pixel(x: 0, y: 0), .black)
    XCTAssertEqual(crop.pixel(x: 1, y: 1), .white)
    XCTAssertNil(image.crop(PixelRect(x: 8, y: 0, width: 4, height: 4)))

    let half = image.downscaledBox(by: 2)
    XCTAssertEqual(half.size, PixelSize(width: 4, height: 3))
    XCTAssertEqual(half.pixel(x: 1, y: 0), .black)
    XCTAssertEqual(half.pixel(x: 2, y: 0), .white)
    // A block straddling the edge averages to mid grey.
    XCTAssertEqual(image.downscaledBox(by: 8).pixel(x: 0, y: 0), RGB(128, 128, 128))
    XCTAssertEqual(image.downscaled(maxSide: 4).size, PixelSize(width: 4, height: 3))
    XCTAssertEqual(image.downscaled(maxSide: 100), image)

    let near = image.resizedNearest(width: 4, height: 3)
    XCTAssertEqual(near.pixel(x: 1, y: 2), .black)
    XCTAssertEqual(near.pixel(x: 2, y: 2), .white)
    let doubled = image.resizedNearest(width: 16, height: 12)
    XCTAssertEqual(doubled.pixel(x: 7, y: 11), .black)
    XCTAssertEqual(doubled.pixel(x: 8, y: 11), .white)
  }

  func testSyntheticDrawingIsRepeatable() {
    var image = PixelImage.noise(width: 64, height: 64, base: RGB(60, 45, 30), amplitude: 10, seed: 7)
    XCTAssertEqual(image, PixelImage.noise(width: 64, height: 64, base: RGB(60, 45, 30), amplitude: 10, seed: 7))
    XCTAssertNotEqual(image, PixelImage.noise(width: 64, height: 64, base: RGB(60, 45, 30), amplitude: 10, seed: 8))

    image.fillDisc(centreX: 32, centreY: 32, radius: 4, RGB(0, 0, 255))
    XCTAssertEqual(image.pixel(x: 32, y: 32), RGB(0, 0, 255))
    XCTAssertEqual(image.pixel(x: 29, y: 32), RGB(0, 0, 255))
    XCTAssertNotEqual(image.pixel(x: 37, y: 32), RGB(0, 0, 255))
    var count = 0
    for y in 0..<64 {
      for x in 0..<64 where image.pixel(x: x, y: y) == RGB(0, 0, 255) { count += 1 }
    }
    // Area of a radius 4 disc is about 50 pixels.
    XCTAssertEqual(Double(count), Double.pi * 16, accuracy: 6)

    // Drawing outside the image is ignored, not a crash.
    image.fillDisc(centreX: -50, centreY: 500, radius: 10, .white)
    image.fillRect(PixelRect(x: 60, y: 60, width: 100, height: 100), .white)
    XCTAssertEqual(image.pixel(x: 63, y: 63), .white)

    let flat = PixelImage.solid(width: 16, height: 16, colour: RGB(90, 90, 90))
    XCTAssertEqual(flat.boxBlurred(radius: 2), flat)
    XCTAssertEqual(flat.meanLuma(), Double(RGB(90, 90, 90).luma))
  }
}
