import XCTest

@testable import QueenCore

/// Property-style checks on Tiler: the same rules asserted over many photo sizes.
final class TilerTests: XCTestCase {

  /// Sizes named in the spec, edge cases around the tile side, and tiny and odd sizes.
  static let fixedSizes: [PixelSize] = {
    let s = Tuning.tileMaxSide
    let pairs: [(Int, Int)] = [
      (3024, 4032), (4032, 3024), (720, 1280), (1280, 720),
      (1, 1), (1, 2), (2, 1), (3, 7), (27, 29), (28, 28), (29, 29), (1, 5000), (5000, 1),
      (s, s), (s + 1, s), (s, s + 1), (s + 1, s + 1), (s - 1, s - 1),
      (2 * s, 2 * s), (2 * s - 1, 2 * s + 1), (3 * s, s),
      (2576, 2576), (1000, 2500), (1793, 3585), (3315, 3316), (4838, 4839),
      (6000, 8000), (8064, 6048), (9999, 10001), (12345, 677),
    ]
    return pairs.map { PixelSize(width: $0.0, height: $0.1) }
  }()

  /// The fixed sizes plus repeatable random ones.
  static let sizes: [PixelSize] = {
    var generator = SeededGenerator(seed: 2026)
    var sizes = fixedSizes
    for _ in 0..<400 {
      sizes.append(
        PixelSize(
          width: Int.random(in: 1...9000, using: &generator),
          height: Int.random(in: 1...9000, using: &generator)))
    }
    return sizes
  }()

  /// Small limits, so tiling rules are exercised on images small enough to
  /// check pixel by pixel. The last has a token cap tighter than its side.
  static let smallLimits: [TileLimits] = [
    TileLimits(maxSide: 64, maxVisualTokens: 100, overlap: 0.15),
    TileLimits(maxSide: 50, maxVisualTokens: 100, overlap: 0.5),
    TileLimits(maxSide: 7, maxVisualTokens: 100, overlap: 0),
    TileLimits(maxSide: 1, maxVisualTokens: 1, overlap: 0.15),
    TileLimits(maxSide: 200, maxVisualTokens: 9, overlap: 0.15),
    TileLimits(maxSide: 100, maxVisualTokens: 10, overlap: 0.9),
  ]

  // MARK: Spec examples

  func testFullPhotoMakesSixTiles() {
    let photo = PixelSize(width: Tuning.assumedPhotoWidth, height: Tuning.assumedPhotoHeight)
    let tiles = Tiler.tiles(for: photo)
    XCTAssertEqual(tiles.count, 6)
    XCTAssertEqual(Set(tiles.map(\.rect.x)).count, 2)
    XCTAssertEqual(Set(tiles.map(\.rect.y)).count, 3)
    // "About 25,000 input tokens."
    XCTAssertEqual(tiles.reduce(0) { $0 + $1.rect.size.visualTokens }, 6 * 4096)
  }

  /// A picture far larger than the glasses' photo is shrunk before tiling, so
  /// one scan never sends more than `Tuning.maxTiles` pass 1 requests.
  func testShrinkFactorKeepsTheTileCountWithinTheLimit() {
    let full = PixelSize(width: Tuning.assumedPhotoWidth, height: Tuning.assumedPhotoHeight)
    XCTAssertEqual(Tiler.shrinkFactor(for: full), 1, "the glasses' own photo is never shrunk")
    XCTAssertEqual(Tiler.shrinkFactor(for: PixelSize(width: 720, height: 1280)), 1)
    XCTAssertEqual(Tiler.shrinkFactor(for: PixelSize(width: 0, height: 0)), 1)

    let huge = PixelSize(width: 6048, height: 8064)
    XCTAssertEqual(Tiler.tiles(for: huge).count, 24)
    XCTAssertEqual(Tiler.shrinkFactor(for: huge), 2)
    XCTAssertEqual(Tiler.shrunkSize(huge, by: 2), full)

    var generator = SeededGenerator(seed: 11)
    for _ in 0..<200 {
      let size = PixelSize(
        width: Int.random(in: 1...20_000, using: &generator), height: Int.random(in: 1...20_000, using: &generator))
      let factor = Tiler.shrinkFactor(for: size)
      XCTAssertLessThanOrEqual(Tiler.tiles(for: Tiler.shrunkSize(size, by: factor)).count, Tuning.maxTiles)
      if factor > 1 {
        XCTAssertGreaterThan(Tiler.tiles(for: Tiler.shrunkSize(size, by: factor - 1)).count, Tuning.maxTiles)
      }
    }
    // `shrunkSize` is the size `downscaledBox` really gives.
    let image = PixelImage.solid(width: 101, height: 67, colour: .white)
    XCTAssertEqual(image.downscaledBox(by: 3).size, Tiler.shrunkSize(image.size, by: 3))
  }

