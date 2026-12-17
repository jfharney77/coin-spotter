import Foundation

/// Decides when to coach, when to take a photo and when to stay silent.
///
/// It is a state machine with no timers and no clock of its own. The app feeds
/// it an event together with the current time, and it answers with the actions
/// to carry out, in order. Because time is always passed in, every rule can be
/// tested with a simulated clock, and the same sequence of events always gives
/// the same actions.
///
/// The app must send an event often enough for the timed rules to fire. Gate
/// events arrive about twice a second while the stream runs; while the stream
/// is paused (for example during photo transfer) the app sends `.tick`.
///
/// Every number comes from `Tuning`.
public struct ScanScheduler: Sendable, Hashable {

  // MARK: Events and actions

  /// Something that happened, reported by the app.
  public enum Event: Sendable, Hashable {
    /// SceneGate's answer for one analysed stream frame.
    case gate(GateState)
    /// The wearer asked for a scan now, whatever the gate says.
    case manualTrigger
    /// The photo arrived and analysis has begun.
    case captureFinished
    /// The photo could not be taken. The scan is over, with nothing to announce.
    case captureFailed
    /// Analysis produced a verdict for the photo.
    case analysisFinished(Verdict)
    /// Evidence asked for another photo of the same frame side
    /// (`Assessment.rescan`). Send it straight after `.analysisFinished`.
    case rescanRequested
    /// The photo was blurred and nothing was sent: take another, without the
    /// usual wait between scans. Send it straight after `.analysisFinished`,
    /// in place of `.rescanRequested`.
    case retakeRequested
    /// A Claude request got no answer because there is no network.
    case networkFailure
    /// The stream started or restarted. Forget what the gate was doing before.
    case streamStarted
    /// Nothing happened; time has passed. Lets the timed rules fire when no
    /// other event is arriving.
    case tick
  }

  /// Something the app should do now.
  public enum Action: Sendable, Hashable {
    /// Say why the gate is closed.
    case speakCoaching(GateReason)
    /// Play the short capture tick.
    case playTick
    /// Take the full-resolution photo.
    case capturePhoto
    /// Play the soft "still working" sound.
    case playProgress
    /// Speak this verdict.
    case announce(Verdict)
    /// Stop making sounds; nothing more will be said until the scene changes.
    case goQuiet
    /// Give up on the scan waiting for the network.
    case dropQueuedScan
    /// The gate has been closed a long time: stop streaming and say so.
    case suggestStopStreaming
    /// A scan was asked for and the spending limit forbids it: say so.
    case refuseForBudget
    /// Several scans of this frame side found nothing. Say that automatic
    /// capture is waiting for a new frame.
    case pauseForSameScene
  }

  /// Where the scheduler is in the scan cycle.
  public enum Phase: Sendable, Hashable {
    /// Watching the gate: coaching while it is closed, waiting for it to hold open.
    case watching
    /// A photo was asked for and has not arrived yet.
    case capturing
    /// The photo is being analysed.
    case analysing
    /// A verdict was given for this scene. Silent until the gate closes.
    case quiet
  }

  // MARK: State

  /// Where the scheduler is in the scan cycle.
  public private(set) var phase: Phase = .watching

  /// The Settings switch "automatic capture". When false an open gate never
  /// starts a scan (so there are no automatic rescans either); only
  /// `.manualTrigger` does. Coaching, the quiet spell and the stop-streaming
  /// rule carry on as usual.
  public var automaticCapture = true

  /// The spending limit forbids any scan. Set by the app from its ledger. An
  /// automatic scan is refused aloud once per spell; a manual one every time,
  /// because the wearer asked.
  public var budgetBlocked = false {
    didSet { if !budgetBlocked { budgetRefusalSaid = false } }
  }
  private var budgetRefusalSaid = false

  /// Scans for which the glasses sent no photo, in a row. Set by the app.
  public var photoFailures = 0

  /// Why automatic scans are held: the provider turned the key away, or the
  /// account is empty. Every further scan would fail the same way. Ends when
  /// the settings change or a scan the wearer asked for goes better.
  public private(set) var heldFor: CantTellReason?

