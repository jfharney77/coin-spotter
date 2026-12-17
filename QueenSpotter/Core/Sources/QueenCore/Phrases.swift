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
    var verdict = sentence(for: assessment.verdict)
    switch assessment.verdict {
    case .notOnThisSide where assessment.sharpPartOnly == true:
      verdict = notInTheSharpPart
    case .markedQueen(let position):
      if assessment.earlierSighting == true {
        verdict = "Marked queen, seen a moment ago. \(capitalised(place(position)))."
      }
      if let seen = assessment.markColour {
        verdict += assessment.expectedColour.map { " The mark looks \(seen.rawValue), not \($0.rawValue)." }
          ?? " \(capitalised(seen.rawValue)) mark."
      }
    case .possibleQueen(let position, let marked):
      var parts = ["\(marked ? "Possible marked queen" : "Possible queen"), \(place(position))"]
      if let other = assessment.alsoAt { parts[0] += ", or \(place(other))" }
      if assessment.earlierSighting == true { parts.append("That was in an earlier photo") }
      // With no more photos coming, "hold still" asks for nothing: the
      // wearer's own eyes are the next step.
      parts.append(assessment.rescan ? "Move closer and hold still" : "Look closely there")
      verdict = parts.joined(separator: ". ") + "."
    default: break
    }
    return assessment.honeyFrameHint ? "\(verdict) \(honeyFrameHint)" : verdict
  }

  /// The verdict in as few words as say it, for a wearer who has heard the
  /// long form often enough: no advice and no hints.
  public static func brief(for assessment: Assessment) -> String {
    switch assessment.verdict {
    case .markedQueen(let position): return "Marked queen, \(cell(position))."
    case .queenLikely(let position): return "Queen, likely, \(cell(position))."
    case .possibleQueen(let position, let marked): return "Possible \(marked ? "marked " : "")queen, \(cell(position))."
    case .notOnThisSide: return assessment.sharpPartOnly == true ? "None seen in the sharp part." : "None seen."
    case .cantTell(let reason):
      // These name something to do, and are short already.
      let full = sentence(for: reason)
      return full.prefix(while: { $0 != "." }) + "."
    }
  }

  /// A good photo with no candidate. Worded as what was seen, never as "there
  /// is no queen": she may be on the other side, or under another bee.
  public static let notOnThisSide = "No queen seen on this side."

  /// The same, when part of the photo was too blurred to search and its tiles
  /// were left out: the claim is narrowed to what was looked at.
  public static let notInTheSharpPart = "No queen seen in the sharp part of this side."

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
    case .tooDark: return "The photo was too dark. Turn toward the light."
    case .tooBright: return "The photo was too bright. Tilt the frame."
    case .tooFar: return "Too far to tell. Move closer."
    case .tooClustered: return "The bees are too clustered to tell. Move closer, or wait for them to spread out."
    case .notAHive: return "That doesn't look like a hive frame. Point at the comb."
    case .noSignal: return "No signal."
    case .requestFailed: return "I couldn't check that photo. Try again."
    case .badKey: return "The API key isn't working. Check it in Settings on the phone."
    case .rateLimited: return "Scan limit reached. Wait a few minutes."
    case .budgetReached: return "Budget reached. That photo was not searched."
    case .apiBusy: return "The service is busy. Try again in a minute."
    case .noCredit: return "The account is out of credit. Add some to carry on."
    case .tooSlow: return "The answer took too long. Try again."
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
    case .gettingPhoto:
      return "Getting the photo"
    case .budgetNearlyUsed:
      return "\(percent(Tuning.budgetWarnFraction)) percent of the budget used"
    case .budgetMarkedOnly:
      return "Budget reached. Marked queens only"
    case .budgetStopped:
      return "Budget reached. Scanning stopped"
    case .waitingForNewFrame:
      return "Same answer \(Tuning.maxEmptyScansPerScene) times. Waiting for a new frame"
    case .noPhoto:
      return "I couldn't take a photo"
    case .watching:
      return "Watching for comb"
    case .stoppedByProblem:
      return "Streaming stopped. Check the phone"
    case .photoNotSaved:
      return "That photo could not be saved"
    case .noKey:
      return "No API key. Photos will not be searched"
    case .phoneBatteryLow:
      return "Phone battery low"
    case .storageLow:
      return "The phone is nearly full. Photos may not be saved"
    case .testAnnouncement:
      return "Queen Spotter test. \(sentence(for: .queenLikely(GridPosition(row: .upper, column: .right, nearEdge: true))))"
    }
  }

  // MARK: - On screen only

  /// "12 scans, $1.20": what a session came to, for the line left on screen
  /// when streaming stops.
  public static func sessionSummary(scans: Int, dollars: Double) -> String {
    guard scans > 0 else { return "No scans" }
    let count = scans == 1 ? "1 scan" : "\(scans) scans"
    return "\(count), \(String(format: "$%.2f", dollars))"
  }

  /// "Scan limit reached. Next scan in 12 minutes", for the screen.
  public static func limitReached(nextIn seconds: TimeInterval) -> String {
    let minutes = max(Int((seconds / 60).rounded(.up)), 1)
    return "Scan limit reached. Next scan in \(minutes == 1 ? "1 minute" : "\(minutes) minutes")"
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

  /// A fraction as a whole number of percent in words up to ninety, the way
  /// it is best spoken: 0.8 is "Eighty".
  static func percent(_ fraction: Double) -> String {
    let whole = Int((fraction * 100).rounded())
    let tens = ["", "Ten", "Twenty", "Thirty", "Forty", "Fifty", "Sixty", "Seventy", "Eighty", "Ninety"]
    if whole % 10 == 0, whole >= 10, whole <= 90 { return tens[whole / 10] }
    return "\(whole)"
  }

  /// First letter upper case, the rest untouched.
  static func capitalised(_ text: String) -> String {
    text.prefix(1).uppercased() + text.dropFirst()
  }
}
