import XCTest

@testable import QueenCore

final class DotFinderTests: XCTestCase {

  // MARK: Test pictures

  /// Paint colours as they might look through the camera: vivid, not pure.
  private let paintRGB: [MarkColour: RGB] = [
    .white: RGB(240, 240, 238),
    .yellow: RGB(235, 205, 35),
    .red: RGB(215, 35, 40),
    .green: RGB(45, 185, 75),
    .blue: RGB(45, 95, 225),
  ]

  private let thoraxBlack = RGB(26, 22, 20)

  /// A dark, busy picture standing in for bees on comb: dark brown ground,
  /// many bee-sized ellipses with orange-brown striped abdomens and black
  /// thoraxes, and brightness noise over everything. It contains no paint.
  private func beeTexture(width: Int = 240, height: Int = 240, seed: UInt64 = 7) -> PixelImage {
    var image = PixelImage.solid(width: width, height: height, colour: RGB(58, 42, 26))
    var generator = SeededGenerator(seed: seed)
    for _ in 0..<(width * height / 900) {
      let x = generator.unit() * Double(width), y = generator.unit() * Double(height)
      let angle = generator.unit() * Double.pi
      // Abdomen, with two lighter bands across it, then the thorax in front.
      image.fillEllipse(centreX: x, centreY: y, radiusX: 11, radiusY: 5, angle: angle, RGB(70, 45, 22))
      image.fillEllipse(centreX: x, centreY: y, radiusX: 2, radiusY: 5, angle: angle, RGB(150, 95, 35))
      image.fillEllipse(
        centreX: x - 5 * cos(angle), centreY: y - 5 * sin(angle), radiusX: 1.5, radiusY: 4, angle: angle,
        RGB(140, 88, 30))
      image.fillDisc(centreX: x + 12 * cos(angle), centreY: y + 12 * sin(angle), radius: 4.5, thoraxBlack)
    }
    image.addNoise(amplitude: 10, seed: seed &+ 1)
    return image
  }

  /// Draws a marked thorax: a black disc with a paint dot `diameter` pixels across in its middle.
  private func drawMarkedThorax(
    on image: inout PixelImage, x: Double, y: Double, diameter: Double, colour: MarkColour
  ) {
    image.fillDisc(centreX: x, centreY: y, radius: diameter + 2, thoraxBlack)
    image.fillDisc(centreX: x, centreY: y, radius: diameter / 2, paintRGB[colour]!)
  }

  /// A centre that makes `fillDisc` draw a disc exactly `diameter` pixels
  /// across: on a pixel corner for even sizes, on a pixel centre for odd ones.
  private func centre(_ whole: Int, diameter: Int) -> Double {
    diameter % 2 == 0 ? Double(whole) : Double(whole) + 0.5
  }

  // MARK: Finding dots

  func testBeeTextureAloneHasNoDots() {
    for seed in [1, 2, 3, 4, 5] as [UInt64] {
      let image = beeTexture(seed: seed)
      XCTAssertEqual(DotFinder.stream().find(in: image), [], "seed \(seed)")
      XCTAssertEqual(DotFinder.photo().find(in: image), [], "seed \(seed)")
    }
  }

  func testFindsEachColourAtEachStreamSize() {
    for colour in MarkColour.paints {
      for diameter in [3, 4, 6, 9, 12] {
        var image = beeTexture()
        let x = centre(120, diameter: diameter), y = centre(90, diameter: diameter)
        drawMarkedThorax(on: &image, x: x, y: y, diameter: Double(diameter), colour: colour)
        image.addNoise(amplitude: 8, seed: 99)

        let dots = DotFinder.stream().find(in: image)
        let label = "\(colour) \(diameter) px"
        XCTAssertEqual(dots.count, 1, label)
        guard let dot = dots.first else { continue }
        XCTAssertEqual(dot.colour, colour, label)
        XCTAssertEqual(dot.x, x, accuracy: 1, label)
        XCTAssertEqual(dot.y, y, accuracy: 1, label)
        XCTAssertEqual(dot.diameter, Double(diameter), accuracy: 1, label)
        XCTAssertEqual(dot.imageSize, image.size, label)
        XCTAssertGreaterThan(dot.score, 0, label)
        XCTAssertLessThanOrEqual(dot.score, 1, label)
      }
    }
  }