  /// Scans in a row with the same empty answer and no long closed spell of
  /// the gate between them, which is how a turned frame shows.
  private var emptyStreak = 0
  private var lastEmpty: Verdict?
  /// Scan now was pressed inside the interval between scans: start as soon as
  /// it is over.
  private var manualWaiting = false
  /// The pause for `emptyStreak` has been announced.
  private var samePauseSaid = false

  /// When the gate last went from closed to open, or nil while it is closed.
  private var gateOpenSince: TimeInterval?
  /// When the gate last went from open to closed, or nil while it is open.
  private var gateClosedSince: TimeInterval?
  /// The stop-streaming suggestion has been made for the current closed spell.
  private var stopSuggested = false

  /// When the scheduler last asked the app to speak (coaching or a verdict).
  private var lastSpokeAt: TimeInterval?
  /// The last hint given and how many times running, with no open gate and
  /// no other hint between.
  private var lastHint: GateReason?
  private var hintRepeats = 0
  /// Start times of scans inside the rolling window, oldest first.
  private var scanStarts: [TimeInterval] = []
  /// The hourly limit has been announced since the last scan started.
  private var limitAnnounced = false

  /// When the last progress sound played, or when analysis began.
  private var lastProgressAt: TimeInterval = 0
  /// When the current scan first hit a network failure, or nil if it has not.
  private var offlineSince: TimeInterval?
  /// Automatic rescans taken for the current scene.
  private var rescansUsed = 0
  /// The next scan may start after `retakeInterval` instead of `scanInterval`.
  private var retakeSoon = false

  public init() {}

  /// The key, provider or model was changed: automatic scans may try again.
  public mutating func settingsChanged() { heldFor = nil }

  /// Seconds until the hourly limit lets another scan start; nil when it
  /// would now.
  public func limitLifts(at now: TimeInterval) -> TimeInterval? {
    let recent = scanStarts.filter { now - $0 < Tuning.scanRateWindow }
    guard recent.count >= Tuning.maxScansPerHour else { return nil }
    return Tuning.scanRateWindow - (now - recent[recent.count - Tuning.maxScansPerHour])
  }

  // MARK: The one entry point

  /// Feeds one event to the scheduler and returns what to do about it.
  ///
  /// - Parameters:
  ///   - event: What happened.
  ///   - now: The current time in seconds on any steadily increasing clock.
  /// - Returns: Actions to carry out in the order given. Often empty.
  public mutating func handle(_ event: Event, at now: TimeInterval) -> [Action] {
    var actions: [Action] = []

    switch event {
    case .gate(let gate):
      trackGate(gate, at: now)
      actions += gateActions(gate, at: now)

    case .manualTrigger:
      actions += manualScan(at: now)

    case .captureFinished:
      if phase == .capturing {
        phase = .analysing
        lastProgressAt = now
        offlineSince = nil
      }

    case .captureFailed:
      // No photo, so no verdict and no reason to go quiet. The scan still
      // counts against the limits, which spaces out the retry.
      if phase == .capturing { phase = .watching }

    case .analysisFinished(let verdict):
      if phase == .analysing {
        actions += finish(announcing: verdict, at: now)
      }

    case .rescanRequested:
      requestRescan()

    case .retakeRequested:
      if requestRescan() { retakeSoon = true }

    case .networkFailure:
      // "No signal" is said once per scan, however many requests fail.
      if phase == .analysing, offlineSince == nil {
        offlineSince = now
        lastSpokeAt = now
        actions.append(.announce(.cantTell(.noSignal)))
      }

    case .streamStarted:
      // A stale "closed since" from before the stream stopped would otherwise
      // trip the stop-streaming rule on the first frame.
      gateOpenSince = nil
      gateClosedSince = nil
      stopSuggested = false
      lastHint = nil
      hintRepeats = 0
      manualWaiting = false

    case .tick:
      break
    }

    if manualWaiting, phase == .watching || phase == .quiet, !isWithin(interval(manual: true), of: scanStarts.last, at: now) {
      actions += startScan(at: now, announceLimit: true, manual: true)
    }

    actions += analysisTimers(at: now)
    return actions
  }

  // MARK: Gate

