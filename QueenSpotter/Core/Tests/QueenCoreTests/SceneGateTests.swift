import XCTest

@testable import QueenCore

/// SceneGate on synthetic pictures: one that should open the gate, and one
/// for each way it should stay closed.
final class SceneGateTests: XCTestCase {

  // Half stream size, so the tests stay quick in a debug build while the
  // gate still shrinks the frame before measuring, as it does on real frames.
  private let width = 360
  private let height = 640

  private let wax = RGB(205, 150, 60)
  private let beeBrown = RGB(45, 28, 12)

  /// A wax-coloured frame covered in dark, bee-sized ellipses at random
  /// angles, with a little sensor noise. A worker in the stream is about
  /// 16 to 24 pixels long and a third as wide.
  private func combImage(seed: UInt64 = 1, offsetX: Double = 0) -> PixelImage {
    var image = PixelImage.solid(width: width, height: height, colour: wax)
    var generator = SeededGenerator(seed: seed)
    for _ in 0..<1400 {
      let x = generator.unit() * Double(width + 80) - 40 + offsetX
      let y = generator.unit() * Double(height)
      let angle = generator.unit() * Double.pi
      image.fillEllipse(centreX: x, centreY: y, radiusX: 10, radiusY: 3.5, angle: angle, beeBrown)
    }
    image.addNoise(amplitude: 6, seed: seed &+ 100)
    return image
  }

  /// Bright green blades on darker green: textured and sharp, but not comb.
  private func grassImage() -> PixelImage {
    var image = PixelImage.solid(width: width, height: height, colour: RGB(60, 140, 50))
    var generator = SeededGenerator(seed: 7)
    for _ in 0..<1400 {
      let x = generator.unit() * Double(width)
      let y = generator.unit() * Double(height)
      let angle = Double.pi / 2 + (generator.unit() - 0.5) * 0.6
      image.fillEllipse(centreX: x, centreY: y, radiusX: 12, radiusY: 3, angle: angle, RGB(120, 210, 90))
    }
    image.addNoise(amplitude: 6, seed: 8)
    return image
  }

  // MARK: Opens

  func testCombImageOpensGate() {
    let image = combImage()
    let state = SceneGate.evaluate(current: image, previous: image)
    XCTAssertTrue(state.isOpen, "failures: \(state.failures), metrics: \(String(describing: state.metrics))")
    XCTAssertNil(state.reason)

    let metrics = try! XCTUnwrap(state.metrics)
    XCTAssertGreaterThanOrEqual(metrics.combFraction, Tuning.combFraction)
    XCTAssertGreaterThan(metrics.sharpness, Tuning.minSharpness)
    XCTAssertEqual(metrics.motion, 0)
    XCTAssertGreaterThanOrEqual(metrics.beeTexture, Tuning.minBeeTextureEnergy)
  }

  func testFirstFrameHasNoMotionAndPassesSteady() {
    let state = SceneGate.evaluate(current: combImage(), previous: nil)
    XCTAssertTrue(state.isOpen, "failures: \(state.failures)")
    XCTAssertNil(state.metrics?.motion)
  }

  func testSensorNoiseBetweenFramesStillCountsAsSteady() {
    // The same scene with fresh noise, as two real frames of a still view are.
    var previous = combImage()
    previous.addNoise(amplitude: 4, seed: 55)
    let state = SceneGate.evaluate(current: combImage(), previous: previous)
    XCTAssertTrue(state.isOpen, "failures: \(state.failures), metrics: \(String(describing: state.metrics))")
  }

  func testByteOrderAndRowPaddingDoNotChangeTheAnswer() {
    let rgba = combImage()
    let bgra = rgba.converted(to: .bgra)
    let a = SceneGate.evaluate(current: rgba, previous: rgba)
    let b = SceneGate.evaluate(current: bgra, previous: bgra)
    XCTAssertEqual(a, b)
  }

  // MARK: Closes, and says why