  func testFindsAllFiveInOnePicture() {
    var image = beeTexture(width: 320, height: 240)
    for (index, colour) in MarkColour.paints.enumerated() {
      drawMarkedThorax(on: &image, x: Double(40 + index * 60), y: 120, diameter: 8, colour: colour)
    }
    let dots = DotFinder.stream().find(in: image)
    XCTAssertEqual(dots.count, 5)
    XCTAssertEqual(Set(dots.map(\.colour)), Set(MarkColour.paints))
    // Best first.
    XCTAssertEqual(dots.map(\.score), dots.map(\.score).sorted(by: >))
  }

  func testByteOrderAndRowPaddingDoNotMatter() {
    var image = beeTexture(width: 100, height: 80)
    drawMarkedThorax(on: &image, x: 30, y: 30, diameter: 6, colour: .blue)
    drawMarkedThorax(on: &image, x: 70, y: 50, diameter: 6, colour: .red)
    let expected = DotFinder.stream().find(in: image)
    XCTAssertEqual(expected.map(\.colour).sorted { $0.rawValue < $1.rawValue }, [.blue, .red])

    // Swapping byte order must not turn red into blue.
    XCTAssertEqual(DotFinder.stream().find(in: image.converted(to: .bgra)), expected)

    // Camera buffers often have unused bytes at the end of each row.
    let stride = image.width * 4 + 12
    var padded = [UInt8](repeating: 0xAA, count: stride * image.height)
    for y in 0..<image.height {
      let row = image.bytes[(y * image.bytesPerRow)..<(y * image.bytesPerRow + image.width * 4)]
      padded.replaceSubrange((y * stride)..<(y * stride + image.width * 4), with: row)
    }
    let paddedImage = PixelImage(width: image.width, height: image.height, bytesPerRow: stride, bytes: padded)!
    XCTAssertEqual(DotFinder.stream().find(in: paddedImage), expected)
  }

  // MARK: Colour filter

  func testColourFilterKeepsOnlyTheNamedColour() {
    var image = beeTexture(width: 320, height: 240)
    for (index, colour) in MarkColour.paints.enumerated() {
      drawMarkedThorax(on: &image, x: Double(40 + index * 60), y: 120, diameter: 8, colour: colour)
    }
    for wanted in MarkColour.paints {
      let dots = DotFinder.stream(colour: wanted).find(in: image)
      XCTAssertEqual(dots.map(\.colour), [wanted], "\(wanted)")
    }
  }

  func testColourFilterFindsNothingWhenTheDotIsAnotherColour() {
    var image = beeTexture()
    drawMarkedThorax(on: &image, x: 120, y: 120, diameter: 8, colour: .green)
    XCTAssertEqual(DotFinder.stream(colour: .forBirthYear(2025)).find(in: image), [])  // blue year
    XCTAssertEqual(DotFinder.stream(colour: .forBirthYear(2024)).find(in: image).count, 1)  // green year
  }

  // MARK: Size range

