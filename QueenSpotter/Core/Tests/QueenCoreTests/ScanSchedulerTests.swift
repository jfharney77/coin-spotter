import XCTest
@testable import QueenCore

/// Simulated-clock tests for ScanScheduler. No test sleeps or reads the real
/// clock: each one feeds events with explicit times and checks the actions.
/// Times are built from `Tuning` so the tests follow the tuning values.
final class ScanSchedulerTests: XCTestCase {
  typealias Action = ScanScheduler.Action

  let open = GateState.open
  let noComb = GateState(failures: [.comb])
  let capture: [Action] = [.playTick, .capturePhoto]
  let here = GridPosition(row: .upper, column: .right, nearEdge: false)

  /// Time between gate events, as in the app.
  let step = Tuning.analysisInterval

  // MARK: Helpers

  /// Sends the same gate state every `step` from `start` up to and including
  /// `end`, and returns each non-empty answer with its time.
  func feed(_ s: inout ScanScheduler, _ gate: GateState, from start: TimeInterval, to end: TimeInterval)
    -> [(time: TimeInterval, actions: [Action])] {
    var out: [(TimeInterval, [Action])] = []
    var i = 0
    while start + Double(i) * step <= end {
      let t = start + Double(i) * step
      let actions = s.handle(.gate(gate), at: t)
      if !actions.isEmpty { out.append((t, actions)) }
      i += 1
    }
    return out
  }

  /// Runs one whole manual scan starting at `t`, ending in `verdict` one second later.
  /// The default is not "no queen seen", so a run of these does not trip the
  /// same-frame pause, which has tests of its own.
  @discardableResult
  func manualScan(_ s: inout ScanScheduler, at t: TimeInterval, verdict: Verdict = .cantTell(.blurry)) -> [Action] {
    let started = s.handle(.manualTrigger, at: t)
    guard started == capture else { return started }
    XCTAssertEqual(s.handle(.captureFinished, at: t + 0.5), [])
    XCTAssertEqual(s.handle(.analysisFinished(verdict), at: t + 1), [.announce(verdict), .goQuiet])
    return started
  }

  // MARK: Budget and the same-frame pause

  func testBudgetBlockRefusesAutomaticScansOnceAndManualOnesEveryTime() {
    var s = ScanScheduler()
    s.budgetBlocked = true
    let answers = feed(&s, open, from: 0, to: 30)
    XCTAssertEqual(answers.map(\.actions), [[.refuseForBudget]])
    XCTAssertEqual(s.phase, .watching)
    XCTAssertEqual(s.handle(.manualTrigger, at: 31), [.refuseForBudget])
    XCTAssertEqual(s.handle(.manualTrigger, at: 32), [.refuseForBudget])
    // Lifted (the limit was raised): scans start again, and a later block is said again.
    s.budgetBlocked = false
    XCTAssertEqual(s.handle(.gate(open), at: 33), capture)
  }

  /// One automatic scan: the gate opens at `t`, holds, the photo is taken and
  /// ends in `verdict`, and then the gate wobbles shut for a moment (less
  /// than a scene change), which ends the quiet spell.
  func gateScan(_ s: inout ScanScheduler, at t: TimeInterval, verdict: Verdict) -> [Action] {
    _ = s.handle(.gate(open), at: t)
    let shot = t + Tuning.gateOpenTime + 0.1  // a little over, clear of rounding
    let started = s.handle(.gate(open), at: shot)
    guard started == capture else { return started }
    _ = s.handle(.captureFinished, at: shot + 0.1)
    _ = s.handle(.analysisFinished(verdict), at: shot + 0.2)
    _ = s.handle(.gate(GateState(failures: [.steady])), at: shot + 0.5)
    return started
  }

  /// Far enough apart for the wait between scans.
  var scanSpacing: TimeInterval { Tuning.scanInterval + Tuning.gateOpenTime + 1 }

