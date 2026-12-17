import XCTest

@testable import QueenCore

final class GeometryTests: XCTestCase {

  static let photoSizes: [PixelSize] = {
    var generator = SeededGenerator(seed: 99)
    var sizes = TilerTests.fixedSizes
    for _ in 0..<60 {
      sizes.append(
        PixelSize(
          width: Int.random(in: 1...9000, using: &generator),
          height: Int.random(in: 1...9000, using: &generator)))
    }
    return sizes
  }()

  func candidate(
    _ x: Double, _ y: Double, _ w: Double, _ h: Double,
    _ kind: CandidateKind = .unsure, _ confidence: Confidence = .medium, _ reason: String = ""
  ) -> LocateCandidate {
    LocateCandidate(x: x, y: y, width: w, height: h, kind: kind, confidence: confidence, reason: reason)
  }

  func reply(_ tile: Tile, _ candidates: [LocateCandidate]) -> Geometry.TileReply {
    Geometry.TileReply(tile: tile, result: LocateResult(view: .beesOnComb, comb: .brood, candidates: candidates))
  }

  // MARK: Coordinate round trip

  /// Tile to photo and back gives the identical box, for every tile of many
  /// photo sizes. Coordinates are whole or quarter pixels, as Claude reports.
  func testTileToPhotoRoundTripIsExact() {
    var generator = SeededGenerator(seed: 1)
    for photo in Self.photoSizes {
      for tile in Tiler.tiles(for: photo) {
        for _ in 0..<8 {
          let quarter = 0.25
          let w = Double(Int.random(in: 1...(tile.rect.width * 4), using: &generator)) * quarter
          let h = Double(Int.random(in: 1...(tile.rect.height * 4), using: &generator)) * quarter
          let x = Double(Int.random(in: 0...(tile.rect.width * 4), using: &generator)) * quarter - w / 2
          let y = Double(Int.random(in: 0...(tile.rect.height * 4), using: &generator)) * quarter - h / 2
          let box = Box(x: x, y: y, width: w, height: h)

          let inPhoto = tile.toPhoto(box)
          XCTAssertEqual(tile.fromPhoto(inPhoto), box)
          XCTAssertEqual(inPhoto.x, box.x + Double(tile.rect.x))
          XCTAssertEqual(inPhoto.y, box.y + Double(tile.rect.y))
          XCTAssertEqual(inPhoto.width, box.width)
          XCTAssertEqual(inPhoto.height, box.height)

          // The clamped conversion lands inside the tile's part of the photo,
          // and so inside the photo, and also round trips exactly.
          if let clamped = Geometry.photoBox(box, in: tile) {
            XCTAssertGreaterThanOrEqual(clamped.minX, Double(tile.rect.x))
            XCTAssertGreaterThanOrEqual(clamped.minY, Double(tile.rect.y))
            XCTAssertLessThanOrEqual(clamped.maxX, Double(tile.rect.maxX))
            XCTAssertLessThanOrEqual(clamped.maxY, Double(tile.rect.maxY))
            XCTAssertEqual(tile.toPhoto(tile.fromPhoto(clamped)), clamped)
          }
        }
      }
    }
  }

  // MARK: Clamping

  func testClampCutsBoxesToTheImage() {
    let size = PixelSize(width: 100, height: 50)
    // Inside: unchanged.
    XCTAssertEqual(Geometry.clamp(Box(x: 10, y: 10, width: 20, height: 20), to: size), Box(x: 10, y: 10, width: 20, height: 20))
    // Hanging over each border.
    XCTAssertEqual(Geometry.clamp(Box(x: -5, y: -5, width: 20, height: 20), to: size), Box(x: 0, y: 0, width: 15, height: 15))
    XCTAssertEqual(Geometry.clamp(Box(x: 90, y: 40, width: 20, height: 20), to: size), Box(x: 90, y: 40, width: 10, height: 10))
    // Larger than the image.
    XCTAssertEqual(Geometry.clamp(Box(x: -1000, y: -1000, width: 5000, height: 5000), to: size), Box(x: 0, y: 0, width: 100, height: 50))
  }

