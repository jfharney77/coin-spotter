import Foundation

/// Every threshold and limit in Queen Spotter, in one place.
///
/// Values the spec states are copied from it. Values marked UNTUNED are starting
/// guesses the spec does not give; they are expected to change after phase 0
/// (device measurements) and phase 2 (evaluation). Change values here, never by
/// writing a literal somewhere else.
///
/// This file is part of the contract: later packages read it and do not edit it.
/// (The integrator added the dot-surround values and the prices, which packages B
/// and D had to define in their own files.)
public enum Tuning {

  // MARK: Stream

  /// Frames per second requested from the glasses (valid: 2, 7, 15, 24, 30).
  public static let streamFrameRate: UInt = 7
  /// Width of a `StreamingResolution.high` frame, in pixels (portrait).
  public static let streamWidth = 720
  /// Height of a `StreamingResolution.high` frame, in pixels (portrait).
  public static let streamHeight = 1280
  /// Minimum seconds between stream frames handed to SceneGate and DotFinder
  /// (so they run about twice a second).
  public static let analysisInterval: TimeInterval = 0.5
  /// UNTUNED. The same when the phone itself reports it is running hot. It is
  /// zipped inside a bee suit in the sun, and analysing frames is the one part
  /// of its work that can be slowed without missing anything.
  public static let hotAnalysisInterval: TimeInterval = 1

  // MARK: Scan cycle and limits

  /// The gate must stay open this long before a photo is taken automatically.
  public static let gateOpenTime: TimeInterval = 0.7
  /// While the gate is closed, say why at most once in this many seconds.
  public static let coachingInterval: TimeInterval = 6
  /// UNTUNED. After the same hint has been given this many times running, the
  /// wearer has heard it; it is then repeated only every `coachingSlowInterval`.
  public static let coachingRepeatsBeforeSlowing = 4
  public static let coachingSlowInterval: TimeInterval = 15
  /// UNTUNED. Once the gate is open its tests are this much easier to pass, so
  /// a reading that hovers at a threshold does not flap it open and shut.
  public static let gateSlack = 0.15
  /// After two or more scans running for which the glasses sent no photo, the
  /// wait before the next automatic one doubles each time, up to this.
  public static let maxPhotoFailureWait: TimeInterval = 60
  /// Minimum seconds between the starts of two scans.
  public static let scanInterval: TimeInterval = 5
  /// Hard ceiling on scans in any rolling hour.
  public static let maxScansPerHour = 120
  /// Length of the rolling window `maxScansPerHour` is counted over, in seconds.
  public static let scanRateWindow: TimeInterval = 3600
  /// A soft "still working" sound plays this often during a full search.
  public static let progressSoundInterval: TimeInterval = 3
  /// Target seconds from the capture tick to a spoken result on the dot (fast) path.
  public static let fastAnswerTarget: TimeInterval = 4
  /// Target seconds from the capture tick to a spoken result on the full search.
  public static let fullSearchTarget: TimeInterval = 12
  /// Stop streaming after the gate has been closed this long, and say so.
  public static let gateClosedStreamStopTime: TimeInterval = 180
  /// With no network, a scan waits in the queue this long before it is dropped.
  public static let offlineQueueTime: TimeInterval = 60
  /// UNTUNED. Most automatic rescans after a "possible queen" on one frame side.
  public static let maxAutomaticRescans = 2

  // MARK: SceneGate

  /// "Comb in view" passes when at least this fraction of pixels look like
  /// wax, honey or bees.
  public static let combFraction = 0.4
  /// UNTUNED. Hue range, in degrees, counted as wax, honey or bee (orange to yellow-brown).
  public static let combHueRange: ClosedRange<Double> = 10...65
  /// UNTUNED. Minimum HSV saturation (0 to 1) for a pixel inside `combHueRange` to count as comb.
  public static let combMinSaturation = 0.15
  /// UNTUNED. HSV value range (0 to 1) of a comb-coloured pixel.
  public static let combValueRange: ClosedRange<Double> = 0.12...0.97
  /// UNTUNED. Pixels darker than this HSV value count as bee (dark brown or black)
  /// whatever their hue, down to `combDarkMinValue`.
  public static let combDarkMaxValue = 0.30
  /// UNTUNED. Pixels below this HSV value are shadow, not bee.
  public static let combDarkMinValue = 0.04
  /// UNTUNED. "Sharp" passes when the variance of the Laplacian of luma (0 to 255 scale)
  /// is above this.
  public static let minSharpness = 60.0
  /// UNTUNED. "Steady" passes when the mean absolute luma difference (0 to 255) from the
  /// previous analysed frame is below this.
  public static let maxMotion = 6.0
  /// UNTUNED. Spatial period, in stream pixels, of the texture bees make at 30 to 45 cm
  /// (a worker is about 16 to 24 pixels long and a third as wide).
  public static let beeTexturePeriodRange: ClosedRange<Double> = 6...24
  /// UNTUNED. "Close enough" passes when band energy in `beeTexturePeriodRange`, as a
  /// fraction of total luma variance, is at least this.
  public static let minBeeTextureEnergy = 0.25
  /// UNTUNED. Mean luma (0 to 255) below this is "Too dark".
  public static let tooDarkLuma = 40.0
  /// UNTUNED. Mean luma (0 to 255) above this is "Too bright, tilt the frame".
  public static let tooBrightLuma = 215.0
  /// UNTUNED. Stream frames are shrunk so the long side is at most this before the
  /// gate's colour, sharpness and motion measurements, to keep them cheap.
  public static let gateAnalysisMaxSide = 320