  func testSameFrameScannedThreeTimesWithNothingFoundPausesAutomaticCapture() {
    XCTAssertLessThan(0.5, Tuning.sceneChangeTime, "the wobble in gateScan must be shorter than a scene change")
    var s = ScanScheduler()
    var t: TimeInterval = 0
    for scan in 1...Tuning.maxEmptyScansPerScene {
      XCTAssertEqual(gateScan(&s, at: t, verdict: .notOnThisSide), capture, "scan \(scan)")
      t += scanSpacing
    }
    // Open again and held: no fourth photo, and the pause is said once.
    let answers = feed(&s, open, from: t, to: t + 60)
    XCTAssertEqual(answers.map(\.actions), [[.pauseForSameScene]])
    // The wearer can still ask.
    XCTAssertEqual(s.handle(.manualTrigger, at: t + 61), capture)
  }

  func testTurningTheFrameEndsTheSameFramePause() {
    var s = ScanScheduler()
    var t: TimeInterval = 0
    for _ in 1...Tuning.maxEmptyScansPerScene {
      XCTAssertEqual(gateScan(&s, at: t, verdict: .notOnThisSide), capture)
      t += scanSpacing
    }
    // The gate stays closed as long as a turned frame keeps it.
    _ = feed(&s, noComb, from: t, to: t + Tuning.sceneChangeTime + 1)
    t += Tuning.sceneChangeTime + 2
    XCTAssertEqual(gateScan(&s, at: t, verdict: .notOnThisSide), capture)
  }

  func testAnyOtherVerdictResetsTheCount() {
    var s = ScanScheduler()
    var t: TimeInterval = 0
    let verdicts: [Verdict] = [.notOnThisSide, .notOnThisSide, .cantTell(.tooFar), .notOnThisSide, .notOnThisSide]
    for verdict in verdicts {
      XCTAssertEqual(gateScan(&s, at: t, verdict: verdict), capture)
      t += scanSpacing
    }
    XCTAssertEqual(gateScan(&s, at: t, verdict: .notOnThisSide), capture, "only two in a row so far")
  }

  // MARK: Retake after a blurred photo

  func testRetakeSkipsTheWaitBetweenScans() {
    var s = ScanScheduler()
    let blurred = Verdict.cantTell(.blurry)
    XCTAssertEqual(s.handle(.gate(open), at: 0), [])
    XCTAssertEqual(s.handle(.gate(open), at: 1), capture)
    XCTAssertEqual(s.handle(.captureFinished, at: 1.5), [])
    XCTAssertEqual(s.handle(.analysisFinished(blurred), at: 1.6), [.announce(blurred), .goQuiet])
    XCTAssertEqual(s.handle(.retakeRequested, at: 1.6), [])
    XCTAssertEqual(s.phase, .watching)
    // Sooner than the retake wait: nothing. After it, well inside `scanInterval`: a photo.
    XCTAssertEqual(s.handle(.gate(open), at: 1 + Tuning.retakeInterval - 0.1), [])
    XCTAssertEqual(s.handle(.gate(open), at: 1 + Tuning.retakeInterval), capture)
    XCTAssertLessThan(Tuning.retakeInterval, Tuning.scanInterval)
  }

  func testAnOrdinaryRescanStillWaits() {
    var s = ScanScheduler()
    let possible = Verdict.possibleQueen(here, marked: false)
    XCTAssertEqual(s.handle(.gate(open), at: 0), [])
    XCTAssertEqual(s.handle(.gate(open), at: 1), capture)
    XCTAssertEqual(s.handle(.captureFinished, at: 1.5), [])
    XCTAssertEqual(s.handle(.analysisFinished(possible), at: 1.6), [.announce(possible), .goQuiet])
    XCTAssertEqual(s.handle(.rescanRequested, at: 1.6), [])
    XCTAssertEqual(s.handle(.gate(open), at: 1 + Tuning.retakeInterval), [])
    XCTAssertEqual(s.handle(.gate(open), at: 1 + Tuning.scanInterval), capture)
  }

