import Foundation

// MARK: - DotFinder

/// Finds queen-marking paint dots: small, saturated, roughly round blobs of a
/// marking colour with something darker around them.
///
/// The same code serves the video stream and the still photo. Only the size
/// range differs, because the photo has about three times the resolution:
///
///     DotFinder.stream(colour: .any).find(in: frame)
///     DotFinder.photo(colour: .blue).find(in: photo)
///
/// A single frame is not trusted in the stream. Feed each frame's result to a
/// `DotTracker`, which only passes dots seen in consecutive frames.
///
/// How a dot is recognised, in order:
///
/// 1. Colour. Each pixel is tested against the five paints. A blob is a group
///    of touching pixels of one paint.
/// 2. Size. The blob must be within `diameterRange` across. Pollen loads,
///    capped cells and patches of honey share the paints' colours but are larger.
/// 3. Shape. Paint is dabbed on as a spot, so the blob must be roughly as wide
///    as tall and fill most of the circle around it. This drops streaks of
///    glare and thin edges of wax.
/// 4. Surround. The dot sits on the queen's black thorax, so what lies beside
///    it must be dark, and clearly darker than the dot, on at least three of
///    its four sides. Three and not four, because a dot near the edge of the
///    thorax touches a wing, a neighbour or wax on one side.
///    This is the rule that separates a white or yellow dot from capped brood,
///    pollen and glare, which are pale things among other pale things.
public struct DotFinder: Sendable {
  /// Accepted dot size, in pixels of the image being searched.
  public var diameterRange: ClosedRange<Double>
  /// The wearer's queen colour, or `.any` to look for all five. Naming the
  /// colour removes most false positives, since the other four are not looked
  /// for at all.
  public var colour: MarkColour

  public init(diameterRange: ClosedRange<Double> = Tuning.dotDiameterRange, colour: MarkColour = .any) {
    self.diameterRange = diameterRange
    self.colour = colour
  }

  /// A finder for stream frames (dots 3 to 12 pixels across).
  public static func stream(colour: MarkColour = .any) -> DotFinder {
    DotFinder(diameterRange: Tuning.dotDiameterRange, colour: colour)
  }

  /// A finder for the still photo, where the dot is about three times larger.
  public static func photo(colour: MarkColour = .any) -> DotFinder {
    DotFinder(diameterRange: Tuning.photoDotDiameterRange, colour: colour)
  }

  // MARK: Colour of one pixel

  /// The paint a pixel could belong to, or nil when it is none of the five.
  ///
  /// Yellow, red, green and blue paint are vivid: high saturation, a hue in
  /// the paint's band, and not too dim. White paint is the opposite: almost no
  /// saturation and very bright. The hue bands leave out the orange-brown of
  /// bees, wax and honey on purpose.
  public static func paint(of pixel: RGB) -> MarkColour? {
    // Value and saturation first, because they are cheap and rule out nearly
    // every pixel of a real picture; hue is only worked out for the few left.
    let brightest = max(pixel.r, pixel.g, pixel.b), dimmest = min(pixel.r, pixel.g, pixel.b)
    guard brightest > 0 else { return nil }
    let value = Double(brightest) / 255
    let saturation = Double(brightest - dimmest) / Double(brightest)
    if saturation <= Tuning.dotWhiteMaxSaturation {
      return value >= Tuning.dotWhiteMinValue ? .white : nil
    }
    guard saturation >= Tuning.dotMinSaturation, value >= Tuning.dotMinValue else { return nil }
    let hue = pixel.hsv.h
    if hue >= Tuning.dotRedHueMin || hue <= Tuning.dotRedHueMax { return .red }
    if Tuning.dotYellowHueRange.contains(hue) { return .yellow }
    if Tuning.dotGreenHueRange.contains(hue) { return .green }
    if Tuning.dotBlueHueRange.contains(hue) { return .blue }
    return nil
  }

  // MARK: Search

  /// All dots in the image, best first.
  ///
  /// Positions and sizes are in pixels of `image`. Nothing is remembered
  /// between calls; use `DotTracker` for the two-frame rule.
  public func find(in image: PixelImage) -> [DotCandidate] {
    var paintMap = paintMap(of: image)

    var dots: [DotCandidate] = []
    var stack: [Int] = []
    for start in 0..<paintMap.count where paintMap[start] != 0 {
      let code = paintMap[start]
      let blob = takeBlob(from: &paintMap, start: start, code: code, image: image, stack: &stack)
      if let dot = judge(blob, colour: Self.paints[Int(code) - 1], in: image) {
        dots.append(dot)
      }
    }

    // Best first; ties broken by position so the order never depends on chance.
    dots.sort { a, b in
      if a.score != b.score { return a.score > b.score }
      if a.y != b.y { return a.y < b.y }
      return a.x < b.x
    }
    return dots
  }

