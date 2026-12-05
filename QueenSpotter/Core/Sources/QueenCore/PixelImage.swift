import Foundation

/// An 8-bit colour with no alpha.
public struct RGB: Sendable, Hashable, Codable {
  public var r: UInt8
  public var g: UInt8
  public var b: UInt8

  public init(_ r: UInt8, _ g: UInt8, _ b: UInt8) {
    self.r = r
    self.g = g
    self.b = b
  }

  public static let black = RGB(0, 0, 0)
  public static let white = RGB(255, 255, 255)

  /// Brightness 0 to 255 (BT.601 weights, whole-number arithmetic).
  public var luma: UInt8 {
    let weighted: Int = 77 * Int(r) + 150 * Int(g) + 29 * Int(b)
    return UInt8(weighted >> 8)
  }

  /// The colour as hue, saturation and value.
  public var hsv: HSV {
    let rf = Double(r) / 255, gf = Double(g) / 255, bf = Double(b) / 255
    let hi = max(rf, gf, bf), lo = min(rf, gf, bf)
    let delta = hi - lo
    var h = 0.0
    if delta > 0 {
      if hi == rf {
        h = 60 * ((gf - bf) / delta)
      } else if hi == gf {
        h = 60 * ((bf - rf) / delta + 2)
      } else {
        h = 60 * ((rf - gf) / delta + 4)
      }
      if h < 0 { h += 360 }
      if h >= 360 { h -= 360 }
    }
    return HSV(h: h, s: hi > 0 ? delta / hi : 0, v: hi)
  }
}

/// Hue in degrees (0 up to but not including 360; 0 for greys), saturation and value 0 to 1.
public struct HSV: Sendable, Hashable, Codable {
  public var h: Double
  public var s: Double
  public var v: Double

  public init(h: Double, s: Double, v: Double) {
    self.h = h
    self.s = s
    self.v = v
  }

  /// The colour as 8-bit RGB. Hue wraps; saturation and value are clamped.
  public var rgb: RGB {
    let s = min(max(self.s, 0), 1), v = min(max(self.v, 0), 1)
    var hue = h.truncatingRemainder(dividingBy: 360)
    if hue < 0 { hue += 360 }
    let c = v * s
    let x = c * (1 - abs((hue / 60).truncatingRemainder(dividingBy: 2) - 1))
    let m = v - c
    let (r, g, b): (Double, Double, Double)
    switch Int(hue / 60) {
    case 0: (r, g, b) = (c, x, 0)
    case 1: (r, g, b) = (x, c, 0)
    case 2: (r, g, b) = (0, c, x)
    case 3: (r, g, b) = (0, x, c)
    case 4: (r, g, b) = (x, 0, c)
    default: (r, g, b) = (c, 0, x)
    }
    func byte(_ f: Double) -> UInt8 { UInt8(min(max(((f + m) * 255).rounded(), 0), 255)) }
    return RGB(byte(r), byte(g), byte(b))
  }
}

/// A plain 8-bit, four-bytes-per-pixel image: the only image type the logic
/// in QueenCore works on. The app converts `CVPixelBuffer` and decoded JPEGs
/// to this and back; nothing here imports an Apple framework.
///
/// Alpha is carried but ignored. Rows may have padding (`bytesPerRow` can be
/// larger than `width * 4`), as camera buffers do.
public struct PixelImage: Sendable, Equatable {
  /// Byte order within a pixel.
  public enum Format: String, Sendable, Hashable, Codable {
    case rgba
    case bgra
  }

  public let width: Int
  public let height: Int
  /// Bytes from the start of one row to the start of the next; at least `width * 4`.
  public let bytesPerRow: Int
  public let format: Format
  /// `bytesPerRow * height` bytes, top row first.
  public private(set) var bytes: [UInt8]

  /// Wraps existing bytes. Returns nil when the sizes do not fit together
  /// (negative or zero size, a row stride under `width * 4`, or too few bytes).
  public init?(width: Int, height: Int, bytesPerRow: Int? = nil, format: Format = .rgba, bytes: [UInt8]) {
    let stride = bytesPerRow ?? width * 4
    guard width > 0, height > 0, stride >= width * 4 else { return nil }
    guard bytes.count >= stride * (height - 1) + width * 4 else { return nil }
    self.width = width
    self.height = height
    self.bytesPerRow = stride
    self.format = format
    self.bytes = bytes
  }