  func testRetakesAreLimitedPerScene() {
    var s = ScanScheduler()
    let blurred = Verdict.cantTell(.blurry)
    var t: TimeInterval = 0
    XCTAssertEqual(s.handle(.gate(open), at: t), [])
    var photos = 0
    for _ in 0..<(Tuning.maxAutomaticRescans + 3) {
      t += Tuning.scanInterval
      guard s.handle(.gate(open), at: t) == capture else { break }
      photos += 1
      _ = s.handle(.captureFinished, at: t + 0.1)
      _ = s.handle(.analysisFinished(blurred), at: t + 0.2)
      _ = s.handle(.retakeRequested, at: t + 0.2)
    }
    XCTAssertEqual(photos, 1 + Tuning.maxAutomaticRescans)
    XCTAssertEqual(s.phase, .quiet)
  }

  // MARK: Capture after the gate holds open

  func testCapturesOnceGateHasBeenOpenLongEnough() {
    var s = ScanScheduler()
    XCTAssertEqual(s.handle(.gate(open), at: 0), [])
    XCTAssertEqual(s.handle(.gate(open), at: Tuning.gateOpenTime * 0.9), [], "too early")
    XCTAssertEqual(s.handle(.gate(open), at: Tuning.gateOpenTime), capture)
    XCTAssertEqual(s.phase, .capturing)
  }

  func testGateClosingRestartsTheOpenTimer() {
    var s = ScanScheduler()
    let half = Tuning.gateOpenTime * 0.6
    XCTAssertEqual(s.handle(.gate(open), at: 0), [])
    XCTAssertEqual(s.handle(.gate(GateState(failures: [.steady])), at: half), [.speakCoaching(.steady)])
    XCTAssertEqual(s.handle(.gate(open), at: half * 2), [])
    // Open for 0.6 of the time since reopening, though 1.8 times since first open.
    XCTAssertEqual(s.handle(.gate(open), at: half * 3), [])
    XCTAssertEqual(s.handle(.gate(open), at: half * 2 + Tuning.gateOpenTime), capture)
  }

  func testOnlyOneCaptureWhileBusy() {
    var s = ScanScheduler()
    let answers = feed(&s, open, from: 0, to: 4)
    XCTAssertEqual(answers.count, 1)
    XCTAssertEqual(answers.first?.actions, capture)
    XCTAssertEqual(s.handle(.manualTrigger, at: 4.5), [], "manual trigger ignored while capturing")
    XCTAssertEqual(s.handle(.captureFinished, at: 4.6), [])
    XCTAssertEqual(s.handle(.manualTrigger, at: 4.7), [], "manual trigger ignored while analysing")
  }

  // MARK: Coaching

  func testCoachingIsSpokenAtMostOncePerInterval() {
    var s = ScanScheduler()
    let answers = feed(&s, noComb, from: 0, to: Tuning.coachingInterval * 3)
    XCTAssertEqual(answers.map(\.time), [0, 1, 2, 3].map { $0 * Tuning.coachingInterval })
    for answer in answers { XCTAssertEqual(answer.actions, [.speakCoaching(.comb)]) }
  }

  func testCoachingSpeaksTheFirstFailureAtTheTime() {
    var s = ScanScheduler()
    XCTAssertEqual(s.handle(.gate(GateState(failures: [.sharp, .close])), at: 0), [.speakCoaching(.sharp)])
    XCTAssertEqual(s.handle(.gate(GateState(failures: [.dark])), at: 1), [], "inside the interval, even for a new reason")
    XCTAssertEqual(s.handle(.gate(GateState(failures: [.dark])), at: Tuning.coachingInterval), [.speakCoaching(.dark)])
  }

  func testNoCoachingWhileCapturingOrAnalysing() {
    var s = ScanScheduler()
    XCTAssertEqual(s.handle(.manualTrigger, at: 0), capture)
    XCTAssertTrue(feed(&s, noComb, from: 0.5, to: 2).isEmpty)
    XCTAssertEqual(s.handle(.captureFinished, at: 2), [])
    let answers = feed(&s, noComb, from: 2.5, to: 2 + Tuning.coachingInterval * 2)
    XCTAssertFalse(answers.isEmpty)
    for answer in answers { XCTAssertEqual(answer.actions, [.playProgress]) }
  }