  func testClampDropsUnusableBoxes() {
    let size = PixelSize(width: 100, height: 50)
    let unusable = [
      Box(x: 200, y: 10, width: 20, height: 20),  // wholly outside
      Box(x: -30, y: 10, width: 20, height: 20),
      Box(x: 100, y: 0, width: 10, height: 10),  // touching the border from outside
      Box(x: 10, y: 10, width: 0, height: 20),  // no area
      Box(x: 10, y: 10, width: -5, height: 20),
      Box(x: .nan, y: 10, width: 20, height: 20),
      Box(x: 10, y: 10, width: .infinity, height: 20),
      Box(x: -.infinity, y: 10, width: .infinity, height: 20),
    ]
    for box in unusable {
      XCTAssertNil(Geometry.clamp(box, to: size), "\(box)")
    }
  }

  // MARK: Merging

  /// A bee on the seam of the top two tiles of a full photo, reported by both.
  func testSameBeeInTwoTilesMergesKeepingHigherConfidence() {
    let photo = PixelSize(width: Tuning.assumedPhotoWidth, height: Tuning.assumedPhotoHeight)
    let tiles = Tiler.tiles(for: photo)
    let left = tiles[0], right = tiles[1]
    let seamX = Double(right.rect.x) + 100  // inside both tiles
    let truth = Box(x: seamX, y: 400, width: 40, height: 90)
    let shifted = truth.offsetBy(dx: 4, dy: -3)  // the second tile's slightly different box

    let a = left.fromPhoto(truth)
    let b = right.fromPhoto(shifted)
    let replies = [
      reply(left, [candidate(a.x, a.y, a.width, a.height, .unsure, .medium, "long abdomen")]),
      reply(right, [candidate(b.x, b.y, b.width, b.height, .queen, .high, "short wings, long abdomen")]),
    ]
    let merged = Geometry.mergedCandidates(from: replies, photoSize: photo)
    XCTAssertEqual(merged.count, 1)
    XCTAssertEqual(merged[0].box, shifted)
    XCTAssertEqual(merged[0].confidence, .high)
    XCTAssertEqual(merged[0].kind, .queen)
    XCTAssertEqual(merged[0].reason, "short wings, long abdomen")
    XCTAssertEqual(merged[0].position, GridPosition(of: shifted, in: photo))
    XCTAssertNil(merged[0].verify)
  }

  func testKindQueenBeatsUnsureBeatsDroneWhateverTheConfidence() {
    let photo = PixelSize(width: Tuning.assumedPhotoWidth, height: Tuning.assumedPhotoHeight)
    let tiles = Tiler.tiles(for: photo)
    let truth = Box(x: Double(tiles[1].rect.x) + 50, y: 300, width: 40, height: 80)
    func replies(_ k0: CandidateKind, _ k1: CandidateKind) -> [Geometry.TileReply] {
      let a = tiles[0].fromPhoto(truth), b = tiles[1].fromPhoto(truth)
      return [
        reply(tiles[0], [candidate(a.x, a.y, a.width, a.height, k0, .high, "first")]),
        reply(tiles[1], [candidate(b.x, b.y, b.width, b.height, k1, .low, "second")]),
      ]
    }
    let droneThenQueen = Geometry.mergedCandidates(from: replies(.drone, .queen), photoSize: photo)
    XCTAssertEqual(droneThenQueen.map(\.kind), [.queen])
    XCTAssertEqual(droneThenQueen.map(\.confidence), [.high])
    XCTAssertEqual(droneThenQueen.map(\.reason), ["first"])
    XCTAssertEqual(Geometry.mergedCandidates(from: replies(.drone, .unsure), photoSize: photo).map(\.kind), [.unsure])
    XCTAssertEqual(Geometry.mergedCandidates(from: replies(.unsure, .queen), photoSize: photo).map(\.kind), [.queen])
  }

