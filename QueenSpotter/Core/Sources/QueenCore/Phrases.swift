import Foundation

/// Every sentence the app speaks, in one place.
///
/// Two promises are kept here and checked by the tests:
/// - An unmarked queen is never worded more strongly than "likely". Under a
///   hundred pixels of abdomen cannot support more, and a wearer who trusts a
///   wrong "found" stops looking.
/// - Absence is never stated. The app only saw one photo of one side, so the
///   most it says is "No queen seen on this side".
public enum Phrases {

  // MARK: - Verdicts

  /// The sentence for a verdict, as in the spec's "Verdicts and what is spoken".
  public static func sentence(for verdict: Verdict) -> String {
    switch verdict {
    case .markedQueen(let position):
      return "Marked queen. \(capitalised(place(position)))."
    case .queenLikely(let position):
      return "Queen, likely. \(capitalised(place(position)))."
    case .possibleQueen(let position, let marked):
      // The instruction is what makes the automatic rescan worth taking:
      // closer and steadier is the only thing that adds pixels.
      let what = marked ? "Possible marked queen" : "Possible queen"
      return "\(what), \(place(position)). \(possibleQueenAdvice)"
    case .notOnThisSide:
      return notOnThisSide
    case .cantTell(let reason):
      return sentence(for: reason)
    }
  }

  /// Everything spoken for an assessment: the verdict, then the honey-frame
  /// hint when Evidence asked for it.
  public static func sentence(for assessment: Assessment) -> String {
    let verdict = sentence(for: assessment.verdict)
    return assessment.honeyFrameHint ? "\(verdict) \(honeyFrameHint)" : verdict
  }

  /// A good photo with no candidate. Worded as what was seen, never as "there
  /// is no queen": she may be on the other side, or under another bee.
  public static let notOnThisSide = "No queen seen on this side."

  /// Follows "Possible queen" and tells the wearer how to make the rescan better.
  public static let possibleQueenAdvice = "Move closer and hold still."

  /// Added when pass 1 says the comb is capped honey or empty foundation, to
  /// every verdict short of "likely" (Evidence decides).
  /// Costs nothing extra and is often the most useful thing said.
  public static let honeyFrameHint = "This looks like a honey frame. She is more likely on brood."

  /// The hint for a comb kind, or nil when the comb gives no reason for one.
  public static func honeyFrameHint(for comb: CombKind) -> String? {
    comb.suggestsHoneyFrame ? honeyFrameHint : nil
  }

  /// Why the app cannot tell, and what to change.
  public static func sentence(for reason: CantTellReason) -> String {
    switch reason {
    case .blurry: return "The photo was blurred. Hold still."
    case .tooFar: return "Too far to tell. Move closer."
    case .tooClustered: return "The bees are too clustered to tell. Move closer, or wait for them to spread out."
    case .notAHive: return "That doesn't look like a hive frame. Point at the comb."
    case .noSignal: return "No signal."
    case .requestFailed: return "I couldn't check that photo."
    case .badKey: return "The API key isn't working. Check it in Settings on the phone."
    case .rateLimited: return "Scan limit reached. Wait a few minutes."
    case .apiBusy: return "Claude is busy. Try again in a minute."
    case .noPhoto: return "I couldn't take a photo."
    }
  }

  // MARK: - Position

  /// The grid cell in words, lower case: "upper left" to "lower right", with
  /// "centre" for the middle cell.
  public static func cell(_ position: GridPosition) -> String {
    switch (position.row, position.column) {
    case (.upper, .left): return "upper left"
    case (.upper, .centre): return "upper centre"
    case (.upper, .right): return "upper right"
    case (.middle, .left): return "centre left"
    case (.middle, .centre): return "centre"
    case (.middle, .right): return "centre right"
    case (.lower, .left): return "lower left"
    case (.lower, .centre): return "lower centre"
    case (.lower, .right): return "lower right"
    }
  }

  /// The cell, plus "near the edge" when the position is within
  /// `Tuning.edgeFraction` of a border (GridPosition works that out). The
  /// edges are where a frame is held and where bees run to, so it is worth
  /// the two extra words.
  public static func place(_ position: GridPosition) -> String {
    position.nearEdge ? "\(cell(position)), \(nearTheEdge)" : cell(position)
  }

  public static let nearTheEdge = "near the edge"

  // MARK: - Coaching

  /// What to say while the gate is closed for this reason. Blur and movement
  /// get the same words because the wearer fixes both the same way.
  public static func coaching(for reason: GateReason) -> String {
    switch reason {
    case .comb: return "I can't see comb"
    case .sharp: return "Hold still"
    case .steady: return "Hold still"
    case .close: return "Move closer"
    case .dark: return "Too dark"
    case .bright: return "Too bright, tilt the frame"
    }
  }

  /// What to say for a gate state: its first failure, or nil when it is open.
  public static func coaching(for gate: GateState) -> String? {
    gate.reason.map { coaching(for: $0) }
  }

  // MARK: - Status

  public static func status(_ status: SpokenStatus) -> String {
    switch status {
    case .noSignal:
      return "No signal"
    case .scanDropped:
      return "Still no signal. That scan was dropped"
    case .streamStopped:
      return "No comb seen for \(duration(Tuning.gateClosedStreamStopTime)). Streaming stopped"
    case .glassesHot:
      return "The glasses are too hot. Streaming stopped"
    case .batteryLow:
      return "Glasses battery low"
    case .scanLimitReached:
      return "Scan limit reached for this hour"
    case .noPhoto:
      return "I couldn't take a photo"
    case .testAnnouncement:
      return "Queen Spotter test. \(sentence(for: .queenLikely(GridPosition(row: .upper, column: .right, nearEdge: true))))"
    }
  }

  // MARK: - Helpers

  /// A length of time in words: "3 minutes", "1 minute", "45 seconds".
  static func duration(_ seconds: TimeInterval) -> String {
    let whole = Int(seconds.rounded())
    if whole >= 60, whole % 60 == 0 {
      let minutes = whole / 60
      return minutes == 1 ? "1 minute" : "\(minutes) minutes"
    }
    return whole == 1 ? "1 second" : "\(whole) seconds"
  }

  /// First letter upper case, the rest untouched.
  static func capitalised(_ text: String) -> String {
    text.prefix(1).uppercased() + text.dropFirst()
  }
}