  func testCoachingDoesNotTalkOverAVerdict() {
    var s = ScanScheduler()
    manualScan(&s, at: 0)  // verdict at 1
    let answers = feed(&s, noComb, from: 1.5, to: 1 + Tuning.coachingInterval + 1)
    XCTAssertEqual(answers.count, 1)
    XCTAssertEqual(answers.first?.actions, [.speakCoaching(.comb)])
    XCTAssertGreaterThanOrEqual(answers.first?.time ?? 0, 1 + Tuning.coachingInterval)
  }

  // MARK: Rate limits

  func testManualScansAreAtLeastScanIntervalApart() {
    var s = ScanScheduler()
    XCTAssertEqual(manualScan(&s, at: 0), capture)
    XCTAssertEqual(s.handle(.manualTrigger, at: Tuning.scanInterval - 0.5), [])
    XCTAssertEqual(s.handle(.manualTrigger, at: Tuning.scanInterval), capture)
  }

  func testAutomaticScanWaitsForScanInterval() {
    var s = ScanScheduler()
    XCTAssertEqual(feed(&s, open, from: 0, to: 1).last?.actions, capture)  // scan starts at 1.0
    XCTAssertEqual(s.handle(.captureFinished, at: 1.2), [])
    XCTAssertEqual(s.handle(.analysisFinished(.notOnThisSide), at: 1.4), [.announce(.notOnThisSide), .goQuiet])
    // The scene changes at once: closed, then open again well before the interval is up.
    XCTAssertEqual(s.handle(.gate(noComb), at: 1.5), [])
    let answers = feed(&s, open, from: 2, to: 10)
    XCTAssertEqual(answers.count, 1)
    XCTAssertEqual(answers.first?.actions, capture)
    XCTAssertEqual(answers.first?.time, 1 + Tuning.scanInterval)
  }

  func testHourlyLimit() {
    var s = ScanScheduler()
    // Twice the scan interval apart, so further down a trigger can be clear of
    // the scan interval and still be stopped by the hourly limit.
    let gap = Tuning.scanInterval * 2
    for i in 0..<Tuning.maxScansPerHour {
      XCTAssertEqual(manualScan(&s, at: Double(i) * gap), capture, "scan \(i)")
    }
    let next = Double(Tuning.maxScansPerHour) * gap
    XCTAssertLessThan(next, Tuning.scanRateWindow, "test assumes the limit is reachable inside the window")

    // A manual trigger over the limit is always answered.
    let limited: [Action] = [.announce(.cantTell(.rateLimited))]
    XCTAssertEqual(s.handle(.manualTrigger, at: next), limited)
    XCTAssertEqual(s.phase, .quiet)

    // The gate path says it once, then stays silent however long the gate is open.
    XCTAssertEqual(s.handle(.gate(noComb), at: next + 0.5), [])
    XCTAssertTrue(feed(&s, open, from: next + 1, to: next + 30).isEmpty)

    // Just before the first scan leaves the rolling window: still blocked.
    XCTAssertEqual(s.handle(.manualTrigger, at: Tuning.scanRateWindow - 1), limited)
    // The first scan (at time 0) leaves the window: exactly one scan is allowed.
    XCTAssertEqual(manualScan(&s, at: Tuning.scanRateWindow), capture)
    XCTAssertEqual(s.handle(.manualTrigger, at: Tuning.scanRateWindow + Tuning.scanInterval), limited)
    // The second scan (at `gap`) leaves the window.
    XCTAssertEqual(manualScan(&s, at: Tuning.scanRateWindow + gap), capture)
  }

  func testHourlyLimitIsAnnouncedOnceOnTheGatePath() {
    var s = ScanScheduler()
    let gap = Tuning.scanInterval
    for i in 0..<Tuning.maxScansPerHour { manualScan(&s, at: Double(i) * gap) }
    let next = Double(Tuning.maxScansPerHour) * gap
    XCTAssertEqual(s.handle(.gate(noComb), at: next), [])  // scene change; still inside the verdict's coaching gap
    let answers = feed(&s, open, from: next + 0.5, to: next + 60)
    XCTAssertEqual(answers.count, 1)
    XCTAssertEqual(answers.first?.actions, [.announce(.cantTell(.rateLimited))])
  }