  func testBoxesThatBarelyOverlapOrComeFromOneTileStaySeparate() {
    let photo = PixelSize(width: Tuning.assumedPhotoWidth, height: Tuning.assumedPhotoHeight)
    let tiles = Tiler.tiles(for: photo)
    let x = Double(tiles[1].rect.x) + 50
    let first = Box(x: x, y: 300, width: 40, height: 80)

    // Different tiles, overlap below the merge threshold.
    let touching = first.offsetBy(dx: 36, dy: 0)
    XCTAssertLessThan(Geometry.overlapOfSmaller(first, touching), Tuning.mergeMinOverlap)
    let a = tiles[0].fromPhoto(first), b = tiles[1].fromPhoto(touching)
    let apart = Geometry.mergedCandidates(
      from: [
        reply(tiles[0], [candidate(a.x, a.y, a.width, a.height)]),
        reply(tiles[1], [candidate(b.x, b.y, b.width, b.height)]),
      ], photoSize: photo)
    XCTAssertEqual(apart.count, 2)

    // Same tile, good overlap: Claude called them two things, so they stay two.
    let close = first.offsetBy(dx: 15, dy: 20)
    XCTAssertGreaterThanOrEqual(Geometry.overlapOfSmaller(first, close), Tuning.mergeMinOverlap)
    let c = tiles[0].fromPhoto(close)
    let sameTile = Geometry.mergedCandidates(
      from: [reply(tiles[0], [candidate(a.x, a.y, a.width, a.height), candidate(c.x, c.y, c.width, c.height)])],
      photoSize: photo)
    XCTAssertEqual(sameTile.count, 2)

    // Nearly the same box: one bee boxed twice, not two queens.
    let copy = tiles[0].fromPhoto(first.offsetBy(dx: 5, dy: 5))
    let twice = Geometry.mergedCandidates(
      from: [reply(tiles[0], [candidate(a.x, a.y, a.width, a.height), candidate(copy.x, copy.y, copy.width, copy.height)])],
      photoSize: photo)
    XCTAssertEqual(twice.count, 1)
  }

  func testDronesDoNotCrowdAPossibleQueenOutOfTheSecondLook() {
    func one(_ kind: CandidateKind, _ confidence: Confidence) -> ScanCandidate {
      ScanCandidate(
        box: Box(x: 1, y: 1, width: 9, height: 9), kind: kind, confidence: confidence, reason: "",
        position: GridPosition(row: .middle, column: .centre))
    }
    let candidates = [one(.drone, .high), one(.drone, .high), one(.drone, .high), one(.drone, .high),
      one(.queen, .medium), one(.unsure, .low)]
    XCTAssertEqual(Geometry.indicesToVerify(in: candidates), [4, 0, 1, 2])
  }

  /// A queen's box is long and thin, so two tiles that box the same bee a
  /// little apart share little of the union. They must still merge, or pass 2
  /// is asked about her twice and Evidence reads two queens.
  func testThinBoxesOfOneBeeMergeAcrossTiles() {
    let photo = PixelSize(width: Tuning.assumedPhotoWidth, height: Tuning.assumedPhotoHeight)
    let tiles = Tiler.tiles(for: photo)
    let first = Box(x: Double(tiles[1].rect.x) + 80, y: 500, width: 30, height: 85)
    for (dx, dy) in [(18.0, 20.0), (20.0, 0.0), (0.0, 20.0), (14.0, 14.0), (20.0, 20.0), (-16.0, -20.0)] {
      let second = first.offsetBy(dx: dx, dy: dy)
      let a = tiles[0].fromPhoto(first), b = tiles[1].fromPhoto(second)
      let merged = Geometry.mergedCandidates(
        from: [
          reply(tiles[0], [candidate(a.x, a.y, a.width, a.height, .queen, .high, "first")]),
          reply(tiles[1], [candidate(b.x, b.y, b.width, b.height, .queen, .high, "second")]),
        ], photoSize: photo)
      XCTAssertEqual(merged.count, 1, "offset \(dx), \(dy)")
    }
    // The old test, intersection over union, would have kept these apart.
    XCTAssertLessThan(first.iou(first.offsetBy(dx: 18, dy: 20)), 0.2)
  }

