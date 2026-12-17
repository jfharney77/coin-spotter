import XCTest

@testable import QueenCore

/// The phone's own look at a still photo: sharp comb passes, blur and bad
/// light fail before anything is sent, and a photo soft in one part is still
/// searched, with the soft tiles left out.
final class PhotoCheckTests: XCTestCase {
  private let wax = RGB(205, 150, 60)
  private let bee = RGB(45, 28, 12)

  /// Bees on wax: dark worker-sized ellipses, sharp-edged.
  private func comb(width: Int = 1600, height: Int = 1200, seed: UInt64 = 3) -> PixelImage {
    var image = PixelImage(width: width, height: height, fill: wax)
    var generator = SeededGenerator(seed: seed)
    for _ in 0..<(width * height / 1500) {
      image.fillEllipse(
        centreX: generator.unit() * Double(width), centreY: generator.unit() * Double(height),
        radiusX: 26, radiusY: 9, angle: generator.unit() * Double.pi, bee)
    }
    return image
  }

  /// Blur in every direction, as from focus or a diagonal shake. (These
  /// drawn bees have far more contrast than real ones, and a blur along one
  /// axis only leaves the edges across it sharp, so a one-way blur of the
  /// same length does not take this picture under the threshold. See
  /// `eval/report/sharpness.md` for what the threshold catches on photos.)
  private func blurred(_ image: PixelImage) -> PixelImage {
    image.boxBlurred(radius: 4)
  }

  func testSharpCombPasses() {
    let check = PhotoCheck.assess(comb())
    XCTAssertEqual(check.quality, .good)
    XCTAssertEqual(check.cells.count, Tuning.photoCheckGrid * Tuning.photoCheckGrid)
    XCTAssertEqual(check.combCells, check.cells.count)
    XCTAssertEqual(check.softCells, 0)
    XCTAssertGreaterThan(check.sharpness, Tuning.photoMinSharpness)
  }

  func testBlurFails() {
    let sharp = comb(width: 800, height: 600)
    let check = PhotoCheck.assess(blurred(sharp))
    XCTAssertEqual(check.quality, .blurred)
    XCTAssertLessThan(check.sharpness, Tuning.photoMinSharpness)
    XCTAssertGreaterThan(PhotoCheck.assess(sharp).sharpness, check.sharpness * 3)
  }

  func testHalfSharpHalfBlurredPassesWithTheSoftCellsFlagged() throws {
    let sharp = comb(width: 800, height: 600)
    let blurred = blurred(sharp)
    // Left three columns of cells sharp, the right column blurred.
    var photo = sharp
    for y in 0..<photo.height {
      for x in 600..<photo.width { photo.setPixel(x: x, y: y, blurred.rgb(x: x, y: y)) }
    }
    let check = PhotoCheck.assess(photo)
    XCTAssertEqual(check.quality, .good)
    XCTAssertEqual(check.softCells, Tuning.photoCheckGrid)
    for cell in check.cells {
      XCTAssertEqual(cell.isSoft, cell.rect.x >= 600, "cell at \(cell.rect.x), \(cell.rect.y)")
    }
    // A tile inside the blurred strip is soft; one that reaches sharp comb is not.
    XCTAssertTrue(check.isSoft(PixelRect(x: 600, y: 0, width: 200, height: 600)))
    XCTAssertFalse(check.isSoft(PixelRect(x: 300, y: 0, width: 500, height: 600)))
    XCTAssertFalse(check.isSoft(PixelRect(x: 0, y: 0, width: 400, height: 600)))
  }

  func testLightIsJudgedBeforeBlur() {
    XCTAssertEqual(PhotoCheck.assess(PixelImage(width: 400, height: 300, fill: RGB(12, 9, 5))).quality, .tooDark)
    XCTAssertEqual(PhotoCheck.assess(PixelImage(width: 400, height: 300, fill: RGB(250, 250, 245))).quality, .tooBright)
  }

