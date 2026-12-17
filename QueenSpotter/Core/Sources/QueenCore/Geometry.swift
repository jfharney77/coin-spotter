import Foundation

/// Coordinate work between tiles, the photo and the spoken grid: converting
/// and clamping the boxes Claude returns, merging the same bee seen in two
/// tiles, and choosing the crops pass 2 is sent.
public enum Geometry {

  // MARK: Clamping and tile-to-photo conversion

  /// A box Claude returned for an image of the given size, cut down to the
  /// part inside that image, or nil if nothing usable is left.
  ///
  /// Claude's coordinates are close but not guaranteed: a box can hang over
  /// the border by a few pixels, or (rarely) be nonsense. Everything
  /// downstream, crops above all, assumes boxes lie inside the image, so the
  /// check is made once, here. A box that is not finite, has no area, or lies
  /// wholly outside is dropped rather than guessed at.
  public static func clamp(_ box: Box, to size: PixelSize) -> Box? {
    guard box.x.isFinite, box.y.isFinite, box.width.isFinite, box.height.isFinite else { return nil }
    return box.clamped(to: size)
  }

  /// A box in a tile's coordinates as a box in photo coordinates, clamped to
  /// the tile first; nil if the box is unusable (see `clamp`).
  ///
  /// The conversion only adds the tile's whole-pixel origin, so it is exact
  /// and `tile.fromPhoto` undoes it exactly.
  public static func photoBox(_ box: Box, in tile: Tile) -> Box? {
    clamp(box, to: tile.rect.size).map(tile.toPhoto)
  }

  // MARK: Merging candidates across tiles

  /// One tile's pass 1 reply, with the tile it answers.
  public struct TileReply: Sendable, Hashable {
    public var tile: Tile
    public var result: LocateResult

    public init(tile: Tile, result: LocateResult) {
      self.tile = tile
      self.result = result
    }
  }

  /// All pass 1 candidates of a scan as merged candidates in photo
  /// coordinates, with grid positions filled in, strongest first.
  ///
  /// Rules:
  /// - Each box is clamped to its tile and moved to photo coordinates;
  ///   unusable boxes are dropped.
  /// - Tiles overlap, so a bee on a seam is reported by two (at a corner, up
  ///   to four) tiles. Two candidates from different tiles are taken to be
  ///   the same bee when their boxes overlap by at least
  ///   `Tuning.mergeMinOverlap` of the smaller box (see `overlapOfSmaller`).
  ///   Two candidates from the same tile are joined only when they are nearly
  ///   the same box (`Tuning.duplicateMinIoU`): Claude saw both in one image,
  ///   so anything less is two bees. A bee boxed twice would otherwise count
  ///   as two queens and cap the verdict at "possible".
  /// - "Same bee" is carried through chains (A matches B, B matches C), so
  ///   the groups do not depend on the order the tiles came back in.
  /// - A group becomes one candidate that keeps the box and the reason of
  ///   its most confident member, the highest confidence in the group, and
  ///   the strongest kind (`queen` over `unsure` over `drone`: a possible
  ///   queen must not be hidden by a neighbouring tile's milder reading).
  ///
  /// The result is the same for any order of `replies` and any order of
  /// candidates inside a reply.
  public static func mergedCandidates(from replies: [TileReply], photoSize: PixelSize) -> [ScanCandidate] {
    // Every usable candidate, in photo coordinates, remembering its tile.
    var found: [Found] = []
    for reply in replies {
      for candidate in reply.result.candidates {
        guard let box = photoBox(candidate.box, in: reply.tile) else { continue }
        found.append(
          Found(
            tileRect: reply.tile.rect, box: box, kind: candidate.kind,
            confidence: candidate.confidence, reason: candidate.reason))
      }
    }

    // Group candidates that are the same bee. `group[i]` is the group number
    // of candidate i; joining two candidates renumbers one group as the other.
    var group = Array(found.indices)
    for i in found.indices {
      for j in found.indices where j > i && group[i] != group[j] {
        let same =
          found[i].tileRect == found[j].tileRect
          ? found[i].box.iou(found[j].box) >= Tuning.duplicateMinIoU
          : overlapOfSmaller(found[i].box, found[j].box) >= Tuning.mergeMinOverlap
        guard same else { continue }
        let from = group[j], to = group[i]
        for k in group.indices where group[k] == from { group[k] = to }
      }
    }

    // One candidate per group.
    var members: [Int: [Found]] = [:]
    for i in found.indices { members[group[i], default: []].append(found[i]) }
    let merged = members.values.map { group -> ScanCandidate in
      // `group` is never empty; the fixed order makes the choice of
      // representative independent of input order, ties included.
      let best = group.min(by: isStronger)!
      let kind = group.map(\.kind).min { kindRank($0) < kindRank($1) }!
      return ScanCandidate(
        box: best.box, kind: kind, confidence: best.confidence, reason: best.reason,
        position: position(of: best.box, in: photoSize))
    }
    // Strongest first, so the caller can take the first few for pass 2.
    return merged.sorted {
      isStronger(
        Found(tileRect: nil, box: $0.box, kind: $0.kind, confidence: $0.confidence, reason: $0.reason),
        Found(tileRect: nil, box: $1.box, kind: $1.kind, confidence: $1.confidence, reason: $1.reason))
    }
  }