  // MARK: DotFinder

  /// A paint dot is this many pixels across in the stream.
  public static let dotDiameterRange: ClosedRange<Double> = 3...12
  /// The dot is about this many times larger in the still photo than in the stream.
  public static let photoDotScale = 3.0
  /// Dot size range in the still photo (`dotDiameterRange` times `photoDotScale`).
  public static let photoDotDiameterRange: ClosedRange<Double> =
    dotDiameterRange.lowerBound * photoDotScale...dotDiameterRange.upperBound * photoDotScale
  /// The surround must be darker than the dot on at least this many of four sides.
  public static let dotDarkSides = 3
  /// A dot must be seen in this many consecutive analysed frames.
  public static let dotConsecutiveFrames = 2
  /// UNTUNED. A dot seen in consecutive frames may have moved at most this many
  /// stream pixels between them.
  public static let dotMatchDistance = 40.0
  /// UNTUNED. Minimum HSV saturation of a yellow, red, green or blue dot.
  public static let dotMinSaturation = 0.5
  /// UNTUNED. Minimum HSV value of a yellow, red, green or blue dot.
  public static let dotMinValue = 0.35
  /// UNTUNED. Maximum HSV saturation of a white dot.
  public static let dotWhiteMaxSaturation = 0.18
  /// UNTUNED. Minimum HSV value of a white dot.
  public static let dotWhiteMinValue = 0.80
  /// UNTUNED. Hue range of a yellow dot, in degrees.
  public static let dotYellowHueRange: ClosedRange<Double> = 42...70
  /// UNTUNED. A red dot has hue at or above this, or at or below `dotRedHueMax` (red wraps at 360).
  public static let dotRedHueMin = 345.0
  /// UNTUNED. See `dotRedHueMin`.
  public static let dotRedHueMax = 12.0
  /// UNTUNED. Hue range of a green dot, in degrees.
  public static let dotGreenHueRange: ClosedRange<Double> = 80...165
  /// UNTUNED. Hue range of a blue dot, in degrees.
  public static let dotBlueHueRange: ClosedRange<Double> = 190...260
  /// UNTUNED. The dot's mean luma must exceed its surround's by this much (0 to 255)
  /// on a side for that side to count as darker.
  public static let dotMinContrast = 30.0
  /// UNTUNED. Blob area divided by the area of the circle through its bounding box;
  /// below this the blob is not round enough.
  public static let dotMinRoundness = 0.6
  /// UNTUNED. Longest bounding-box side divided by shortest; above this it is not round.
  public static let dotMaxAspect = 1.6
  /// UNTUNED. Pixels skipped between the edge of a dot and the strip of
  /// surround measured beside it. Compression and lens blur smear the dot's
  /// edge over about one pixel, and that smear is neither dot nor surround.
  public static let dotSurroundGap = 1
  /// UNTUNED. Thickness of the measured strip of surround, as a fraction of
  /// the dot's diameter (never less than one pixel). Kept thin because the
  /// dark thing around a paint dot is the queen's thorax, which is only a
  /// little wider than the dot; a thick strip would reach past it onto wings,
  /// other bees and comb.
  public static let dotSurroundThickness = 0.25
  /// UNTUNED. A side only counts as dark when its mean luma (0 to 255) is at
  /// most this, however much brighter the dot is. Being darker than the dot is
  /// not enough by itself: wax is darker than the white cap of a cell or a
  /// burnt-out highlight, yet wax is not a dark surround. A sunlit black
  /// thorax is well below this; wax, cappings and pollen are well above.
  public static let dotSurroundMaxLuma = 120.0

  // MARK: Tiler