  func testGrassIsNotComb() {
    let check = PhotoCheck.assess(PixelImage(width: 400, height: 300, fill: RGB(60, 140, 50)))
    XCTAssertEqual(check.quality, .notComb)
    XCTAssertEqual(check.combCells, 0)
  }

  /// A dense dark cluster has little edge detail even when sharp, so the
  /// blur verdict is never given on only a cell or two of comb.
  func testNeverCalledBlurredOnTwoCombCells() {
    var photo = PixelImage(width: 800, height: 600, fill: RGB(70, 150, 60))
    // Two cells of plain wax (no detail at all) in a photo of grass.
    photo.fillRect(PixelRect(x: 0, y: 0, width: 400, height: 150), wax)
    let check = PhotoCheck.assess(photo)
    XCTAssertEqual(check.combCells, 2)
    XCTAssertEqual(check.quality, .good)
  }

  func testAssessmentSurvivesCoding() throws {
    let check = PhotoCheck.assess(comb(width: 400, height: 300))
    let decoded = try JSONDecoder().decode(PhotoAssessment.self, from: JSONEncoder().encode(check))
    XCTAssertEqual(decoded, check)
  }

  /// A scan saved before the photo check existed still loads.
  func testOldScanResultDecodes() throws {
    let old = ScanResult(time: 1, photoSize: PixelSize(width: 10, height: 10))
    var object = try XCTUnwrap(
      JSONSerialization.jsonObject(with: JSONEncoder().encode(old)) as? [String: Any])
    object.removeValue(forKey: "photoCheck")
    object.removeValue(forKey: "softTilesDropped")
    let decoded = try JSONDecoder().decode(ScanResult.self, from: JSONSerialization.data(withJSONObject: object))
    XCTAssertNil(decoded.photoCheck)
    XCTAssertEqual(decoded.softTilesDropped, 0)
  }

  // MARK: What Evidence and Phrases make of it

  private func scan(_ quality: PhotoQuality) -> ScanResult {
    ScanResult(
      time: 10, photoSize: PixelSize(width: 3024, height: 4032),
      photoCheck: PhotoAssessment(quality: quality, sharpness: 0, meanLuma: 100, cells: []))
  }

  func testEachFailureHasItsVerdict() {
    XCTAssertEqual(Evidence.assess([scan(.blurred)]).verdict, .cantTell(.blurry))
    XCTAssertEqual(Evidence.assess([scan(.tooDark)]).verdict, .cantTell(.tooDark))
    XCTAssertEqual(Evidence.assess([scan(.tooBright)]).verdict, .cantTell(.tooBright))
    XCTAssertEqual(Evidence.assess([scan(.notComb)]).verdict, .cantTell(.notAHive))
    XCTAssertEqual(Evidence.assess([scan(.good)]).verdict, .notOnThisSide)
  }

  func testOnlyABlurredPhotoIsRetakenAndOnlySoOften() {
    XCTAssertTrue(Evidence.assess([scan(.blurred)]).rescan)
    XCTAssertFalse(Evidence.assess([scan(.tooDark)]).rescan)
    XCTAssertFalse(Evidence.assess([scan(.notComb)]).rescan)
    let many = Array(repeating: scan(.blurred), count: Tuning.maxAutomaticRescans + 1)
    XCTAssertFalse(Evidence.assess(many).rescan)
  }

  func testNoQueenSeenIsNarrowedWhenSoftTilesWereDropped() {
    var result = scan(.good)
    result.softTilesDropped = 2
    let assessment = Evidence.assess([result])
    XCTAssertEqual(assessment.verdict, .notOnThisSide)
    XCTAssertEqual(assessment.sharpPartOnly, true)
    XCTAssertEqual(Phrases.sentence(for: assessment), "No queen seen in the sharp part of this side.")
    XCTAssertEqual(Phrases.sentence(for: Evidence.assess([scan(.good)])), Phrases.notOnThisSide)
  }
}