  /// An image of one colour. Width and height are raised to at least 1.
  public init(width: Int, height: Int, fill: RGB, format: Format = .rgba) {
    let w = max(width, 1), h = max(height, 1)
    self.width = w
    self.height = h
    self.bytesPerRow = w * 4
    self.format = format
    var data = [UInt8](repeating: 255, count: w * h * 4)
    let (o0, o2) = format == .rgba ? (fill.r, fill.b) : (fill.b, fill.r)
    var i = 0
    while i < data.count {
      data[i] = o0
      data[i + 1] = fill.g
      data[i + 2] = o2
      i += 4
    }
    self.bytes = data
  }

  public var size: PixelSize { PixelSize(width: width, height: height) }
  public var bounds: PixelRect { PixelRect(x: 0, y: 0, width: width, height: height) }

  private var redOffset: Int { format == .rgba ? 0 : 2 }
  private var blueOffset: Int { format == .rgba ? 2 : 0 }

  // MARK: Pixel access

  /// Whether the coordinates are inside the image.
  public func contains(x: Int, y: Int) -> Bool {
    x >= 0 && y >= 0 && x < width && y < height
  }

  /// The colour at a pixel, or nil outside the image.
  public func pixel(x: Int, y: Int) -> RGB? {
    guard contains(x: x, y: y) else { return nil }
    return rgb(x: x, y: y)
  }

  /// The colour at a pixel, with coordinates outside the image moved to the
  /// nearest edge. Convenient for filters that read a neighbourhood.
  public func rgb(x: Int, y: Int) -> RGB {
    let cx = min(max(x, 0), width - 1), cy = min(max(y, 0), height - 1)
    let i = cy * bytesPerRow + cx * 4
    return RGB(bytes[i + redOffset], bytes[i + 1], bytes[i + blueOffset])
  }

  /// Brightness 0 to 255 at a pixel; coordinates outside are moved to the nearest edge.
  public func luma(x: Int, y: Int) -> UInt8 {
    rgb(x: x, y: y).luma
  }

  /// Hue, saturation and value at a pixel; coordinates outside are moved to the nearest edge.
  public func hsv(x: Int, y: Int) -> HSV {
    rgb(x: x, y: y).hsv
  }

  /// Sets a pixel. Does nothing outside the image.
  public mutating func setPixel(x: Int, y: Int, _ colour: RGB) {
    guard contains(x: x, y: y) else { return }
    let i = y * bytesPerRow + x * 4
    bytes[i + redOffset] = colour.r
    bytes[i + 1] = colour.g
    bytes[i + blueOffset] = colour.b
  }

  /// Brightness of every pixel, `width * height` values, row by row with no padding.
  public func lumaPlane() -> [UInt8] {
    var out = [UInt8](repeating: 0, count: width * height)
    let ro = redOffset, bo = blueOffset
    bytes.withUnsafeBufferPointer { src in
      for y in 0..<height {
        var i = y * bytesPerRow
        let row = y * width
        for x in 0..<width {
          let red = Int(src[i + ro]), green = Int(src[i + 1]), blue = Int(src[i + bo])
          let weighted: Int = 77 * red + 150 * green + 29 * blue
          out[row + x] = UInt8(weighted >> 8)
          i += 4
        }
      }
    }
    return out
  }

  /// Mean brightness of the whole image, 0 to 255.
  public func meanLuma() -> Double {
    let plane = lumaPlane()
    var sum = 0
    for v in plane { sum += Int(v) }
    return Double(sum) / Double(plane.count)
  }

  // MARK: Crop and resize

  /// The part of the image inside `rect`, with tight rows. The rectangle is
  /// clamped to the image; nil when nothing of it is inside.
  public func crop(_ rect: PixelRect) -> PixelImage? {
    guard let r = rect.clamped(to: size) else { return nil }
    var out = [UInt8](repeating: 0, count: r.width * r.height * 4)
    for row in 0..<r.height {
      let from = (r.y + row) * bytesPerRow + r.x * 4
      let to = row * r.width * 4
      out.replaceSubrange(to..<(to + r.width * 4), with: bytes[from..<(from + r.width * 4)])
    }
    return PixelImage(width: r.width, height: r.height, format: format, bytes: out)
  }

