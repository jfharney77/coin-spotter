import Foundation

// The shared types every other file in QueenCore and the app imports.
// This file is the contract between packages; later packages do not edit it.
//
// Conventions used throughout:
// - Coordinates are pixels with the origin at the top left, x to the right, y down.
// - `Box` is fractional (Double) and is used for anything Claude or a detector
//   reports. `PixelRect` is whole pixels and is used for anything that is cut
//   out of an image (tiles, crops).
// - Times are seconds as `TimeInterval` on whatever clock the caller injects
//   (the app uses seconds since the reference date; tests use a simulated clock).

// MARK: - Geometry

/// A whole-pixel size.
public struct PixelSize: Sendable, Hashable, Codable {
  public var width: Int
  public var height: Int

  public init(width: Int, height: Int) {
    self.width = width
    self.height = height
  }

  /// The longer of width and height.
  public var longSide: Int { max(width, height) }
  /// The shorter of width and height.
  public var shortSide: Int { min(width, height) }
  /// Visual tokens Claude charges for an unscaled image of this size
  /// (one per `Tuning.visualTokenPixels` square, partial squares rounded up).
  public var visualTokens: Int {
    let p = Tuning.visualTokenPixels
    return ((width + p - 1) / p) * ((height + p - 1) / p)
  }
}

/// A whole-pixel rectangle: a tile or a crop.
public struct PixelRect: Sendable, Hashable, Codable {
  public var x: Int
  public var y: Int
  public var width: Int
  public var height: Int

  public init(x: Int, y: Int, width: Int, height: Int) {
    self.x = x
    self.y = y
    self.width = width
    self.height = height
  }

  public var maxX: Int { x + width }
  public var maxY: Int { y + height }
  public var size: PixelSize { PixelSize(width: width, height: height) }
  public var isEmpty: Bool { width <= 0 || height <= 0 }
  /// The same rectangle as a fractional `Box`.
  public var box: Box { Box(x: Double(x), y: Double(y), width: Double(width), height: Double(height)) }

  /// The part of this rectangle inside an image of the given size, or nil if none.
  public func clamped(to size: PixelSize) -> PixelRect? {
    let x0 = max(x, 0), y0 = max(y, 0)
    let x1 = min(maxX, size.width), y1 = min(maxY, size.height)
    guard x1 > x0, y1 > y0 else { return nil }
    return PixelRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
  }
}

/// A rectangle in pixels, possibly fractional.
public struct Box: Sendable, Hashable, Codable {
  public var x: Double
  public var y: Double
  public var width: Double
  public var height: Double

  public init(x: Double, y: Double, width: Double, height: Double) {
    self.x = x
    self.y = y
    self.width = width
    self.height = height
  }

  /// A box of the given size centred on a point.
  public init(centreX: Double, centreY: Double, width: Double, height: Double) {
    self.init(x: centreX - width / 2, y: centreY - height / 2, width: width, height: height)
  }

  public var minX: Double { x }
  public var minY: Double { y }
  public var maxX: Double { x + width }
  public var maxY: Double { y + height }
  public var midX: Double { x + width / 2 }
  public var midY: Double { y + height / 2 }
  /// Zero for boxes with no extent.
  public var area: Double { isEmpty ? 0 : width * height }
  public var isEmpty: Bool { width <= 0 || height <= 0 }