  /// The five paints in a fixed order. A pixel's code in the paint map is its
  /// paint's place in this list plus one; zero means "no paint".
  private static let paints = MarkColour.paints

  /// One byte per pixel: zero for "not paint", otherwise the paint's code.
  /// Paints the wearer did not ask for are left as zero, so they cost nothing
  /// later and can never be reported.
  private func paintMap(of image: PixelImage) -> [UInt8] {
    let width = image.width, height = image.height
    let redOffset = image.format == .rgba ? 0 : 2
    let blueOffset = image.format == .rgba ? 2 : 0
    let wanted = colour
    var map = [UInt8](repeating: 0, count: width * height)
    image.bytes.withUnsafeBufferPointer { bytes in
      for y in 0..<height {
        var i = y * image.bytesPerRow
        let row = y * width
        for x in 0..<width {
          let pixel = RGB(bytes[i + redOffset], bytes[i + 1], bytes[i + blueOffset])
          i += 4
          guard let paint = Self.paint(of: pixel), wanted.accepts(paint) else { continue }
          map[row + x] = UInt8(Self.paints.firstIndex(of: paint)! + 1)
        }
      }
    }
    return map
  }

  /// A group of touching pixels of one paint.
  private struct Blob {
    var minX: Int, maxX: Int, minY: Int, maxY: Int
    /// Number of pixels.
    var area = 0
    /// Sum of the pixels' brightness, for the mean.
    var lumaSum = 0

    var width: Int { maxX - minX + 1 }
    var height: Int { maxY - minY + 1 }
    var meanLuma: Double { Double(lumaSum) / Double(area) }
  }

  /// Collects the blob containing `start` and erases it from the map, so each
  /// pixel is visited once however large the blob is. Pixels touching at a
  /// corner count as touching: a dot three pixels across is often a ragged
  /// shape after video compression, and must not fall apart into pieces.
  private func takeBlob(
    from map: inout [UInt8], start: Int, code: UInt8, image: PixelImage, stack: inout [Int]
  ) -> Blob {
    let width = image.width, height = image.height
    var blob = Blob(minX: start % width, maxX: start % width, minY: start / width, maxY: start / width)
    stack.removeAll(keepingCapacity: true)
    stack.append(start)
    map[start] = 0
    while let index = stack.popLast() {
      let x = index % width, y = index / width
      blob.area += 1
      blob.lumaSum += Int(image.luma(x: x, y: y))
      blob.minX = min(blob.minX, x)
      blob.maxX = max(blob.maxX, x)
      blob.minY = min(blob.minY, y)
      blob.maxY = max(blob.maxY, y)
      for ny in max(y - 1, 0)...min(y + 1, height - 1) {
        for nx in max(x - 1, 0)...min(x + 1, width - 1) {
          let neighbour = ny * width + nx
          if map[neighbour] == code {
            map[neighbour] = 0
            stack.append(neighbour)
          }
        }
      }
    }
    return blob
  }

  /// Applies the size, shape and surround rules to one blob. Returns the dot,
  /// or nil when any rule fails.
  private func judge(_ blob: Blob, colour: MarkColour, in image: PixelImage) -> DotCandidate? {
    let blobWidth = Double(blob.width), blobHeight = Double(blob.height)

    // Size: the right number of pixels across for a paint dot at this resolution.
    let diameter = (blobWidth + blobHeight) / 2
    guard diameterRange.contains(diameter) else { return nil }

    // Shape: about as wide as tall...
    let aspect = max(blobWidth, blobHeight) / min(blobWidth, blobHeight)
    guard aspect <= Tuning.dotMaxAspect else { return nil }
    // ...and filling most of the circle of that diameter. A ring, a crescent
    // or a diagonal streak has the right bounding box but too few pixels.
    let roundness = Double(blob.area) / (Double.pi * diameter * diameter / 4)
    guard roundness >= Tuning.dotMinRoundness else { return nil }

    // Surround: darker on enough sides.
    let thickness = max(Int((diameter * Tuning.dotSurroundThickness).rounded()), 1)
    let near = Tuning.dotSurroundGap + 1  // first pixel of the strip, counted from the blob's edge
    let far = Tuning.dotSurroundGap + thickness
    let strips = [
      PixelRect(x: blob.minX - far, y: blob.minY, width: thickness, height: blob.height),  // left
      PixelRect(x: blob.maxX + near, y: blob.minY, width: thickness, height: blob.height),  // right
      PixelRect(x: blob.minX, y: blob.minY - far, width: blob.width, height: thickness),  // above
      PixelRect(x: blob.minX, y: blob.maxY + near, width: blob.width, height: thickness),  // below
    ]
    var darkSides = 0
    var contrastSum = 0.0
    for strip in strips {
      // A side that is off the picture is unknown, and unknown does not count as dark.
      guard let surround = Self.meanLuma(of: strip, in: image) else { continue }
      let contrast = blob.meanLuma - surround
      if contrast >= Tuning.dotMinContrast, surround <= Tuning.dotSurroundMaxLuma {
        darkSides += 1
        contrastSum += contrast
      }
    }
    guard darkSides >= Tuning.dotDarkSides else { return nil }

    // Score, for ranking only: rounder, more surrounded and more contrasty is better.
    let roundnessTerm = min(roundness, 1)
    let sidesTerm = Double(darkSides) / Double(strips.count)
    let contrastTerm = min(contrastSum / Double(darkSides) / 255, 1)
    let score = (roundnessTerm + sidesTerm + contrastTerm) / 3

    return DotCandidate(
      x: Double(blob.minX) + blobWidth / 2,
      y: Double(blob.minY) + blobHeight / 2,
      diameter: diameter,
      colour: colour,
      score: score,
      imageSize: image.size)
  }