  func testIgnoresBlobsOutsideTheSizeRange() {
    for colour in MarkColour.paints {
      // Too large for the stream (a pollen load, a capped cell), right for the photo.
      var large = beeTexture()
      drawMarkedThorax(on: &large, x: 120, y: 120, diameter: 20, colour: colour)
      XCTAssertEqual(DotFinder.stream().find(in: large), [], "\(colour) large, stream")
      XCTAssertEqual(DotFinder.photo().find(in: large).map(\.colour), [colour], "\(colour) large, photo")

      // Right for the stream, too small for the photo.
      var small = beeTexture()
      drawMarkedThorax(on: &small, x: 120, y: 120, diameter: 6, colour: colour)
      XCTAssertEqual(DotFinder.stream().find(in: small).map(\.colour), [colour], "\(colour) small, stream")
      XCTAssertEqual(DotFinder.photo().find(in: small), [], "\(colour) small, photo")

      // Too small for either: two pixels across.
      var tiny = beeTexture()
      drawMarkedThorax(on: &tiny, x: 120, y: 120, diameter: 2, colour: colour)
      XCTAssertEqual(DotFinder.stream().find(in: tiny), [], "\(colour) tiny, stream")

      // Too large for either.
      var huge = beeTexture()
      drawMarkedThorax(on: &huge, x: 120, y: 120, diameter: 44, colour: colour)
      XCTAssertEqual(DotFinder.photo().find(in: huge), [], "\(colour) huge, photo")
    }
  }

  func testSizeRangeIsAParameter() {
    var image = beeTexture()
    drawMarkedThorax(on: &image, x: 120, y: 120, diameter: 16, colour: .red)
    XCTAssertEqual(DotFinder(diameterRange: 14...18).find(in: image).count, 1)
    XCTAssertEqual(DotFinder(diameterRange: 3...12).find(in: image), [])
    XCTAssertEqual(DotFinder(diameterRange: 20...30).find(in: image), [])
  }

  func testPhotoRangeIsStreamRangeScaled() {
    XCTAssertEqual(DotFinder.stream().diameterRange, Tuning.dotDiameterRange)
    XCTAssertEqual(DotFinder.photo().diameterRange, Tuning.photoDotDiameterRange)
    XCTAssertEqual(
      Tuning.photoDotDiameterRange.lowerBound, Tuning.dotDiameterRange.lowerBound * Tuning.photoDotScale)
    XCTAssertEqual(
      Tuning.photoDotDiameterRange.upperBound, Tuning.dotDiameterRange.upperBound * Tuning.photoDotScale)
  }

  // MARK: Pale things on a pale surround

  func testIgnoresPaleBlobsOnPaleSurround() {
    // Capped brood: pale domed caps, dot-sized at this distance, on pale wax.
    var brood = PixelImage.solid(width: 200, height: 200, colour: RGB(214, 190, 140))
    for row in 0..<8 {
      for column in 0..<8 {
        brood.fillDisc(
          centreX: Double(20 + column * 22), centreY: Double(20 + row * 22), radius: 4, RGB(244, 240, 228))
      }
    }
    brood.addNoise(amplitude: 6, seed: 3)
    XCTAssertEqual(DotFinder.stream().find(in: brood), [])
    XCTAssertEqual(DotFinder.stream(colour: .white).find(in: brood), [])
    XCTAssertEqual(DotFinder.stream(colour: .yellow).find(in: brood), [])

    // Glare: small burnt-out highlights on wet, light honey comb.
    var glare = PixelImage.solid(width: 200, height: 200, colour: RGB(236, 214, 150))
    var generator = SeededGenerator(seed: 11)
    for _ in 0..<30 {
      glare.fillDisc(
        centreX: 10 + generator.unit() * 180, centreY: 10 + generator.unit() * 180,
        radius: 1.5 + generator.unit() * 4, .white)
    }
    XCTAssertEqual(DotFinder.stream().find(in: glare), [])
    XCTAssertEqual(DotFinder.photo().find(in: glare), [])
  }

  func testIgnoresPollenColouredBlobsOnComb() {
    // Dot-sized bright yellow pollen in cells of mid-toned comb: the right
    // colour, size and shape, and brighter than the comb, but the comb is not dark.
    var comb = PixelImage.solid(width: 200, height: 200, colour: RGB(190, 150, 70))
    for row in 0..<6 {
      for column in 0..<6 {
        comb.fillDisc(
          centreX: Double(25 + column * 30), centreY: Double(25 + row * 30), radius: 4, RGB(250, 225, 40))
      }
    }
    comb.addNoise(amplitude: 6, seed: 4)
    XCTAssertEqual(DotFinder.stream().find(in: comb), [])
    XCTAssertEqual(DotFinder.stream(colour: .yellow).find(in: comb), [])
  }

