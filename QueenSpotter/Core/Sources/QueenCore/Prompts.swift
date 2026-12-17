import Foundation

/// The text sent to Claude with each image. They are mirrored in
/// `eval/prompts/` from `mirror` below, so the evaluation runs the text the
/// app ships.
///
/// Status of the wording: the pass 1 text is the variant the prompt rehearsal
/// kept (`eval/prompts/round1/v1.txt`, without the JSON-shape lines the
/// rehearsal added, since the API enforces the shape here). Two rehearsal
/// rounds of three variants each found no variant that beat it; see
/// `eval/report/rehearsal.md`. Those rounds used 12 images each and agent
/// answers, so they are indicative only. Pass 2 and the dot check have not
/// been rehearsed at all. The paid measurement with `run_eval.py`, which the
/// spec says picks the final prompts, has not been run.
///
/// How they are written, and why:
/// - Plain prose that describes the situation and what the answer is used for,
///   so Claude can weigh a doubtful bee the way the beekeeper would. A list of
///   bare rules gives it nothing to reason from when a bee fits none of them.
/// - Each prompt says what each kind of mistake costs. Pass 1 and pass 2 have
///   opposite costs (pass 1 must not miss, pass 2 must not cry wolf), and
///   Claude cannot know that unless it is told.
/// - Absolute pixel coordinates are asked for by name, because that is the
///   form Claude locates things in most accurately. The app does any scaling.
/// - "Cannot tell" is offered as a good answer. At these pixel sizes it is
///   often the true one, and the app has a spoken verdict for it.
/// - Bee sizes are worked out from `Tuning`, so they follow the phase 0
///   measurements when those replace the estimates.
///
/// The JSON shape is not described here. `ClaudeRequests` sends it as a schema
/// in `output_config.format`, which the API enforces.
public enum Prompts {

  // MARK: Pass 1

  /// Pass 1, locate. Sent after one tile of the photo. `ClaudeRequests` adds a
  /// line giving the tile's size in pixels.
  public static let locate = """
    This picture was taken by a camera built into glasses worn by a beekeeper \
    during a hive inspection. The beekeeper is holding a frame of comb in front \
    of them and wants to know where the queen is on this side of it. Their hands \
    are full and they are wearing a veil, so the answer will be spoken to them.

    What you see is one tile cut from a larger photo and sent at full \
    resolution, so the frame usually runs past the borders and bees at the \
    borders may be cut off. The lens is wide and the frame is 25 to 55 cm away, \
    so the bees are small. A worker is roughly \(workerPixels) pixels long in \
    this picture and a queen roughly \(queenPixels), more if the frame is held \
    close. A hive has one queen among thousands of workers, so most tiles do \
    not contain her.

    Point out any bee that could be the queen. Each one you report gets a \
    second, closer look before anything is said to the beekeeper.

    A queen's abdomen is long and tapers to a point, and it reaches well past \
    the tips of her folded wings, so her wings look short for her body. Her \
    thorax is bare, dark and shiny where a worker's is fuzzy. Her legs are \
    longer and often splayed. Workers near her tend to turn and face her in a \
    loose ring, sometimes with a small clearing around her. She may carry a dot \
    of paint on her thorax: white, yellow, red, green or blue.

    The main lookalike is the drone. A drone is bigger than a worker too, but \
    he is stocky with a blunt, rounded end, has very large eyes that meet on \
    top of his head, and his wings cover his abdomen. When a large bee is \
    clearly a drone, report it as a drone, because knowing where the drones are \
    helps the second look. Other things that pass for a queen at this size: a \
    worker stretched out as it walks, two workers overlapping so they read as \
    one long body, a worker with its head in a cell, and a patch of shadow or \
    glare.

    Because the second look is cheap, a missed queen costs far more here than \
    an extra candidate. If you leave her out, the beekeeper is told she was not \
    seen on this side and goes on searching the rest of the hive. So include a \
    bee you have real doubts about and say so with kind unsure and low or \
    medium confidence. Do not list ordinary workers, though: every candidate \
    adds seconds while the hive stands open, and high confidence on the wrong \
    bee sends the beekeeper to look in the wrong place. Keep high for when you \
    can see the long pointed abdomen with short wings, or a paint dot on a bee. \
    When nothing stands out, an empty list is the correct and useful answer.

    For each candidate give a box around the whole bee: x and y of its top left \
    corner, then its width and height, in absolute pixels of this picture, with \
    the origin at the top left corner, x to the right and y down. Whole pixel \
    numbers, not fractions or percentages of the picture. In reason, say in one \
    short sentence what you saw that made you pick it.

    For view, say what the picture lets you do. Use bees_on_comb when you can \
    make out individual bees well enough to compare their shapes. Use too_far \
    when the bees are too small for that, too_blurry when motion or focus blur \
    hides their outlines, and not_a_hive when the picture does not show comb \
    and bees. If you cannot do the job with this picture, saying so is worth \
    more to the beekeeper than a guess: they will be told to move closer or \
    hold still and the photo will be taken again.

    For comb, say what the comb in the picture mostly holds: brood (capped or \
    open brood cells), honey (capped honey or nectar), pollen, empty (empty \
    cells or bare foundation), mixed, or unclear when bees cover it or you \
    cannot tell. The queen is rarely on a honey frame, and the beekeeper is \
    told when they are holding one.
    """

