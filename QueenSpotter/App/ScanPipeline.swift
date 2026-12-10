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
}

enum PipelineEvent: Sendable {
  /// One stream frame was analysed.
  case frame(gate: GateState, dots: [DotCandidate], preview: PixelImage?)
  /// A line for the main screen.
  case status(String)
  /// Speak. `urgent` sentences (verdicts) cut in ahead of anything queued.
  case say(String, urgent: Bool)
  /// Play the capture tick.
  case tick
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

  private static func stem(for record: ScanRecord) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyyMMdd-HHmmss"
    return "\(formatter.string(from: record.date))-\(record.id.uuidString.prefix(8))"
  }

  /// Writes the photo, returning its file name, or nil if it could not be written.
  static func savePhoto(_ data: Data, for record: ScanRecord) -> String? {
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
  static func save(_ record: ScanRecord, photo: Data?) -> ScanRecord {
    var record = record
    if let photo {
      record.photoFile = savePhoto(photo, for: record)
    }
    saveRecord(record)
    return record
  }

  /// Writes (or rewrites, after the wearer marks it) the record's JSON file.
  static func saveRecord(_ record: ScanRecord) {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    encoder.dateEncodingStrategy = .iso8601
    guard let data = try? encoder.encode(record) else { return }
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try? data.write(to: folder.appendingPathComponent("\(stem(for: record)).json"), options: .atomic)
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
  /// Seconds on the clock every `ScanResult.time` and scheduler call uses.
  private let clock: @Sendable () -> TimeInterval

  private var settings = ScanSettings()
  private var wantsPreview = true

  private var scheduler = ScanScheduler()
  /// The stream is running. Set by `streamStarted`, cleared by `streamStopped`;
  /// a frame that arrives outside the two is ignored.
  private var streaming = false
  /// The frame analysed before this one, for SceneGate's steadiness test.
  private var previousFrame: PixelImage?
  private var tracker = DotTracker()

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

  /// How long past the scheduler's own queue time the transport keeps a
  /// request, so that it is the scheduler that drops a scan with no signal.
  private static let queueGrace: TimeInterval = 15

  init(
    codec: ImageCodec,
    client: ClaudeClient = ClaudeClient(),
    save: @escaping @Sendable (ScanRecord, Data?) -> ScanRecord = { ScanStore.save($0, photo: $1) },
    clock: @escaping @Sendable () -> TimeInterval = { Date().timeIntervalSinceReferenceDate },
    capture: @escaping @Sendable () async -> CapturedPhoto?,
    emit: @escaping @Sendable (PipelineEvent) -> Void
  ) {
    self.codec = codec
    self.client = client
    self.save = save
    self.clock = clock
    self.capture = capture
    self.emit = emit
  }

  // MARK: Settings and lifecycle

  func apply(_ settings: ScanSettings) {
    if settings.markColour != self.settings.markColour || settings.queenMarked != self.settings.queenMarked {
      tracker.reset()
      streamDot = nil
    }
    self.settings = settings
    scheduler.automaticCapture = settings.automaticCapture
  }

  func setWantsPreview(_ wantsPreview: Bool) {
    self.wantsPreview = wantsPreview
  }

  /// The stream began (or began again).
  func streamStarted() {
    streaming = true
    previousFrame = nil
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
    previousFrame = nil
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
    let state = SceneGate.evaluate(current: frame, previous: previousFrame)
    previousFrame = frame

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
    feed(.manualTrigger)
  }

  private func feed(_ event: ScanScheduler.Event) {
    for action in scheduler.handle(event, at: clock()) {
      switch action {
      case .speakCoaching(let reason):
        emit(.say(Phrases.coaching(for: reason), urgent: false))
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
          emit(.say(Phrases.sentence(for: assessment), urgent: true))
        } else {
          emit(.say(Phrases.sentence(for: verdict), urgent: true))
        }
      case .goQuiet:
        break
      case .dropQueuedScan:
        abandonScan()
        emit(.say(Phrases.status(.scanDropped), urgent: true))
        emit(.status(Phrases.status(.scanDropped)))
      case .suggestStopStreaming:
        emit(.say(Phrases.status(.streamStopped), urgent: true))
        emit(.idleTimeout)
      }
    }
  }

  /// The scheduler asked for a photo.
  private func startScan() {
    // The scheduler only asks while it is watching or quiet, so no scan of
    // its own is running. A library scan may be; it has its own state and is
    // not touched here.
    scanNumber += 1
    let number = scanNumber
    scanning = true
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
    let scene = self.scene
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
    let captureSeconds = Date().timeIntervalSince(started)
    guard number == scanNumber else { return }

    guard let photo else {
      scanning = false
      feed(.captureFailed)
      emit(.say(Phrases.status(.noPhoto), urgent: true))
      emit(.status(Phrases.status(.noPhoto)))
      emitScanning()
      return
    }
    feed(.captureFinished)

    let outcome = await analysePhoto(photo, source: source, streamDot: hint, scan: number)
    guard number == scanNumber else { return }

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
    pendingAssessment = assessment
    feed(.analysisFinished(assessment.verdict))
    pendingAssessment = nil
    // The scheduler is now quiet until the gate closes. Ask it to look again
    // for "possible queen", and also when the scene already changed under
    // this scan: the gate closing that would end the quiet spell has been and
    // gone, and the new side has not been photographed.
    if assessment.rescan || !sameScene { feed(.rescanRequested) }
    record(
      outcome, assessment: assessment, photoData: photoData, source: source,
      started: started, captureSeconds: captureSeconds)
    emitScanning()
  }

  // MARK: A scan of a library photo

  /// Runs a saved picture through the same analysis as a glasses photo. It
  /// goes round the scheduler and does not touch the current frame side's
  /// history, and nothing the glasses do (a scan of their own, the stream
  /// stopping) discards it. The spec's limits on scans apply to it here.
  func scanLibraryPhoto(_ data: Data) async {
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
    libraryStarts.append(now)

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
    let outcome = await analysePhoto(photo, source: .library, streamDot: nil, scan: nil)
    progress.cancel()

    let assessment = Evidence.assess([outcome.result])
    libraryScanning = false
    emit(.say(Phrases.sentence(for: assessment), urgent: true))
    record(
      outcome, assessment: assessment, photoData: data, source: .library,
      started: started, captureSeconds: 0)
    emitScanning()
  }

  /// Saves the scan and tells the screens.
  private func record(
    _ outcome: Outcome, assessment: Assessment, photoData: Data?, source: PhotoSource,
    started: Date, captureSeconds: TimeInterval
  ) {
    let spoken = Phrases.sentence(for: assessment)
    let record = save(
      ScanRecord(
        date: started, source: source, captureSeconds: captureSeconds,
        totalSeconds: Date().timeIntervalSince(started), photoFile: nil, tiles: outcome.tiles,
        result: outcome.result, assessment: assessment, spoken: spoken,
        model: outcome.backend.modelID, costDollars: outcome.backend.dollars(for: outcome.result.usage),
        mark: nil),
      photoData)
    emit(.scanFinished(record))
    emit(.status(spoken))
  }

  // MARK: Analysing one photo

  private struct Outcome {
    var result: ScanResult
    var tiles = 0
    var backend: LLMBackend
  }

  /// The dot check, then (unless a dot was confirmed) pass 1 and pass 2.
  /// Never throws: whatever went wrong is recorded in `ScanResult.failure`.
  ///
  /// - Parameter scan: the glasses scan this belongs to, so the scheduler can
  ///   be told about a lost connection; nil for a library photo.
  private func analysePhoto(
    _ original: PixelImage, source: PhotoSource, streamDot: DotCandidate?, scan: Int?
  ) async -> Outcome {
    var outcome = await search(original, source: source, streamDot: streamDot, scan: scan)
    outcome.result.finishedTime = clock()
    return outcome
  }

  private func search(
    _ original: PixelImage, source: PhotoSource, streamDot: DotCandidate?, scan: Int?
  ) async -> Outcome {
    let settings = self.settings
    let backend = settings.backend
    let key = settings.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)

    // A picture much larger than the glasses' own photo (a library picture
    // from a phone camera, say) would make dozens of tiles. It is shrunk by a
    // whole factor until it fits `Tuning.maxTiles`; boxes and positions are
    // then in the shrunk picture, whose size the result records.
    let factor = Tiler.shrinkFactor(for: original.size)
    let photo = factor > 1 ? original.downscaledBox(by: factor) : original

    var outcome = Outcome(
      result: ScanResult(time: clock(), photoSize: photo.size, dotOnly: source == .streamFrame), backend: backend)

    let emit = self.emit
    let offline: @Sendable () -> Void
    if let scan {
      offline = { [weak self] in Task { await self?.networkFailed(scan) } }
    } else {
      offline = { emit(.say(Phrases.status(.noSignal), urgent: true)) }
    }
    // Every reply is priced as it arrives, so a scan that is abandoned or
    // dropped later still shows in the session total.
    let spent: @Sendable (ClaudeHTTPReply) -> Void = { reply in
      let dollars = backend.dollars(for: LLMRequests.usage(fromReply: reply.body, backend: backend))
      if dollars > 0 { emit(.spent(dollars)) }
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
        do {
          // No queue for this one: with no signal the dot is announced
          // straight away as a possible marked queen, unconfirmed.
          let reply = try await client.send(request, queueUntil: Date(), onOffline: offline, onReply: spent)
          do {
            let parsed = try LLMRequests.parseVerify(
              backend: backend, status: reply.status, body: reply.body, retryAfter: reply.retryAfter)
            confirmation.result = parsed.result
            outcome.result.usage = outcome.result.usage + parsed.usage
          } catch {
            dotFailure = Self.failure(from: error)
            outcome.result.usage = outcome.result.usage + LLMRequests.usage(fromReply: reply.body, backend: backend)
          }
        } catch {
          dotFailure = Self.failure(from: error)
        }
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

    // Pass 1, locate: one request per tile, all at once. Tiles that are
    // mostly not comb are dropped; the colour test samples a grid, so it is
    // cheap even on a full-size tile.
    emit(.status("Searching the photo"))
    let tiles = Tiler.tiles(for: photo.size) { rect in SceneGate.combFraction(of: photo, in: rect) }
    guard !tiles.isEmpty else {
      // Nothing in the photo is comb-coloured.
      outcome.result.view = .notAHive
      return outcome
    }
    var sent: [(tile: Tile, request: ClaudeRequest)] = []
    for tile in tiles {
      guard let jpeg = codec.jpeg(photo, tile.rect, nil) else { continue }
      sent.append(
        (tile, LLMRequests.locate(apiKey: key, backend: backend, tileJPEG: jpeg, tileSize: tile.rect.size)))
    }
    outcome.tiles = sent.count
    guard !sent.isEmpty else {
      outcome.result.failure = .unreadable("the tiles could not be made")
      return outcome
    }
    emit(.requestsSent(sent.count))
    let deadline = Date().addingTimeInterval(Tuning.offlineQueueTime + Self.queueGrace)
    let located = await client.sendAll(
      sent.map(\.request), queueUntil: deadline, onOffline: offline, onReply: spent)
    var replies: [Geometry.TileReply] = []
    var firstFailure: ClaudeFailure?
    for (index, outcomeOfSend) in located.enumerated() {
      switch outcomeOfSend {
      case .failure(let failure):
        firstFailure = firstFailure ?? failure
      case .success(let reply):
        do {
          let parsed = try LLMRequests.parseLocate(
            backend: backend, status: reply.status, body: reply.body, tileSize: sent[index].tile.rect.size,
            retryAfter: reply.retryAfter)
          replies.append(Geometry.TileReply(tile: sent[index].tile, result: parsed.result))
          outcome.result.usage = outcome.result.usage + parsed.usage
        } catch {
          firstFailure = firstFailure ?? Self.failure(from: error)
          outcome.result.usage = outcome.result.usage + LLMRequests.usage(fromReply: reply.body, backend: backend)
        }
      }
    }
    // With a tile unanswered, "no queen seen" would be claimed for comb nobody
    // looked at, so a missing tile is recorded as a failure even when the
    // others answered. Candidates from the tiles that did answer are kept.
    // A dot check that got no usable answer counts the same way.
    outcome.result.failure = firstFailure ?? dotFailure
    guard !replies.isEmpty else { return outcome }
    outcome.result.view = Geometry.combinedView(replies.map(\.result))
    outcome.result.comb = Geometry.combinedComb(replies.map(\.result))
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
      else { continue }
      verifying.append(
        (index, LLMRequests.verify(apiKey: key, backend: backend, closeCropJPEG: close, contextCropJPEG: context)))
    }
    if !verifying.isEmpty {
      emit(.status("Checking \(verifying.count) candidate\(verifying.count == 1 ? "" : "s")"))
      emit(.requestsSent(verifying.count))
      let verified = await client.sendAll(
        verifying.map(\.request), queueUntil: deadline, onOffline: offline, onReply: spent)
      for (position, outcomeOfSend) in verified.enumerated() {
        // A failed check leaves `verify` nil, which Evidence reads as "not checked".
        guard case .success(let reply) = outcomeOfSend else { continue }
        if let parsed = try? LLMRequests.parseVerify(
          backend: backend, status: reply.status, body: reply.body, retryAfter: reply.retryAfter)
        {
          candidates[verifying[position].index].verify = parsed.result
          outcome.result.usage = outcome.result.usage + parsed.usage
        } else {
          outcome.result.usage = outcome.result.usage + LLMRequests.usage(fromReply: reply.body, backend: backend)
        }
      }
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
}
