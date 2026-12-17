import Foundation

/// Decides, from the video stream alone, whether it is worth taking a photo.
///
/// The stream cannot find an unmarked queen, but it can answer four cheap
/// questions for free, on the phone, twice a second:
///
/// 1. Comb in view: is this a frame of bees, not grass or sky?
/// 2. Sharp: is the picture in focus and free of motion blur?
/// 3. Steady: has the view stopped moving since the last look?
/// 4. Close enough: are the bees large enough in the picture to tell apart?
///
/// All four must pass for the gate to open. Two extra checks, too dark and
/// too bright, exist because the spec coaches them by name and because bad
/// light makes the other four fail for a reason the wearer cannot guess.
///
/// SceneGate keeps no state. The caller holds the previous analysed frame and
/// passes it in, so the same inputs always give the same answer.
///
/// Every threshold is read from `Tuning`.
public enum SceneGate {

  // MARK: The gate

  /// Judges one analysed stream frame.
  ///
  /// - Parameters:
  ///   - current: The frame to judge, at stream resolution. The close-enough
  ///     test assumes stream scale (`Tuning.beeTexturePeriodRange` is in
  ///     stream pixels).
  ///   - previous: The frame analysed before this one, or nil for the first.
  ///     With no previous frame the steady test passes: the scheduler still
  ///     needs the gate open for `Tuning.gateOpenTime`, which is longer than
  ///     one analysis interval, so a second frame is always compared before a
  ///     photo is taken. A previous frame of a different size is treated the
  ///     same way.
  /// - Returns: The failures in the order they should be coached, with the
  ///   raw measurements attached.
  public static func evaluate(current: PixelImage, previous: PixelImage?) -> GateState {
    evaluate(current: current, since: previous.map(Glance.init)).state
  }

  /// What the steady test needs to remember of a frame: its brightness at the
  /// gate's reduced size. Keeping this and not the frame saves shrinking the
  /// same frame a second time when the next one arrives.
  public struct Glance: Sendable, Hashable {
    var size: PixelSize
    var luma: [UInt8]

    init(size: PixelSize, luma: [UInt8]) {
      self.size = size
      self.luma = luma
    }

    public init(_ frame: PixelImage) {
      self.init(
        size: frame.size, luma: frame.downscaled(maxSide: Tuning.gateAnalysisMaxSide).lumaPlane())
    }
  }

  /// `evaluate(current:previous:)` for a caller that keeps the glance of each
  /// frame: pass the last one in and keep the one returned.
  ///
  /// `wasOpen`: the gate was open at the frame before, which makes it easier
  /// to keep open (`Tuning.gateSlack`).
  public static func evaluate(
    current: PixelImage, since previous: Glance?, wasOpen: Bool = false
  ) -> (state: GateState, glance: Glance) {
    // Colour, sharpness and motion do not need full resolution, so they are
    // measured on a shrunk copy to keep the twice-a-second cost low.
    let small = current.downscaled(maxSide: Tuning.gateAnalysisMaxSide)
    let smallLuma = small.lumaPlane()

    var motion: Double?
    if let previous, previous.size == current.size {
      motion = meanAbsoluteDifference(smallLuma, previous.luma)
    }

    let metrics = GateMetrics(
      combFraction: combFraction(of: small),
      sharpness: laplacianVariance(luma: smallLuma, width: small.width, height: small.height),
      motion: motion,
      // Bee texture is measured at full stream resolution: the shrunk copy
      // would average away the lower end of the bee-sized band.
      beeTexture: beeTextureEnergy(of: current),
      meanLuma: mean(smallLuma)
    )
    return (
      GateState(failures: failures(for: metrics, wasOpen: wasOpen), metrics: metrics),
      Glance(size: current.size, luma: smallLuma))
  }

  /// Turns measurements into the list of failed tests, most useful to coach first.
  ///
  /// The order is a choice:
  /// - Light comes first. In a dark or blown-out frame the colour, sharpness
  ///   and texture tests all fail too, and "Hold still" or "Move closer"
  ///   would send the wearer the wrong way.
  /// - Comb next: if the wearer is not looking at a frame, nothing else matters.
  /// - Then sharp and steady (both spoken as "Hold still"), then close.
  ///   Close comes last because a blurred or moving picture has no fine
  ///   texture either, so "Move closer" is only trustworthy once the picture
  ///   is sharp and still.
  public static func failures(for metrics: GateMetrics, wasOpen: Bool = false) -> [GateReason] {
    let floor = wasOpen ? 1 - Tuning.gateSlack : 1
    let ceiling = wasOpen ? 1 + Tuning.gateSlack : 1
    var failed: [GateReason] = []
    if metrics.meanLuma < Tuning.tooDarkLuma { failed.append(.dark) }
    if metrics.meanLuma > Tuning.tooBrightLuma { failed.append(.bright) }
    if metrics.combFraction < Tuning.combFraction * floor { failed.append(.comb) }
    if metrics.sharpness <= Tuning.minSharpness * floor { failed.append(.sharp) }
    if let motion = metrics.motion, motion >= Tuning.maxMotion * ceiling { failed.append(.steady) }
    if metrics.beeTexture < Tuning.minBeeTextureEnergy * floor { failed.append(.close) }
    return failed
  }