  func testGrassClosesGateForComb() {
    let image = grassImage()
    let state = SceneGate.evaluate(current: image, previous: image)
    XCTAssertFalse(state.isOpen)
    XCTAssertEqual(state.reason, .comb)
    // Grass is sharp, still and textured; colour is the only thing wrong.
    XCTAssertEqual(state.failures, [.comb], "metrics: \(String(describing: state.metrics))")
  }

  func testBlurredImageClosesGateForSharp() {
    // A heavy blur. The gate measures sharpness on a shrunk copy of the frame
    // and the drawn bees have far more contrast than real ones, so a light
    // blur of this picture stays above the (untuned) threshold.
    let image = combImage().boxBlurred(radius: 8)
    let state = SceneGate.evaluate(current: image, previous: image)
    XCTAssertFalse(state.isOpen)
    XCTAssertEqual(state.reason, .sharp, "failures: \(state.failures), metrics: \(String(describing: state.metrics))")
    XCTAssertFalse(state.failures.contains(.comb))
    XCTAssertFalse(state.failures.contains(.steady))
  }

  func testShiftedImageClosesGateForSteady() {
    // The same frame of bees, moved 14 pixels sideways between two looks.
    let previous = combImage(offsetX: 0)
    let current = combImage(offsetX: 14)
    let state = SceneGate.evaluate(current: current, previous: previous)
    XCTAssertFalse(state.isOpen)
    XCTAssertEqual(state.failures, [.steady], "metrics: \(String(describing: state.metrics))")
    XCTAssertGreaterThanOrEqual(try XCTUnwrap(state.metrics?.motion), Tuning.maxMotion)
  }

  func testFlatCombColouredImageFailsSharpAndClose() {
    // Bare wax with nothing on it: the right colour, but nothing to focus on
    // and nothing bee-sized.
    let image = PixelImage.solid(width: width, height: height, colour: wax)
    let state = SceneGate.evaluate(current: image, previous: image)
    XCTAssertFalse(state.isOpen)
    XCTAssertEqual(state.failures, [.sharp, .close])
    XCTAssertEqual(state.metrics?.beeTexture, 0)
  }

  func testFineSpeckleWithoutBeeSizedTextureClosesGateForClose() {
    // Bees too far away shrink to speckle: sharp and comb-coloured, but all
    // the detail is finer than a bee. The coaching must be "Move closer".
    let image = PixelImage.noise(width: width, height: height, base: RGB(150, 105, 45), amplitude: 60, seed: 3)
    let state = SceneGate.evaluate(current: image, previous: image)
    XCTAssertFalse(state.isOpen)
    XCTAssertEqual(state.failures, [.close], "metrics: \(String(describing: state.metrics))")
  }

  func testDarkImageIsCoachedAsDarkFirst() {
    var image = PixelImage.solid(width: width, height: height, colour: RGB(12, 9, 5))
    image.addNoise(amplitude: 3, seed: 4)
    let state = SceneGate.evaluate(current: image, previous: image)
    XCTAssertEqual(state.reason, .dark)
  }

  func testBlownOutImageIsCoachedAsBrightFirst() {
    let image = PixelImage.solid(width: width, height: height, colour: RGB(250, 250, 245))
    let state = SceneGate.evaluate(current: image, previous: image)
    XCTAssertEqual(state.reason, .bright)
    XCTAssertTrue(state.failures.contains(.comb))
  }

  func testPreviousFrameOfAnotherSizeIsIgnored() {
    let previous = PixelImage.solid(width: 100, height: 100, colour: .black)
    let state = SceneGate.evaluate(current: combImage(), previous: previous)
    XCTAssertNil(state.metrics?.motion)
    XCTAssertFalse(state.failures.contains(.steady))
  }

  // MARK: Thresholds