  func testOverlapOfSmaller() {
    let box = Box(x: 0, y: 0, width: 30, height: 85)
    XCTAssertEqual(Geometry.overlapOfSmaller(box, box), 1)
    XCTAssertEqual(Geometry.overlapOfSmaller(box, box.offsetBy(dx: 30, dy: 0)), 0)
    XCTAssertEqual(Geometry.overlapOfSmaller(box, box.offsetBy(dx: 15, dy: 0)), 0.5, accuracy: 1e-9)
    // A small box inside a large one is wholly shared.
    XCTAssertEqual(Geometry.overlapOfSmaller(box, Box(x: 5, y: 5, width: 10, height: 10)), 1)
    XCTAssertEqual(Geometry.overlapOfSmaller(box, Box(x: 0, y: 0, width: 0, height: 10)), 0)
  }

  func testUnusableBoxesAreDroppedAndOverhangingOnesClamped() {
    let photo = PixelSize(width: 720, height: 1280)
    let tile = Tiler.tiles(for: photo)[0]
    let merged = Geometry.mergedCandidates(
      from: [
        reply(
          tile,
          [
            candidate(-10, 1270, 50, 50, .queen, .high),  // hangs over the bottom left corner
            candidate(5000, 5000, 40, 40),  // outside
            candidate(.nan, 0, 40, 40),
            candidate(10, 10, 0, 0),
          ])
      ], photoSize: photo)
    XCTAssertEqual(merged.map(\.box), [Box(x: 0, y: 1270, width: 40, height: 10)])
    XCTAssertEqual(merged.first?.position, GridPosition(row: .lower, column: .left, nearEdge: true))
  }

  func testNoRepliesOrNoCandidatesGiveNothing() {
    let photo = PixelSize(width: 720, height: 1280)
    XCTAssertEqual(Geometry.mergedCandidates(from: [], photoSize: photo), [])
    XCTAssertEqual(Geometry.mergedCandidates(from: [reply(Tiler.tiles(for: photo)[0], [])], photoSize: photo), [])
  }