  /// Longest side of a tile sent to Claude, in pixels (1792 x 1792 is 4096 visual tokens).
  public static let tileMaxSide = 1792
  /// Most visual tokens Claude gives one image before shrinking it.
  public static let maxVisualTokens = 4784
  /// One visual token covers a square this many pixels on a side.
  public static let visualTokenPixels = 28
  /// Longest side Claude sees at full size; anything larger is shrunk.
  public static let maxFullSizeLongSide = 2576
  /// Neighbouring tiles share this fraction of a tile's side.
  public static let tileOverlap = 0.15
  /// UNTUNED. Most pass 1 tiles one scan may send. A full glasses photo makes
  /// 6. A larger picture (from the photo library, say) is shrunk by a whole
  /// factor before tiling until it fits, so one scan cannot cost several
  /// times the estimate or send two dozen requests in one burst.
  public static let maxTiles = 8
  /// UNTUNED. A tile is dropped when less than this fraction of it is comb-coloured.
  /// Kept low on purpose: dropping the tile with the queen in it costs far more
  /// than sending one tile of grass.
  public static let tileMinCombFraction = 0.2

  // MARK: Photo check

  /// The photo is cut into this many rows and columns for the blur check.
  public static let photoCheckGrid = 4
  /// Side of the patch, at the middle of each cell, that sharpness is measured on.
  public static let photoSharpnessPatchSide = 256
  /// A photo is blurred when the median sharpness (variance of the Laplacian,
  /// at the photo's own resolution) over its comb cells is under this.
  /// Chosen from `eval/report/sharpness.md`: on the evaluation images it turns
  /// away under 1 percent of clean photos and catches about 6 in 10 with a
  /// 7 pixel motion blur and 8 in 10 with 11 pixels. Deliberately low, because
  /// a threshold that is too high would call every photo blurred. UNTUNED for
  /// real glasses photos, which none of those images are.
  public static let photoMinSharpness = 150.0
  /// The blur verdict needs at least this many comb cells to stand on.
  public static let photoCheckMinCombCells = 3
  /// After a blurred photo the next one may be taken this soon, without the
  /// usual `scanInterval` wait: nothing was sent, so nothing was spent.
  public static let retakeInterval: TimeInterval = 2

  // MARK: Budget

  /// Spending limits a new install starts with, in dollars. Guesses.
  public static let defaultSessionBudget = 3.0
  public static let defaultMonthBudget = 20.0
  /// "Eighty percent of the budget used" is said at this share of a limit.
  public static let budgetWarnFraction = 0.8
  /// Past the limit a paint dot is still confirmed, at under a cent a time,
  /// until this share of it; then nothing more is sent.
  public static let budgetStopFraction = 1.2
  /// After this many scans in a row that end "no queen seen" without the
  /// frame being turned, automatic capture waits for a new frame.
  public static let maxEmptyScansPerScene = 3
  /// For the estimate of a search's cost: text tokens sent with each image,
  /// and tokens in each answer.
  public static let estimateTextTokens = 1200
  public static let estimateOutputTokens = 400
  /// "Getting the photo" is said when the photo takes longer than this to
  /// arrive, so a slow transfer is not mistaken for slow thinking.
  public static let slowPhotoTime: TimeInterval = 3

  // MARK: Claude requests

  /// Path of the Messages endpoint.
  public static let apiURL = "https://api.anthropic.com/v1/messages"
  /// Value of the `anthropic-version` header.
  public static let apiVersion = "2026-10-21"
  /// Beta header value that enables refusal fallbacks.
  public static let fallbackBeta = "server-side-fallback-2026-07-01"
  /// Value of the `fallbacks` field on models that support it.
  public static let fallbacks = "default"
  /// `max_tokens` on every request.
  public static let maxTokens = 8000
  /// `output_config.effort`. Starting value; phase 2 picks the final one.
  public static let effort = "medium"
  /// Model used unless the wearer picks another.
  public static let defaultModel = ClaudeModel.opus
  /// Value of `transformations.oversized_image` on every image block.
  public static let oversizedImage = "error"
  /// UNTUNED. JPEG quality (0 to 1) for tiles and crops sent to Claude.
  public static let jpegQuality = 0.9
  /// UNTUNED. Seconds a request may go without an answer before it is given
  /// up. Requests are not streamed, so nothing arrives until Claude has
  /// finished, and a pass 1 tile on Opus with adaptive thinking can take well
  /// over half a minute. A request that runs out of time is not sent again:
  /// it may already have been billed.
  public static let requestTimeout: TimeInterval = 90
  /// UNTUNED. The same for the dot confirmation, which is one small crop and
  /// is meant to be the fast answer.
  public static let dotRequestTimeout: TimeInterval = 30
  /// UNTUNED. An answer of "busy" (429, 529 or another server error) is asked
  /// again at most this many times. Such an answer is not billed.
  public static let maxBusyRetries = 2
  /// UNTUNED. Seconds before the first of those retries, when the reply does
  /// not say how long to wait; doubled for the second.
  public static let busyRetryPause: TimeInterval = 1.5
  /// UNTUNED. A reply that asks for a longer wait than this is not waited out:
  /// the wearer is standing with a frame in their hands.
  public static let maxBusyWait: TimeInterval = 8
  /// Longest error message kept on a scan's record.
  public static let maxErrorMessageLength = 300
  /// Seconds a test of the API key may take.
  public static let keyCheckTimeout: TimeInterval = 15
  /// Anthropic's models endpoint, which answers for free: used to test a key.
  public static let modelsURL = "https://api.anthropic.com/v1/models"
  /// US dollars per million input tokens, by model.
  public static let inputDollarsPerMillion: [ClaudeModel: Double] = [
    .opus: 4, .sonnet: 2, .haiku: 0.10,
  ]
  /// US dollars per million output tokens, by model.
  public static let outputDollarsPerMillion: [ClaudeModel: Double] = [
    .opus: 20, .sonnet: 10, .haiku: 0.50,
  ]
  /// Tokens the prices above are quoted per.
  public static let priceTokenUnit = 1_000_000.0