  func testPhotoWithinLimitsIsOneTile() {
    for (w, h) in [(720, 1280), (1, 1), (3, 7), (Tuning.tileMaxSide, Tuning.tileMaxSide), (1792, 5)] {
      let tiles = Tiler.tiles(for: PixelSize(width: w, height: h))
      XCTAssertEqual(tiles, [Tile(index: 0, rect: PixelRect(x: 0, y: 0, width: w, height: h))], "\(w)x\(h)")
    }
  }

  func testEmptyPhotoHasNoTiles() {
    XCTAssertEqual(Tiler.tiles(for: PixelSize(width: 0, height: 100)), [])
    XCTAssertEqual(Tiler.tiles(for: PixelSize(width: 100, height: 0)), [])
    XCTAssertEqual(Tiler.tiles(for: PixelSize(width: -5, height: -5)), [])
  }

  func testTuningLimitsAreNotTightenedByTheTokenCap() {
    XCTAssertEqual(TileLimits.tuning.side, Tuning.tileMaxSide)
    // A cap that does bite: 9 tokens is 3 x 3 token squares.
    let tight = TileLimits(maxSide: 200, maxVisualTokens: 9, overlap: 0.15)
    XCTAssertEqual(tight.side, 3 * Tuning.visualTokenPixels)
  }

  // MARK: Properties over many sizes

  func testPropertiesWithTuningLimits() {
    for photo in Self.sizes {
      checkProperties(photo: photo, limits: .tuning)
    }
  }

  func testPropertiesWithSmallLimits() {
    var generator = SeededGenerator(seed: 7)
    for limits in Self.smallLimits {
      for _ in 0..<60 {
        // Up to about six tiles a side, whatever the tile size.
        let longest = limits.side * 6 + 5
        let photo = PixelSize(
          width: Int.random(in: 1...longest, using: &generator),
          height: Int.random(in: 1...longest, using: &generator))
        checkProperties(photo: photo, limits: limits)
      }
    }
  }

  /// Coverage counted pixel by pixel, independently of how the tiles were laid out.
  func testEveryPixelIsCoveredOnSmallPhotos() {
    var generator = SeededGenerator(seed: 11)
    for limits in Self.smallLimits {
      for _ in 0..<25 {
        let w = Int.random(in: 1...150, using: &generator)
        let h = Int.random(in: 1...150, using: &generator)
        var covered = [Bool](repeating: false, count: w * h)
        for tile in Tiler.tiles(for: PixelSize(width: w, height: h), limits: limits) {
          for y in tile.rect.y..<tile.rect.maxY {
            for x in tile.rect.x..<tile.rect.maxX { covered[y * w + x] = true }
          }
        }
        XCTAssertFalse(covered.contains(false), "\(w)x\(h) \(limits)")
      }
    }
  }