  /// Resized to exactly the given size by picking the nearest source pixel.
  /// Works for shrinking and enlarging. Sizes are raised to at least 1.
  public func resizedNearest(width newWidth: Int, height newHeight: Int) -> PixelImage {
    let w = max(newWidth, 1), h = max(newHeight, 1)
    var out = [UInt8](repeating: 0, count: w * h * 4)
    for y in 0..<h {
      let sy = min((2 * y + 1) * height / (2 * h), height - 1)
      for x in 0..<w {
        let sx = min((2 * x + 1) * width / (2 * w), width - 1)
        let from = sy * bytesPerRow + sx * 4
        let to = (y * w + x) * 4
        out[to] = bytes[from]
        out[to + 1] = bytes[from + 1]
        out[to + 2] = bytes[from + 2]
        out[to + 3] = bytes[from + 3]
      }
    }
    return PixelImage(width: w, height: h, format: format, bytes: out)!
  }

  /// Shrunk by a whole factor, each output pixel the mean of a
  /// `factor` x `factor` block (blocks at the right and bottom edges may be
  /// smaller). A factor of 1 or less returns the image with tight rows.
  public func downscaledBox(by factor: Int) -> PixelImage {
    let f = max(factor, 1)
    let w = (width + f - 1) / f, h = (height + f - 1) / f
    var out = [UInt8](repeating: 0, count: w * h * 4)
    bytes.withUnsafeBufferPointer { src in
      for oy in 0..<h {
        let y0 = oy * f, y1 = min(y0 + f, height)
        for ox in 0..<w {
          let x0 = ox * f, x1 = min(x0 + f, width)
          var s0 = 0, s1 = 0, s2 = 0, s3 = 0
          for y in y0..<y1 {
            var i = y * bytesPerRow + x0 * 4
            for _ in x0..<x1 {
              s0 += Int(src[i])
              s1 += Int(src[i + 1])
              s2 += Int(src[i + 2])
              s3 += Int(src[i + 3])
              i += 4
            }
          }
          let n = (y1 - y0) * (x1 - x0)
          let to = (oy * w + ox) * 4
          out[to] = UInt8((s0 + n / 2) / n)
          out[to + 1] = UInt8((s1 + n / 2) / n)
          out[to + 2] = UInt8((s2 + n / 2) / n)
          out[to + 3] = UInt8((s3 + n / 2) / n)
        }
      }
    }
    return PixelImage(width: w, height: h, format: format, bytes: out)!
  }

  /// Shrunk by the smallest whole factor that brings the long side to at most
  /// `maxSide`, using box averaging. Returned unchanged when already small enough.
  public func downscaled(maxSide: Int) -> PixelImage {
    let limit = max(maxSide, 1)
    let long = max(width, height)
    guard long > limit else { return self }
    return downscaledBox(by: (long + limit - 1) / limit)
  }

  /// The same picture in the other byte order, with tight rows.
  public func converted(to target: Format) -> PixelImage {
    var out = [UInt8](repeating: 0, count: width * height * 4)
    let swap = target != format
    for y in 0..<height {
      var from = y * bytesPerRow
      var to = y * width * 4
      for _ in 0..<width {
        out[to] = bytes[from + (swap ? 2 : 0)]
        out[to + 1] = bytes[from + 1]
        out[to + 2] = bytes[from + (swap ? 0 : 2)]
        out[to + 3] = bytes[from + 3]
        from += 4
        to += 4
      }
    }
    return PixelImage(width: width, height: height, format: target, bytes: out)!
  }
}

// MARK: - Synthetic images for tests

/// A small, fast random number generator that gives the same sequence for the
/// same seed on every platform (SplitMix64). For tests and synthetic images;
/// not for anything that needs real randomness.
public struct SeededGenerator: RandomNumberGenerator, Sendable {
  private var state: UInt64

  public init(seed: UInt64) {
    state = seed
  }

  public mutating func next() -> UInt64 {
    state &+= 0x9E37_79B9_7F4A_7C15
    var z = state
    z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
    z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
    return z ^ (z >> 31)
  }

  /// A value from 0 up to but not including 1.
  public mutating func unit() -> Double {
    Double(next() >> 11) / Double(1 << 53)
  }
}

/// Drawing helpers for building test pictures. They live in the library, not
/// the test target, so every package's tests (and the app's test mode) can use them.
extension PixelImage {
  /// An image of one colour. Same as `init(width:height:fill:format:)`.
  public static func solid(width: Int, height: Int, colour: RGB, format: Format = .rgba) -> PixelImage {
    PixelImage(width: width, height: height, fill: colour, format: format)
  }

  /// An image where every pixel is independent noise around `base`: each
  /// channel moves by up to `amplitude` either way, the same amount on all
  /// three when `grey` is true.
  public static func noise(
    width: Int, height: Int, base: RGB, amplitude: Int, seed: UInt64,
    grey: Bool = true, format: Format = .rgba
  ) -> PixelImage {
    var image = PixelImage(width: width, height: height, fill: base, format: format)
    image.addNoise(amplitude: amplitude, seed: seed, grey: grey)
    return image
  }