  // MARK: Pass 2

  /// Pass 2, verify. Sent after two labelled images of one candidate: the
  /// close crop, then the context crop.
  public static let verify = """
    These two pictures come from one photo taken by a camera built into glasses \
    worn by a beekeeper, who is holding a frame of comb and looking for the \
    queen. An earlier pass over the whole photo picked out one bee as a \
    possible queen, and you are being asked to check it.

    Image 1 is a small area centred on that bee, enlarged \(Tuning.verifyCropScale) \
    times. The enlargement adds no detail; it only makes the bee easier to \
    look at. In it a worker is roughly \(closeWorkerPixels) pixels long and a \
    queen roughly \(closeQueenPixels). Image 2 is a wider area around the same \
    bee at the photo's own scale, with the bee at its centre, so you can \
    compare it with its neighbours and see how they are behaving. When the bee \
    is near the border of the photo, the part of either image that lies beyond \
    the border is filled with plain grey. That grey is not part of the scene; \
    the bee is still the one at the centre.

    Decide what the bee at the centre of image 1 is.

    A queen's abdomen is long and tapers to a point, and it reaches well past \
    the tips of her folded wings, so her wings look short for her body. Her \
    thorax is bare, dark and shiny where a worker's is fuzzy, and her legs are \
    longer and often splayed. Compared with the workers around her in image 2 \
    she is clearly longer, and they often face her in a loose ring. A drone is \
    large as well, but stocky with a blunt, rounded end, very large eyes that \
    meet on top of his head, and wings that cover his abdomen. A worker is the \
    same size as nearly every other bee in image 2. Use not_a_bee when the \
    thing at the centre is a shadow, glare, a cell, debris, or two overlapping \
    bees that only looked like one long one.

    Your answer is what the beekeeper hears, so here a wrong "queen" is the \
    costly mistake. Told the queen is likely on a spot, they may set the frame \
    aside believing she is safe on it, or pick up the wrong bee to mark or \
    cage. Calling the real queen a worker costs less, because the frame is \
    photographed again as they keep looking, but it still sends them through \
    the rest of the hive for nothing. So answer queen with high confidence \
    only when you can see the features yourself in these pictures, not because \
    the earlier pass suggested it. When the bee is too small, blurred, turned \
    away or half hidden under other bees for you to judge, answer cannot_tell. \
    That is an honest and useful answer: the beekeeper is asked to move closer \
    and hold still, and a better photo is taken.

    Say also whether the bee has a paint mark. Beekeepers put a small dot of \
    paint on the top of a queen's thorax, between the wing bases, in white, \
    yellow, red, green or blue. A dot like that is strong evidence for a queen, \
    since nobody marks workers. Balls of pollen on a worker's hind legs, a \
    glint of light on a shiny thorax, and pale capped cells showing between \
    bees are not marks. Set mark_visible to true only for a dot on the thorax \
    of the centre bee, and give its colour in mark_colour; otherwise use none. \
    If you see a dot but cannot name its colour, keep mark_visible true and use \
    none for the colour.

    In reason, say in one short sentence what you saw that decided it.
    """

  // MARK: Dot confirmation