  /// The area two boxes share as a fraction of the smaller box: 0 when they
  /// are apart, 1 when one lies inside the other.
  ///
  /// This is the merge test, in place of intersection over union, because a
  /// bee's box is long and thin. Two tiles that put the same 30 x 85 pixel
  /// queen 18 pixels apart sideways share under a fifth of the union, yet
  /// most of either box that could be shared at that offset is shared.
  public static func overlapOfSmaller(_ a: Box, _ b: Box) -> Double {
    guard let shared = a.intersection(b)?.area, shared > 0 else { return 0 }
    let smaller = min(a.area, b.area)
    return smaller > 0 ? shared / smaller : 0
  }

  /// A pass 1 candidate in photo coordinates, before merging.
  private struct Found {
    var tileRect: PixelRect?
    var box: Box
    var kind: CandidateKind
    var confidence: Confidence
    var reason: String
  }

  /// 0 for queen, 1 for unsure, 2 for drone: the order kinds win a merge in.
  private static func kindRank(_ kind: CandidateKind) -> Int {
    switch kind {
    case .queen: return 0
    case .unsure: return 1
    case .drone: return 2
    }
  }

  /// A total order on candidates: higher confidence first, then stronger
  /// kind. The remaining comparisons (top to bottom, left to right, size,
  /// reason text) carry no meaning; they exist so that ties are always broken
  /// the same way and the output never depends on input order.
  private static func isStronger(_ a: Found, _ b: Found) -> Bool {
    if a.confidence != b.confidence { return a.confidence > b.confidence }
    if a.kind != b.kind { return kindRank(a.kind) < kindRank(b.kind) }
    if a.box.y != b.box.y { return a.box.y < b.box.y }
    if a.box.x != b.box.x { return a.box.x < b.box.x }
    if a.box.width != b.box.width { return a.box.width < b.box.width }
    if a.box.height != b.box.height { return a.box.height < b.box.height }
    return a.reason < b.reason
  }

  // MARK: Combining tiles and choosing what to verify

  /// Pass 1's `view` across the tiles of one photo, as `ScanResult.view`
  /// defines it: bees on comb if any tile says so (one good tile is a photo
  /// worth searching), otherwise the most common answer. Ties go to the kind
  /// listed first in `ViewKind`, so the answer does not depend on tile order.
  /// No replies at all gives `beesOnComb`, the neutral value.
  public static func combinedView(_ results: [LocateResult]) -> ViewKind {
    if results.isEmpty || results.contains(where: { $0.view == .beesOnComb }) { return .beesOnComb }
    var best = ViewKind.beesOnComb
    var bestCount = 0
    for kind in ViewKind.allCases {
      let count = results.filter { $0.view == kind }.count
      if count > bestCount {
        best = kind
        bestCount = count
      }
    }
    return best
  }

  /// Pass 1's `comb` across the tiles of one photo, as `ScanResult.comb`
  /// defines it: the single answer if all agree, otherwise `mixed`. Tiles
  /// that answered `unclear` are ignored when others are clear.
  ///
  /// Honey and empty foundation count as one group: a frame whose tiles say
  /// only those two is a honey frame for the purpose of the hint, so it is
  /// reported as `honey` and not as `mixed`.
  public static func combinedComb(_ results: [LocateResult]) -> CombKind {
    let clear = Set(results.map(\.comb).filter { $0 != .unclear })
    guard let first = clear.first else { return .unclear }
    if clear.count == 1 { return first }
    return clear.allSatisfy(\.suggestsHoneyFrame) ? .honey : .mixed
  }

  /// Which merged candidates go to pass 2, as indices into `candidates`:
  /// those above `Tuning.verifyAboveConfidence`, strongest first, at most
  /// `Tuning.maxVerifyCandidates`. Pass 2 costs a request each, and a
  /// low-confidence candidate is not worth one. A bee pass 1 called a drone
  /// goes last: several sure drones must not crowd out a possible queen.
  ///
  /// `candidates` is expected in the order `mergedCandidates` returns
  /// (strongest first); the order is kept.
  public static func indicesToVerify(in candidates: [ScanCandidate]) -> [Int] {
    let worthIt = candidates.indices.filter { candidates[$0].confidence > Tuning.verifyAboveConfidence }
    let queensFirst = worthIt.filter { candidates[$0].kind != .drone } + worthIt.filter { candidates[$0].kind == .drone }
    return Array(queensFirst.prefix(Tuning.maxVerifyCandidates))
  }

  // MARK: Grid position