  /// Mean brightness of the part of `rect` inside the image, or nil when none of it is.
  private static func meanLuma(of rect: PixelRect, in image: PixelImage) -> Double? {
    let x0 = max(rect.x, 0), x1 = min(rect.x + rect.width, image.width)
    let y0 = max(rect.y, 0), y1 = min(rect.y + rect.height, image.height)
    guard x0 < x1, y0 < y1 else { return nil }
    var sum = 0
    for y in y0..<y1 {
      for x in x0..<x1 {
        sum += Int(image.luma(x: x, y: y))
      }
    }
    return Double(sum) / Double((x1 - x0) * (y1 - y0))
  }
}

// MARK: - DotTracker

/// Applies the "seen in two consecutive analysed frames" rule to the stream.
///
/// One frame is weak evidence: a glint off a wing, a compression artefact or a
/// drop of nectar can pass every test once. A real dot is still there half a
/// second later, close to where it was. The tracker therefore reports a dot
/// only when the frame before had a dot of the same colour nearby.
///
/// Call `update(with:)` once for every analysed frame, including frames where
/// nothing was found (pass an empty list); skipping those would let two
/// sightings with a gap between them count as consecutive. Call `reset()` when
/// the stream stops or the scene changes.
public struct DotTracker: Sendable {
  /// A dot that has been seen in every one of the last `frames` frames.
  private struct Track: Sendable {
    var dot: DotCandidate
    var frames: Int
  }

  /// How far a dot may move between frames and still be the same dot, in
  /// pixels of the frames being tracked.
  public var matchDistance: Double
  /// How many frames in a row a dot must appear in.
  public var framesRequired: Int

  private var tracks: [Track] = []

  public init(
    matchDistance: Double = Tuning.dotMatchDistance,
    framesRequired: Int = Tuning.dotConsecutiveFrames
  ) {
    self.matchDistance = matchDistance
    self.framesRequired = framesRequired
  }

  /// Takes the dots found in the newest frame and returns those that have now
  /// been seen in enough consecutive frames, best first, at their newest position.
  public mutating func update(with dots: [DotCandidate]) -> [DotCandidate] {
    var previous = tracks
    var current: [Track] = []
    // Strongest dots choose first, so a weak look-alike cannot take a real dot's history.
    for dot in dots.sorted(by: { $0.score > $1.score }) {
      var nearest: Int?
      var nearestDistance = matchDistance
      for (index, track) in previous.enumerated() where track.dot.colour == dot.colour {
        let distance = ((track.dot.x - dot.x) * (track.dot.x - dot.x)
          + (track.dot.y - dot.y) * (track.dot.y - dot.y)).squareRoot()
        if distance <= nearestDistance {
          nearest = index
          nearestDistance = distance
        }
      }
      if let nearest {
        // Each earlier dot can continue as only one new dot.
        current.append(Track(dot: dot, frames: previous.remove(at: nearest).frames + 1))
      } else {
        current.append(Track(dot: dot, frames: 1))
      }
    }
    // Earlier dots that were not seen again are forgotten: their run is broken.
    tracks = current
    return current.filter { $0.frames >= framesRequired }.map(\.dot)
  }

  /// Forgets everything, so the next dot starts from one frame again.
  public mutating func reset() {
    tracks.removeAll()
  }
}