  func checkProperties(photo: PixelSize, limits: TileLimits, file: StaticString = #filePath, line: UInt = #line) {
    let tiles = Tiler.tiles(for: photo, limits: limits)
    let name = "\(photo.width)x\(photo.height) \(limits)"
    func fail(_ message: String) { XCTFail("\(name): \(message)", file: file, line: line) }

    guard !tiles.isEmpty else { return fail("no tiles") }

    // Limits are never exceeded, and every tile is inside the photo.
    for tile in tiles {
      let r = tile.rect
      if r.width < 1 || r.height < 1 { fail("empty tile \(r)") }
      if r.width > limits.maxSide || r.height > limits.maxSide { fail("tile too large \(r)") }
      if r.size.visualTokens > limits.maxVisualTokens { fail("tile over token cap \(r)") }
      if r.x < 0 || r.y < 0 || r.maxX > photo.width || r.maxY > photo.height { fail("tile outside photo \(r)") }
    }

    // Tiles are a full grid (every row span with every column span), listed
    // row by row from the top left with matching indexes.
    let xs = Set(tiles.map(\.rect.x)).sorted()
    let ys = Set(tiles.map(\.rect.y)).sorted()
    if tiles.count != xs.count * ys.count { fail("not a grid") }
    for (i, tile) in tiles.enumerated() {
      if tile.index != i { fail("index \(tile.index) at place \(i)") }
      if i < xs.count * ys.count, tile.rect.x != xs[i % xs.count] || tile.rect.y != ys[i / xs.count] {
        fail("tile \(i) out of order")
      }
    }
    let width = tiles[0].rect.width, height = tiles[0].rect.height
    if tiles.contains(where: { $0.rect.width != width || $0.rect.height != height }) { fail("mixed tile sizes") }

    // Each axis: starts at 0, ends at the far border, neighbours share at
    // least the required overlap (which also means no gaps), and one tile
    // fewer could not have done it.
    checkAxis(starts: xs, side: width, length: photo.width, limits: limits, fail: fail)
    checkAxis(starts: ys, side: height, length: photo.height, limits: limits, fail: fail)

    // Already within limits means exactly one tile, the whole photo.
    let fits =
      photo.longSide <= limits.maxSide
      && PixelSize(width: photo.longSide, height: photo.longSide).visualTokens <= limits.maxVisualTokens
    if fits, tiles.map(\.rect) != [PixelRect(x: 0, y: 0, width: photo.width, height: photo.height)] {
      fail("photo within limits was cut")
    }
  }

  func checkAxis(starts: [Int], side: Int, length: Int, limits: TileLimits, fail: (String) -> Void) {
    if starts.first != 0 { fail("axis does not start at 0") }
    if (starts.last ?? 0) + side != length { fail("axis does not end at the border") }
    let overlap = Int((limits.overlap * Double(side)).rounded(.up))
    // Tiles one pixel wide cannot overlap and still advance; then gaps are the only rule.
    let required = min(overlap, side - 1)
    for (a, b) in zip(starts, starts.dropFirst()) {
      let shared = a + side - b
      if shared < required { fail("overlap \(shared) below \(required)") }
      if b <= a { fail("tiles do not advance") }
    }
    // Fewest: the furthest n - 1 tiles of the largest allowed side can reach,
    // overlapping by exactly the minimum, falls short of the photo.
    let n = starts.count
    if n > 1 {
      let maxSide = limits.side
      let minOverlap = limits.overlapPixels(forSide: maxSide)
      let reach = (n - 1) * maxSide - (n - 2) * minOverlap
      if reach >= length { fail("\(n) tiles used where \(n - 1) reach \(reach) of \(length)") }
    }
  }

  // MARK: Dropping tiles that are not comb

  func testTilesThatAreMostlyNotCombAreDropped() {
    let photo = PixelSize(width: Tuning.assumedPhotoWidth, height: Tuning.assumedPhotoHeight)
    let all = Tiler.tiles(for: photo)
    let limit = Tuning.tileMinCombFraction

    // Comb only in the top row of tiles; the fraction exactly at the limit is kept.
    let kept = Tiler.tiles(for: photo) { rect in
      rect.y == 0 ? limit : limit / 2
    }
    XCTAssertEqual(kept, all.filter { $0.rect.y == 0 })
    XCTAssertEqual(kept.map(\.index), [0, 1], "indexes are those from before dropping")

    XCTAssertEqual(Tiler.tiles(for: photo) { _ in 1 }, all)
    XCTAssertEqual(Tiler.tiles(for: photo) { _ in 0 }, [])
  }
}