  // MARK: Pass 1 and pass 2

  /// UNTUNED. Candidates from overlapping tiles merge when the area their
  /// boxes share is at least this fraction of the smaller box. The spec says
  /// "when their boxes overlap"; the fraction keeps two neighbouring bees
  /// whose boxes only brush each other apart. It is measured against the
  /// smaller box and not the union because a queen's box is long and thin
  /// (about 30 x 85 pixels), so two tiles that disagree by 20 pixels sideways
  /// share little of the union while plainly boxing the same bee.
  public static let mergeMinOverlap = 0.2
  /// UNTUNED. Two boxes in the same tile are one bee boxed twice when they
  /// share at least this much of their union. High, because the model saw both
  /// in one image: only a near copy is taken for a slip.
  public static let duplicateMinIoU = 0.6

  // MARK: The phone

  /// UNTUNED. The wearer is warned at Start when less than this is free: about
  /// 100 scans at 3 MB a photo, with room for the rest of the phone to work.
  public static let minFreeBytes = 500_000_000
  /// The wearer is warned once when the phone's battery is at or under this.
  public static let phoneBatteryLow = 0.1
  /// Most merged candidates sent to pass 2 in one scan.
  public static let maxVerifyCandidates = 4
  /// Candidates must be above this confidence to reach pass 2.
  public static let verifyAboveConfidence = Confidence.low
  /// Side of the pass 2 close crop as sent, in pixels.
  public static let verifyCropSide = 448
  /// The close crop is enlarged by this factor, so it covers
  /// `verifyCropSide / verifyCropScale` photo pixels a side.
  public static let verifyCropScale = 2
  /// Side of the pass 2 context crop, in photo pixels, sent unscaled.
  public static let contextCropSide = 1024
  /// UNTUNED. Grey level (0 to 255) that fills the part of a pass 2 crop that
  /// runs off the photo, so the candidate stays at the centre of the crop.
  public static let cropPaddingGrey: UInt8 = 128

  // MARK: Evidence and position

  /// Two scans this close in time with candidates in the same or adjacent grid
  /// cells promote the verdict one level. The gap runs from the end of the
  /// earlier scan (its verdict) to the capture of the later one: a full search
  /// alone can take most of 20 seconds, so start to start would rule out the
  /// automatic rescan the rule exists for.
  public static let promotionWindow: TimeInterval = 20
  /// UNTUNED. A paint mark Claude confirmed keeps answering "marked queen" for
  /// this frame side for this long after the scan that saw it, when later
  /// photos miss the dot. Past that the position is too old to send anyone to.
  public static let markMemoryTime: TimeInterval = 60
  /// UNTUNED. The gate closed for this long means the wearer turned the frame
  /// or picked up another, so earlier scans stop being evidence. Shorter than
  /// this is a wobble while moving closer.
  public static let sceneChangeTime: TimeInterval = 2
  /// Rows and columns of the grid positions are spoken on.
  public static let gridSize = 3
  /// "Near the edge" is spoken within this fraction of the photo's width or
  /// height from a border.
  public static let edgeFraction = 0.10

  // MARK: Camera estimates (replace with phase 0 measurements)

  /// ESTIMATE. Pixels per millimetre in the stream at 40 cm.
  public static let streamPixelsPerMm = 1.3
  /// ESTIMATE. Pixels per millimetre in a full still photo at 40 cm.
  public static let photoPixelsPerMm = 4.0
  /// ESTIMATE. Width of a `PhotoResolution.full` photo, in pixels.
  public static let assumedPhotoWidth = 3024
  /// ESTIMATE. Height of a `PhotoResolution.full` photo, in pixels.
  public static let assumedPhotoHeight = 4032
  /// Length of a queen, in millimetres.
  public static let queenLengthMm: ClosedRange<Double> = 18...22
  /// Length of a worker, in millimetres.
  public static let workerLengthMm: ClosedRange<Double> = 12...15
}