  func testSameWhiteBlobIsFoundOnDarkSurround() {
    // The control for the test above: the blob is not the problem, the surround is.
    var image = PixelImage.solid(width: 60, height: 60, colour: thoraxBlack)
    image.fillDisc(centreX: 30, centreY: 30, radius: 4, RGB(244, 240, 228))
    XCTAssertEqual(DotFinder.stream().find(in: image).map(\.colour), [.white])
  }

  // MARK: Darker on three sides

  /// A white dot on black, with pale wax laid over the surround on some sides.
  private func dotWithPaleSides(left: Bool = false, right: Bool = false, above: Bool = false, below: Bool = false)
    -> PixelImage
  {
    let pale = RGB(222, 196, 140)
    var image = PixelImage.solid(width: 60, height: 60, colour: thoraxBlack)
    if left { image.fillRect(PixelRect(x: 0, y: 0, width: 26, height: 60), pale) }
    if right { image.fillRect(PixelRect(x: 34, y: 0, width: 26, height: 60), pale) }
    if above { image.fillRect(PixelRect(x: 0, y: 0, width: 60, height: 26), pale) }
    if below { image.fillRect(PixelRect(x: 0, y: 34, width: 60, height: 26), pale) }
    image.fillDisc(centreX: 30, centreY: 30, radius: 4, RGB(250, 250, 250))
    return image
  }

  func testNeedsDarkerSurroundOnThreeSides() {
    XCTAssertEqual(Tuning.dotDarkSides, 3)
    let finder = DotFinder.stream()
    XCTAssertEqual(finder.find(in: dotWithPaleSides()).count, 1, "dark all round")
    // One pale side is allowed: the dot may sit at the edge of the thorax, next to a wing or wax.
    XCTAssertEqual(finder.find(in: dotWithPaleSides(left: true)).count, 1, "pale left")
    XCTAssertEqual(finder.find(in: dotWithPaleSides(right: true)).count, 1, "pale right")
    XCTAssertEqual(finder.find(in: dotWithPaleSides(above: true)).count, 1, "pale above")
    XCTAssertEqual(finder.find(in: dotWithPaleSides(below: true)).count, 1, "pale below")
    // Two pale sides are not.
    XCTAssertEqual(finder.find(in: dotWithPaleSides(left: true, right: true)), [], "pale left and right")
    XCTAssertEqual(finder.find(in: dotWithPaleSides(above: true, below: true)), [], "pale above and below")
    XCTAssertEqual(finder.find(in: dotWithPaleSides(left: true, above: true)), [], "pale left and above")
  }

  func testSidesOffThePictureDoNotCountAsDark() {
    // In the corner two sides cannot be seen, so the rule cannot be met.
    var corner = PixelImage.solid(width: 60, height: 60, colour: thoraxBlack)
    corner.fillDisc(centreX: 3, centreY: 3, radius: 3, paintRGB[.blue]!)
    XCTAssertEqual(DotFinder.stream().find(in: corner), [])

    // Against one edge three sides can be seen, which is enough.
    var edge = PixelImage.solid(width: 60, height: 60, colour: thoraxBlack)
    edge.fillDisc(centreX: 3, centreY: 30, radius: 3, paintRGB[.blue]!)
    XCTAssertEqual(DotFinder.stream().find(in: edge).count, 1)
  }

  // MARK: Shape