  /// The overlap of two boxes, or nil when they do not overlap (touching edges do not count).
  public func intersection(_ other: Box) -> Box? {
    let x0 = max(minX, other.minX), y0 = max(minY, other.minY)
    let x1 = min(maxX, other.maxX), y1 = min(maxY, other.maxY)
    guard x1 > x0, y1 > y0 else { return nil }
    return Box(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
  }

  /// The smallest box containing both.
  public func union(_ other: Box) -> Box {
    let x0 = min(minX, other.minX), y0 = min(minY, other.minY)
    let x1 = max(maxX, other.maxX), y1 = max(maxY, other.maxY)
    return Box(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
  }

  /// Intersection over union, 0 (disjoint, or either box empty) to 1 (identical).
  public func iou(_ other: Box) -> Double {
    guard let overlap = intersection(other)?.area, overlap > 0 else { return 0 }
    let total = area + other.area - overlap
    return total > 0 ? overlap / total : 0
  }

  public func overlaps(_ other: Box) -> Bool { intersection(other) != nil }

  /// True for points inside or on the top and left edges.
  public func contains(x px: Double, y py: Double) -> Bool {
    px >= minX && px < maxX && py >= minY && py < maxY
  }

  /// Moved by the given amounts. Exact when everything is a whole number, which
  /// is how tile coordinates become photo coordinates and back.
  public func offsetBy(dx: Double, dy: Double) -> Box {
    Box(x: x + dx, y: y + dy, width: width, height: height)
  }

  /// Position and size multiplied by a factor (about the origin).
  public func scaled(by factor: Double) -> Box {
    Box(x: x * factor, y: y * factor, width: width * factor, height: height * factor)
  }

  /// The part inside an image of the given size, or nil if none.
  public func clamped(to size: PixelSize) -> Box? {
    intersection(Box(x: 0, y: 0, width: Double(size.width), height: Double(size.height)))
  }

  /// The smallest whole-pixel rectangle containing this box.
  public var pixelRect: PixelRect {
    let x0 = Int(minX.rounded(.down)), y0 = Int(minY.rounded(.down))
    let x1 = Int(maxX.rounded(.up)), y1 = Int(maxY.rounded(.up))
    return PixelRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
  }
}

/// Where in the photo something is, on the 3 x 3 grid positions are spoken on.
public struct GridPosition: Sendable, Hashable, Codable {
  public enum Row: Int, Sendable, Hashable, Codable, CaseIterable {
    case upper = 0, middle = 1, lower = 2
  }
  public enum Column: Int, Sendable, Hashable, Codable, CaseIterable {
    case left = 0, centre = 1, right = 2
  }

  public var row: Row
  public var column: Column
  /// Within `Tuning.edgeFraction` of a border of the photo.
  public var nearEdge: Bool

  public init(row: Row, column: Column, nearEdge: Bool = false) {
    self.row = row
    self.column = column
    self.nearEdge = nearEdge
  }

  /// The position of a point in an image of the given size. Points outside the
  /// image are treated as on its nearest border.
  public init(x: Double, y: Double, in size: PixelSize) {
    let w = Double(max(size.width, 1)), h = Double(max(size.height, 1))
    let fx = min(max(x / w, 0), 1), fy = min(max(y / h, 0), 1)
    let n = Double(Tuning.gridSize)
    let c = min(Int(fx * n), Tuning.gridSize - 1)
    let r = min(Int(fy * n), Tuning.gridSize - 1)
    let e = Tuning.edgeFraction
    self.init(
      row: Row(rawValue: r) ?? .middle,
      column: Column(rawValue: c) ?? .centre,
      nearEdge: fx < e || fx > 1 - e || fy < e || fy > 1 - e)
  }

  /// The position of a box's centre in an image of the given size.
  public init(of box: Box, in size: PixelSize) {
    self.init(x: box.midX, y: box.midY, in: size)
  }

  /// True when the two positions are the same cell or neighbours, diagonals
  /// included. `nearEdge` is ignored. This is the "same grid cell or adjacent
  /// cells" test in the Evidence rules.
  public func isSameOrAdjacent(to other: GridPosition) -> Bool {
    abs(row.rawValue - other.row.rawValue) <= 1 && abs(column.rawValue - other.column.rawValue) <= 1
  }
}

// MARK: - On-phone detection

/// Queen marking colours. `any` is a setting ("look for every colour"), never
/// the colour of a detected dot.
public enum MarkColour: String, Sendable, Hashable, Codable, CaseIterable {
  case white, yellow, red, green, blue, any

  /// The five real colours, without `any`.
  public static let paints: [MarkColour] = [.white, .yellow, .red, .green, .blue]

  /// The international colour for a queen born in the given year:
  /// white 1 and 6, yellow 2 and 7, red 3 and 8, green 4 and 9, blue 5 and 0.
  public static func forBirthYear(_ year: Int) -> MarkColour {
    switch ((year % 5) + 5) % 5 {
    case 1: return .white
    case 2: return .yellow
    case 3: return .red
    case 4: return .green
    default: return .blue
    }
  }

  /// Whether a dot of `colour` satisfies this setting.
  public func accepts(_ colour: MarkColour) -> Bool {
    self == .any || self == colour
  }
}

/// One reason the scene gate is closed. Listed in the order they are coached:
/// the first failure in `GateState.failures` is the one spoken.
public enum GateReason: String, Sendable, Hashable, Codable, CaseIterable {
  /// Too little of the view is wax, honey or bees. "I can't see comb".
  case comb
  /// Variance of the Laplacian too low. Spoken as "Hold still" unless too dark.
  case sharp
  /// Too much change since the previous analysed frame. "Hold still".
  case steady
  /// No bee-sized texture. "Move closer".
  case close
  /// Too little light. "Too dark".
  case dark
  /// Glare or overexposure. "Too bright, tilt the frame".
  case bright
}

/// The raw measurements behind a gate decision, kept for tuning and the History screen.
public struct GateMetrics: Sendable, Hashable, Codable {
  /// Fraction of pixels that look like wax, honey or bees, 0 to 1.
  public var combFraction: Double
  /// Variance of the Laplacian of luma.
  public var sharpness: Double
  /// Mean absolute luma difference from the previous analysed frame; nil for the first frame.
  public var motion: Double?
  /// Energy in the bee-sized spatial frequency band.
  public var beeTexture: Double
  /// Mean luma, 0 to 255.
  public var meanLuma: Double

  public init(combFraction: Double, sharpness: Double, motion: Double?, beeTexture: Double, meanLuma: Double) {
    self.combFraction = combFraction
    self.sharpness = sharpness
    self.motion = motion
    self.beeTexture = beeTexture
    self.meanLuma = meanLuma
  }
}

/// SceneGate's answer for one analysed stream frame.
public struct GateState: Sendable, Hashable, Codable {
  /// Every test that failed, most important to coach first. Empty means open.
  public var failures: [GateReason]
  /// The measurements, when the producer has them.
  public var metrics: GateMetrics?

  public init(failures: [GateReason] = [], metrics: GateMetrics? = nil) {
    self.failures = failures
    self.metrics = metrics
  }

  /// A gate with nothing failing.
  public static let open = GateState()

  /// All tests passed; a photo may be taken once this has held for `Tuning.gateOpenTime`.
  public var isOpen: Bool { failures.isEmpty }
  /// The reason to coach, or nil when open.
  public var reason: GateReason? { failures.first }
}

/// A paint-dot-like blob found by DotFinder, in the pixel coordinates of the
/// image it was found in (a stream frame or the photo).
public struct DotCandidate: Sendable, Hashable, Codable {
  /// Centre, in pixels of the searched image.
  public var x: Double
  public var y: Double
  /// Mean of the blob's width and height, in pixels.
  public var diameter: Double
  /// One of the five paints, never `any`.
  public var colour: MarkColour
  /// 0 to 1, higher is more dot-like. Only for ranking candidates against each other.
  public var score: Double
  /// Size of the image the dot was found in, so the position can be compared
  /// between the stream and the photo.
  public var imageSize: PixelSize

  public init(x: Double, y: Double, diameter: Double, colour: MarkColour, score: Double, imageSize: PixelSize) {
    self.x = x
    self.y = y
    self.diameter = diameter
    self.colour = colour
    self.score = score
    self.imageSize = imageSize
  }

  /// The square around the dot.
  public var box: Box { Box(centreX: x, centreY: y, width: diameter, height: diameter) }
  /// Where it is on the spoken grid.
  public var position: GridPosition { GridPosition(x: x, y: y, in: imageSize) }
}

// MARK: - Tiles

/// One piece of the photo sent to Claude in pass 1.
public struct Tile: Sendable, Hashable, Codable {
  /// Position in the tiler's output, row by row from the top left, before any are dropped.
  public var index: Int
  /// Where the tile sits in the photo.
  public var rect: PixelRect

  public init(index: Int, rect: PixelRect) {
    self.index = index
    self.rect = rect
  }

  /// A box in this tile's coordinates, moved to photo coordinates.
  public func toPhoto(_ box: Box) -> Box { box.offsetBy(dx: Double(rect.x), dy: Double(rect.y)) }
  /// A box in photo coordinates, moved to this tile's coordinates.
  public func fromPhoto(_ box: Box) -> Box { box.offsetBy(dx: -Double(rect.x), dy: -Double(rect.y)) }
}

// MARK: - Pass 1: locate

/// Pass 1 `view`: what the tile shows.
public enum ViewKind: String, Sendable, Hashable, Codable, CaseIterable {
  case beesOnComb = "bees_on_comb"
  case tooFar = "too_far"
  case tooBlurry = "too_blurry"
  case notAHive = "not_a_hive"
}

/// Pass 1 `comb`: what the comb mostly holds.
public enum CombKind: String, Sendable, Hashable, Codable, CaseIterable {
  case brood, honey, pollen, empty, mixed, unclear

  /// Honey or empty foundation: "This looks like a honey frame. She is more likely on brood."
  public var suggestsHoneyFrame: Bool { self == .honey || self == .empty }
}

/// Pass 1 `kind`: what Claude thinks a candidate is.
public enum CandidateKind: String, Sendable, Hashable, Codable, CaseIterable {
  case queen, drone, unsure
}

/// Claude's stated confidence. Ordered: `low < medium < high`.
public enum Confidence: String, Sendable, Hashable, Codable, CaseIterable, Comparable {
  case low, medium, high

  /// 0 for low, 1 for medium, 2 for high.
  public var rank: Int {
    switch self {
    case .low: return 0
    case .medium: return 1
    case .high: return 2
    }
  }

  public static func < (a: Confidence, b: Confidence) -> Bool { a.rank < b.rank }

  /// One level up, stopping at high.
  public var promoted: Confidence {
    switch self {
    case .low: return .medium
    case .medium, .high: return .high
    }
  }
}

/// One candidate from pass 1, exactly as in the reply JSON. Coordinates are
/// absolute pixels in the tile that was sent.
public struct LocateCandidate: Sendable, Hashable, Codable {
  public var x: Double
  public var y: Double
  public var width: Double
  public var height: Double
  public var kind: CandidateKind
  public var confidence: Confidence
  /// One short sentence.
  public var reason: String

  public init(
    x: Double, y: Double, width: Double, height: Double,
    kind: CandidateKind, confidence: Confidence, reason: String
  ) {
    self.x = x
    self.y = y
    self.width = width
    self.height = height
    self.kind = kind
    self.confidence = confidence
    self.reason = reason
  }

  /// The candidate's rectangle, in tile coordinates.
  public var box: Box { Box(x: x, y: y, width: width, height: height) }
}

/// The pass 1 reply for one tile. Encodes and decodes the JSON in the spec.
public struct LocateResult: Sendable, Hashable, Codable {
  public var view: ViewKind
  public var comb: CombKind
  public var candidates: [LocateCandidate]

  public init(view: ViewKind, comb: CombKind, candidates: [LocateCandidate]) {
    self.view = view
    self.comb = comb
    self.candidates = candidates
  }
}

// MARK: - Pass 2: verify

/// Pass 2 answer for one candidate.
public enum VerifyLabel: String, Sendable, Hashable, Codable, CaseIterable {
  case queen
  case drone
  case worker
  case notABee = "not_a_bee"
  case cannotTell = "cannot_tell"
}

/// The pass 2 reply for one candidate. Also the reply to a dot confirmation.
///
/// JSON keys: `label`, `confidence`, `mark_visible`, `mark_colour`, `reason`.
/// `mark_colour` decodes to nil when absent or null; the request parser in
/// ClaudeRequests maps any "no mark" string the schema uses to nil.
public struct VerifyResult: Sendable, Hashable, Codable {
  public var label: VerifyLabel
  public var confidence: Confidence
  /// A paint mark is visible on the bee.
  public var markVisible: Bool
  /// Its colour, one of the five paints, when visible and nameable.
  public var markColour: MarkColour?
  /// One short sentence, shown in History.
  public var reason: String

  public init(
    label: VerifyLabel, confidence: Confidence,
    markVisible: Bool = false, markColour: MarkColour? = nil, reason: String = ""
  ) {
    self.label = label
    self.confidence = confidence
    self.markVisible = markVisible
    self.markColour = markColour
    self.reason = reason
  }

  enum CodingKeys: String, CodingKey {
    case label, confidence, reason
    case markVisible = "mark_visible"
    case markColour = "mark_colour"
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    label = try c.decode(VerifyLabel.self, forKey: .label)
    confidence = try c.decode(Confidence.self, forKey: .confidence)
    markVisible = try c.decodeIfPresent(Bool.self, forKey: .markVisible) ?? false
    markColour = try c.decodeIfPresent(MarkColour.self, forKey: .markColour)
    reason = try c.decodeIfPresent(String.self, forKey: .reason) ?? ""
  }
}

// MARK: - One scan

/// A pass 1 candidate after merging across tiles, in photo coordinates, with
/// its pass 2 answer once there is one.
public struct ScanCandidate: Sendable, Hashable, Codable {
  /// In photo pixels.
  public var box: Box
  /// From pass 1. When merged boxes disagree, `queen` beats `unsure` beats `drone`.
  public var kind: CandidateKind
  /// From pass 1. The highest among the merged boxes.
  public var confidence: Confidence
  /// Pass 1's sentence (from the highest-confidence merged box).
  public var reason: String
  /// Where the box's centre is on the spoken grid of the photo.
  public var position: GridPosition
  /// Pass 2's answer; nil when the candidate was not sent (low confidence,
  /// over the limit of `Tuning.maxVerifyCandidates`) or the request failed.
  public var verify: VerifyResult?

  public init(
    box: Box, kind: CandidateKind, confidence: Confidence, reason: String,
    position: GridPosition, verify: VerifyResult? = nil
  ) {
    self.box = box
    self.kind = kind
    self.confidence = confidence
    self.reason = reason
    self.position = position
    self.verify = verify
  }
}

/// The fast path: a dot DotFinder saw, and what Claude said about a crop of it.
public struct DotConfirmation: Sendable, Hashable, Codable {
  /// The dot, in the coordinates of the image it was found in.
  public var dot: DotCandidate
  /// Where it is on the spoken grid.
  public var position: GridPosition
  /// Claude's answer for the crop; nil when it has not been asked or gave no
  /// usable answer. With no signal the dot then stands unconfirmed ("Possible
  /// marked queen"); with any other failure the failure is what is reported.
  public var result: VerifyResult?

  public init(dot: DotCandidate, position: GridPosition, result: VerifyResult? = nil) {
    self.dot = dot
    self.position = position
    self.result = result
  }
}

/// Token counts from the `usage` field of one or more replies.
public struct TokenUsage: Sendable, Hashable, Codable {
  public var inputTokens: Int
  public var outputTokens: Int
  /// Number of API requests these counts cover.
  public var requests: Int
  /// What the provider said these requests cost, in US dollars, when it says
  /// (OpenRouter returns `usage.cost`). Nil when the cost has to be worked out
  /// from token counts and a price table.
  public var reportedDollars: Double?

  public init(inputTokens: Int = 0, outputTokens: Int = 0, requests: Int = 0, reportedDollars: Double? = nil) {
    self.inputTokens = inputTokens
    self.outputTokens = outputTokens
    self.requests = requests
    self.reportedDollars = reportedDollars
  }

  public static let zero = TokenUsage()

  public static func + (a: TokenUsage, b: TokenUsage) -> TokenUsage {
    var dollars: Double?
    if a.reportedDollars != nil || b.reportedDollars != nil {
      dollars = (a.reportedDollars ?? 0) + (b.reportedDollars ?? 0)
    }
    return TokenUsage(
      inputTokens: a.inputTokens + b.inputTokens,
      outputTokens: a.outputTokens + b.outputTokens,
      requests: a.requests + b.requests,
      reportedDollars: dollars)
  }
}

/// Everything learned from one photo. Evidence turns a list of these (the
/// scans of the current frame side, oldest first) into a verdict.
public struct ScanResult: Sendable, Hashable, Codable {
  /// When the photo was taken, in seconds on the caller's clock.
  public var time: TimeInterval
  /// When its analysis ended, on the same clock; nil when not recorded.
  /// Evidence measures the gap to a later scan from here.
  public var finishedTime: TimeInterval?
  /// The picture was a stream frame standing in for a photo that did not
  /// arrive. It was searched for a paint dot only, so it can never end as
  /// "no queen seen".
  public var dotOnly: Bool
  /// Size of the photo, in pixels.
  public var photoSize: PixelSize
  /// Merged pass 1 candidates in photo coordinates, with pass 2 answers.
  public var candidates: [ScanCandidate]
  /// The dot path's outcome, when DotFinder saw a dot.
  public var dot: DotConfirmation?
  /// Pass 1's view, combined across tiles: `beesOnComb` if any tile says so,
  /// otherwise the most common answer.
  public var view: ViewKind
  /// Pass 1's comb, combined across tiles: the single answer if all agree,
  /// `honey` when every clear tile is honey or empty, otherwise `mixed`
  /// (ignoring `unclear` tiles when others are clear).
  public var comb: CombKind
  /// Set when the Claude passes could not be completed; the scan then carries
  /// only what the phone found by itself.
  public var failure: ClaudeFailure?
  /// Tokens the scan spent.
  public var usage: TokenUsage
  /// What the phone made of the photo before sending anything; nil when the
  /// check did not run (a stream frame, or the check switched off).
  public var photoCheck: PhotoAssessment?
  /// Pass 1 tiles left out because they lay wholly in blurred comb.
  public var softTilesDropped: Int
  /// The full search was not run because the spending limit was reached.
  public var skippedForBudget: Bool
  /// Pass 1 candidates left out because their box was unusable. A steady
  /// non-zero count means the prompt needs work.
  public var droppedCandidates: Int
  /// A second look that got no usable answer. The candidate it was about has
  /// not been ruled out, so the scan cannot end as "no queen seen".
  public var verifyFailure: ClaudeFailure?
  /// Tiles the model called too blurry or too far while others were good.
  public var unclearTiles: Int = 0
  /// The mark the wearer said their queen carries; nil when they said she has
  /// none, and in older scans.
  public var expectedMark: MarkColour?

  public init(
    time: TimeInterval, photoSize: PixelSize,
    candidates: [ScanCandidate] = [], dot: DotConfirmation? = nil,
    view: ViewKind = .beesOnComb, comb: CombKind = .unclear,
    failure: ClaudeFailure? = nil, usage: TokenUsage = .zero,
    finishedTime: TimeInterval? = nil, dotOnly: Bool = false,
    photoCheck: PhotoAssessment? = nil, softTilesDropped: Int = 0, skippedForBudget: Bool = false,
    droppedCandidates: Int = 0
  ) {
    self.time = time
    self.finishedTime = finishedTime
    self.dotOnly = dotOnly
    self.photoSize = photoSize
    self.candidates = candidates
    self.dot = dot
    self.view = view
    self.comb = comb
    self.failure = failure
    self.usage = usage
    self.photoCheck = photoCheck
    self.softTilesDropped = softTilesDropped
    self.skippedForBudget = skippedForBudget
    self.droppedCandidates = droppedCandidates
  }

  /// `finishedTime`, `dotOnly`, `photoCheck`, `softTilesDropped`,
  /// `skippedForBudget` and `droppedCandidates` were added after the first saved scans, so a record without them still decodes.
  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    time = try c.decode(TimeInterval.self, forKey: .time)
    finishedTime = try c.decodeIfPresent(TimeInterval.self, forKey: .finishedTime)
    dotOnly = try c.decodeIfPresent(Bool.self, forKey: .dotOnly) ?? false
    photoSize = try c.decode(PixelSize.self, forKey: .photoSize)
    candidates = try c.decode([ScanCandidate].self, forKey: .candidates)
    dot = try c.decodeIfPresent(DotConfirmation.self, forKey: .dot)
    view = try c.decode(ViewKind.self, forKey: .view)
    comb = try c.decode(CombKind.self, forKey: .comb)
    failure = try c.decodeIfPresent(ClaudeFailure.self, forKey: .failure)
    usage = try c.decode(TokenUsage.self, forKey: .usage)
    photoCheck = try c.decodeIfPresent(PhotoAssessment.self, forKey: .photoCheck)
    softTilesDropped = try c.decodeIfPresent(Int.self, forKey: .softTilesDropped) ?? 0
    skippedForBudget = try c.decodeIfPresent(Bool.self, forKey: .skippedForBudget) ?? false
    droppedCandidates = try c.decodeIfPresent(Int.self, forKey: .droppedCandidates) ?? 0
    verifyFailure = try c.decodeIfPresent(ClaudeFailure.self, forKey: .verifyFailure)
    unclearTiles = try c.decodeIfPresent(Int.self, forKey: .unclearTiles) ?? 0
    expectedMark = try c.decodeIfPresent(MarkColour.self, forKey: .expectedMark)
  }

  /// When this scan stopped being "now": the end of its analysis, or its
  /// capture when that was not recorded.
  public var endTime: TimeInterval { finishedTime ?? time }
}

// MARK: - Verdict

/// Why the app cannot give an answer, and so what the wearer should change.
public enum CantTellReason: String, Sendable, Hashable, Codable, CaseIterable {
  /// Photo blurred. "Hold still".
  case blurry
  /// The photo itself is too dark to search.
  case tooDark
  /// The photo itself is washed out by glare or direct sun.
  case tooBright
  /// Bees too small in the photo. "Move closer".
  case tooFar
  /// Bees piled on each other so bodies cannot be told apart.
  case tooClustered
  /// The photo does not show a hive frame.
  case notAHive
  /// No network. "No signal".
  case noSignal
  /// Claude refused, the reply was unusable, or the API returned an error.
  case requestFailed
  /// The API key is missing or rejected; fix it in Settings.
  case badKey
  /// Out of scans for the hour (the app's own limit).
  case rateLimited
  /// The spending limit is reached: only a paint dot is still checked.
  case budgetReached
  /// The API answered 429, 529 or another server error: rate limited,
  /// overloaded or down on its side.
  case apiBusy
  /// The account with the provider has no credit left.
  case noCredit
  /// The request was sent and no answer came in time.
  case tooSlow
  /// The glasses delivered no photo, only a stream frame, which is searched
  /// for a paint dot and nothing else.
  case noPhoto
}

/// What is spoken about the current frame side: the five verdicts in the spec.
public enum Verdict: Sendable, Hashable, Codable {
  /// A paint dot confirmed on a bee. "Marked queen. Lower left."
  case markedQueen(GridPosition)
  /// Pass 2 said queen with high confidence, or two scans agree.
  /// "Queen, likely. Centre, slightly right." Never worded more strongly.
  case queenLikely(GridPosition)
  /// One medium-confidence candidate; triggers an automatic rescan.
  /// With `marked` true it is a dot the phone saw that Claude has not
  /// confirmed: "Possible marked queen".
  case possibleQueen(GridPosition, marked: Bool)
  /// A good photo with no candidate. "No queen seen on this side." Never "there is no queen".
  case notOnThisSide
  /// No usable answer; the reason says what to change.
  case cantTell(CantTellReason)