  /// Records how long the gate has been open or closed. Runs in every phase,
  /// so the timings are right whenever the scheduler returns to watching.
  private mutating func trackGate(_ gate: GateState, at now: TimeInterval) {
    if gate.isOpen {
      if gateOpenSince == nil { gateOpenSince = now }
      gateClosedSince = nil
      stopSuggested = false
      lastHint = nil
      hintRepeats = 0
    } else {
      if gateClosedSince == nil { gateClosedSince = now }
      gateOpenSince = nil
      // Closed this long is a frame being turned or swapped, not a wobble:
      // what the last side's scans found says nothing about this one.
      if let closedSince = gateClosedSince, now - closedSince >= Tuning.sceneChangeTime {
        emptyStreak = 0
        samePauseSaid = false
      }
    }
  }

  private mutating func gateActions(_ gate: GateState, at now: TimeInterval) -> [Action] {
    // Rule: after a verdict, stay quiet until the scene changes. The wearer
    // turning the frame or picking up another always closes the gate (motion,
    // or no comb in view), so a closed gate ends the quiet spell and the
    // reopening that follows is treated as a new scene.
    if phase == .quiet, !gate.isOpen {
      phase = .watching
      rescansUsed = 0
      retakeSoon = false
    }
    guard phase == .watching else { return [] }

    if let openSince = gateOpenSince {
      // Rule: capture once the gate has held open for `gateOpenTime`. A single
      // good frame is not enough: the wearer may be passing through a good
      // position, and the photo would be blurred.
      guard automaticCapture, heldFor == nil, now - openSince >= Tuning.gateOpenTime else { return [] }
      // Rule: the same frame side scanned `maxEmptyScansPerScene` times with
      // nothing found is not scanned again by itself. A gate that wobbles
      // shut and open would otherwise pay for the same answer all day.
      if emptyStreak >= Tuning.maxEmptyScansPerScene {
        guard !samePauseSaid else { return [] }
        samePauseSaid = true
        lastSpokeAt = now
        return [.pauseForSameScene]
      }
      return startScan(at: now, announceLimit: !limitAnnounced, manual: false)
    }

    // Rule: stop streaming after the gate has been closed for
    // `gateClosedStreamStopTime`, to save battery and heat. Said once per
    // closed spell, and instead of coaching so two phrases do not overlap.
    if let closedSince = gateClosedSince, !stopSuggested,
       now - closedSince >= Tuning.gateClosedStreamStopTime {
      stopSuggested = true
      lastSpokeAt = now
      return [.suggestStopStreaming]
    }

    // Rule: coach at most once every `coachingInterval`. More often than that
    // is nagging, and the wearer needs time to act on the last hint. The
    // interval also runs from a verdict, so coaching never talks over one.
    // The same hint over and over says nothing new, so it is then spaced out.
    if let reason = gate.reason {
      let repeats = reason == lastHint ? hintRepeats : 0
      let interval =
        repeats >= Tuning.coachingRepeatsBeforeSlowing ? Tuning.coachingSlowInterval : Tuning.coachingInterval
      guard !isWithin(interval, of: lastSpokeAt, at: now) else { return [] }
      lastSpokeAt = now
      lastHint = reason
      hintRepeats = repeats + 1
      return [.speakCoaching(reason)]
    }
    return []
  }

  // MARK: Starting a scan

  /// A manual trigger skips the gate and the quiet spell, because the wearer
  /// knows what they are looking at. It does not skip the rate limits, which
  /// exist to cap cost.
  private mutating func manualScan(at now: TimeInterval) -> [Action] {
    guard phase == .watching || phase == .quiet else { return [] }
    return startScan(at: now, announceLimit: true, manual: true)
  }