  /// The property the spec asks for: the merged result does not depend on the
  /// order tiles come back in (nor on the order of candidates in a reply).
  func testMergeIsIndependentOfTileAndCandidateOrder() {
    var generator = SeededGenerator(seed: 4242)
    let kinds = CandidateKind.allCases, confidences = Confidence.allCases
    let photos = [
      PixelSize(width: 3024, height: 4032), PixelSize(width: 4032, height: 3024),
      PixelSize(width: 720, height: 1280), PixelSize(width: 2000, height: 2000),
      PixelSize(width: 1793, height: 3585), PixelSize(width: 6000, height: 8000),
      PixelSize(width: 5001, height: 333),
    ]
    var sawMerge = false
    for photo in photos {
      let tiles = Tiler.tiles(for: photo)
      for round in 0..<30 {
        // "Bees" in photo coordinates. Each tile that contains one reports it
        // with a little jitter and its own opinion, as Claude would. Some
        // rounds crowd the bees together so chains of overlaps occur.
        let crowded = round % 3 == 0
        let originX = Double.random(in: 0...Double(photo.width), using: &generator)
        let originY = Double.random(in: 0...Double(photo.height), using: &generator)
        var replies: [Geometry.TileReply] = tiles.map { reply($0, []) }
        var reported = 0
        for bee in 0..<12 {
          let w = Double(Int.random(in: 20...60, using: &generator))
          let h = Double(Int.random(in: 40...100, using: &generator))
          let x =
            crowded
            ? originX + Double(Int.random(in: -80...80, using: &generator))
            : Double(Int.random(in: -20...photo.width, using: &generator))
          let y =
            crowded
            ? originY + Double(Int.random(in: -80...80, using: &generator))
            : Double(Int.random(in: -20...photo.height, using: &generator))
          let truth = Box(x: x.rounded(), y: y.rounded(), width: w, height: h)
          for (i, tile) in tiles.enumerated() where tile.rect.box.overlaps(truth) {
            let jittered = truth.offsetBy(
              dx: Double(Int.random(in: -4...4, using: &generator)),
              dy: Double(Int.random(in: -4...4, using: &generator)))
            let local = tile.fromPhoto(jittered)
            replies[i].result.candidates.append(
              candidate(
                local.x, local.y, local.width, local.height,
                kinds.randomElement(using: &generator)!, confidences.randomElement(using: &generator)!,
                "bee \(bee) tile \(i)"))
            reported += 1
          }
        }

        let expected = Geometry.mergedCandidates(from: replies, photoSize: photo)
        if expected.count < reported { sawMerge = true }
        XCTAssertLessThanOrEqual(expected.count, reported)
        for candidate in expected {
          XCTAssertNotNil(Geometry.clamp(candidate.box, to: photo), "merged box outside the photo")
          XCTAssertEqual(Geometry.clamp(candidate.box, to: photo), candidate.box)
          XCTAssertEqual(candidate.position, GridPosition(of: candidate.box, in: photo))
        }
        // Strongest first.
        for (a, b) in zip(expected, expected.dropFirst()) {
          XCTAssertGreaterThanOrEqual(a.confidence, b.confidence)
        }

        XCTAssertEqual(Geometry.mergedCandidates(from: replies.reversed(), photoSize: photo), expected)
        for _ in 0..<5 {
          var shuffled = replies.shuffled(using: &generator)
          for i in shuffled.indices { shuffled[i].result.candidates.shuffle(using: &generator) }
          XCTAssertEqual(
            Geometry.mergedCandidates(from: shuffled, photoSize: photo), expected,
            "\(photo.width)x\(photo.height) round \(round)")
        }
      }
    }
    XCTAssertTrue(sawMerge, "the generated data never exercised a merge")
  }

  // MARK: Grid position and adjacency

  func testGridPositionOnThreeByThreeGrid() {
    for photo in Self.photoSizes where photo.width >= 30 && photo.height >= 30 {
      let w = Double(photo.width), h = Double(photo.height)
      let rows = GridPosition.Row.allCases, columns = GridPosition.Column.allCases
      let n = Double(Tuning.gridSize)
      for (r, row) in rows.enumerated() {
        for (c, column) in columns.enumerated() {
          // A small box centred in the middle of the cell.
          let box = Box(centreX: (Double(c) + 0.5) * w / n, centreY: (Double(r) + 0.5) * h / n, width: 2, height: 2)
          let position = Geometry.position(of: box, in: photo)
          XCTAssertEqual(position.row, row)
          XCTAssertEqual(position.column, column)
          XCTAssertFalse(position.nearEdge, "cell centres are not near an edge")
        }
      }
    }
  }

  func testNearEdgeWithinEdgeFractionOfABorder() {
    let photo = PixelSize(width: 3000, height: 4000)
    let e = Tuning.edgeFraction
    func position(_ fx: Double, _ fy: Double) -> GridPosition {
      Geometry.position(of: Box(centreX: fx * 3000, centreY: fy * 4000, width: 10, height: 10), in: photo)
    }
    XCTAssertTrue(position(e / 2, 0.5).nearEdge)
    XCTAssertTrue(position(1 - e / 2, 0.5).nearEdge)
    XCTAssertTrue(position(0.5, e / 2).nearEdge)
    XCTAssertTrue(position(0.5, 1 - e / 2).nearEdge)
    XCTAssertFalse(position(e * 1.5, 0.5).nearEdge)
    XCTAssertFalse(position(0.5, 1 - e * 1.5).nearEdge)
    XCTAssertFalse(position(0.5, 0.5).nearEdge)

    XCTAssertEqual(position(e / 2, 1 - e / 2), GridPosition(row: .lower, column: .left, nearEdge: true))
    XCTAssertEqual(position(0.9, 0.2), GridPosition(row: .upper, column: .right, nearEdge: false))
  }

