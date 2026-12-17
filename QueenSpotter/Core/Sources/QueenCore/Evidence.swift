import Foundation

/// Turns the scans of the current frame side into one verdict.
///
/// A pure function: the same history always gives the same answer, and nothing
/// here reads a clock. "Now" is the time of the newest scan.
///
/// The rules, in the order they are applied (each is explained where it is coded):
///
/// 1. A paint mark Claude confirmed on a bee, in the newest scan or in a scan
///    of this side that ended within `Tuning.markMemoryTime`, is a marked
///    queen, regardless of the rest.
/// 2. Otherwise the newest scan decides. Each candidate is rated from its two
///    passes; when a scan holds more than one claim that would be spoken
///    ("possible" or stronger) only the best is kept and it is worth
///    "possible" at most.
/// 3. An earlier scan within `Tuning.promotionWindow` with its own claim in the
///    same or a neighbouring grid cell promotes the newest claim one level.
/// 4. With nothing to report, the app says why it cannot tell (request failed,
///    blurred, too far, not a hive, bees it could not make out) before it will
///    say "no queen seen", and it will not say that while a recent scan of this
///    side saw a possible queen.
public enum Evidence {

  // MARK: - Entry points

  /// The verdict for the current frame side, with the honey-frame hint, whether
  /// to take another photo, and the candidate to draw.
  ///
  /// - Parameter history: the scans of this frame side, oldest first. The
  ///   caller clears it when the scene changes.
  public static func assess(_ history: [ScanResult]) -> Assessment {
    guard let current = history.last else {
      // Nothing has been scanned, so there is nothing to say about the frame.
      // Callers are expected to assess after a scan; this keeps the function total.
      return Assessment(verdict: .cantTell(.requestFailed))
    }
    let earlier = history.dropLast()

    // Rule 1. Dot confirmed: marked queen, regardless of the rest. A paint mark
    // is far stronger evidence than body shape at this resolution, and the fact
    // stays true for this frame side even if a later photo misses the dot, so
    // earlier scans are searched too. The newest sighting gives the position,
    // because she walks, and for the same reason a sighting is only used for
    // `Tuning.markMemoryTime`: after that the place it names is stale, and the
    // caller may not have noticed that the frame was turned.
    for (age, scan) in history.reversed().enumerated() {
      guard gap(from: scan, to: current) <= Tuning.markMemoryTime else { continue }
      if let marked = confirmedMark(in: scan) {
        var assessment = Assessment(verdict: .markedQueen(marked.position), candidate: marked.candidate)
        if age > 0 { assessment.earlierSighting = true }
        // A colour the wearer did not expect may be another queen: last
        // year's was replaced, or this is not the hive they think it is.
        if let expected = scan.expectedMark, let seen = marked.colour {
          if expected == .any {
            assessment.markColour = seen
          } else if expected != seen {
            assessment.markColour = seen
            assessment.expectedColour = expected
          }
        }
        return assessment
      }
    }

    // Rules 2 and 3. The newest scan's best claim, promoted if an earlier scan agrees.
    if var finding = finding(in: current) {
      if agrees(finding, with: earlier, current: current) {
        finding.strength = finding.strength.promoted
      }
      // "Possible at most" holds after promotion too: agreement between scans
      // does not settle which of two bees in this photo is the queen.
      if finding.oneOfSeveral {
        finding.strength = min(finding.strength, .possible)
      }
      switch finding.strength {
      case .likely:
        return Assessment(verdict: .queenLikely(finding.position), candidate: finding.candidate)
      case .possible:
        var assessment = Assessment(
          verdict: .possibleQueen(finding.position, marked: finding.marked),
          honeyFrameHint: current.comb.suggestsHoneyFrame,
          rescan: mayRescan(history),
          candidate: finding.candidate)
        assessment.alsoAt = finding.other
        return assessment
      case .weak:
        break  // Not enough to speak of; falls through to the reasons below.
      }
    }

    // Rule 4. No claim worth speaking.
    let verdict = quietVerdict(current: current, earlier: earlier)
    // A photo the phone itself found blurred cost nothing, and a steadier one
    // is the whole remedy, so it is retaken like a "possible queen" is.
    if photoWasBlurred(current) {
      return Assessment(verdict: verdict, rescan: mayRescan(history))
    }
    // The glasses sent no photo: ask again without waiting for a new frame.
    let again = verdict.wantsRescan || verdict == .cantTell(.noPhoto)
    let partly = current.softTilesDropped > 0 || current.unclearTiles > 0
    var assessment = Assessment(
      verdict: verdict,
      // The spec adds the hint whenever pass 1 calls the comb honey or empty.
      // It is given with every verdict short of "likely" (here, and with
      // "possible queen" above), where it tells the wearer where to look next
      // or how far to trust a doubtful sighting. It is left off "Queen,
      // likely" and "Marked queen": "she is more likely on brood" straight
      // after "here she is" would only contradict the answer.
      honeyFrameHint: verdict.level <= 1 && current.comb.suggestsHoneyFrame,
      rescan: again && mayRescan(history),
      sharpPartOnly: verdict == .notOnThisSide && partly ? true : nil)
    // `quietVerdict` only says "possible" on the strength of an earlier photo.
    if verdict.wantsRescan { assessment.earlierSighting = true }
    return assessment
  }