  // MARK: Progress sound

  func testProgressSoundEveryIntervalWhileAnalysing() {
    var s = ScanScheduler()
    XCTAssertEqual(s.handle(.manualTrigger, at: 0), capture)
    // Nothing while the photo is still on its way.
    for i in 1...16 { XCTAssertEqual(s.handle(.tick, at: Double(i) * step), []) }
    let begun = 8.0
    XCTAssertEqual(s.handle(.captureFinished, at: begun), [])

    var times: [TimeInterval] = []
    let p = Tuning.progressSoundInterval
    var t = begun + step
    while t <= begun + p * 3 + 1 {
      let actions = s.handle(.tick, at: t)
      if !actions.isEmpty {
        XCTAssertEqual(actions, [.playProgress])
        times.append(t)
      }
      t += step
    }
    XCTAssertEqual(times, [begun + p, begun + p * 2, begun + p * 3])

    XCTAssertEqual(s.handle(.analysisFinished(.notOnThisSide), at: t), [.announce(.notOnThisSide), .goQuiet])
    XCTAssertEqual(s.handle(.tick, at: t + p * 2), [], "no progress sound after the verdict")
  }

  func testGateEventsAlsoDriveTheProgressSound() {
    var s = ScanScheduler()
    XCTAssertEqual(s.handle(.manualTrigger, at: 0), capture)
    XCTAssertEqual(s.handle(.captureFinished, at: 1), [])
    let answers = feed(&s, open, from: 1.5, to: 1 + Tuning.progressSoundInterval)
    XCTAssertEqual(answers.map(\.time), [1 + Tuning.progressSoundInterval])
    XCTAssertEqual(answers.first?.actions, [.playProgress])
  }

  // MARK: Quiet until the scene changes

  func testQuietAfterVerdictUntilGateClosesAndReopens() {
    var s = ScanScheduler()
    XCTAssertEqual(feed(&s, open, from: 0, to: 1).last?.actions, capture)
    XCTAssertEqual(s.handle(.captureFinished, at: 2), [])
    let verdict = Verdict.queenLikely(here)
    XCTAssertEqual(s.handle(.analysisFinished(verdict), at: 3), [.announce(verdict), .goQuiet])
    XCTAssertEqual(s.phase, .quiet)

    // Same scene for a minute: nothing at all, though the gate is open and the limits allow a scan.
    XCTAssertTrue(feed(&s, open, from: 3.5, to: 63).isEmpty)

    // The wearer turns the frame: gate closes (coaching resumes), then reopens.
    XCTAssertEqual(s.handle(.gate(noComb), at: 63.5), [.speakCoaching(.comb)])
    XCTAssertEqual(s.phase, .watching)
    XCTAssertEqual(s.handle(.gate(open), at: 64), [])
    XCTAssertEqual(s.handle(.gate(open), at: 64 + Tuning.gateOpenTime * 1.5), capture)
  }

  func testManualTriggerWorksWhileQuiet() {
    var s = ScanScheduler()
    manualScan(&s, at: 0)
    XCTAssertEqual(s.phase, .quiet)
    XCTAssertEqual(s.handle(.manualTrigger, at: Tuning.scanInterval), capture)
  }

  // MARK: Automatic rescan after "possible queen"

  func testPossibleQueenRescansWithoutASceneChange() {
    var s = ScanScheduler()
    let possible = Verdict.possibleQueen(here, marked: false)
    XCTAssertEqual(feed(&s, open, from: 0, to: 1).last?.actions, capture)  // scan at 1.0
    XCTAssertEqual(s.handle(.captureFinished, at: 2), [])
    XCTAssertEqual(s.handle(.analysisFinished(possible), at: 3), [.announce(possible), .goQuiet])
    XCTAssertEqual(s.handle(.rescanRequested, at: 3), [])
    XCTAssertEqual(s.phase, .watching)

    // The gate never closed, but the scan interval still applies.
    let answers = feed(&s, open, from: 3.5, to: 12)
    XCTAssertEqual(answers.count, 1)
    XCTAssertEqual(answers.first?.actions, capture)
    XCTAssertEqual(answers.first?.time, 1 + Tuning.scanInterval)
  }

