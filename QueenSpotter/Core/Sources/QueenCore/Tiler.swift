import Foundation

/// The limits a tile must stay within. The app always uses `.tuning`; tests
/// pass other values to exercise the rules on small images.
public struct TileLimits: Sendable, Hashable {
  /// Longest allowed side of a tile, in pixels.
  public var maxSide: Int
  /// Most visual tokens one tile may cost.
  public var maxVisualTokens: Int
  /// Fraction of a tile's side that neighbouring tiles must share, 0 up to (not including) 1.
  public var overlap: Double

  public init(maxSide: Int, maxVisualTokens: Int, overlap: Double) {
    self.maxSide = maxSide
    self.maxVisualTokens = maxVisualTokens
    self.overlap = overlap
  }

  /// The limits in `Tuning`.
  public static let tuning = TileLimits(
    maxSide: Tuning.tileMaxSide,
    maxVisualTokens: Tuning.maxVisualTokens,
    overlap: Tuning.tileOverlap)

  /// The longest side a tile may really have: `maxSide`, or less if a square
  /// of `maxSide` would cost more than `maxVisualTokens`.
  ///
  /// Working with one square limit keeps the two axes independent: any tile
  /// whose sides are both at most this is inside the token cap, whatever its
  /// shape. With the values in `Tuning` the token cap does not bite (1792 is
  /// 64 tokens a side, 4096 a tile) and this is simply `maxSide`.
  public var side: Int {
    let pixelsPerToken = Tuning.visualTokenPixels
    // Largest whole number of tokens per side whose square fits the cap.
    var tokensPerSide = Int(Double(max(maxVisualTokens, 0)).squareRoot())
    while tokensPerSide * tokensPerSide > maxVisualTokens { tokensPerSide -= 1 }
    while (tokensPerSide + 1) * (tokensPerSide + 1) <= maxVisualTokens { tokensPerSide += 1 }
    // Never below one pixel, so tiling always makes progress.
    return max(1, min(maxSide, tokensPerSide * pixelsPerToken))
  }

  /// Pixels neighbouring tiles of the given side must share, rounded up so the
  /// overlap is never less than asked for.
  ///
  /// Capped one pixel short of the side: tiles that overlap completely would
  /// never advance across the photo.
  public func overlapPixels(forSide side: Int) -> Int {
    let wanted = Int((overlap * Double(side)).rounded(.up))
    return min(max(wanted, 0), max(side - 1, 0))
  }
}

/// Cuts a photo into the pieces Claude is sent in pass 1.
///
/// Why tile at all: Claude shrinks any image over its size and token limits,
/// and shrinking throws away the detail (a queen is under 90 pixels long in a
/// full photo) the photo was taken to capture. Tiles are sent unscaled, so
/// every one must be inside the limits by construction.
public enum Tiler {

  /// The fewest tiles that cover a photo of the given size.
  ///
  /// Rules:
  /// - A photo already within the limits is one tile, the whole photo. Cutting
  ///   it would only cost more requests.
  /// - Otherwise each axis is cut separately into the fewest spans that cover
  ///   it with at least the required overlap, and the tiles are every
  ///   combination of a row span and a column span.
  /// - Every tile lies wholly inside the photo, so no padding is ever sent.
  ///
  /// Tiles are returned row by row from the top left, with `index` counting in
  /// that order. An empty photo gives no tiles.
  public static func tiles(for photo: PixelSize, limits: TileLimits = .tuning) -> [Tile] {
    guard photo.width > 0, photo.height > 0 else { return [] }
    let columns = spans(length: photo.width, limits: limits)
    let rows = spans(length: photo.height, limits: limits)
    var tiles: [Tile] = []
    tiles.reserveCapacity(rows.count * columns.count)
    for row in rows {
      for column in columns {
        let rect = PixelRect(x: column.start, y: row.start, width: column.length, height: row.length)
        tiles.append(Tile(index: tiles.count, rect: rect))
      }
    }
    return tiles
  }

  /// The tiles worth sending: `tiles(for:)` without those that are mostly not comb.
  ///
  /// `combFraction` returns the fraction (0 to 1) of a rectangle of the photo
  /// that is comb-coloured; the app supplies it from SceneGate's colour test,
  /// so Tiler does not depend on SceneGate. A tile is kept when the fraction
  /// is at least `Tuning.tileMinCombFraction`. Kept tiles keep the `index`
  /// they had before any were dropped, so a tile can still be traced to its
  /// place in the grid.
  public static func tiles(
    for photo: PixelSize,
    limits: TileLimits = .tuning,
    combFraction: (PixelRect) -> Double
  ) -> [Tile] {
    tiles(for: photo, limits: limits).filter { combFraction($0.rect) >= Tuning.tileMinCombFraction }
  }

  /// The whole factor to shrink a photo by before tiling so that it makes at
  /// most `maxTiles` tiles: 1 for any photo the glasses take. A much larger
  /// picture loses detail this way, which is the lesser harm: unshrunk it
  /// would cost several scans' worth of requests in one burst.
  ///
  /// Shrink with `PixelImage.downscaledBox(by:)`, which gives the size
  /// `shrunkSize` returns.
  public static func shrinkFactor(
    for photo: PixelSize, maxTiles: Int = Tuning.maxTiles, limits: TileLimits = .tuning
  ) -> Int {
    guard photo.width > 0, photo.height > 0, maxTiles > 0 else { return 1 }
    var factor = 1
    // One tile is always reachable, so this ends.
    while tiles(for: shrunkSize(photo, by: factor), limits: limits).count > maxTiles { factor += 1 }
    return factor
  }

  /// The size `PixelImage.downscaledBox(by:)` gives a photo of this size.
  public static func shrunkSize(_ photo: PixelSize, by factor: Int) -> PixelSize {
    let f = max(factor, 1)
    return PixelSize(width: (photo.width + f - 1) / f, height: (photo.height + f - 1) / f)
  }

  /// One axis of a tile: where it starts and how long it is, in pixels.
  struct Span: Hashable {
    var start: Int
    var length: Int
    var end: Int { start + length }
  }

  /// Cuts one axis of the photo into the fewest spans.
  ///
  /// When the axis is longer than a tile, every span is a full tile side:
  /// a full-size tile costs no extra request, and the slack beyond the
  /// required overlap is spread evenly, so every seam gets more shared
  /// pixels than the minimum. A bee on a seam is then more likely to be whole
  /// in at least one tile.
  static func spans(length: Int, limits: TileLimits) -> [Span] {
    guard length > 0 else { return [] }
    let side = limits.side
    // Short enough to send whole.
    if length <= side { return [Span(start: 0, length: length)] }

    // Each tile after the first may advance at most `side - overlap` pixels,
    // and the last must end exactly at the far border.
    let maxStep = side - limits.overlapPixels(forSide: side)
    let travel = length - side
    let steps = (travel + maxStep - 1) / maxStep  // rounded up
    // Spread the starts evenly from 0 to `travel`. Whole-number division
    // makes consecutive steps differ by at most one pixel, and none exceeds
    // `maxStep`, because `travel / steps` is at most `maxStep`.
    return (0...steps).map { i in Span(start: i * travel / steps, length: side) }
  }
}