  /// Where to look, for the verdicts that have a place.
  public var position: GridPosition? {
    switch self {
    case .markedQueen(let p), .queenLikely(let p), .possibleQueen(let p, _): return p
    case .notOnThisSide, .cantTell: return nil
    }
  }

  /// Strength for comparing and promoting: 0 can't tell or not on this side,
  /// 1 possible, 2 likely, 3 marked.
  public var level: Int {
    switch self {
    case .cantTell, .notOnThisSide: return 0
    case .possibleQueen: return 1
    case .queenLikely: return 2
    case .markedQueen: return 3
    }
  }

  /// "Possible queen" asks for another photo.
  public var wantsRescan: Bool {
    if case .possibleQueen = self { return true }
    return false
  }
}

/// Evidence's full output for the current frame side: the verdict plus what
/// the announcer and the screens need alongside it.
public struct Assessment: Sendable, Hashable, Codable {
  public var verdict: Verdict
  /// Add "This looks like a honey frame. She is more likely on brood."
  public var honeyFrameHint: Bool
  /// Take another photo automatically.
  public var rescan: Bool
  /// The candidate behind a positive verdict, for drawing its box; nil otherwise.
  public var candidate: ScanCandidate?
  /// "No queen seen" covers only the sharp part of the photo: tiles in
  /// blurred comb were left out. Optional so scans saved before it decode.
  public var sharpPartOnly: Bool?
  /// The place comes from an earlier photo of this side; the newest did not
  /// show her.
  public var earlierSighting: Bool?
  /// Where a second bee that might be the queen is, when it is another cell.
  public var alsoAt: GridPosition?
  /// The colour of the paint mark seen, when it is worth saying: the wearer
  /// asked for any colour, or for a different one (`expectedColour`).
  public var markColour: MarkColour?
  public var expectedColour: MarkColour?