  /// Starts a scan if the rate limits allow it.
  ///
  /// - Parameter announceLimit: Whether to say so when the hourly limit is
  ///   what stops the scan.
  private mutating func startScan(at now: TimeInterval, announceLimit: Bool, manual: Bool) -> [Action] {
    // Rule: no scan once the spending limit forbids it.
    if budgetBlocked {
      manualWaiting = false
      guard manual || !budgetRefusalSaid else { return [] }
      budgetRefusalSaid = true
      lastSpokeAt = now
      return [.refuseForBudget]
    }

    // Rule: at most one scan every `scanInterval`. Blocked silently: the wait
    // is short and the scan simply starts a moment later.
    // A retake after a blurred photo waits only `retakeInterval`: that photo
    // was never sent, so the interval's job of capping cost does not apply.
    // A button press is remembered, so it is not a press that did nothing.
    if isWithin(interval(manual: manual), of: scanStarts.last, at: now) {
      if manual { manualWaiting = true }
      return []
    }
    manualWaiting = false

    // Rule: at most `maxScansPerHour` in any rolling hour, a hard ceiling on
    // what a session can cost. Said once, not on every blocked frame.
    scanStarts.removeAll { now - $0 >= Tuning.scanRateWindow }
    if scanStarts.count >= Tuning.maxScansPerHour {
      guard announceLimit else { return [] }
      limitAnnounced = true
      lastSpokeAt = now
      return [.announce(.cantTell(.rateLimited))]
    }

    scanStarts.append(now)
    retakeSoon = false
    limitAnnounced = false
    phase = .capturing
    // The tick tells the wearer the photo is being taken, so they hold still.
    return [.playTick, .capturePhoto]
  }

  /// Seconds that must lie between this scan's start and the last one's.
  private func interval(manual: Bool) -> TimeInterval {
    if retakeSoon { return Tuning.retakeInterval }
    // The glasses are not sending photos. Asking every few seconds wears
    // their battery down and says "I couldn't take a photo" all day.
    if !manual, photoFailures >= 2 {
      return min(Tuning.scanInterval * pow(2, Double(min(photoFailures, 10) - 1)), Tuning.maxPhotoFailureWait)
    }
    return Tuning.scanInterval
  }

  // MARK: Finishing a scan

  private mutating func finish(announcing verdict: Verdict, at now: TimeInterval) -> [Action] {
    phase = .quiet
    offlineSince = nil
    lastSpokeAt = now
    switch verdict {
    case .notOnThisSide, .cantTell(.tooFar), .cantTell(.tooClustered), .cantTell(.notAHive):
      emptyStreak = verdict == lastEmpty ? emptyStreak + 1 : 1
      lastEmpty = verdict
    default:
      emptyStreak = 0
      lastEmpty = nil
    }
    switch verdict {
    case .cantTell(.badKey): heldFor = .badKey
    case .cantTell(.noCredit): heldFor = .noCredit
    default: heldFor = nil
    }
    return [.announce(verdict), .goQuiet]
  }

  /// Rule: "possible queen" is the one verdict that does not wait for a scene
  /// change, because a second look at the same frame side is what settles it.
  /// The rescan still waits for the gate to hold open and for the rate limits,
  /// and there are at most `maxAutomaticRescans` per scene so an unresolvable
  /// "possible" cannot loop for ever.
  @discardableResult
  private mutating func requestRescan() -> Bool {
    guard phase == .quiet, rescansUsed < Tuning.maxAutomaticRescans else { return false }
    rescansUsed += 1
    phase = .watching
    return true
  }

  // MARK: Timers while analysing

  private mutating func analysisTimers(at now: TimeInterval) -> [Action] {
    guard phase == .analysing else { return [] }

    // Rule: with no network a scan waits `offlineQueueTime` and is then
    // dropped. The wearer has already heard "No signal", so nothing more is
    // said, and the scene is treated as answered.
    if let offlineSince, now - offlineSince >= Tuning.offlineQueueTime {
      phase = .quiet
      self.offlineSince = nil
      return [.dropQueuedScan, .goQuiet]
    }

    // Rule: a soft sound every `progressSoundInterval` while analysing, so a
    // long search is not mistaken for the app having stopped.
    if now - lastProgressAt >= Tuning.progressSoundInterval {
      lastProgressAt = now
      return [.playProgress]
    }
    return []
  }

  // MARK: Helpers

  /// True when `earlier` exists and less than `interval` has passed since it.
  private func isWithin(_ interval: TimeInterval, of earlier: TimeInterval?, at now: TimeInterval) -> Bool {
    guard let earlier else { return false }
    return now - earlier < interval
  }
}