  /// The phone's own check turned the photo away as blurred, before any request.
  public static func photoWasBlurred(_ scan: ScanResult) -> Bool {
    scan.photoCheck?.quality == .blurred
  }

  /// The verdict alone. See `assess`.
  public static func verdict(for history: [ScanResult]) -> Verdict {
    assess(history).verdict
  }

  /// Whether Claude's answer to a dot crop confirms the dot (the "Dot
  /// confirmed" rule). The scan pipeline uses this to decide whether the fast
  /// answer is enough: when it is false the full search should still run, so
  /// that a dot Claude did not back never ends as "no queen seen" on a photo
  /// that was not searched.
  public static func dotConfirmed(_ dot: DotConfirmation) -> Bool {
    dot.result.map { markReading($0) == .confirmed } ?? false
  }

  // MARK: - Rating one candidate

  /// How strong a single scan's queen claim is. `weak` is never spoken by
  /// itself; it exists so that a second scan agreeing with it has something to
  /// promote ("promote one level").
  enum Strength: Int, Comparable {
    case weak, possible, likely

    static func < (a: Strength, b: Strength) -> Bool { a.rawValue < b.rawValue }

    /// One level up, stopping at likely. There is no promotion to "marked":
    /// that needs a confirmed paint dot, not agreement.
    var promoted: Strength {
      switch self {
      case .weak: return .possible
      case .possible, .likely: return .likely
      }
    }
  }

  /// What Claude's answer says about a paint mark.
  enum MarkReading {
    /// No mark seen, or the thing is not a bee.
    case none
    /// A mark is visible, but Claude says the bee is a worker or a drone.
    /// The two halves of the answer disagree, so it is only a possibility.
    case unsure
    /// A mark is visible on a bee Claude calls a queen or cannot classify.
    case confirmed
  }

  /// "Dot confirmed on a bee". A mark counts as confirmed unless Claude says
  /// the bee itself is something else: "Marked queen" is the strongest thing
  /// the app says, so it must not contradict Claude's own reading of the body.
  /// `cannot_tell` does not contradict: at this size the dot is often clearer
  /// than the abdomen, which is the whole point of marking a queen.
  static func markReading(_ result: VerifyResult) -> MarkReading {
    guard result.markVisible else { return .none }
    switch result.label {
    case .queen, .cannotTell: return .confirmed
    case .worker, .drone: return .unsure
    case .notABee: return .none
    }
  }

  /// One candidate's claim to be the queen, or nil when it makes none.
  ///
  /// - Pass 2 "queen": high is likely, medium is possible, low is weak.
  /// - Pass 2 "worker", "drone" or "not a bee": no claim. Pass 2 looks at an
  ///   enlarged crop, so it overrules pass 1.
  /// - Pass 2 "cannot tell", or no pass 2 answer (not sent, or the request
  ///   failed): pass 1 stands alone, one level lower than pass 2 would give.
  ///   Pass 1 "queen, high" is possible, "queen, medium" is weak, anything
  ///   else is no claim. Pass 1 sees the bee small, so it never reaches
  ///   "likely" without pass 2.
  /// - A visible paint mark on a bee pass 2 calls a worker or drone: possible,
  ///   and worded as a possible marked queen.
  static func claim(of candidate: ScanCandidate) -> (strength: Strength, marked: Bool)? {
    if let verify = candidate.verify {
      if markReading(verify) == .unsure { return (.possible, true) }
      switch verify.label {
      case .queen:
        switch verify.confidence {
        case .high: return (.likely, false)
        case .medium: return (.possible, false)
        case .low: return (.weak, false)
        }
      case .worker, .drone, .notABee:
        return nil
      case .cannotTell:
        break
      }
    }
    guard candidate.kind == .queen else { return nil }
    switch candidate.confidence {
    case .high: return (.possible, false)
    case .medium: return (.weak, false)
    case .low: return nil
    }
  }

  // MARK: - Reading one scan

  /// The one queen claim a scan is taken to make.
  struct Finding {
    var position: GridPosition
    var strength: Strength
    /// The claim rests on a paint mark that is not confirmed.
    var marked: Bool
    /// The pass 1 candidate behind it; nil when it came from DotFinder.
    var candidate: ScanCandidate?
    /// The scan held more than one queen claim.
    var oneOfSeveral: Bool
    /// Where the next best claim is, when that is another cell.
    var other: GridPosition?
  }