  /// Where a box is on the spoken 3 x 3 grid of the photo, judged by its
  /// centre, with `nearEdge` set when the centre is within
  /// `Tuning.edgeFraction` of a border. The rule itself lives in
  /// `GridPosition` (Types); this is the one place Geometry applies it.
  public static func position(of box: Box, in photoSize: PixelSize) -> GridPosition {
    GridPosition(of: box, in: photoSize)
  }

  /// Whether two positions are the same cell or touching cells, diagonals
  /// included. The queen walks between scans, so Evidence asks only for
  /// "about the same place", not the same cell.
  public static func areSameOrAdjacent(_ a: GridPosition, _ b: GridPosition) -> Bool {
    a.isSameOrAdjacent(to: b)
  }

  // MARK: Pass 2 crops

  /// The two rectangles of the photo sent to pass 2 for one candidate.
  ///
  /// Both are centred on the candidate, because the prompts tell Claude to
  /// judge "the bee at the centre". Near a border a rectangle therefore runs
  /// off the photo (negative origin, or past the far side); cut it out with
  /// `PixelImage.paddedCrop`, which fills the missing part with plain grey.
  public struct VerifyCrops: Sendable, Hashable {
    /// Centred on the candidate; the app enlarges it by
    /// `Tuning.verifyCropScale` before sending.
    public var close: PixelRect
    /// The wider surroundings, sent unscaled, so Claude can compare the
    /// candidate with the workers around it.
    public var context: PixelRect

    public init(close: PixelRect, context: PixelRect) {
      self.close = close
      self.context = context
    }

    /// Size of the close crop as sent, after enlarging.
    public var closeSentSize: PixelSize {
      PixelSize(
        width: close.width * Tuning.verifyCropScale,
        height: close.height * Tuning.verifyCropScale)
    }
  }

  /// The pass 2 crops for a candidate box in photo coordinates.
  ///
  /// The close crop covers `Tuning.verifyCropSide / Tuning.verifyCropScale`
  /// photo pixels a side, so that enlarged it is `verifyCropSide` square. The
  /// context crop is `Tuning.contextCropSide` square. Both are centred on the
  /// candidate's centre and always full size.
  public static func verifyCrops(for box: Box, in photoSize: PixelSize) -> VerifyCrops {
    VerifyCrops(
      close: crop(side: Tuning.verifyCropSide / Tuning.verifyCropScale, around: box, in: photoSize),
      context: crop(side: Tuning.contextCropSide, around: box, in: photoSize))
  }

  /// A square of the given side centred on a box's centre.
  ///
  /// The square is not moved or cut to fit the photo: a candidate near a
  /// border stays at the centre and the square hangs over the edge. Sliding
  /// it back inside would put a different bee at the centre, and the centre
  /// is the bee Claude is asked about. The centre itself is held inside the
  /// photo, so at least a quarter of the square is always picture.
  public static func crop(side: Int, around box: Box, in photoSize: PixelSize) -> PixelRect {
    let length = max(side, 0)
    return PixelRect(
      x: start(length: length, centre: box.midX, limit: photoSize.width),
      y: start(length: length, centre: box.midY, limit: photoSize.height),
      width: length, height: length)
  }

  /// Where a span of `length` pixels centred on `centre` starts. The centre
  /// is first held within `0...limit`.
  private static func start(length: Int, centre: Double, limit: Int) -> Int {
    let far = Double(max(limit, 0))
    // A centre that is not a number has no meaning; use the middle of the photo.
    let held = centre.isFinite ? min(max(centre, 0), far) : far / 2
    return Int((held - Double(length) / 2).rounded())
  }
}

extension PixelImage {
  /// The part of the image inside `rect` as an image of exactly `rect`'s
  /// size, with whatever lies outside the image filled with `fill`. Unlike
  /// `crop`, the rectangle is not clamped, so what was at its centre stays at
  /// the centre. Nil only for an empty rectangle.
  public func paddedCrop(
    _ rect: PixelRect, fill: RGB = RGB(Tuning.cropPaddingGrey, Tuning.cropPaddingGrey, Tuning.cropPaddingGrey)
  ) -> PixelImage? {
    guard !rect.isEmpty else { return nil }
    var out = [UInt8](repeating: 255, count: rect.width * rect.height * 4)
    let (first, third) = format == .rgba ? (fill.r, fill.b) : (fill.b, fill.r)
    var i = 0
    while i < out.count {
      out[i] = first
      out[i + 1] = fill.g
      out[i + 2] = third
      i += 4
    }
    if let inside = rect.clamped(to: size) {
      for row in 0..<inside.height {
        let from = (inside.y + row) * bytesPerRow + inside.x * 4
        let to = ((inside.y - rect.y + row) * rect.width + (inside.x - rect.x)) * 4
        out.replaceSubrange(to..<(to + inside.width * 4), with: bytes[from..<(from + inside.width * 4)])
      }
    }
    return PixelImage(width: rect.width, height: rect.height, format: format, bytes: out)
  }
}