  public init(
    verdict: Verdict, honeyFrameHint: Bool = false, rescan: Bool = false, candidate: ScanCandidate? = nil,
    sharpPartOnly: Bool? = nil
  ) {
    self.verdict = verdict
    self.honeyFrameHint = honeyFrameHint
    self.rescan = rescan
    self.candidate = candidate
    self.sharpPartOnly = sharpPartOnly
  }
}

// MARK: - Spoken status

/// Things the app says that are not about a scan's result.
public enum SpokenStatus: String, Sendable, Hashable, Codable, CaseIterable {
  /// A scan is waiting for the network.
  case noSignal
  /// A queued scan waited `Tuning.offlineQueueTime` and was dropped.
  case scanDropped
  /// Streaming was stopped after `Tuning.gateClosedStreamStopTime` with the gate closed.
  case streamStopped
  /// The glasses reported `thermalHot`.
  case glassesHot
  /// The glasses reported `batteryLow`.
  case batteryLow
  /// The hourly scan limit (`Tuning.maxScansPerHour`) is used up.
  case scanLimitReached
  /// The photo is taking a while to arrive from the glasses.
  case gettingPhoto
  /// `Tuning.budgetWarnFraction` of a spending limit is used.
  case budgetNearlyUsed
  /// A spending limit is reached; paint dots are still checked.
  case budgetMarkedOnly
  /// Spending has stopped altogether.
  case budgetStopped
  /// Several scans of the same frame side found nothing; waiting for a new one.
  case waitingForNewFrame
  /// The glasses did not deliver a photo.
  case noPhoto
  /// Settings, "play a test announcement".
  case testAnnouncement
  /// The stream began and frames are being checked.
  case watching
  /// Streaming ended on an error whose details are on the phone.
  case stoppedByProblem
  /// The scan's photo could not be written to the phone.
  case photoNotSaved
  /// Streaming began with no API key, so nothing can be searched.
  case noKey
  /// The phone's own battery is low.
  case phoneBatteryLow
  /// The phone is nearly full: photos will soon not be saved.
  case storageLow
}

// MARK: - Claude

/// The models the wearer can choose between.
public enum ClaudeModel: String, Sendable, Hashable, Codable, CaseIterable {
  case opus = "claude-opus-5-5"
  case sonnet = "claude-sonnet-5-5"
  case haiku = "claude-haiku-5-5"

