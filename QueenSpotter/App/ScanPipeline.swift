import Foundation
import QueenCore

// This file imports only Foundation and QueenCore on purpose: it holds the
// app's control flow, and keeping Apple frameworks out of it means it can be
// type-checked on Linux beside the Core package. Pixels come in as
// `PixelImage` and leave as JPEG through the injected `ImageCodec`.

// MARK: - Types shared with the screens

/// What the wearer has chosen in Settings, as the pipeline needs it.
struct ScanSettings: Sendable, Equatable {
  /// The key for the chosen provider.
  var apiKey = ""
  /// The Claude model, when the provider is Anthropic.
  var model = Tuning.defaultModel
  var provider = LLMProvider.anthropic
  /// The model id, when the provider is OpenRouter.
  var openRouterModel = Tuning.openRouterDefaultModel

  /// The provider and model requests go to.
  var backend: LLMBackend {
    switch provider {
    case .anthropic:
      return .anthropic(model)
    case .openRouter:
      let id = openRouterModel.trimmingCharacters(in: .whitespacesAndNewlines)
      return .openRouter(model: id.isEmpty ? Tuning.openRouterDefaultModel : id)
    }
  }
  /// The queen carries a paint dot, so the dot finder should run.
  var queenMarked = true
  /// Her colour, or `.any`.
  var markColour = MarkColour.any
  /// Take a photo by itself when the gate has been open long enough.
  var automaticCapture = true
  /// Judge each photo on the phone (blur, light, comb) before sending it,
  /// and retake a blurred one instead of paying to be told it is blurred.
  var checkPhotoQuality = true
  /// Spending limits; zero means none.
  var budget = BudgetLimits()
  /// The hive being inspected, kept on each scan; empty for none.
  var hive = ""
  /// Speak verdicts in as few words as say them.
  var brief = false

  /// What a held automatic scan is waiting to see changed.
  fileprivate var account: [String] { [KeyText.clean(apiKey), backend.modelID, provider.rawValue] }
}

/// Where a scan's picture came from, in the order the app prefers them.
enum PhotoSource: String, Sendable, Codable, CaseIterable {
  /// `Camera.photo.capturePhoto(resolution: .full, quality: .high)`.
  case fullPhoto
  /// `Stream.capturePhoto(format: .jpeg)`.
  case streamPhoto
  /// The sharpest of the last few stream frames. Good for dot detection only.
  case streamFrame
  /// Picked from the photo library in Settings.
  case library

  var label: String {
    switch self {
    case .fullPhoto: return "Full photo"
    case .streamPhoto: return "Stream photo"
    case .streamFrame: return "Stream frame"
    case .library: return "Library photo"
    }
  }
}

/// A photo from the glasses, still encoded.
struct CapturedPhoto: Sendable {
  /// JPEG or HEIC.
  let data: Data
  let source: PhotoSource
}

/// Image conversions the pipeline needs. The app supplies `PixelBridge`'s.
struct ImageCodec: Sendable {
  /// A JPEG or HEIC as pixels, upright.
  var decode: @Sendable (Data) -> PixelImage?
  /// Part of an image as JPEG, optionally resized. Nil when the rectangle is outside the image.
  var jpeg: @Sendable (_ image: PixelImage, _ crop: PixelRect, _ outputSize: PixelSize?) -> Data?
}

/// One scan as History shows it and as it is saved for the evaluation set.
struct ScanRecord: Sendable, Codable, Identifiable, Equatable {
  enum Mark: String, Sendable, Codable {
    case right, wrong
  }

  var id = UUID()
  var date: Date
  var source: PhotoSource
  /// Seconds from the tick to the photo arriving.
  var captureSeconds: TimeInterval
  /// Seconds from the tick to the verdict.
  var totalSeconds: TimeInterval
  /// Name of the photo file in the scans folder; nil if it could not be saved.
  var photoFile: String?
  /// Pass 1 tiles sent.
  var tiles: Int
  var result: ScanResult
  var assessment: Assessment
  /// The sentence for the verdict.
  var spoken: String
  /// The Claude model's id.
  var model: String
  var costDollars: Double
  /// The wearer's judgement of the verdict, set in History.
  var mark: Mark?
  /// Where the scan's time went; nil in scans saved before this was recorded.
  var timings: ScanTimings?
  /// Which build made the scan, and `Prompts.version` of the wording it sent.
  /// Nil in older scans. Without them a saved scan cannot be compared with
  /// one made after a change.
  var appVersion: String?
  var promptVersion: String?
  /// The wearer's own words about the scan, typed in History.
  var note: String?
  /// What she really was, for a scan marked wrong.
  var wrongBecause: WrongReason?
  /// The hive named in Settings at the time.
  var hive: String?
  /// Which frame side of the session this was, counted from 1 each time the
  /// wearer is taken to have turned the frame.
  var side: Int?
  /// The scan whose photo this one searched again.
  var searchAgainOf: UUID?

  /// "1.0 (1)", from the app's bundle; nil outside the app.
  static let currentAppVersion: String? = {
    guard let info = Bundle.main.infoDictionary, let version = info["CFBundleShortVersionString"] as? String else {
      return nil
    }
    return (info["CFBundleVersion"] as? String).map { "\(version) (\($0))" } ?? version
  }()

  /// The scan ended on a confirmed paint dot without a full search: the
  /// fast path, with its own time target.
  var tookDotPath: Bool { tiles == 0 && result.dot != nil && result.failure == nil }

  /// Seconds to the verdict for full searches and for dot-path scans,
  /// leaving out scans that failed or sent nothing.
  static func verdictSeconds(_ records: [ScanRecord]) -> (fullSearch: [Double], marked: [Double]) {
    var full: [Double] = []
    var marked: [Double] = []
    for record in records where record.result.failure == nil {
      if record.tookDotPath {
        marked.append(record.totalSeconds)
      } else if record.tiles > 0 {
        full.append(record.totalSeconds)
      }
    }
    return (full, marked)
  }