  func testAdjacencyOfGridCells() {
    var all: [GridPosition] = []
    for row in GridPosition.Row.allCases {
      for column in GridPosition.Column.allCases { all.append(GridPosition(row: row, column: column)) }
    }
    for a in all {
      for b in all {
        let expected = abs(a.row.rawValue - b.row.rawValue) <= 1 && abs(a.column.rawValue - b.column.rawValue) <= 1
        XCTAssertEqual(Geometry.areSameOrAdjacent(a, b), expected)
        XCTAssertEqual(Geometry.areSameOrAdjacent(a, b), Geometry.areSameOrAdjacent(b, a))
      }
      XCTAssertTrue(Geometry.areSameOrAdjacent(a, a))
      // The centre touches everything.
      XCTAssertTrue(Geometry.areSameOrAdjacent(a, GridPosition(row: .middle, column: .centre)))
    }
    let upperLeft = GridPosition(row: .upper, column: .left)
    XCTAssertTrue(Geometry.areSameOrAdjacent(upperLeft, GridPosition(row: .middle, column: .centre)))
    XCTAssertFalse(Geometry.areSameOrAdjacent(upperLeft, GridPosition(row: .upper, column: .right)))
    XCTAssertFalse(Geometry.areSameOrAdjacent(upperLeft, GridPosition(row: .lower, column: .left)))
    // The near-edge flag plays no part.
    XCTAssertTrue(Geometry.areSameOrAdjacent(upperLeft, GridPosition(row: .upper, column: .left, nearEdge: true)))
  }

  // MARK: Pass 2 crops

  func testCropsAreCentredOnTheCandidateWhenThereIsRoom() {
    let photo = PixelSize(width: Tuning.assumedPhotoWidth, height: Tuning.assumedPhotoHeight)
    let box = Box(x: 1480, y: 1960, width: 40, height: 80)  // centre 1500, 2000
    let crops = Geometry.verifyCrops(for: box, in: photo)
    let close = Tuning.verifyCropSide / Tuning.verifyCropScale
    XCTAssertEqual(crops.close, PixelRect(x: 1500 - close / 2, y: 2000 - close / 2, width: close, height: close))
    let context = Tuning.contextCropSide
    XCTAssertEqual(crops.context, PixelRect(x: 1500 - context / 2, y: 2000 - context / 2, width: context, height: context))
    XCTAssertEqual(crops.closeSentSize, PixelSize(width: Tuning.verifyCropSide, height: Tuning.verifyCropSide))
  }

  /// The prompts say "the bee at the centre", so a candidate near a border
  /// stays at the centre and the crop hangs over the edge of the photo.
  func testCropsStayCentredAtTheBorders() {
    let photo = PixelSize(width: Tuning.assumedPhotoWidth, height: Tuning.assumedPhotoHeight)
    let close = Tuning.verifyCropSide / Tuning.verifyCropScale, context = Tuning.contextCropSide
    // A bee 20 px from the left edge, 30 from the top.
    let nearCorner = Geometry.verifyCrops(for: Box(centreX: 20, centreY: 30, width: 30, height: 30), in: photo)
    XCTAssertEqual(nearCorner.close, PixelRect(x: 20 - close / 2, y: 30 - close / 2, width: close, height: close))
    XCTAssertEqual(
      nearCorner.context, PixelRect(x: 20 - context / 2, y: 30 - context / 2, width: context, height: context))
    let bottomRight = Geometry.verifyCrops(
      for: Box(centreX: Double(photo.width) - 15, centreY: Double(photo.height) - 15, width: 30, height: 30),
      in: photo)
    XCTAssertEqual(
      bottomRight.close,
      PixelRect(x: photo.width - 15 - close / 2, y: photo.height - 15 - close / 2, width: close, height: close))
  }