  /// A confirmed paint mark in this scan: the dot DotFinder saw, when Claude
  /// confirmed it, otherwise a pass 2 candidate Claude saw a mark on.
  static func confirmedMark(
    in scan: ScanResult
  ) -> (position: GridPosition, candidate: ScanCandidate?, colour: MarkColour?)? {
    if let dot = scan.dot, let result = dot.result, markReading(result) == .confirmed {
      return (dot.position, nil, result.markColour)
    }
    let marked = scan.candidates.filter { candidate in
      candidate.verify.map { markReading($0) == .confirmed } ?? false
    }
    guard let best = firstBest(marked, by: { ($0.verify?.confidence.rank ?? 0, $0.confidence.rank, 0) }) else {
      return nil
    }
    return (best.position, best, best.verify?.markColour)
  }

  /// The scan's best queen claim, or nil when it has none.
  static func finding(in scan: ScanResult) -> Finding? {
    var best: Finding?

    // More than one "queen" in a scan: keep the highest confidence and say
    // "possible" at most. A hive has one queen; two means at least one is wrong.
    // Only claims that would be spoken by themselves ("possible" or stronger)
    // count towards "more than one". A weak claim is pass 1 pointing at a bee
    // it had doubts about, which its prompt asks it to do freely, and pass 2
    // either not backing it or never being asked; that is not a second queen,
    // and letting it demote a clear pass 2 "queen, high" would make "Queen,
    // likely" rare. Weak claims can still be promoted by a second scan.
    let claims = scan.candidates.compactMap { candidate -> (ScanCandidate, Strength, Bool)? in
      claim(of: candidate).map { (candidate, $0.strength, $0.marked) }
    }
    // Strength first, then pass 2's confidence, then pass 1's.
    let top = firstBest(claims, by: { ($0.1.rawValue, $0.0.verify?.confidence.rank ?? -1, $0.0.confidence.rank) })
    if let (candidate, strength, marked) = top {
      let several = claims.filter { $0.1 >= .possible }.count > 1
      best = Finding(
        position: candidate.position,
        strength: several ? min(strength, .possible) : strength,
        marked: marked, candidate: candidate, oneOfSeveral: several)
      let rest = claims.filter { $0.1 >= .possible && !sameCell($0.0.position, candidate.position) }
      best?.other = firstBest(
        rest, by: { ($0.1.rawValue, $0.0.verify?.confidence.rank ?? -1, $0.0.confidence.rank) })?.0.position
    }

    // A dot the phone saw that Claude has not confirmed: either Claude was not
    // reached (no signal), or it saw the mark but called the bee a worker or
    // drone. Dot detection keeps working without Claude, but unconfirmed it is
    // only "possible marked queen". A dot Claude looked at and did not see a
    // mark on is dropped. The dot is preferred to an equally strong candidate
    // because the marked queen is the dependable case.
    //
    // An unanswered dot only counts with no signal (or when nothing went
    // wrong and it simply was not asked). When the request failed for another
    // reason (bad key, API busy, refusal, an error status) the wearer must
    // hear that reason: with a rejected key every pollen-coloured blob would
    // otherwise be announced as a possible marked queen, scan after scan.
    if let dot = scan.dot, dot.result.map({ markReading($0) == .unsure }) ?? unansweredDotStands(in: scan) {
      if best.map({ $0.strength <= .possible }) ?? true {
        let passedOver = best.flatMap { $0.strength >= .possible && !sameCell($0.position, dot.position) ? $0.position : nil }
        best = Finding(
          position: dot.position, strength: .possible, marked: true,
          candidate: nil, oneOfSeveral: best?.oneOfSeveral ?? false, other: passedOver)
      }
    }
    return best
  }

  /// Whether a dot Claude gave no answer for may be reported unconfirmed.
  static func unansweredDotStands(in scan: ScanResult) -> Bool {
    switch scan.failure {
    case nil, .noConnection: return true
    default: return false
    }
  }

  // MARK: - Across scans

  /// Seconds from the end of an earlier scan to the capture of a later one.
  /// Measured from the end because the wearer hears the verdict then, and the
  /// next photo cannot be taken before it; never negative.
  static func gap(from earlier: ScanResult, to later: ScanResult) -> TimeInterval {
    max(later.time - earlier.endTime, 0)
  }

  /// Two scans within the window with candidates in the same grid cell or
  /// adjacent cells: promote one level. She walks, so the exact position is not
  /// required, and two photos making the same mistake in the same place is much
  /// less likely than one. Each earlier scan speaks through its one kept claim.
  static func agrees(_ finding: Finding, with earlier: ArraySlice<ScanResult>, current: ScanResult) -> Bool {
    earlier.contains { scan in
      guard gap(from: scan, to: current) <= Tuning.promotionWindow, let other = Evidence.finding(in: scan) else {
        return false
      }
      return finding.position.isSameOrAdjacent(to: other.position)
    }
  }