  /// Every request of every scan as CSV, one row each, for comparing builds.
  static func timingCSV(_ records: [ScanRecord]) -> String {
    var lines = [
      "scan_date,source,model,verdict_seconds,photo_seconds,photo_bytes,pass,tile,sent,finished,seconds,status,tries,input_tokens,output_tokens,served_by,failure,request_id"
    ]
    let dates = ISO8601DateFormatter()
    func number(_ value: Double) -> String { String(format: "%.2f", value) }
    for record in records {
      guard let timings = record.timings else { continue }
      let scan = [
        dates.string(from: record.date), record.source.rawValue, CSV.field(record.model),
        number(timings.verdictReady), number(timings.photoArrived), String(timings.photoBytes),
      ]
      if timings.requests.isEmpty {
        lines.append((scan + Array(repeating: "", count: 12)).joined(separator: ","))
      }
      for request in timings.requests {
        let row = [
          request.pass.rawValue, request.tile.map(String.init) ?? "", number(request.sent),
          number(request.finished), number(request.seconds), request.status.map(String.init) ?? "",
          String(request.tries), String(request.inputTokens), String(request.outputTokens),
          CSV.field(request.servedBy), CSV.field(request.failure), CSV.field(request.requestID),
        ]
        lines.append((scan + row).joined(separator: ","))
      }
    }
    return lines.joined(separator: "\n") + "\n"
  }
}

enum PipelineEvent: Sendable {
  /// One stream frame was analysed.
  case frame(gate: GateState, dots: [DotCandidate], preview: PixelImage?)
  /// A line for the main screen.
  case status(String)
  /// Speak. `urgent` sentences (verdicts) cut in ahead of anything queued.
  case say(String, urgent: Bool)
  /// Say why no photo is being taken. Only worth hearing now: it is dropped,
  /// not queued, when something else is being said.
  case coach(String)
  /// Play the capture tick.
  case tick
  /// A queen was seen, marked or likely: play the sound for it, ahead of the words.
  case found
  /// Play the soft "still working" sound.
  case progress
  /// Whether any scan (from the glasses or of a library photo) is running.
  case scanning(Bool)
  /// This many requests were sent to Claude.
  case requestsSent(Int)
  /// A reply arrived that cost this many dollars. Sent as each reply comes
  /// in, so the session total includes scans that were later abandoned.
  case spent(Double)
  /// A scan ended with a verdict. Its cost has already been reported through `.spent`.
  case scanFinished(ScanRecord)
  /// The gate has been closed for three minutes: stop streaming.
  case idleTimeout
}

// MARK: - Saved scans

/// Scans are kept as files in Documents/Scans: the photo exactly as captured,
/// and beside it a JSON `ScanRecord`. The folder is visible in the Files app,
/// which is how marked scans reach the evaluation set.
enum ScanStore {
  static var folder: URL {
    let documents =
      FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
      ?? FileManager.default.temporaryDirectory
    return documents.appendingPathComponent("Scans", isDirectory: true)
  }

  static func photoURL(for record: ScanRecord) -> URL? {
    record.photoFile.map { folder.appendingPathComponent($0) }
  }

  static func stem(for record: ScanRecord) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyyMMdd-HHmmss"
    return "\(formatter.string(from: record.date))-\(record.id.uuidString.prefix(8))"
  }

  /// Writes the photo, returning its file name, or nil if it could not be written.
  static func savePhoto(_ data: Data, for record: ScanRecord, in folder: URL = ScanStore.folder) -> String? {
    // JPEG files start FF D8; the glasses may also send HEIC.
    let isJPEG = data.count > 2 && data[data.startIndex] == 0xFF && data[data.startIndex + 1] == 0xD8
    let name = "\(stem(for: record)).\(isJPEG ? "jpg" : "heic")"
    do {
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      try data.write(to: folder.appendingPathComponent(name), options: .atomic)
      return name
    } catch {
      return nil
    }
  }

  /// Saves a finished scan: the photo, then the record naming it. Returns the
  /// record with `photoFile` filled in when the photo was written.
  static func save(_ record: ScanRecord, photo: Data?, in folder: URL = ScanStore.folder) -> ScanRecord {
    var record = record
    if let photo {
      record.photoFile = savePhoto(photo, for: record, in: folder)
    }
    if !write(record, to: folder.appendingPathComponent("\(stem(for: record)).json")), let name = record.photoFile {
      // A photo with no record beside it is never listed and so never
      // deleted. The caller sees no photo file and says it was not saved.
      try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
      record.photoFile = nil
    }
    return record
  }

  /// Writes (or rewrites, after the wearer marks it) the record's JSON file.
  static func saveRecord(_ record: ScanRecord, in folder: URL = ScanStore.folder) {
    write(record, to: recordURL(for: record, in: folder))
  }

  @discardableResult
  private static func write(_ record: ScanRecord, to url: URL) -> Bool {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    encoder.dateEncodingStrategy = .iso8601
    guard let data = try? encoder.encode(record) else { return false }
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    do { try data.write(to: url, options: .atomic) } catch { return false }
    return true
  }
}

// MARK: - The pipeline