  /// Over many photo sizes and candidate positions: crops are always full
  /// size, within Claude's limits, hold part of the photo, and have the
  /// candidate's centre at their own centre.
  func testCropProperties() {
    var generator = SeededGenerator(seed: 5)
    let close = Tuning.verifyCropSide / Tuning.verifyCropScale, context = Tuning.contextCropSide
    for photo in Self.photoSizes {
      let w = Double(photo.width), h = Double(photo.height)
      var boxes = [
        Box(x: 0, y: 0, width: 1, height: 1), Box(x: w - 1, y: h - 1, width: 1, height: 1),
        Box(x: 0, y: 0, width: w, height: h),
        Box(x: -500, y: -500, width: 10, height: 10), Box(x: w + 500, y: h + 500, width: 10, height: 10),
        Box(x: .nan, y: .infinity, width: 10, height: 10), Box(x: 1e300, y: -1e300, width: 10, height: 10),
      ]
      for _ in 0..<20 {
        boxes.append(
          Box(
            centreX: Double.random(in: 0...w, using: &generator), centreY: Double.random(in: 0...h, using: &generator),
            width: Double.random(in: 1...120, using: &generator), height: Double.random(in: 1...120, using: &generator)))
      }
      for box in boxes {
        let crops = Geometry.verifyCrops(for: box, in: photo)
        for (rect, side) in [(crops.close, close), (crops.context, context)] {
          XCTAssertEqual(rect.width, side)
          XCTAssertEqual(rect.height, side)
          XCTAssertNotNil(rect.clamped(to: photo), "crop \(rect) holds none of \(photo)")
          let inside = box.midX.isFinite && box.midY.isFinite && box.midX >= 0 && box.midX <= w && box.midY >= 0 && box.midY <= h
          if inside {
            // Whole-pixel rounding moves the centre by at most half a pixel.
            XCTAssertEqual(Double(rect.x) + Double(side) / 2, box.midX, accuracy: 0.5, "\(box) in \(rect)")
            XCTAssertEqual(Double(rect.y) + Double(side) / 2, box.midY, accuracy: 0.5, "\(box) in \(rect)")
          }
        }
        // What is sent stays inside the limits for one image.
        XCTAssertLessThanOrEqual(crops.closeSentSize.longSide, Tuning.verifyCropSide)
        XCTAssertLessThanOrEqual(crops.context.size.visualTokens, Tuning.maxVisualTokens)
        XCTAssertLessThanOrEqual(crops.closeSentSize.visualTokens, Tuning.maxVisualTokens)
      }
    }
  }

  func testPaddedCropKeepsTheCentreAndFillsOutsideWithGrey() {
    var photo = PixelImage.solid(width: 300, height: 400, colour: RGB(200, 150, 40))
    photo.setPixel(x: 20, y: 30, RGB(255, 0, 0))  // the "bee"
    let crops = Geometry.verifyCrops(for: Box(centreX: 20.5, centreY: 30.5, width: 1, height: 1), in: photo.size)
    let side = Tuning.verifyCropSide / Tuning.verifyCropScale
    guard let crop = photo.paddedCrop(crops.close) else { return XCTFail("no crop") }
    XCTAssertEqual(crop.size, PixelSize(width: side, height: side))
    // The marked pixel is where the photo pixel (20, 30) lands, at the centre.
    XCTAssertEqual(crop.rgb(x: 20 - crops.close.x, y: 30 - crops.close.y), RGB(255, 0, 0))
    XCTAssertEqual(20 - crops.close.x, side / 2, accuracy: 1)
    XCTAssertEqual(30 - crops.close.y, side / 2, accuracy: 1)
    // Beyond the photo's left and top edges it is plain grey; inside, the photo.
    let grey = RGB(Tuning.cropPaddingGrey, Tuning.cropPaddingGrey, Tuning.cropPaddingGrey)
    XCTAssertEqual(crop.rgb(x: 0, y: 0), grey)
    XCTAssertEqual(crop.rgb(x: side - 1, y: side - 1), RGB(200, 150, 40))
    // A rectangle inside the photo is the plain crop; BGRA stays BGRA.
    let inside = PixelRect(x: 10, y: 10, width: 50, height: 60)
    XCTAssertEqual(photo.paddedCrop(inside), photo.crop(inside))
    let bgra = photo.converted(to: .bgra)
    XCTAssertEqual(bgra.paddedCrop(crops.close)?.rgb(x: 0, y: 0), grey)
    XCTAssertEqual(bgra.paddedCrop(crops.close)?.rgb(x: 20 - crops.close.x, y: 30 - crops.close.y), RGB(255, 0, 0))
    // Wholly outside: all grey. Empty: nil.
    XCTAssertEqual(photo.paddedCrop(PixelRect(x: -50, y: -50, width: 10, height: 10))?.rgb(x: 5, y: 5), grey)
    XCTAssertNil(photo.paddedCrop(PixelRect(x: 0, y: 0, width: 0, height: 10)))
  }