  // MARK: On screen

  /// One measurement beside the threshold it is judged by, for the
  /// Measurements panel: what is needed to set the thresholds on real frames.
  public struct Reading: Sendable, Hashable, Identifiable {
    public var name: String
    public var value: String
    public var needs: String
    public var passes: Bool
    public var id: String { name }
  }

  public static func readings(_ metrics: GateMetrics) -> [Reading] {
    let failed = Set(failures(for: metrics))
    func number(_ value: Double, _ places: Int) -> String { String(format: "%.\(places)f", value) }
    return [
      Reading(
        name: "Comb in view", value: number(metrics.combFraction * 100, 0) + "%",
        needs: "at least \(number(Tuning.combFraction * 100, 0))%", passes: !failed.contains(.comb)),
      Reading(
        name: "Sharpness", value: number(metrics.sharpness, 0),
        needs: "above \(number(Tuning.minSharpness, 0))", passes: !failed.contains(.sharp)),
      Reading(
        name: "Movement", value: metrics.motion.map { number($0, 1) } ?? "first frame",
        needs: "below \(number(Tuning.maxMotion, 1))", passes: !failed.contains(.steady)),
      Reading(
        name: "Bee texture", value: number(metrics.beeTexture, 2),
        needs: "at least \(number(Tuning.minBeeTextureEnergy, 2))", passes: !failed.contains(.close)),
      Reading(
        name: "Brightness", value: number(metrics.meanLuma, 0),
        needs: "\(number(Tuning.tooDarkLuma, 0)) to \(number(Tuning.tooBrightLuma, 0))",
        passes: !failed.contains(.dark) && !failed.contains(.bright)),
    ]
  }

  // MARK: Comb in view

  /// Whether one pixel has the colour of wax, honey or a bee.
  ///
  /// Deliberately crude. Its job is to tell a hive frame from grass, sky or a
  /// bee suit, not to find anything on the comb. A pixel counts when it is
  /// either:
  /// - orange to yellow-brown with some saturation and a sensible brightness
  ///   (wax, honey, pollen, the brown of a bee), or
  /// - dark, whatever its hue (bees are dark brown to black, and a dark
  ///   pixel's hue is mostly sensor noise), but not so dark it is plain shadow.
  public static func isCombColoured(_ colour: RGB) -> Bool {
    let hsv = colour.hsv
    if hsv.v >= Tuning.combDarkMinValue && hsv.v < Tuning.combDarkMaxValue {
      return true
    }
    return Tuning.combHueRange.contains(hsv.h)
      && hsv.s >= Tuning.combMinSaturation
      && Tuning.combValueRange.contains(hsv.v)
  }

  /// The fraction of an image, or of one rectangle of it, that is comb-coloured.
  ///
  /// This is the per-region test the Tiler's caller uses to drop tiles of a
  /// photo that are mostly not comb (compare the result with
  /// `Tuning.tileMinCombFraction`). To hand it to the Tiler as a closure:
  ///
  ///     let combTest = { rect in SceneGate.combFraction(of: photo, in: rect) }
  ///
  /// Large regions are sampled on a regular grid, not read in full: a
  /// fraction does not need every pixel, and a photo tile has millions. The
  /// grid is spaced so that at most about `Tuning.gateAnalysisMaxSide`
  /// samples are taken along the longer side.
  ///
  /// - Parameters:
  ///   - image: Any image, stream frame or photo.
  ///   - rect: The region to test, in the image's pixels; nil for the whole
  ///     image. It is clamped to the image.
  /// - Returns: 0 to 1. A rectangle wholly outside the image gives 0.
  public static func combFraction(of image: PixelImage, in rect: PixelRect? = nil) -> Double {
    guard let region = (rect ?? image.bounds).clamped(to: image.size) else { return 0 }
    let longSide = max(region.width, region.height)
    let limit = max(Tuning.gateAnalysisMaxSide, 1)
    let step = max((longSide + limit - 1) / limit, 1)

    var samples = 0
    var comb = 0
    // Start half a step in, so the samples sit in the middle of their cells.
    var y = region.y + step / 2
    while y < region.maxY {
      var x = region.x + step / 2
      while x < region.maxX {
        samples += 1
        if isCombColoured(image.rgb(x: x, y: y)) { comb += 1 }
        x += step
      }
      y += step
    }
    return samples > 0 ? Double(comb) / Double(samples) : 0
  }

  // MARK: Sharp