  func testRescanWaitsForTheGateToHoldOpen() {
    var s = ScanScheduler()
    manualScan(&s, at: 0, verdict: .possibleQueen(here, marked: false))
    XCTAssertEqual(s.handle(.rescanRequested, at: 1), [])
    // The wearer moves closer as asked; the gate is closed while they move.
    let moving = GateState(failures: [.steady])
    XCTAssertTrue(feed(&s, moving, from: 1.5, to: 6.5).isEmpty, "inside the coaching gap after the verdict")
    XCTAssertEqual(s.handle(.gate(moving), at: 7), [.speakCoaching(.steady)])
    XCTAssertEqual(s.handle(.gate(open), at: 8), [])
    XCTAssertEqual(s.handle(.gate(open), at: 8 + Tuning.gateOpenTime / 2), [])
    XCTAssertEqual(s.handle(.gate(open), at: 8 + Tuning.gateOpenTime * 1.5), capture)
  }

  func testAutomaticRescansAreCappedPerScene() {
    var s = ScanScheduler()
    let possible = Verdict.possibleQueen(here, marked: false)
    var t = 0.0
    XCTAssertEqual(s.handle(.gate(open), at: t), [])

    /// Feeds an open gate until a capture starts or `limit` seconds pass, then
    /// finishes the scan as "possible queen" and asks for a rescan.
    func scanIfOffered(within limit: TimeInterval) -> Bool {
      let end = t + limit
      while t <= end {
        t += step
        if s.handle(.gate(open), at: t) == capture {
          XCTAssertEqual(s.handle(.captureFinished, at: t + 0.1), [])
          XCTAssertEqual(s.handle(.analysisFinished(possible), at: t + 0.2), [.announce(possible), .goQuiet])
          XCTAssertEqual(s.handle(.rescanRequested, at: t + 0.2), [])
          return true
        }
      }
      return false
    }

    XCTAssertTrue(scanIfOffered(within: 10), "first scan")
    for i in 0..<Tuning.maxAutomaticRescans {
      XCTAssertTrue(scanIfOffered(within: 10), "rescan \(i + 1)")
    }
    XCTAssertEqual(s.phase, .quiet, "the request over the cap is refused")
    XCTAssertFalse(scanIfOffered(within: 60))

    // A new scene gets a fresh allowance.
    t += step
    _ = s.handle(.gate(noComb), at: t)
    XCTAssertTrue(scanIfOffered(within: 10), "first scan of the new scene")
    XCTAssertTrue(scanIfOffered(within: 10), "rescan of the new scene")
  }

  func testRescanRequestIsIgnoredUnlessAVerdictWasJustGiven() {
    var s = ScanScheduler()
    XCTAssertEqual(s.handle(.rescanRequested, at: 0), [])
    XCTAssertEqual(s.phase, .watching)
    XCTAssertEqual(s.handle(.manualTrigger, at: 1), capture)
    XCTAssertEqual(s.handle(.rescanRequested, at: 2), [])
    XCTAssertEqual(s.phase, .capturing)
  }

  // MARK: Stop streaming

  /// The same hint is spaced out after a few repeats; a different one, or the
  /// gate opening, starts the count again.
  func testTheSameHintIsSlowedDown() {
    var s = ScanScheduler()
    let quick = Tuning.coachingInterval, slow = Tuning.coachingSlowInterval
    let last = quick * Double(Tuning.coachingRepeatsBeforeSlowing - 1)
    let answers = feed(&s, noComb, from: 0, to: last + slow)
    XCTAssertEqual(
      answers.map(\.time),
      (0..<Tuning.coachingRepeatsBeforeSlowing).map { Double($0) * quick } + [last + slow])
    // Another hint does not wait for the slow interval.
    let dark = GateState(failures: [.dark])
    XCTAssertEqual(s.handle(.gate(dark), at: last + slow + quick), [.speakCoaching(.dark)])
    // Nor does the first hint after the gate was open.
    _ = s.handle(.gate(open), at: last + slow + quick + 0.1)
    XCTAssertEqual(s.handle(.gate(noComb), at: last + slow + quick * 2), [.speakCoaching(.comb)])
    XCTAssertEqual(s.handle(.gate(noComb), at: last + slow + quick * 3), [.speakCoaching(.comb)])
  }