  /// Fills a rectangle (clipped to the image).
  public mutating func fillRect(_ rect: PixelRect, _ colour: RGB) {
    guard let r = rect.clamped(to: size) else { return }
    for y in r.y..<r.maxY {
      for x in r.x..<r.maxX {
        setPixel(x: x, y: y, colour)
      }
    }
  }

  /// Fills a disc: every pixel whose centre is within `radius` of the given
  /// centre. A disc of radius r is about 2r pixels across.
  public mutating func fillDisc(centreX: Double, centreY: Double, radius: Double, _ colour: RGB) {
    fillEllipse(centreX: centreX, centreY: centreY, radiusX: radius, radiusY: radius, colour)
  }

  /// Fills an ellipse, optionally rotated by `angle` radians (clockwise on
  /// screen). Useful for drawing bee-shaped blobs.
  public mutating func fillEllipse(
    centreX: Double, centreY: Double, radiusX: Double, radiusY: Double,
    angle: Double = 0, _ colour: RGB
  ) {
    guard radiusX > 0, radiusY > 0 else { return }
    let reach = max(radiusX, radiusY)
    let x0 = max(Int((centreX - reach).rounded(.down)), 0)
    let x1 = min(Int((centreX + reach).rounded(.up)), width - 1)
    let y0 = max(Int((centreY - reach).rounded(.down)), 0)
    let y1 = min(Int((centreY + reach).rounded(.up)), height - 1)
    guard x0 <= x1, y0 <= y1 else { return }
    let ca = cos(angle), sa = sin(angle)
    for y in y0...y1 {
      for x in x0...x1 {
        let dx = Double(x) + 0.5 - centreX, dy = Double(y) + 0.5 - centreY
        let u = (dx * ca + dy * sa) / radiusX
        let v = (-dx * sa + dy * ca) / radiusY
        if u * u + v * v <= 1 {
          setPixel(x: x, y: y, colour)
        }
      }
    }
  }

  /// Adds independent noise to every pixel: each channel moves by a whole
  /// number from `-amplitude` to `amplitude`, clamped to 0...255. With `grey`
  /// true all three channels of a pixel move together (brightness noise only).
  public mutating func addNoise(amplitude: Int, seed: UInt64, grey: Bool = true) {
    guard amplitude > 0 else { return }
    var generator = SeededGenerator(seed: seed)
    func shift(_ value: UInt8, _ delta: Int) -> UInt8 {
      UInt8(min(max(Int(value) + delta, 0), 255))
    }
    for y in 0..<height {
      for x in 0..<width {
        let c = rgb(x: x, y: y)
        let d0 = Int.random(in: -amplitude...amplitude, using: &generator)
        let d1 = grey ? d0 : Int.random(in: -amplitude...amplitude, using: &generator)
        let d2 = grey ? d0 : Int.random(in: -amplitude...amplitude, using: &generator)
        setPixel(x: x, y: y, RGB(shift(c.r, d0), shift(c.g, d1), shift(c.b, d2)))
      }
    }
  }

  /// Blurs with a square mean filter of the given radius (a `2r + 1` square),
  /// for making deliberately unsharp test pictures.
  public func boxBlurred(radius: Int) -> PixelImage {
    guard radius > 0 else { return self }
    var out = PixelImage(width: width, height: height, fill: .black, format: format)
    // Two passes, horizontal then vertical, each a running mean.
    var mid = out
    for y in 0..<height {
      for x in 0..<width {
        var r = 0, g = 0, b = 0
        for k in -radius...radius {
          let c = rgb(x: x + k, y: y)
          r += Int(c.r)
          g += Int(c.g)
          b += Int(c.b)
        }
        let n = 2 * radius + 1
        mid.setPixel(x: x, y: y, RGB(UInt8(r / n), UInt8(g / n), UInt8(b / n)))
      }
    }
    for y in 0..<height {
      for x in 0..<width {
        var r = 0, g = 0, b = 0
        for k in -radius...radius {
          let c = mid.rgb(x: x, y: y + k)
          r += Int(c.r)
          g += Int(c.g)
          b += Int(c.b)
        }
        let n = 2 * radius + 1
        out.setPixel(x: x, y: y, RGB(UInt8(r / n), UInt8(g / n), UInt8(b / n)))
      }
    }
    return out
  }
}