  func testIgnoresBlobsThatAreNotRound() {
    let finder = DotFinder.stream()
    // A streak: right height, far too long.
    var streak = PixelImage.solid(width: 80, height: 60, colour: thoraxBlack)
    streak.fillRect(PixelRect(x: 30, y: 28, width: 12, height: 4), paintRGB[.yellow]!)
    XCTAssertEqual(finder.find(in: streak), [])

    // A thin diagonal line: square bounding box, almost empty.
    var line = PixelImage.solid(width: 80, height: 60, colour: thoraxBlack)
    for step in 0..<10 { line.setPixel(x: 30 + step, y: 20 + step, paintRGB[.red]!) }
    XCTAssertEqual(finder.find(in: line), [])

    // A ring: round outline, dark middle.
    var ring = PixelImage.solid(width: 80, height: 60, colour: thoraxBlack)
    ring.fillDisc(centreX: 40, centreY: 30, radius: 6, paintRGB[.green]!)
    ring.fillDisc(centreX: 40, centreY: 30, radius: 4.5, thoraxBlack)
    XCTAssertEqual(finder.find(in: ring), [])
  }

  func testIgnoresDullAndOffColourBlobs() {
    let finder = DotFinder.stream()
    let lookAlikes: [(String, RGB)] = [
      ("orange pollen", RGB(230, 130, 30)),
      ("bee abdomen band", RGB(170, 110, 40)),
      ("grey wing glint", RGB(150, 150, 150)),
      ("dull blue-grey", RGB(90, 100, 120)),
      ("dark red propolis", RGB(80, 20, 15)),
    ]
    for (name, colour) in lookAlikes {
      var image = PixelImage.solid(width: 60, height: 60, colour: thoraxBlack)
      image.fillDisc(centreX: 30, centreY: 30, radius: 4, colour)
      XCTAssertEqual(finder.find(in: image), [], name)
    }
  }

  func testPaintOfPixel() {
    for colour in MarkColour.paints {
      XCTAssertEqual(DotFinder.paint(of: paintRGB[colour]!), colour)
    }
    XCTAssertNil(DotFinder.paint(of: .black))
    XCTAssertNil(DotFinder.paint(of: thoraxBlack))
    XCTAssertNil(DotFinder.paint(of: RGB(128, 128, 128)))
    // Red wraps round the top of the hue circle.
    XCTAssertEqual(DotFinder.paint(of: HSV(h: 355, s: 0.9, v: 0.8).rgb), .red)
    XCTAssertEqual(DotFinder.paint(of: HSV(h: 5, s: 0.9, v: 0.8).rgb), .red)
  }

  // MARK: Tracker

  private func dot(_ x: Double, _ y: Double, _ colour: MarkColour = .blue, score: Double = 0.8) -> DotCandidate {
    DotCandidate(
      x: x, y: y, diameter: 6, colour: colour, score: score,
      imageSize: PixelSize(width: Tuning.streamWidth, height: Tuning.streamHeight))
  }

  func testTrackerNeedsTwoConsecutiveFrames() {
    XCTAssertEqual(Tuning.dotConsecutiveFrames, 2)
    var tracker = DotTracker()
    XCTAssertEqual(tracker.update(with: [dot(100, 100)]), [], "first sighting is not enough")
    XCTAssertEqual(tracker.update(with: [dot(104, 98)]), [dot(104, 98)], "second in a row is, at its new position")
    XCTAssertEqual(tracker.update(with: [dot(108, 97)]), [dot(108, 97)], "and it stays confirmed")
  }

  func testTrackerIgnoresOneFrameFlickers() {
    var tracker = DotTracker()
    // Seen, gone, seen, gone: never two in a row.
    for frame in 0..<6 {
      let seen = frame % 2 == 0 ? [dot(100, 100)] : []
      XCTAssertEqual(tracker.update(with: seen), [], "frame \(frame)")
    }
    // A flicker somewhere else does not confirm either.
    XCTAssertEqual(tracker.update(with: [dot(100, 100)]), [])
    XCTAssertEqual(tracker.update(with: [dot(500, 900)]), [])
  }