  func testSuggestsStoppingTheStreamAfterGateClosedLongEnough() {
    var s = ScanScheduler()
    let limit = Tuning.gateClosedStreamStopTime
    let answers = feed(&s, noComb, from: 0, to: limit * 2)
    let stops = answers.filter { $0.actions.contains(.suggestStopStreaming) }
    XCTAssertEqual(stops.count, 1, "said once per closed spell")
    XCTAssertEqual(stops.first?.time, limit)
    XCTAssertEqual(stops.first?.actions, [.suggestStopStreaming], "replaces coaching on that frame")
    // Everything else it said was coaching, and never closer together than the interval.
    let spoken = answers.map(\.time)
    for (a, b) in zip(spoken, spoken.dropFirst()) {
      XCTAssertGreaterThanOrEqual(b - a, Tuning.coachingInterval)
    }
  }

  func testOpeningTheGateRestartsTheStopTimer() {
    var s = ScanScheduler()
    let limit = Tuning.gateClosedStreamStopTime
    _ = feed(&s, noComb, from: 0, to: limit - 10)
    // Open for one frame only: too short to capture, long enough to reset.
    XCTAssertEqual(s.handle(.gate(open), at: limit - 9.5), [])
    let later = feed(&s, noComb, from: limit - 9, to: limit * 2 - 10)
    XCTAssertFalse(later.contains { $0.actions.contains(.suggestStopStreaming) })
    let after = feed(&s, noComb, from: limit * 2 - 9.5, to: limit * 2)
    XCTAssertEqual(after.filter { $0.actions.contains(.suggestStopStreaming) }.map(\.time), [limit * 2 - 9])
  }

  func testStreamRestartForgetsTheOldClosedSpell() {
    var s = ScanScheduler()
    let limit = Tuning.gateClosedStreamStopTime
    XCTAssertTrue(feed(&s, noComb, from: 0, to: limit).contains { $0.actions == [.suggestStopStreaming] })
    // The stream is off for ten minutes, then restarted, still pointing at nothing.
    let restart = limit + 600
    XCTAssertEqual(s.handle(.streamStarted, at: restart), [])
    let answers = feed(&s, noComb, from: restart, to: restart + limit + 1)
    XCTAssertEqual(answers.first?.actions, [.speakCoaching(.comb)])
    XCTAssertEqual(answers.filter { $0.actions == [.suggestStopStreaming] }.map(\.time), [restart + limit])
  }

  // MARK: Network failure

  func testNoSignalIsSaidOnceAndTheScanDroppedAfterTheQueueTime() {
    var s = ScanScheduler()
    XCTAssertEqual(s.handle(.manualTrigger, at: 0), capture)
    XCTAssertEqual(s.handle(.captureFinished, at: 1), [])
    XCTAssertEqual(s.handle(.networkFailure, at: 2), [.announce(.cantTell(.noSignal))])
    XCTAssertEqual(s.handle(.networkFailure, at: 2.5), [], "said once per scan")
    XCTAssertEqual(s.phase, .analysing, "the scan waits in the queue")

    var dropped: [TimeInterval] = []
    var t = 3.0
    while t <= 2 + Tuning.offlineQueueTime + 5 {
      let actions = s.handle(.tick, at: t)
      if actions.contains(.dropQueuedScan) {
        XCTAssertEqual(actions, [.dropQueuedScan, .goQuiet])
        dropped.append(t)
      } else if !actions.isEmpty {
        XCTAssertEqual(actions, [.playProgress])
      }
      t += step
    }
    XCTAssertEqual(dropped, [2 + Tuning.offlineQueueTime])
    XCTAssertEqual(s.phase, .quiet)
  }