  func testFailuresFollowTuningThresholdsAndCoachingOrder() {
    let good = GateMetrics(
      combFraction: Tuning.combFraction,
      sharpness: Tuning.minSharpness + 1,
      motion: Tuning.maxMotion - 0.1,
      beeTexture: Tuning.minBeeTextureEnergy,
      meanLuma: (Tuning.tooDarkLuma + Tuning.tooBrightLuma) / 2
    )
    XCTAssertEqual(SceneGate.failures(for: good), [])

    var bad = good
    bad.combFraction = Tuning.combFraction - 0.01
    bad.sharpness = Tuning.minSharpness
    bad.motion = Tuning.maxMotion
    bad.beeTexture = Tuning.minBeeTextureEnergy - 0.01
    bad.meanLuma = Tuning.tooDarkLuma - 1
    XCTAssertEqual(SceneGate.failures(for: bad), [.dark, .comb, .sharp, .steady, .close])

    bad.meanLuma = Tuning.tooBrightLuma + 1
    XCTAssertEqual(SceneGate.failures(for: bad).first, .bright)
  }

  // MARK: Colour test

  func testCombColours() {
    XCTAssertTrue(SceneGate.isCombColoured(wax))
    XCTAssertTrue(SceneGate.isCombColoured(RGB(230, 180, 70)), "honey")
    XCTAssertTrue(SceneGate.isCombColoured(beeBrown), "bee")
    XCTAssertTrue(SceneGate.isCombColoured(RGB(40, 40, 45)), "a dark bee counts whatever its hue")

    XCTAssertFalse(SceneGate.isCombColoured(RGB(80, 170, 60)), "grass")
    XCTAssertFalse(SceneGate.isCombColoured(RGB(110, 160, 230)), "sky")
    XCTAssertFalse(SceneGate.isCombColoured(.white), "bee suit")
    XCTAssertFalse(SceneGate.isCombColoured(.black), "deep shadow")
    XCTAssertFalse(SceneGate.isCombColoured(RGB(150, 150, 150)), "grey")
  }

  // MARK: Per-region comb test

  func testCombFractionOfRegions() {
    // Left half wax, right half grass.
    var image = PixelImage.solid(width: 400, height: 200, colour: RGB(80, 170, 60))
    image.fillRect(PixelRect(x: 0, y: 0, width: 200, height: 200), wax)

    XCTAssertEqual(SceneGate.combFraction(of: image), 0.5, accuracy: 0.01)
    XCTAssertEqual(SceneGate.combFraction(of: image, in: PixelRect(x: 0, y: 0, width: 200, height: 200)), 1)
    XCTAssertEqual(SceneGate.combFraction(of: image, in: PixelRect(x: 200, y: 0, width: 200, height: 200)), 0)
    XCTAssertEqual(
      SceneGate.combFraction(of: image, in: PixelRect(x: 150, y: 50, width: 200, height: 100)), 0.25,
      accuracy: 0.01)
  }

  func testCombFractionClampsAndHandlesRegionsOutsideTheImage() {
    let image = PixelImage.solid(width: 50, height: 50, colour: wax)
    XCTAssertEqual(SceneGate.combFraction(of: image, in: PixelRect(x: -20, y: -20, width: 40, height: 40)), 1)
    XCTAssertEqual(SceneGate.combFraction(of: image, in: PixelRect(x: 60, y: 0, width: 10, height: 10)), 0)
    XCTAssertEqual(SceneGate.combFraction(of: image, in: PixelRect(x: 0, y: 0, width: 0, height: 10)), 0)
  }

  func testCombFractionSamplesLargeRegions() {
    // Photo-tile sized: far more pixels than the sampling grid reads, and the
    // sampled answer must still match the true fraction.
    let side = Tuning.tileMaxSide
    var image = PixelImage.solid(width: side, height: side, colour: RGB(80, 170, 60))
    image.fillRect(PixelRect(x: 0, y: 0, width: side, height: side * 3 / 10), wax)
    let fraction = SceneGate.combFraction(of: image)
    XCTAssertEqual(fraction, 0.3, accuracy: 0.02)
    XCTAssertGreaterThanOrEqual(fraction, Tuning.tileMinCombFraction)
  }

  func testCombFractionDecidesWhichTilesToDrop() {
    let comb = combImage()
    let grass = grassImage()
    XCTAssertGreaterThanOrEqual(SceneGate.combFraction(of: comb), Tuning.tileMinCombFraction)
    XCTAssertLessThan(SceneGate.combFraction(of: grass), Tuning.tileMinCombFraction)
  }
}