  /// The `model` field of a request.
  public var id: String { rawValue }

  /// Name shown in Settings.
  public var displayName: String {
    switch self {
    case .opus: return "Opus 5.5"
    case .sonnet: return "Sonnet 5.5"
    case .haiku: return "Haiku 5.5"
    }
  }

  /// Whether the request may carry `fallbacks` (and the fallback beta header).
  public var supportsFallbacks: Bool { self != .haiku }
}

/// Everything that can go wrong with one Claude request, as a typed error.
public enum ClaudeFailure: Error, Sendable, Hashable, Codable {
  /// HTTP 401 or 403: the API key is missing, wrong or not permitted.
  case badKey
  /// HTTP 429 (or 529 overloaded). Seconds to wait, when the reply says.
  case rateLimited(retryAfter: TimeInterval?)
  /// Any other non-success status, with the API's error message if it could be read.
  case http(status: Int, message: String)
  /// `stop_reason` was `refusal`.
  case refused
  /// `stop_reason` was `max_tokens`: the JSON is cut short.
  case truncated
  /// The reply arrived but was not the JSON asked for. Says what was wrong.
  case unreadable(String)
  /// The request never got an answer because there is no network. Raised by
  /// the app's transport, not by reply parsing.
  case noConnection
  /// The request was sent and no answer came within `Tuning.requestTimeout`.
  /// Not the same as no network: it is not sent again, and the wearer is not
  /// told "No signal". Raised by the app's transport.
  case timedOut
}