  /// Variance of the Laplacian of brightness: the standard cheap focus measure.
  ///
  /// The Laplacian (each pixel's four neighbours minus four times itself)
  /// responds to edges and fine detail. A sharp picture has strong responses
  /// of both signs, so their variance is high; focus blur and motion blur
  /// flatten edges and the variance collapses.
  ///
  /// - Parameters:
  ///   - luma: Brightness 0 to 255, `width * height` values, row by row.
  /// - Returns: The variance, 0 for images too small to have an interior.
  static func laplacianVariance(luma: [UInt8], width: Int, height: Int) -> Double {
    guard width >= 3, height >= 3, luma.count >= width * height else { return 0 }
    var sum = 0.0
    var sumOfSquares = 0.0
    // Border pixels are skipped: they lack a neighbour on one side.
    for y in 1..<(height - 1) {
      let row = y * width
      for x in 1..<(width - 1) {
        let i = row + x
        let response =
          Int(luma[i - 1]) + Int(luma[i + 1]) + Int(luma[i - width]) + Int(luma[i + width])
          - 4 * Int(luma[i])
        sum += Double(response)
        sumOfSquares += Double(response * response)
      }
    }
    let count = Double((width - 2) * (height - 2))
    let mean = sum / count
    return max(sumOfSquares / count - mean * mean, 0)
  }

  // MARK: Steady

  /// Mean absolute brightness difference between two frames of the same size.
  ///
  /// When the wearer's head or the frame is moving, each pixel shows a
  /// different part of the scene from one analysed frame to the next and the
  /// difference is large. A photo taken then would be blurred, and the
  /// glasses take a moment to capture, so the gate waits for the view to settle.
  static func meanAbsoluteDifference(_ a: [UInt8], _ b: [UInt8]) -> Double? {
    guard a.count == b.count, !a.isEmpty else { return nil }
    var sum = 0
    for i in 0..<a.count {
      sum += abs(Int(a[i]) - Int(b[i]))
    }
    return Double(sum) / Double(a.count)
  }

  // MARK: Close enough

  /// How much of the picture's brightness variation is at the scale of a bee,
  /// as a fraction from 0 to 1 of the total variance.
  ///
  /// At a useful distance a worker is a dark blob some tens of pixels long,
  /// so a frame covered in bees varies strongly over distances in
  /// `Tuning.beeTexturePeriodRange`. Too far away, the bees shrink to speckle
  /// finer than that band; bare comb, a lid or a wall vary mostly over
  /// distances much longer than it. Both give a low fraction.
  ///
  /// The band is cut out with two square mean filters, a cheap stand-in for a
  /// proper band-pass filter:
  /// - a small one, half the shortest period wide, which removes detail
  ///   finer than the band (half a period is the widest average that still
  ///   leaves that period standing);
  /// - a large one, the longest period wide, which removes the band and
  ///   everything finer and keeps only slow changes such as lighting.
  ///
  /// Their difference is what lies in between. Dividing its energy by the
  /// total variance makes the measure independent of contrast and exposure.
  ///
  /// The spec allows this test to be dropped if it proves unreliable on real
  /// frames; to do that, set `Tuning.minBeeTextureEnergy` to 0.
  static func beeTextureEnergy(of image: PixelImage) -> Double {
    let width = image.width, height = image.height
    let luma = image.lumaPlane()
    let fineSide = max(Int((Tuning.beeTexturePeriodRange.lowerBound / 2).rounded()), 1)
    let coarseSide = max(Int(Tuning.beeTexturePeriodRange.upperBound.rounded()), fineSide + 1)

    // Summed-area table: table[(y, x)] is the sum of all brightness above and
    // to the left of (x, y). It gives the sum over any rectangle from four
    // lookups, so both filters cost the same whatever their size.
    let tableWidth = width + 1
    var table = [Int](repeating: 0, count: tableWidth * (height + 1))
    for y in 0..<height {
      var rowSum = 0
      for x in 0..<width {
        rowSum += Int(luma[y * width + x])
        table[(y + 1) * tableWidth + x + 1] = table[y * tableWidth + x + 1] + rowSum
      }
    }

    /// Mean brightness of the square of the given side centred on (x, y),
    /// cut off at the image border.
    func boxMean(x: Int, y: Int, side: Int) -> Double {
      let x0 = max(x - side / 2, 0), y0 = max(y - side / 2, 0)
      let x1 = min(x0 + side, width), y1 = min(y0 + side, height)
      let sum =
        table[y1 * tableWidth + x1] - table[y0 * tableWidth + x1]
        - table[y1 * tableWidth + x0] + table[y0 * tableWidth + x0]
      return Double(sum) / Double((x1 - x0) * (y1 - y0))
    }

    var lumaSum = 0.0
    var lumaSumOfSquares = 0.0
    var bandSumOfSquares = 0.0
    for y in 0..<height {
      for x in 0..<width {
        let value = Double(luma[y * width + x])
        lumaSum += value
        lumaSumOfSquares += value * value
        let band = boxMean(x: x, y: y, side: fineSide) - boxMean(x: x, y: y, side: coarseSide)
        bandSumOfSquares += band * band
      }
    }
    let count = Double(width * height)
    let lumaMean = lumaSum / count
    let variance = lumaSumOfSquares / count - lumaMean * lumaMean
    // A flat picture has no texture at any scale.
    guard variance > 0 else { return 0 }
    return min(bandSumOfSquares / count / variance, 1)
  }

  // MARK: Helpers

  private static func mean(_ values: [UInt8]) -> Double {
    guard !values.isEmpty else { return 0 }
    var sum = 0
    for value in values { sum += Int(value) }
    return Double(sum) / Double(values.count)
  }
}