  /// The fast path. Sent after a single crop centred on a paint-coloured dot
  /// the phone found. The answer has the same shape as pass 2.
  public static let confirmDot = """
    This picture is a small area cut from a photo taken by a camera built into \
    glasses worn by a beekeeper, who is holding a frame of comb and looking for \
    a queen that may be marked with paint. A simple colour filter on the phone \
    found a small bright dot at the centre of this picture, and you are being \
    asked whether it really is a paint mark on a queen. The picture is enlarged \
    \(Tuning.verifyCropScale) times, and if the dot is near the border of the \
    photo the part beyond the border is filled with plain grey.

    Beekeepers put a small dot of paint on the top of a queen's thorax, between \
    the wing bases, in white, yellow, red, green or blue. The filter is crude \
    and is often fooled by balls of pollen on a worker's hind legs, pollen \
    packed in a cell, pale capped brood, a drop of nectar, or a glint of light. \
    Look at what the dot is sitting on. A real mark is on the back of a bee, \
    and that bee usually has the long, pointed abdomen of a queen reaching well \
    past her wing tips.

    The beekeeper will be told "marked queen" if you confirm it, and will act \
    on that, so confirm only what you can see. Set mark_visible to true and \
    give the colour in mark_colour only when the dot is paint on the thorax of \
    a bee; otherwise set mark_visible to false and mark_colour to none. For the \
    label, say what the thing under the dot is: queen, drone, worker, or \
    not_a_bee when the dot is not on a bee at all. If the picture is too small \
    or blurred to decide, answer cannot_tell. That is a good answer: the \
    beekeeper is asked to move closer and the photo is taken again.

    In reason, say in one short sentence what you saw that decided it.
    """

  // MARK: Lines added by ClaudeRequests

  /// Tells Claude the size of the picture it was sent, so that it has the
  /// range its pixel coordinates must fall in.
  public static func imageSizeLine(_ size: PixelSize) -> String {
    imageSizeTemplate
      .replacingOccurrences(of: "{width}", with: String(size.width))
      .replacingOccurrences(of: "{height}", with: String(size.height))
  }

  /// `imageSizeLine` with `{width}` and `{height}` standing for the numbers,
  /// which is how the evaluation's prompt files write it.
  static let imageSizeTemplate = "The picture is {width} pixels wide and {height} pixels high."

  // MARK: Mirror for the evaluation

  /// The prompts as the files `eval/prompts/` holds, so the evaluation runs
  /// the text the app ships: file name, then contents. `run_eval.py` reads a
  /// plain text file as the user message and fills `{width}` and `{height}`
  /// with the image's size, which reproduces what `ClaudeRequests` sends.
  ///
  /// The files are written by the test `PromptsMirrorTests`: run it with
  /// `QUEEN_PROMPTS_DIR=../eval/prompts` to regenerate them after a prompt
  /// changes. The same test fails when a file there differs from this text.
  public static var mirror: [(file: String, text: String)] {
    [
      ("pass1.txt", locate + "\n\n" + imageSizeTemplate + "\n"),
      ("pass2.txt", verify + "\n"),
      ("confirm_dot.txt", confirmDot + "\n"),
    ]
  }

  /// Eight hex digits that change when any prompt does, kept on every scan
  /// so a result can be traced to the wording that gave it. FNV-1a over the
  /// mirrored files; `run_eval.py` computes the same from `eval/prompts`.
  public static let version: String = {
    var hash: UInt32 = 2_166_136_261
    for entry in mirror {
      for byte in entry.text.utf8 { hash = (hash ^ UInt32(byte)) &* 16_777_619 }
    }
    return String(format: "%08x", hash)
  }()

  /// Labels put before each image when a request carries more than one, so
  /// the prompt can refer to them by name.
  public static func imageLabel(_ number: Int) -> String { "Image \(number):" }

  // MARK: Bee sizes

  /// "48 to 60": a body length range in millimetres as pixels at `scale` times
  /// the photo's own size.
  static func pixelRange(_ millimetres: ClosedRange<Double>, scale: Double = 1) -> String {
    let perMm = Tuning.photoPixelsPerMm * scale
    let low = Int((millimetres.lowerBound * perMm).rounded())
    let high = Int((millimetres.upperBound * perMm).rounded())
    return "\(low) to \(high)"
  }

  static let workerPixels = pixelRange(Tuning.workerLengthMm)
  static let queenPixels = pixelRange(Tuning.queenLengthMm)
  static let closeWorkerPixels = pixelRange(Tuning.workerLengthMm, scale: Double(Tuning.verifyCropScale))
  static let closeQueenPixels = pixelRange(Tuning.queenLengthMm, scale: Double(Tuning.verifyCropScale))
}