  /// Another photo is taken automatically for "possible queen", but only so
  /// many times on one frame side, or a stubborn "possible" would spend money
  /// for ever. The first scan is not a rescan, hence `count - 1`.
  static func mayRescan(_ history: [ScanResult]) -> Bool {
    history.count - 1 < Tuning.maxAutomaticRescans
  }

  /// The verdict when the newest scan has no claim worth speaking.
  static func quietVerdict(current: ScanResult, earlier: ArraySlice<ScanResult>) -> Verdict {
    // The Claude passes did not finish, so the photo was never properly
    // searched. Saying "no queen seen" would be untrue.
    if let failure = current.failure {
      return .cantTell(reason(for: failure))
    }

    // The phone turned the photo away before sending anything.
    switch current.photoCheck?.quality {
    case .blurred: return .cantTell(.blurry)
    case .tooDark: return .cantTell(.tooDark)
    case .tooBright: return .cantTell(.tooBright)
    case .notComb: return .cantTell(.notAHive)
    case .good, nil: break
    }

    // The spending limit stopped the search, so the photo was not searched.
    if current.skippedForBudget { return .cantTell(.budgetReached) }

    // No photo arrived and a stream frame stood in for it. It was looked at
    // for a paint dot and nothing else, so the honest reason is the missing
    // photo, not the distance.
    if current.dotOnly { return .cantTell(.noPhoto) }

    // Claude says the photo is no good. The reason tells the wearer what to change.
    switch current.view {
    case .tooBlurry: return .cantTell(.blurry)
    case .tooFar: return .cantTell(.tooFar)
    case .notAHive: return .cantTell(.notAHive)
    case .beesOnComb: break
    }

    // Pass 1 pointed at a bee that might be her and the second look at it
    // never happened: the request failed, or there were more such bees than
    // are checked. She has not been ruled out, so "no queen seen" would claim
    // more than is known.
    let unchecked = current.candidates.contains {
      $0.kind != .drone && $0.confidence > Tuning.verifyAboveConfidence && $0.verify == nil
    }
    if unchecked { return .cantTell(current.verifyFailure.map(reason(for:)) ?? .tooClustered) }

    // A good photo, and Claude pointed at a bee it then could not classify
    // (or would only call a queen with low confidence). That is not a clean
    // "no candidate", so it is reported as can't tell. The usual cause at this
    // resolution is bees packed too tightly to see one abdomen whole.
    let unresolved = current.candidates.contains { candidate in
      if claim(of: candidate) != nil { return true }
      return candidate.kind != .drone && candidate.verify?.label == .cannotTell
    }
    if unresolved { return .cantTell(.tooClustered) }

    // A good photo with no candidate. But if a recent scan of this side saw a
    // possible queen, one empty photo does not cancel it: she may be under
    // another bee this time. Stay at "possible", at the place she was seen,
    // and never stronger, because the newest photo does not back it.
    for scan in earlier.reversed() where gap(from: scan, to: current) <= Tuning.promotionWindow {
      if let seen = finding(in: scan), seen.strength >= .possible {
        return .possibleQueen(seen.position, marked: seen.marked)
      }
    }

    return .notOnThisSide
  }

  /// Why a failed request means the app cannot tell.
  public static func reason(for failure: ClaudeFailure) -> CantTellReason {
    switch failure {
    case .noConnection: return .noSignal
    case .badKey: return .badKey
    // The API's own limit, not the app's hourly one, so it has its own words.
    case .rateLimited: return .apiBusy
    case .timedOut: return .tooSlow
    case .http(let status, _) where status == 402: return .noCredit
    // The provider's own trouble: nothing is wrong with the photo or the app.
    case .http(let status, _) where status >= 500: return .apiBusy
    case .http, .refused, .truncated, .unreadable: return .requestFailed
    }
  }

  // MARK: - Helpers

  /// The same cell of the grid, edge or no edge: the same words when spoken.
  static func sameCell(_ a: GridPosition, _ b: GridPosition) -> Bool {
    a.row == b.row && a.column == b.column
  }

  /// The element with the largest key; the earliest one wins ties, so the
  /// result does not depend on anything but the order the scan lists them in.
  static func firstBest<Element>(_ items: [Element], by key: (Element) -> (Int, Int, Int)) -> Element? {
    var best: (item: Element, key: (Int, Int, Int))?
    for item in items {
      let k = key(item)
      if let current = best, !(current.key < k) { continue }
      best = (item, k)
    }
    return best?.item
  }
}