/// Frame in, sentence out. Stream frames go to SceneGate and DotFinder;
/// ScanScheduler decides when to coach, when to capture and when to speak; a
/// photo goes through the dot check or the two Claude passes; Evidence turns
/// the scans of the current frame side into a verdict.
///
/// Everything is serialised on this actor. A scan runs as a task on the actor
/// and suspends while the photo transfers and while Claude answers, so stream
/// frames keep being analysed in between.
///
/// A scan of a library photo is separate from the scans the scheduler starts:
/// it has its own flag and its own limits, so neither kind can discard the
/// other, and both may run at once.
actor ScanPipeline {
  private let emit: @Sendable (PipelineEvent) -> Void
  /// Asks the glasses for a photo (full photo, then stream photo). Nil when both failed.
  private let capture: @Sendable () async -> CapturedPhoto?
  private let codec: ImageCodec
  private let client: ClaudeClient
  /// Saves a finished scan and returns the record with its photo's file name.
  private let save: @Sendable (ScanRecord, Data?) -> ScanRecord
  /// Seconds on the clock every `ScanResult.time`, scheduler call and scan
  /// timing uses.
  private let clock: @Sendable () -> TimeInterval
  /// What has been spent, for the spending limits.
  private let ledger: SpendLedger

  private var settings = ScanSettings()
  private var wantsPreview = true

  private var scheduler = ScanScheduler()
  /// The stream is running. Set by `streamStarted`, cleared by `streamStopped`;
  /// a frame that arrives outside the two is ignored.
  private var streaming = false
  /// What SceneGate's steadiness test needs of the frame before this one.
  private var previousGlance: SceneGate.Glance?
  private var tracker = DotTracker()
  /// The gate was open at the last frame.
  private var gateWasOpen = false

  /// The last few analysed frames, newest last, for the last-resort capture path.
  private var recentFrames: [(image: PixelImage, sharpness: Double)] = []
  private static let recentFrameCount = 4
  /// The best dot the stream showed lately, and when.
  private var streamDot: (dot: DotCandidate, time: TimeInterval)?
  /// A stream dot older than this many seconds is not carried into a scan.
  private static let streamDotMaxAge: TimeInterval = 3

  /// Scans of the current frame side, oldest first.
  private var history: [ScanResult] = []
  private static let historyLimit = 8
  /// Goes up each time the wearer is taken to have turned the frame or picked
  /// up another. A scan that started on an earlier scene is not evidence for
  /// this one.
  private var scene = 0
  /// Frame sides scanned this session, and the scene the last of them was.
  private var sides = 0
  private var sideScene: Int?
  /// When the gate last went from open to closed; nil while it is open.
  private var gateClosedSince: TimeInterval?
  /// The current closed spell has already been counted as a scene change.
  private var closedSpellCounted = false
  /// The assessment whose verdict the scheduler is about to announce.
  private var pendingAssessment: Assessment?

  /// A scan the scheduler started is running.
  private var scanning = false
  /// Goes up with every glasses scan started, dropped or reset, so a scan that
  /// was overtaken does not act on, or clear the flag of, the one after it.
  private var scanNumber = 0
  private var scanTask: Task<Void, Never>?
  /// Feeds the scheduler time while a scan is running, for its progress
  /// sounds and its offline queue.
  private var clockTask: Task<Void, Never>?

  /// A library photo is being scanned.
  private var libraryScanning = false
  /// Start times of library scans in the rolling hour, oldest first. They go
  /// round the scheduler, so the spec's limits are applied to them here.
  private var libraryStarts: [TimeInterval] = []

  /// When the running glasses scan's tick was, and whether "Getting the
  /// photo" has been said for it.
  private var scanStartedAt: TimeInterval = 0
  private var saidGettingPhoto = false
  /// The wearer has been told the last photo could not be saved.
  private var saidNotSaved = false

  /// The photo a glasses scan is waiting for answers about, so that it can be
  /// kept when the scan is dropped for want of a signal.
  private struct InFlight {
    var photoData: Data?
    var size: PixelSize
    var source: PhotoSource
    var started: Date
    var tick: TimeInterval
    var photoArrived: TimeInterval
    var side: Int
    var backend: LLMBackend
    /// The session's spending when the scan began.
    var spentBefore: Double
  }
  private var inFlight: InFlight?

  /// What the last few full searches cost, for judging whether the next one
  /// fits the budget.
  private var searchCosts: [Double] = []
  private static let searchCostsKept = 10
  /// The provider and model those searches were sent to.
  private var searchCostsBackend: LLMBackend?
  /// The budget level the wearer has been told about.
  private var announcedBudget = BudgetLevel.ok

  /// How long past the scheduler's own queue time the transport keeps a
  /// request, so that it is the scheduler that drops a scan with no signal.
  private static let queueGrace: TimeInterval = 15

  init(
    codec: ImageCodec,
    client: ClaudeClient = ClaudeClient(),
    save: @escaping @Sendable (ScanRecord, Data?) -> ScanRecord = { ScanStore.save($0, photo: $1) },
    clock: @escaping @Sendable () -> TimeInterval = ScanPipeline.steadyClock,
    ledger: SpendLedger = SpendLedger(file: nil),
    capture: @escaping @Sendable () async -> CapturedPhoto?,
    emit: @escaping @Sendable (PipelineEvent) -> Void
  ) {
    self.codec = codec
    var client = client
    client.clock = clock
    self.client = client
    self.save = save
    self.clock = clock
    self.ledger = ledger
    self.capture = capture
    self.emit = emit
  }

  /// The app's clock: see `SteadyClock`.
  static let steadyClock: @Sendable () -> TimeInterval = {
    let clock = SteadyClock()
    return { clock.now }
  }()

  // MARK: Settings and lifecycle

  func apply(_ settings: ScanSettings) {
    if settings.markColour != self.settings.markColour || settings.queenMarked != self.settings.queenMarked {
      tracker.reset()
      streamDot = nil
    }
    if settings.account != self.settings.account { scheduler.settingsChanged() }
    self.settings = settings
    scheduler.automaticCapture = settings.automaticCapture
    updateBudget(announce: false)
  }

  // MARK: Budget

  /// What one more full search is expected to cost: what the last few did,
  /// or before any has run, a figure from the price table.
  func typicalSearchDollars() -> Double {
    // What searches cost on another model says nothing about this one.
    if !searchCosts.isEmpty, searchCostsBackend == settings.backend { return searchCosts.reduce(0, +) / Double(searchCosts.count) }
    let photo = PixelSize(width: Tuning.assumedPhotoWidth, height: Tuning.assumedPhotoHeight)
    let tiles = Tiler.tiles(for: photo).map(\.rect.size)
    return Budget.estimatedSearchDollars(tiles: tiles, backend: settings.backend) ?? 0
  }

  private func budgetLevel() -> BudgetLevel {
    Budget.level(
      limits: settings.budget, session: ledger.sessionTotal, month: ledger.monthTotal,
      nextSearch: typicalSearchDollars())
  }

  /// With an unmarked queen there is no cheap dot check to fall back on, so
  /// "marked queens only" is the same as stopping.
  private func scansBlocked(at level: BudgetLevel) -> Bool {
    level == .stopped || (level == .dotsOnly && !settings.queenMarked)
  }

  /// Brings the scheduler up to date with the ledger and, when the level has
  /// risen, says so once.
  private func updateBudget(announce: Bool) {
    let level = budgetLevel()
    scheduler.budgetBlocked = scansBlocked(at: level)
    if level > announcedBudget {
      guard announce else { return }
      let status: SpokenStatus
      switch level {
      case .ok: return
      case .warned: status = .budgetNearlyUsed
      case .dotsOnly: status = scansBlocked(at: level) ? .budgetStopped : .budgetMarkedOnly
      case .stopped: status = .budgetStopped
      }
      emit(.say(Phrases.status(status), urgent: false))
      emit(.status(Phrases.status(status)))
    }
    announcedBudget = level
  }

  func setWantsPreview(_ wantsPreview: Bool) {
    self.wantsPreview = wantsPreview
  }

  /// The wearer pressed Start: frame sides are counted from one again. The
  /// stream can stop and start within a session, so it is not the stream's doing.
  func sessionStarted() {
    sides = 0
    sideScene = nil
  }

  /// The stream began (or began again).
  func streamStarted() {
    streaming = true
    previousGlance = nil
    gateWasOpen = false
    gateClosedSince = nil
    closedSpellCounted = false
    feed(.streamStarted)
  }

  /// The stream stopped: forget everything about the scene, and abandon a
  /// scan from the glasses that is running. The scheduler is kept, because it
  /// holds the hourly scan count, and is walked back to watching. A library
  /// scan does not depend on the stream and carries on.
  func streamStopped() {
    streaming = false
    abandonScan()
    let now = clock()
    switch scheduler.phase {
    case .capturing:
      _ = scheduler.handle(.captureFailed, at: now)
    case .analysing:
      // Finish and immediately ask to look again, which returns it to
      // watching. The announcement it asks for is not spoken.
      _ = scheduler.handle(.analysisFinished(.cantTell(.requestFailed)), at: now)
      _ = scheduler.handle(.rescanRequested, at: now)
    case .watching, .quiet:
      break
    }
    previousGlance = nil
    tracker.reset()
    recentFrames = []
    streamDot = nil
    gateClosedSince = nil
    closedSpellCounted = false
    startNewScene()
    pendingAssessment = nil
    // The screens clear their own "scanning" mark when the stream stops; a
    // library scan may still be running, so tell them how things stand.
    emitScanning()
  }

  /// Stops a running glasses scan without a verdict.
  private func abandonScan() {
    scanNumber += 1
    inFlight = nil
    scanTask?.cancel()
    scanTask = nil
    clockTask?.cancel()
    clockTask = nil
    if scanning {
      scanning = false
      emitScanning()
    }
  }

  private func emitScanning() {
    emit(.scanning(scanning || libraryScanning))
  }

  /// The wearer is looking at something else now: earlier scans are not
  /// evidence about it.
  private func startNewScene() {
    history = []
    scene += 1
  }

  // MARK: Stream frames

  /// Call with each stream frame chosen for analysis (about twice a second).
  func analyze(_ frame: PixelImage) {
    // A frame that was already on its way when the stream stopped. Analysing
    // it would refill what `streamStopped` cleared and could start a scan
    // against a camera that is gone.
    guard streaming else { return }
    let now = clock()
    let (state, glance) = SceneGate.evaluate(current: frame, since: previousGlance, wasOpen: gateWasOpen)
    previousGlance = glance
    gateWasOpen = state.isOpen

    var found: [DotCandidate] = []
    if settings.queenMarked {
      found = tracker.update(with: DotFinder.stream(colour: settings.markColour).find(in: frame))
      if let best = found.first { streamDot = (best, now) }
    }

    recentFrames.append((frame, state.metrics?.sharpness ?? 0))
    if recentFrames.count > Self.recentFrameCount { recentFrames.removeFirst() }

    emit(.frame(gate: state, dots: found, preview: wantsPreview ? frame : nil))

    if state.isOpen {
      gateClosedSince = nil
      closedSpellCounted = false
    } else if gateClosedSince == nil {
      gateClosedSince = now
    }

    // After a verdict the scheduler is quiet until the gate closes, which is
    // how it knows the wearer turned the frame or picked up another. That is
    // also the moment this side's scans stop being evidence.
    let wasQuiet = scheduler.phase == .quiet
    // With automatic capture off the scheduler still sees every gate result
    // (for coaching, the end of a quiet spell and the stop-streaming rule);
    // it just never starts a scan from one.
    feed(.gate(state))
    let quietEnded = wasQuiet && scheduler.phase == .watching && !state.isOpen
    // In any other phase (waiting to rescan after "possible queen", or with a
    // scan running) a closed gate is only a new scene once it has lasted: a
    // wobble while moving closer keeps the evidence, turning the frame over
    // does not.
    let closedLong = gateClosedSince.map { now - $0 >= Tuning.sceneChangeTime } ?? false
    if !closedSpellCounted, quietEnded || closedLong {
      closedSpellCounted = true
      startNewScene()
    }
  }

  // MARK: The scheduler

  /// The wearer asked for a scan (the Scan now button).
  func requestScan() {
    guard streaming else {
      emit(.status("The camera is not running"))
      return
    }
    guard scheduler.phase == .watching || scheduler.phase == .quiet else {
      emit(.status("A scan is already running"))
      return
    }
    feed(.manualTrigger)
  }

  private func feed(_ event: ScanScheduler.Event) {
    for action in scheduler.handle(event, at: clock()) {
      switch action {
      case .speakCoaching(let reason):
        emit(.coach(Phrases.coaching(for: reason)))
      case .playTick:
        emit(.tick)
      case .capturePhoto:
        startScan()
      case .playProgress:
        emit(.progress)
      case .announce(let verdict):
        // The verdict of a finished scan is spoken with its honey-frame hint.
        if let assessment = pendingAssessment, assessment.verdict == verdict {
          pendingAssessment = nil
          speak(assessment)
        } else {
          emit(.say(Phrases.sentence(for: verdict), urgent: true))
          if verdict == .cantTell(.rateLimited), let wait = scheduler.limitLifts(at: clock()) {
            emit(.status(Phrases.limitReached(nextIn: wait)))
          }
        }
      case .goQuiet:
        break
      case .dropQueuedScan:
        keepUnsearchedPhoto()
        abandonScan()
        emit(.say(Phrases.status(.scanDropped), urgent: true))
        emit(.status(Phrases.status(.scanDropped)))
      case .suggestStopStreaming:
        emit(.say(Phrases.status(.streamStopped), urgent: true))
        emit(.idleTimeout)
      case .refuseForBudget:
        emit(.say(Phrases.status(.budgetStopped), urgent: true))
        emit(.status(Phrases.status(.budgetStopped)))
      case .pauseForSameScene:
        emit(.say(Phrases.status(.waitingForNewFrame), urgent: false))
        emit(.status(Phrases.status(.waitingForNewFrame)))
      }
    }
  }

  /// Says what a scan found.
  private func speak(_ assessment: Assessment) {
    if assessment.verdict.level >= 2 { emit(.found) }
    emit(.say(settings.brief ? Phrases.brief(for: assessment) : Phrases.sentence(for: assessment), urgent: true))
  }

  /// The running scan is about to be dropped for want of a signal. Its photo
  /// is kept, with a record that says it was not searched, so it can be
  /// searched from History once there is one.
  private func keepUnsearchedPhoto() {
    guard let scan = inFlight else { return }
    var result = ScanResult(time: scan.tick, photoSize: scan.size)
    result.failure = .noConnection
    result.finishedTime = clock()
    var outcome = Outcome(result: result, backend: scan.backend)
    outcome.timings.photoArrived = scan.photoArrived
    outcome.timings.photoBytes = scan.photoData?.count ?? 0
    record(
      outcome, assessment: Evidence.assess([result]), photoData: scan.photoData, source: scan.source,
      started: scan.started, tick: scan.tick, side: scan.side,
      dollars: max(ledger.sessionTotal - scan.spentBefore, 0))
  }

  /// The scheduler asked for a photo.
  private func startScan() {
    // The scheduler only asks while it is watching or quiet, so no scan of
    // its own is running. A library scan may be; it has its own state and is
    // not touched here.
    scanNumber += 1
    let number = scanNumber
    scanning = true
    scanStartedAt = clock()
    saidGettingPhoto = false
    emitScanning()
    emit(.status("Taking a photo"))
    scanTask = Task { await self.runGlassesScan(number) }

    clockTask?.cancel()
    clockTask = Task {
      while !Task.isCancelled {
        try? await Task.sleep(nanoseconds: 500_000_000)
        if Task.isCancelled { break }
        self.clockTick(number)
      }
    }
  }

  private func clockTick(_ number: Int) {
    guard number == scanNumber else { return }
    // A slow transfer from the glasses is not slow thinking: say which it is.
    if scheduler.phase == .capturing, !saidGettingPhoto, clock() - scanStartedAt >= Tuning.slowPhotoTime {
      saidGettingPhoto = true
      emit(.say(Phrases.status(.gettingPhoto), urgent: false))
      emit(.status(Phrases.status(.gettingPhoto)))
    }
    feed(.tick)
    if number == scanNumber, scheduler.phase != .capturing, scheduler.phase != .analysing {
      clockTask?.cancel()
      clockTask = nil
    }
  }

  /// A request found no connection. The scheduler says "No signal" once and
  /// starts the clock on its offline queue.
  private func networkFailed(_ number: Int) {
    guard number == scanNumber, scheduler.phase == .analysing else { return }
    feed(.networkFailure)
    emit(.status(Phrases.status(.noSignal)))
  }

  // MARK: A scan from the glasses

  private func runGlassesScan(_ number: Int) async {
    let started = Date()
    let tick = scanStartedAt
    let scene = self.scene
    if sideScene != scene {
      sides += 1
      sideScene = scene
    }
    let side = sides
    let hint = streamDot.flatMap { clock() - $0.time <= Self.streamDotMaxAge ? $0.dot : nil }

    // Photo, in the spec's fallback order. The first two paths are tried by
    // the capture closure; the third is here because the frames are.
    var photo: PixelImage?
    var photoData: Data?
    var source = PhotoSource.fullPhoto
    if let captured = await capture(), let decoded = codec.decode(captured.data) {
      photo = decoded
      photoData = captured.data
      source = captured.source
    } else if let frame = recentFrames.max(by: { $0.sharpness < $1.sharpness })?.image {
      photo = frame
      photoData = codec.jpeg(frame, frame.bounds, nil)
      source = .streamFrame
    }
    let photoArrived = clock() - tick
    guard number == scanNumber else { return }

    guard let photo else {
      scanning = false
      scheduler.photoFailures += 1
      feed(.captureFailed)
      emit(.say(Phrases.status(.noPhoto), urgent: true))
      emit(.status(Phrases.status(.noPhoto)))
      emitScanning()
      return
    }
    feed(.captureFinished)
    inFlight = InFlight(
      photoData: photoData, size: photo.size, source: source, started: started, tick: tick,
      photoArrived: photoArrived, side: side, backend: settings.backend, spentBefore: ledger.sessionTotal)

    var outcome = await analysePhoto(photo, source: source, streamDot: hint, scan: number, tick: tick)
    guard number == scanNumber else { return }
    inFlight = nil
    outcome.timings.photoArrived = photoArrived
    outcome.timings.photoBytes = photoData?.count ?? 0

    var assessment: Assessment
    let sameScene = scene == self.scene
    if sameScene {
      history.append(outcome.result)
      if history.count > Self.historyLimit { history.removeFirst() }
      assessment = Evidence.assess(history)
    } else {
      // The wearer turned the frame while this photo was being analysed. Its
      // verdict is still spoken, but it stands alone: it is not promoted by
      // the old side's scans and is not kept as evidence about the new side.
      assessment = Evidence.assess([outcome.result])
      assessment.rescan = false
    }

    scanning = false
    scheduler.photoFailures = assessment.verdict == .cantTell(.noPhoto) ? scheduler.photoFailures + 1 : 0
    pendingAssessment = assessment
    feed(.analysisFinished(assessment.verdict))
    pendingAssessment = nil
    // The scheduler is now quiet until the gate closes. Ask it to look again
    // for "possible queen", and also when the scene already changed under
    // this scan: the gate closing that would end the quiet spell has been and
    // gone, and the new side has not been photographed.
    // A photo the phone found blurred was never sent, so its retake does not
    // wait out the interval between scans.
    if assessment.rescan || !sameScene {
      feed(sameScene && Evidence.photoWasBlurred(outcome.result) ? .retakeRequested : .rescanRequested)
    }
    record(
      outcome, assessment: assessment, photoData: photoData, source: source, started: started, tick: tick,
      side: side)
    emitScanning()
  }

  // MARK: A scan of a library photo

  /// Runs a saved picture through the same analysis as a glasses photo. It
  /// goes round the scheduler and does not touch the current frame side's
  /// history, and nothing the glasses do (a scan of their own, the stream
  /// stopping) discards it. The spec's limits on scans apply to it here.
  ///
  /// - Parameter original: the saved scan this photo is from, when it is being
  ///   searched again: after no signal, or to see what another model says.
  func scanLibraryPhoto(_ data: Data, again original: ScanRecord? = nil) async {
    guard !libraryScanning else {
      emit(.status("A scan is already running"))
      return
    }
    let now = clock()
    libraryStarts.removeAll { now - $0 >= Tuning.scanRateWindow }
    if let last = libraryStarts.last, now - last < Tuning.scanInterval {
      emit(.status("Wait a few seconds between scans"))
      return
    }
    guard libraryStarts.count < Tuning.maxScansPerHour else {
      emit(.status(Phrases.status(.scanLimitReached)))
      return
    }
    // The spending limit applies to a library picture as to any other.
    guard !scansBlocked(at: budgetLevel()) else {
      emit(.say(Phrases.status(.budgetStopped), urgent: true))
      emit(.status(Phrases.status(.budgetStopped)))
      return
    }
    libraryStarts.append(now)
    let tick = now

    libraryScanning = true
    emitScanning()
    emit(.status("Reading the picture"))
    let started = Date()
    guard let photo = codec.decode(data) else {
      libraryScanning = false
      emit(.status("That picture could not be read"))
      emitScanning()
      return
    }

    // The scheduler is not running this scan, so the progress sound is made here.
    let emit = self.emit
    let progress = Task {
      while !Task.isCancelled {
        try? await Task.sleep(nanoseconds: UInt64(Tuning.progressSoundInterval * 1_000_000_000))
        if Task.isCancelled { break }
        emit(.progress)
      }
    }
    var outcome = await analysePhoto(photo, source: .library, streamDot: nil, scan: nil, tick: tick)
    progress.cancel()
    outcome.timings.photoBytes = data.count

    let assessment = Evidence.assess([outcome.result])
    libraryScanning = false
    speak(assessment)
    record(
      outcome, assessment: assessment, photoData: data, source: .library, started: started, tick: tick,
      side: original?.side, again: original)
    emitScanning()
  }

  /// Saves the scan and tells the screens.
  private func record(
    _ outcome: Outcome, assessment: Assessment, photoData: Data?, source: PhotoSource,
    started: Date, tick: TimeInterval, side: Int? = nil, again original: ScanRecord? = nil, dollars: Double? = nil
  ) {
    let spoken = Phrases.sentence(for: assessment)
    var timings = outcome.timings
    timings.verdictReady = clock() - tick
    let cost = dollars ?? outcome.backend.dollars(for: outcome.result.usage)
    let hive = original.map { $0.hive ?? "" } ?? settings.hive.trimmingCharacters(in: .whitespacesAndNewlines)
    // Only a search that ran to the end shows what a search costs: one whose
    // tiles failed is cheap, and would let the next one over the limit.
    if outcome.tiles > 0, outcome.result.failure == nil, cost > 0 {
      if searchCostsBackend != outcome.backend {
        searchCosts = []
        searchCostsBackend = outcome.backend
      }
      searchCosts.append(cost)
      if searchCosts.count > Self.searchCostsKept { searchCosts.removeFirst() }
    }
    let record = save(
      ScanRecord(
        date: started, source: source, captureSeconds: timings.photoArrived,
        totalSeconds: timings.verdictReady, photoFile: nil, tiles: outcome.tiles,
        result: outcome.result, assessment: assessment, spoken: spoken,
        model: outcome.backend.modelID, costDollars: cost,
        mark: nil, timings: timings, appVersion: ScanRecord.currentAppVersion, promptVersion: Prompts.version,
        hive: hive.isEmpty ? nil : hive, side: side, searchAgainOf: original?.id),
      photoData)
    emit(.scanFinished(record))
    emit(.status(spoken))
    // A full phone loses the photo, and with it the scan's use as evidence
    // and for the evaluation set. Said once, until one is saved again.
    if photoData != nil, record.photoFile == nil {
      if !saidNotSaved { emit(.say(Phrases.status(.photoNotSaved), urgent: false)) }
      saidNotSaved = true
    } else {
      saidNotSaved = false
    }
    // After the verdict, so a budget sentence follows it and never replaces it.
    updateBudget(announce: true)
  }

  // MARK: Analysing one photo

  private struct Outcome {
    var result: ScanResult
    var tiles = 0
    var backend: LLMBackend
    var timings = ScanTimings()
  }

  /// The dot check, then (unless a dot was confirmed) pass 1 and pass 2.
  /// Never throws: whatever went wrong is recorded in `ScanResult.failure`.
  ///
  /// - Parameter scan: the glasses scan this belongs to, so the scheduler can
  ///   be told about a lost connection; nil for a library photo.
  private func analysePhoto(
    _ original: PixelImage, source: PhotoSource, streamDot: DotCandidate?, scan: Int?, tick: TimeInterval
  ) async -> Outcome {
    var outcome = await search(original, source: source, streamDot: streamDot, scan: scan, tick: tick)
    outcome.result.finishedTime = clock()
    return outcome
  }

  private func search(
    _ original: PixelImage, source: PhotoSource, streamDot: DotCandidate?, scan: Int?, tick: TimeInterval
  ) async -> Outcome {
    let settings = self.settings
    let backend = settings.backend
    let key = KeyText.clean(settings.apiKey)

    // A picture much larger than the glasses' own photo (a library picture
    // from a phone camera, say) would make dozens of tiles. It is shrunk by a
    // whole factor until it fits `Tuning.maxTiles`; boxes and positions are
    // then in the shrunk picture, whose size the result records.
    let factor = Tiler.shrinkFactor(for: original.size)
    let photo = factor > 1 ? original.downscaledBox(by: factor) : original

    var outcome = Outcome(
      result: ScanResult(time: clock(), photoSize: photo.size, dotOnly: source == .streamFrame), backend: backend)
    outcome.result.expectedMark = settings.queenMarked ? settings.markColour : nil

    // The phone's own look at the photo, before anything is spent. A stream
    // frame standing in for the photo was already judged by the gate, at its
    // own scale, and is only searched for a dot.
    var photoCheck: PhotoAssessment?
    if settings.checkPhotoQuality, source != .streamFrame {
      let assessed = PhotoCheck.assess(photo)
      outcome.result.photoCheck = assessed
      outcome.timings.checked = clock() - tick
      guard assessed.quality == .good else { return outcome }
      photoCheck = assessed
    }

    // The spending limit. Past it altogether nothing is sent; at it, only
    // the paint dot check below still runs.
    let budget = budgetLevel()
    guard budget != .stopped else {
      outcome.result.skippedForBudget = true
      return outcome
    }

    let emit = self.emit
    let offline: @Sendable () -> Void
    if let scan {
      offline = { [weak self] in Task { await self?.networkFailed(scan) } }
    } else {
      offline = { emit(.say(Phrases.status(.noSignal), urgent: true)) }
    }
    // Every reply is priced as it arrives, so a scan that is abandoned or
    // dropped later still shows in the session total.
    let ledger = self.ledger
    let backendName = "\(backend.provider.displayName) \(backend.modelID)"
    func spent(_ pass: ScanPass) -> @Sendable (ClaudeHTTPReply) -> Void {
      { reply in
        let dollars = backend.dollars(for: LLMRequests.usage(fromReply: reply.body, backend: backend))
        guard dollars > 0 else { return }
        ledger.add(pass: pass, backend: backendName, dollars: dollars)
        emit(.spent(dollars))
      }
    }

    // Fast answer: a paint dot, in the photo or carried over from the stream.
    var dotFailure: ClaudeFailure?
    if settings.queenMarked, let dot = dotToConfirm(in: photo, source: source, streamDot: streamDot) {
      emit(.status("Checking a paint dot"))
      var confirmation = DotConfirmation(dot: dot, position: dot.position)
      let crops = Geometry.verifyCrops(for: dot.box, in: photo.size)
      if key.isEmpty {
        dotFailure = .badKey
      } else if let crop = photo.paddedCrop(crops.close),
        let jpeg = codec.jpeg(crop, crop.bounds, crops.closeSentSize)
      {
        var request = LLMRequests.confirmDot(apiKey: key, backend: backend, cropJPEG: jpeg)
        request.timeout = Tuning.dotRequestTimeout
        emit(.requestsSent(1))
        // No queue for this one: with no signal the dot is announced
        // straight away as a possible marked queen, unconfirmed.
        let trace = await client.sendTraced(
          request, queueUntil: Date(), onOffline: offline, onReply: spent(.confirmDot))
        var usage = TokenUsage.zero
        var servedBy: String?
        switch trace.result {
        case .success(let reply):
          do {
            let parsed = try LLMRequests.parseVerify(
              backend: backend, status: reply.status, body: reply.body, retryAfter: reply.retryAfter)
            confirmation.result = parsed.result
            usage = parsed.usage
            servedBy = parsed.servedBy
          } catch {
            dotFailure = Self.failure(from: error)
            usage = LLMRequests.usage(fromReply: reply.body, backend: backend)
          }
          outcome.result.usage = outcome.result.usage + usage
        case .failure(let failure):
          dotFailure = failure
        }
        outcome.timings.requests.append(
          Self.timing(
            trace, pass: .confirmDot, tile: nil, tick: tick, usage: usage, servedBy: servedBy, failure: dotFailure))
        outcome.timings.dotDone = clock() - tick
      } else {
        dotFailure = .unreadable("the dot crop could not be made")
      }
      outcome.result.dot = confirmation
      outcome.result.failure = dotFailure

      switch dotFailure {
      case nil:
        // Evidence owns the rule for what counts as confirmed, so it is asked.
        // A dot Claude did not confirm is not the end: the full search below
        // still runs, so the photo is never reported as searched when it was not.
        if Evidence.dotConfirmed(confirmation) { return outcome }
      case .refused, .truncated, .unreadable:
        // This one answer was no use, which says nothing about the next
        // request, so the full search still runs.
        break
      case .noConnection, .badKey, .rateLimited, .http, .timedOut:
        // A full search would fail the same way. With no signal Evidence lets
        // the dot stand unconfirmed ("Possible marked queen"); for the other
        // failures it reports the failure, so the wearer hears the real reason.
        return outcome
      }
    }

    // A stream frame has too few pixels for an unmarked queen: dot detection
    // only. `dotOnly` is set on the result, so with no dot, or a dot Claude
    // turned down, Evidence answers "I couldn't take a photo" and never
    // "No queen seen on this side".
    guard source != .streamFrame else { return outcome }
    guard !key.isEmpty else {
      outcome.result.failure = .badKey
      return outcome
    }
    guard budget < .dotsOnly else {
      outcome.result.skippedForBudget = true
      return outcome
    }

    // Pass 1, locate: one request per tile, all at once. Tiles that are
    // mostly not comb are dropped; the colour test samples a grid, so it is
    // cheap even on a full-size tile.
    emit(.status("Searching the photo"))
    var tiles = Tiler.tiles(for: photo.size) { rect in SceneGate.combFraction(of: photo, in: rect) }
    // A tile that lies wholly in blurred comb would only come back "too
    // blurry". It is left out, and the verdict is worded to say so.
    if let photoCheck {
      let sharp = tiles.filter { !photoCheck.isSoft($0.rect) }
      if !sharp.isEmpty {
        outcome.result.softTilesDropped = tiles.count - sharp.count
        tiles = sharp
      }
    }
    guard !tiles.isEmpty else {
      // Nothing in the photo is comb-coloured.
      outcome.result.view = .notAHive
      return outcome
    }
    // Comb nobody looked at must not be reported as searched.
    var notMade: ClaudeFailure?
    var sent: [(tile: Tile, request: ClaudeRequest)] = []
    for tile in tiles {
      guard let jpeg = codec.jpeg(photo, tile.rect, nil) else {
        notMade = .unreadable("a tile could not be made")
        continue
      }
      sent.append(
        (tile, LLMRequests.locate(apiKey: key, backend: backend, tileJPEG: jpeg, tileSize: tile.rect.size)))
    }
    outcome.tiles = sent.count
    guard !sent.isEmpty else {
      outcome.result.failure = .unreadable("the tiles could not be made")
      return outcome
    }
    // Now that the tiles are known, so is the price: a search that would
    // cross a limit is not started.
    if let estimate = Budget.estimatedSearchDollars(tiles: sent.map(\.tile.rect.size), backend: backend),
      Budget.wouldCross(
        limits: settings.budget, session: ledger.sessionTotal, month: ledger.monthTotal, adding: estimate)
    {
      outcome.tiles = 0
      outcome.result.skippedForBudget = true
      return outcome
    }
    outcome.timings.tilesReady = clock() - tick
    emit(.requestsSent(sent.count))
    let deadline = Date().addingTimeInterval(Tuning.offlineQueueTime + Self.queueGrace)
    let located = await client.sendAllTraced(
      sent.map(\.request), queueUntil: deadline, onOffline: offline, onReply: spent(.locate))
    var replies: [Geometry.TileReply] = []
    var firstFailure: ClaudeFailure?
    for (index, trace) in located.enumerated() {
      var usage = TokenUsage.zero
      var servedBy: String?
      var failed: ClaudeFailure?
      switch trace.result {
      case .failure(let failure):
        failed = failure
      case .success(let reply):
        do {
          let parsed = try LLMRequests.parseLocate(
            backend: backend, status: reply.status, body: reply.body, tileSize: sent[index].tile.rect.size,
            retryAfter: reply.retryAfter)
          replies.append(Geometry.TileReply(tile: sent[index].tile, result: parsed.result))
          outcome.result.droppedCandidates += parsed.droppedCandidates
          usage = parsed.usage
          servedBy = parsed.servedBy
        } catch {
          failed = Self.failure(from: error)
          usage = LLMRequests.usage(fromReply: reply.body, backend: backend)
        }
        outcome.result.usage = outcome.result.usage + usage
      }
      firstFailure = firstFailure ?? failed
      outcome.timings.requests.append(
        Self.timing(
          trace, pass: .locate, tile: index + 1, tick: tick, usage: usage, servedBy: servedBy, failure: failed))
    }
    outcome.timings.pass1Done = clock() - tick
    // With a tile unanswered, "no queen seen" would be claimed for comb nobody
    // looked at, so a missing tile is recorded as a failure even when the
    // others answered. Candidates from the tiles that did answer are kept.
    // A dot check that got no usable answer counts the same way.
    outcome.result.failure = firstFailure ?? notMade ?? dotFailure
    guard !replies.isEmpty else { return outcome }
    outcome.result.view = Geometry.combinedView(replies.map(\.result))
    outcome.result.comb = Geometry.combinedComb(replies.map(\.result))
    if outcome.result.view == .beesOnComb {
      outcome.result.unclearTiles = replies.filter { $0.result.view == .tooBlurry || $0.result.view == .tooFar }.count
    }
    var candidates = Geometry.mergedCandidates(from: replies, photoSize: photo.size)

    // Pass 2, verify: the strongest few candidates above "low", all at once.
    // Each crop is centred on its candidate, padded with grey where it runs
    // off the photo, because the prompt asks about "the bee at the centre".
    let chosen = Geometry.indicesToVerify(in: candidates)
    var verifying: [(index: Int, request: ClaudeRequest)] = []
    for index in chosen {
      let crops = Geometry.verifyCrops(for: candidates[index].box, in: photo.size)
      guard let closeCrop = photo.paddedCrop(crops.close),
        let close = codec.jpeg(closeCrop, closeCrop.bounds, crops.closeSentSize),
        let contextCrop = photo.paddedCrop(crops.context),
        let context = codec.jpeg(contextCrop, contextCrop.bounds, nil)
      else {
        outcome.result.verifyFailure = .unreadable("a close crop could not be made")
        continue
      }
      verifying.append(
        (index, LLMRequests.verify(apiKey: key, backend: backend, closeCropJPEG: close, contextCropJPEG: context)))
    }
    if !verifying.isEmpty {
      emit(.status("Checking \(verifying.count) candidate\(verifying.count == 1 ? "" : "s")"))
      emit(.requestsSent(verifying.count))
      let verified = await client.sendAllTraced(
        verifying.map(\.request), queueUntil: deadline, onOffline: offline, onReply: spent(.verify))
      for (position, trace) in verified.enumerated() {
        var usage = TokenUsage.zero
        var servedBy: String?
        var failed: ClaudeFailure?
        // A failed check leaves `verify` nil, which Evidence reads as "not
        // checked", and why is kept so the wearer hears the real reason.
        switch trace.result {
        case .failure(let failure):
          failed = failure
        case .success(let reply):
          do {
            let parsed = try LLMRequests.parseVerify(
              backend: backend, status: reply.status, body: reply.body, retryAfter: reply.retryAfter)
            candidates[verifying[position].index].verify = parsed.result
            usage = parsed.usage
            servedBy = parsed.servedBy
          } catch {
            failed = Self.failure(from: error)
            usage = LLMRequests.usage(fromReply: reply.body, backend: backend)
          }
          outcome.result.usage = outcome.result.usage + usage
        }
        outcome.result.verifyFailure = outcome.result.verifyFailure ?? failed
        outcome.timings.requests.append(
          Self.timing(
            trace, pass: .verify, tile: nil, tick: tick, usage: usage, servedBy: servedBy, failure: failed))
      }
      outcome.timings.pass2Done = clock() - tick
    }
    outcome.result.candidates = candidates
    return outcome
  }

  /// The dot to ask Claude about: the best one in the photo, or failing that
  /// the one the stream showed, moved to the photo's coordinates.
  private func dotToConfirm(in photo: PixelImage, source: PhotoSource, streamDot: DotCandidate?) -> DotCandidate? {
    let colour = settings.markColour
    // A stream frame standing in for the photo has stream-sized dots.
    let finder = source == .streamFrame ? DotFinder.stream(colour: colour) : DotFinder.photo(colour: colour)
    if let inPhoto = finder.find(in: photo).first { return inPhoto }

    guard let streamDot, streamDot.imageSize.width > 0, streamDot.imageSize.height > 0 else { return nil }
    // Assumes the photo and the stream show the same field of view, which
    // phase 0 has yet to confirm. The crop sent to Claude is many times the
    // dot's size, which absorbs a small mismatch and the bee walking.
    let sx = Double(photo.width) / Double(streamDot.imageSize.width)
    let sy = Double(photo.height) / Double(streamDot.imageSize.height)
    return DotCandidate(
      x: streamDot.x * sx, y: streamDot.y * sy, diameter: streamDot.diameter * max(sx, sy),
      colour: streamDot.colour, score: streamDot.score, imageSize: photo.size)
  }

  // MARK: Small rules

  private static func failure(from error: Error) -> ClaudeFailure {
    (error as? ClaudeFailure) ?? .unreadable(String(describing: error))
  }

  /// One request's line in the scan's timings.
  private static func timing(
    _ trace: SendTrace, pass: ScanPass, tile: Int?, tick: TimeInterval, usage: TokenUsage, servedBy: String?,
    failure: ClaudeFailure?
  ) -> RequestTiming {
    var status: Int?
    var requestID: String?
    if case .success(let reply) = trace.result {
      status = reply.status
      requestID = reply.requestID
    }
    return RequestTiming(
      pass: pass, tile: tile, sent: trace.started - tick, finished: trace.finished - tick, status: status,
      tries: trace.tries, inputTokens: usage.inputTokens, outputTokens: usage.outputTokens, servedBy: servedBy,
      failure: failure.map(Self.word(for:)), requestID: requestID)
  }

  /// A failure in a word or two, for the timings table.
  private static func word(for failure: ClaudeFailure) -> String {
    switch failure {
    case .badKey: return "bad key"
    case .rateLimited: return "rate limited"
    case .http(402, _): return "no credit"
    case .http(let status, _): return "HTTP \(status)"
    case .refused: return "refused"
    case .truncated: return "cut short"
    case .unreadable: return "unreadable"
    case .noConnection: return "no connection"
    case .timedOut: return "timed out"
    }
  }
}