  func testTrackerMatchesByDistanceAndColour() {
    let limit = Tuning.dotMatchDistance
    var tracker = DotTracker()
    _ = tracker.update(with: [dot(100, 100)])
    XCTAssertEqual(tracker.update(with: [dot(100 + limit, 100)]).count, 1, "exactly at the limit")

    tracker.reset()
    _ = tracker.update(with: [dot(100, 100)])
    XCTAssertEqual(tracker.update(with: [dot(100 + limit + 1, 100)]), [], "just past the limit")

    tracker.reset()
    _ = tracker.update(with: [dot(100, 100, .blue)])
    XCTAssertEqual(tracker.update(with: [dot(100, 100, .white)]), [], "same place, different colour")
  }

  func testTrackerFollowsSeveralDotsAndDropsLostOnes() {
    var tracker = DotTracker()
    _ = tracker.update(with: [dot(100, 100, .blue), dot(400, 800, .yellow)])
    // Blue is seen again, yellow is not, and a red one appears.
    let second = tracker.update(with: [dot(102, 101, .blue), dot(300, 300, .red)])
    XCTAssertEqual(second.map(\.colour), [.blue])
    // Yellow returning now starts again from one frame; red is on its second.
    let third = tracker.update(with: [dot(400, 800, .yellow), dot(301, 300, .red)])
    XCTAssertEqual(third.map(\.colour), [.red])
  }

  func testOneEarlierDotConfirmsOnlyOneNewDot() {
    var tracker = DotTracker()
    _ = tracker.update(with: [dot(100, 100)])
    let confirmed = tracker.update(with: [dot(110, 100, score: 0.5), dot(101, 100, score: 0.9)])
    XCTAssertEqual(confirmed, [dot(101, 100, score: 0.9)])
  }

  func testTrackerReset() {
    var tracker = DotTracker()
    _ = tracker.update(with: [dot(100, 100)])
    tracker.reset()
    XCTAssertEqual(tracker.update(with: [dot(100, 100)]), [])
  }

  // MARK: Finder and tracker together

  func testStreamOfFramesConfirmsARealDotAndNotAFlicker() {
    let finder = DotFinder.stream()
    var tracker = DotTracker()

    /// A frame with the queen's dot at the given place, and optionally a
    /// one-frame glint somewhere else.
    func frame(queenX: Double, glint: Bool, seed: UInt64) -> PixelImage {
      var image = beeTexture(seed: 7)
      drawMarkedThorax(on: &image, x: queenX, y: 100, diameter: 6, colour: .yellow)
      if glint { drawMarkedThorax(on: &image, x: 200, y: 200, diameter: 4, colour: .white) }
      image.addNoise(amplitude: 6, seed: seed)
      return image
    }

    let first = tracker.update(with: finder.find(in: frame(queenX: 80, glint: false, seed: 1)))
    XCTAssertEqual(first, [])
    let second = tracker.update(with: finder.find(in: frame(queenX: 86, glint: true, seed: 2)))
    XCTAssertEqual(second.map(\.colour), [.yellow], "queen confirmed, glint on its first frame")
    XCTAssertEqual(second.first?.x ?? 0, 86, accuracy: 1)
    let third = tracker.update(with: finder.find(in: frame(queenX: 91, glint: false, seed: 3)))
    XCTAssertEqual(third.map(\.colour), [.yellow], "glint gone, never reported")
  }

  // MARK: Photo-sized picture

  func testFindsDotInAPhotoSizedPicture() {
    // A piece of photo at photo scale: dot three times the stream size.
    var image = beeTexture(width: 600, height: 400, seed: 21)
    let diameter = 7 * Tuning.photoDotScale
    drawMarkedThorax(on: &image, x: 410.5, y: 150.5, diameter: diameter, colour: .green)
    image.addNoise(amplitude: 8, seed: 5)
    let dots = DotFinder.photo().find(in: image)
    XCTAssertEqual(dots.map(\.colour), [.green])
    XCTAssertEqual(dots.first?.diameter ?? 0, diameter, accuracy: 1)
    XCTAssertEqual(dots.first?.position, GridPosition(x: 410.5, y: 150.5, in: image.size))
    // The stream finder, looking for smaller dots, does not report it.
    XCTAssertEqual(DotFinder.stream().find(in: image), [])
  }
}