  // MARK: Combining tiles and choosing what to verify

  func testCombinedViewPrefersBeesOnCombThenTheMostCommonAnswer() {
    func tile(_ view: ViewKind) -> LocateResult { LocateResult(view: view, comb: .unclear, candidates: []) }
    XCTAssertEqual(Geometry.combinedView([]), .beesOnComb)
    XCTAssertEqual(Geometry.combinedView([tile(.tooFar), tile(.tooFar), tile(.beesOnComb)]), .beesOnComb)
    XCTAssertEqual(Geometry.combinedView([tile(.tooFar), tile(.tooBlurry), tile(.tooBlurry)]), .tooBlurry)
    XCTAssertEqual(Geometry.combinedView([tile(.notAHive)]), .notAHive)
    // A tie does not depend on tile order.
    XCTAssertEqual(
      Geometry.combinedView([tile(.tooFar), tile(.tooBlurry)]),
      Geometry.combinedView([tile(.tooBlurry), tile(.tooFar)]))
  }

  func testCombinedCombIsTheSingleAnswerOrMixedIgnoringUnclear() {
    func tile(_ comb: CombKind) -> LocateResult { LocateResult(view: .beesOnComb, comb: comb, candidates: []) }
    XCTAssertEqual(Geometry.combinedComb([]), .unclear)
    XCTAssertEqual(Geometry.combinedComb([tile(.unclear), tile(.unclear)]), .unclear)
    XCTAssertEqual(Geometry.combinedComb([tile(.honey), tile(.unclear), tile(.honey)]), .honey)
    XCTAssertEqual(Geometry.combinedComb([tile(.honey), tile(.brood)]), .mixed)
    // Honey and empty foundation together are still a honey frame.
    XCTAssertEqual(Geometry.combinedComb([tile(.honey), tile(.empty), tile(.unclear)]), .honey)
    XCTAssertEqual(Geometry.combinedComb([tile(.empty), tile(.empty)]), .empty)
    XCTAssertEqual(Geometry.combinedComb([tile(.honey), tile(.empty), tile(.brood)]), .mixed)
  }

  func testIndicesToVerifySkipsLowConfidenceAndStopsAtTheLimit() {
    func candidate(_ confidence: Confidence) -> ScanCandidate {
      ScanCandidate(
        box: Box(x: 0, y: 0, width: 10, height: 10), kind: .queen, confidence: confidence, reason: "",
        position: GridPosition(row: .middle, column: .centre))
    }
    XCTAssertEqual(Geometry.indicesToVerify(in: []), [])
    XCTAssertEqual(Geometry.indicesToVerify(in: [candidate(.high), candidate(.low), candidate(.medium)]), [0, 2])
    let many = Array(repeating: candidate(.high), count: Tuning.maxVerifyCandidates + 3)
    XCTAssertEqual(Geometry.indicesToVerify(in: many), Array(0..<Tuning.maxVerifyCandidates))
  }
}