  func testQueuedScanCanStillFinish() {
    var s = ScanScheduler()
    XCTAssertEqual(s.handle(.manualTrigger, at: 0), capture)
    XCTAssertEqual(s.handle(.captureFinished, at: 1), [])
    XCTAssertEqual(s.handle(.networkFailure, at: 2), [.announce(.cantTell(.noSignal))])
    let unconfirmed = Verdict.possibleQueen(here, marked: true)
    XCTAssertEqual(s.handle(.analysisFinished(unconfirmed), at: 2.5), [.announce(unconfirmed), .goQuiet])
    // The old failure does not drop anything later.
    XCTAssertEqual(s.handle(.tick, at: 2 + Tuning.offlineQueueTime + 1), [])
    // Nor does it leak into the next scan.
    XCTAssertEqual(s.handle(.manualTrigger, at: 100), capture)
    XCTAssertEqual(s.handle(.captureFinished, at: 100.5), [])
    XCTAssertEqual(s.handle(.tick, at: 101), [])
  }

  func testNetworkFailureOutsideAnalysisIsIgnored() {
    var s = ScanScheduler()
    XCTAssertEqual(s.handle(.networkFailure, at: 0), [])
    XCTAssertEqual(s.phase, .watching)
  }

  // MARK: Odd orders

  func testCaptureFailureReturnsToWatchingWithoutGoingQuiet() {
    var s = ScanScheduler()
    XCTAssertEqual(feed(&s, open, from: 0, to: 1).last?.actions, capture)  // scan at 1.0
    XCTAssertEqual(s.handle(.captureFailed, at: 1.5), [])
    XCTAssertEqual(s.phase, .watching)
    // Same scene, gate still open: it tries again once the scan interval allows.
    let answers = feed(&s, open, from: 2, to: 10)
    XCTAssertEqual(answers.map(\.time), [1 + Tuning.scanInterval])
    XCTAssertEqual(answers.first?.actions, capture)
  }

  func testEventsOutOfPhaseAreIgnored() {
    var s = ScanScheduler()
    XCTAssertEqual(s.handle(.captureFinished, at: 0), [])
    XCTAssertEqual(s.handle(.analysisFinished(.notOnThisSide), at: 0), [])
    XCTAssertEqual(s.handle(.captureFailed, at: 0), [])
    XCTAssertEqual(s.phase, .watching)
  }

  func testSameEventsGiveSameActions() {
    func run() -> [[Action]] {
      var s = ScanScheduler()
      var out: [[Action]] = []
      for i in 0..<400 {
        let t = Double(i) * step
        let gate = (i / 30) % 2 == 0 ? open : noComb
        out.append(s.handle(.gate(gate), at: t))
        if i % 30 == 5 { out.append(s.handle(.captureFinished, at: t)) }
        if i % 30 == 20 { out.append(s.handle(.analysisFinished(.notOnThisSide), at: t)) }
      }
      return out
    }
    let first = run()
    XCTAssertEqual(first, run())
    XCTAssertTrue(first.contains(capture))
  }

  // MARK: Automatic capture off

  func testAutomaticCaptureOffNeverScansFromTheGateButStillCoachesAndTakesManualScans() {
    var s = ScanScheduler()
    s.automaticCapture = false
    // A minute of open gate: no photo.
    XCTAssertTrue(feed(&s, open, from: 0, to: 60).isEmpty)
    // Coaching still works.
    XCTAssertEqual(s.handle(.gate(noComb), at: 61), [.speakCoaching(.comb)])
    // A manual trigger still scans, and the quiet spell still ends on a closed gate.
    manualScan(&s, at: 62, verdict: .possibleQueen(here, marked: false))
    XCTAssertEqual(s.phase, .quiet)
    _ = s.handle(.rescanRequested, at: 63.5)
    XCTAssertTrue(feed(&s, open, from: 70, to: 90).isEmpty, "no automatic rescan either")
    XCTAssertEqual(s.handle(.manualTrigger, at: 91), capture)
  }
}
