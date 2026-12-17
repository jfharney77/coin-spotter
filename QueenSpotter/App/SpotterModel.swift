import AVFoundation
import MWDATCamera
import MWDATCore
import MWDATMockDevice
import Observation
import QueenCore
import SwiftUI
import UIKit

/// Which photo path a scan uses. "Automatic" is the spec's fallback order; the
/// others pin one path, for measuring each of them in phase 0.
enum PhotoPathChoice: String, CaseIterable, Identifiable {
  case automatic, fullPhoto, streamPhoto, streamFrame

  var id: String { rawValue }

  var label: String {
    switch self {
    case .automatic: return "Automatic"
    case .fullPhoto: return "Full photo only"
    case .streamPhoto: return "Stream photo only"
    case .streamFrame: return "Stream frame only"
    }
  }
}

/// How fast the app speaks.
enum SpeechSpeed: String, CaseIterable, Identifiable {
  case slow, normal, fast

  var id: String { rawValue }
  var label: String { rawValue.capitalized }
  /// In `AVSpeechUtterance`'s units, where 0.5 is the system's normal speed.
  var rate: Float {
    switch self {
    case .slow: return 0.42
    case .normal: return AVSpeechUtteranceDefaultSpeechRate
    case .fast: return 0.56
    }
  }
}

/// Lets one stream frame at a time into the pipeline and enforces the analysis
/// interval, so a slow frame is dropped instead of queued.
final class FrameGate: @unchecked Sendable {
  private let lock = NSLock()
  private var busy = false
  private var lastEntry = Date.distantPast

  func tryEnter() -> Bool {
    lock.lock()
    defer { lock.unlock() }
    let now = Date()
    guard !busy else { return false }
    // A hot phone does this work half as often, before iOS slows everything.
    // Low Power Mode asks for the same.
    let phone = ProcessInfo.processInfo
    let spare = phone.thermalState == .serious || phone.thermalState == .critical || phone.isLowPowerModeEnabled
    let interval =
      spare ? Tuning.hotAnalysisInterval : Tuning.analysisInterval
    guard now.timeIntervalSince(lastEntry) >= interval else { return false }
    busy = true
    lastEntry = now
    return true
  }

  func leave() {
    lock.lock()
    busy = false
    lock.unlock()
  }
}

/// Owns the glasses connection, the camera stream, photo capture and the scan
/// pipeline, and exposes what the screens show.
///
/// Everything here runs on the main actor. The SDK's publishers call back on
/// their own threads; each callback copies out what it needs and hops to the
/// main actor, except the video frame callback, which decodes and converts the
/// frame where it is and hands the pipeline a plain `PixelImage`.
@Observable
@MainActor
final class SpotterModel {
  // MARK: Glasses

  var registrationState: RegistrationState
  var hasActiveDevice = false
  var sessionState: DeviceSessionState = .idle
  var streamState: StreamState = .stopped
  var askBeforeCameraPermission = false

  // MARK: Scanning

  var preview: UIImage?
  var gate: GateState?
  var dots: [DotCandidate] = []
  var activity = "Not running"
  var isScanning = false
  /// Every scan of the session, newest first.
  var history: [ScanRecord] = []
  /// Scans saved before the app was opened this time, newest first.
  var earlier: [ScanRecord] = []
  /// Saved scans whose record could not be read.
  var unreadableScans = 0
  /// What the saved scans take up on the phone.
  var savedBytes = 0
  /// When the running scan began, for the seconds shown beside it.
  var scanStartedAt: Date?
  /// Photos on the phone with no record beside them.
  var strayPhotos: [URL] = []
  /// How often the gate was open this session, and what held it up most.
  var gateSummary: String?
  /// Where sound goes now, by name.
  var audioOutput = Announcer.outputName
  var framesAnalyzed = 0
  var claudeRequests = 0
  /// Dollars spent on Claude this session.
  var sessionCost = 0.0
  /// Dollars spent this calendar month, across sessions, from the ledger file.
  var monthCost = 0.0
  /// Dollars per day, newest first.
  var dayCosts: [DayCost] = []
  /// Dollars per calendar month, newest first.
  var monthCosts: [DayCost] = []
  /// This month's dollars for each provider and model, most first.
  var modelCosts: [ModelCost] = []
  /// What the month comes to at this rate, and when its count starts again.
  var projectedMonth: Double?
  var nextMonth: Date?
  /// This session's dollars for each kind of request.
  var passCosts: [ScanPass: Double] = [:]
  /// What one full search is expected to cost, and how many more fit the limits.
  var searchCost = 0.0
  var searchesLeft: Int?

  struct DayCost: Identifiable {
    var day: Date
    var dollars: Double
    var id: Date { day }
  }

  struct ModelCost: Identifiable {
    var name: String
    var dollars: Double
    var id: String { name }
  }

  // MARK: Settings

  /// Which service photos are sent to.
  var provider: LLMProvider {
    didSet { UserDefaults.standard.set(provider.rawValue, forKey: "llmProvider"); keyCheck = nil; applySettings() }
  }
  /// The Anthropic API key.
  var apiKey: String { didSet { keyTyped() } }
  var openRouterKey: String { didSet { keyTyped() } }
  /// What the last test of the key found.
  var keyCheck: KeyCheck?
  var checkingKey = false
  /// The OpenRouter model id, such as "anthropic/claude-opus-5.5".
  var openRouterModel: String {
    didSet { UserDefaults.standard.set(openRouterModel, forKey: "openRouterModel"); keyCheck = nil; applySettings() }
  }
  /// The key for the chosen provider.
  var activeKey: String { KeyText.clean(provider == .openRouter ? openRouterKey : apiKey) }
  /// What looks wrong with the key or the model before anything is sent.
  var keyProblem: String? {
    KeyText.problem(with: activeKey, for: provider)
      ?? (provider == .openRouter ? KeyText.problem(withModel: openRouterModel) : nil)
  }
  var claudeModel: ClaudeModel {
    didSet { UserDefaults.standard.set(claudeModel.rawValue, forKey: "claudeModel"); keyCheck = nil; applySettings() }
  }
  var queenMarked: Bool {
    didSet { UserDefaults.standard.set(queenMarked, forKey: "queenMarked"); applySettings() }
  }
  var markColour: MarkColour {
    didSet { UserDefaults.standard.set(markColour.rawValue, forKey: "markColour"); applySettings() }
  }
  var automaticCapture: Bool {
    didSet { UserDefaults.standard.set(automaticCapture, forKey: "automaticCapture"); applySettings() }
  }
  var photoPath: PhotoPathChoice {
    didSet { UserDefaults.standard.set(photoPath.rawValue, forKey: "photoPath") }
  }
  /// Judge each photo on the phone and retake a blurred one before sending it.
  var checkPhotoQuality: Bool {
    didSet { UserDefaults.standard.set(checkPhotoQuality, forKey: "checkPhotoQuality"); applySettings() }
  }
  /// Say why no photo is being taken ("Move closer").
  var speakHints: Bool { didSet { UserDefaults.standard.set(speakHints, forKey: "speakHints") } }
  /// Play the soft sound while a search is running.
  var workingSound: Bool { didSet { UserDefaults.standard.set(workingSound, forKey: "workingSound") } }
  /// Verdicts in as few words as say them.
  var briefSpeech: Bool { didSet { UserDefaults.standard.set(briefSpeech, forKey: "briefSpeech"); applySettings() } }
  /// The hive being inspected, kept on each scan.
  var hive: String { didSet { UserDefaults.standard.set(hive, forKey: "hive"); applySettings() } }
  var speechSpeed: SpeechSpeed {
    didSet {
      UserDefaults.standard.set(speechSpeed.rawValue, forKey: "speechSpeed")
      announcer.rate = speechSpeed.rate
    }
  }
  /// How long saved scans are kept. Acted on when the app next opens and not
  /// at once, so a slip of the finger in Settings can be put right.
  var retention: ScanRetention {
    didSet { UserDefaults.standard.set(retention.rawValue, forKey: "scanRetention") }
  }
  /// Spending limits in dollars; zero means no limit.
  var sessionBudget: Double {
    didSet { UserDefaults.standard.set(sessionBudget, forKey: "sessionBudget"); applySettings() }
  }
  var monthBudget: Double {
    didSet { UserDefaults.standard.set(monthBudget, forKey: "monthBudget"); applySettings() }
  }

  /// "Full search: median 10.4 s (target 12)." for this session's scans.
  var timingLines: [String] {
    let seconds = ScanRecord.verdictSeconds(history)
    return [
      Timings.line("Full search", seconds: seconds.fullSearch, target: Tuning.fullSearchTarget),
      Timings.line("Marked queen", seconds: seconds.marked, target: Tuning.fastAnswerTarget),
    ].compactMap { $0 }
  }
  var testModeOn = false

  // MARK: Errors

  var errorMessage = ""
  var showError = false

  var isRegistered: Bool { registrationState == .registered }
  var isRunning: Bool {
    switch sessionState {
    case .starting, .started, .paused, .stopping: return true
    case .idle, .stopped: return false
    }
  }
  var needsApiKey: Bool { activeKey.isEmpty }
  /// Every scan on the phone, newest first.
  var allScans: [ScanRecord] { history + earlier }
  var lastRecord: ScanRecord? { history.first }
  var isStreaming: Bool { streamState == .streaming }

  /// The app's one model, for Siri and Shortcuts, which start outside any view.
  static weak var current: SpotterModel?

  @ObservationIgnored private let wearables: WearablesInterface
  @ObservationIgnored private let deviceSelector: AutoDeviceSelector
  @ObservationIgnored private var deviceSession: DeviceSession?
  @ObservationIgnored private var camera: MWDATCamera.Camera?
  @ObservationIgnored private let sessionTokens = ListenerTokenBag()
  @ObservationIgnored private let streamTokens = ListenerTokenBag()
  @ObservationIgnored private let decoder = FrameDecoder()
  @ObservationIgnored private let frameGate = FrameGate()
  @ObservationIgnored private let announcer = Announcer()
  @ObservationIgnored private var pipeline: ScanPipeline!
  /// Every reply's cost, kept in a file so the month's total outlives the app.
  @ObservationIgnored private let ledger = SpendLedger(file: SpendLedger.defaultFile)

  // Photo capture state.
  @ObservationIgnored private var photoState: PhotoState = .stopped
  @ObservationIgnored private var capturingPhoto = false
  @ObservationIgnored private var pendingPhoto: PendingPhoto?
  @ObservationIgnored private var photoWaitID = 0
  @ObservationIgnored private var photoDeadline = Date.distantPast
  /// When a photo was last being taken, to recognise a stream stop it caused.
  @ObservationIgnored private var lastPhotoActivity = Date.distantPast
  /// Failures in a row of each path. In automatic mode a path that has failed
  /// twice running is skipped for the rest of the session, so its timeout is
  /// not paid on every scan.
  @ObservationIgnored private var fullPhotoFailures = 0
  @ObservationIgnored private var streamPhotoFailures = 0
  /// A capture on a path timed out and its photo may still be on its way.
  /// Until the time given (or until that photo or an error does arrive) the
  /// path is not used, so a late photo can never be taken for the answer to
  /// a newer scan's request.
  @ObservationIgnored private var unsettledUntil: [PhotoSource: Date] = [:]
  @ObservationIgnored private var warnedBatteryLow = false
  /// The last message sent to the pipeline about the stream. Each waits for
  /// the one before, so "started" and "stopped" reach it in the order they happened.
  @ObservationIgnored private var pipelineOrder: Task<Void, Never>?
  /// The last change to the scans folder. Each waits for the one before, so a
  /// mark cannot be written after the scan it belongs to was deleted.
  @ObservationIgnored private var diskOrder: Task<Void, Never>?
  /// Writes the keys to the Keychain once typing pauses.
  @ObservationIgnored private var keySave: Task<Void, Never>?
  /// Every gate reading of the session, for setting the thresholds. Not
  /// observed: it changes twice a second and only its summary is on screen.
  @ObservationIgnored private var gateStats = GateStats()
  /// When Start was pressed; nil when nothing is running.
  @ObservationIgnored private var sessionStartedAt: Date?
  @ObservationIgnored private var warnedPhoneBattery = false
  /// The wearer has heard that this session is watching.
  @ObservationIgnored private var saidWatching = false
  /// The session reported an error nobody has been told about aloud.
  @ObservationIgnored private var sessionProblem = false

  private struct PendingPhoto {
    let id: Int
    let source: PhotoSource
    let continuation: CheckedContinuation<Data?, Never>
  }

  /// How one photo path fared in one scan.
  private enum PathResult {
    case photo(Data)
    /// The path was asked for a photo and timed out or reported an error.
    case failed
    /// The path was not asked, or the camera went away while waiting. Says
    /// nothing about whether the path works.
    case notTried
  }

  /// Seconds to wait for `Photo` to report it has started.
  private static let photoStartTimeout: TimeInterval = 3
  /// Seconds to wait for a full photo, counted from the last transfer progress.
  private static let fullPhotoTimeout: TimeInterval = 10
  /// Seconds to wait for a stream photo.
  private static let streamPhotoTimeout: TimeInterval = 4
  private static let skipPathAfterFailures = 2
  /// A stream stop this soon after a photo is put down to the photo.
  private static let photoStreamStopWindow: TimeInterval = 2
  /// Seconds to wait for the stream to come back before a stream photo.
  private static let streamRestartTimeout: TimeInterval = 3
  /// Seconds a path is left alone after a capture on it timed out.
  private static let latePhotoWindow: TimeInterval = 20

  init(wearables: WearablesInterface) {
    self.wearables = wearables
    self.deviceSelector = AutoDeviceSelector(wearables: wearables)
    self.registrationState = wearables.registrationState
    let defaults = UserDefaults.standard
    self.provider = defaults.string(forKey: "llmProvider").flatMap(LLMProvider.init(rawValue:)) ?? .anthropic
    self.apiKey = KeyStore.load()
    self.openRouterKey = KeyStore.load(KeyStore.openRouterAccount)
    self.openRouterModel = defaults.string(forKey: "openRouterModel") ?? Tuning.openRouterDefaultModel
    self.claudeModel =
      defaults.string(forKey: "claudeModel").flatMap(ClaudeModel.init(rawValue:)) ?? Tuning.defaultModel
    self.queenMarked = defaults.object(forKey: "queenMarked") as? Bool ?? true
    self.markColour = defaults.string(forKey: "markColour").flatMap(MarkColour.init(rawValue:)) ?? .any
    self.automaticCapture = defaults.object(forKey: "automaticCapture") as? Bool ?? true
    self.photoPath =
      defaults.string(forKey: "photoPath").flatMap(PhotoPathChoice.init(rawValue:)) ?? .automatic
    self.checkPhotoQuality = defaults.object(forKey: "checkPhotoQuality") as? Bool ?? true
    self.speakHints = defaults.object(forKey: "speakHints") as? Bool ?? true
    self.workingSound = defaults.object(forKey: "workingSound") as? Bool ?? true
    self.briefSpeech = defaults.object(forKey: "briefSpeech") as? Bool ?? false
    self.hive = defaults.string(forKey: "hive") ?? ""
    self.speechSpeed = defaults.string(forKey: "speechSpeed").flatMap(SpeechSpeed.init(rawValue:)) ?? .normal
    self.retention = ScanRetention(rawValue: defaults.integer(forKey: "scanRetention")) ?? .forever
    self.sessionBudget = defaults.object(forKey: "sessionBudget") as? Double ?? Tuning.defaultSessionBudget
    self.monthBudget = defaults.object(forKey: "monthBudget") as? Double ?? Tuning.defaultMonthBudget

    let codec = ImageCodec(
      decode: { PixelBridge.pixelImage(fromEncoded: $0) },
      jpeg: { image, crop, outputSize in PixelBridge.jpeg(from: image, crop: crop, outputSize: outputSize) })
    self.pipeline = ScanPipeline(
      codec: codec,
      ledger: ledger,
      capture: { [weak self] in await self?.capturePhoto() },
      emit: { [weak self] event in
        Task { @MainActor in self?.handle(event) }
      })
    announcer.rate = speechSpeed.rate
    announcer.onOutputChange = { [weak self] name in self?.audioOutput = name }
    applySettings()
    refreshSpending()
    loadEarlierScans()
    SpotterModel.current = self

    // The phone is what the whole inspection runs on, and nobody is looking at it.
    UIDevice.current.isBatteryMonitoringEnabled = true
    _ = NotificationCenter.default.addObserver(
      forName: UIDevice.batteryLevelDidChangeNotification, object: nil, queue: .main
    ) { [weak self] _ in
      Task { @MainActor in self?.phoneBatteryChanged() }
    }

    Task { [weak self] in
      for await state in wearables.registrationStateStream() {
        self?.registrationState = state
      }
    }
    let selector = deviceSelector
    Task { [weak self] in
      for await device in selector.activeDeviceStream() {
        self?.hasActiveDevice = device != nil
      }
    }
  }

  // MARK: Registration with the Meta AI app

  func connectGlasses() {
    guard registrationState != .registering else { return }
    Task {
      do { try await wearables.startRegistration() } catch { report(error) }
    }
  }

  func disconnectGlasses() {
    stop()
    Task {
      do { try await wearables.startUnregistration() } catch { report(error) }
    }
  }

  /// Meta AI returns to the app through the queenspotter:// URL scheme.
  func handleCallback(_ url: URL) {
    guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
      components.queryItems?.contains(where: { $0.name == "metaWearablesAction" }) == true
    else { return }
    Task {
      do { _ = try await wearables.handleUrl(url) } catch { report(error) }
    }
  }

  // MARK: Start and stop

  func start() {
    guard !isRunning else { return }
    announcer.prepare()
    fullPhotoFailures = 0
    streamPhotoFailures = 0
    unsettledUntil = [:]
    warnedBatteryLow = false
    saidWatching = false
    sessionProblem = false
    warnedPhoneBattery = false
    sessionStartedAt = Date()
    gateStats = GateStats()
    gateSummary = nil
    tellPipeline { await $0.sessionStarted() }
    if needsApiKey { announcer.say(Phrases.status(.noKey)) }
    phoneBatteryChanged()
    warnIfStorageIsLow()
    do {
      let session = try wearables.createSession(deviceSelector: deviceSelector)
      deviceSession = session
      // Subscribe before start() so no state change is missed.
      session.statePublisher.listen { [weak self] state in
        Task { @MainActor in self?.sessionChanged(to: state) }
      }.store(in: sessionTokens)
      session.errorPublisher.listen { [weak self] error in
        Task { @MainActor in self?.sessionFailed(error) }
      }.store(in: sessionTokens)
      sessionState = .starting
      activity = "Connecting to glasses"
      try session.start()
    } catch {
      report(error)
      sessionState = .idle
      sessionStartedAt = nil
      endSession()
    }
  }

  func stop() {
    guard let session = deviceSession else { return }
    sessionState = .stopping
    session.stop()
  }

  private func sessionChanged(to state: DeviceSessionState) {
    sessionState = state
    switch state {
    case .started:
      // A camera left over with its stream stopped (the session paused while
      // a photo was being taken) would block a new one from being made.
      if camera != nil, streamState == .stopped, !capturingPhoto { endStream() }
      Task { await startCameraIfAllowed() }
    case .paused:
      activity = "Paused by the glasses"
      // A stream that stopped while a photo was being taken was left alone,
      // to be restarted after the photo. With the session paused it cannot
      // be, so the stop was real: take the camera down, and the next
      // `.started` builds a new one.
      if camera != nil, streamState == .stopped, !capturingPhoto { endStream() }
    case .stopped:
      if sessionProblem { announcer.sayNow(Phrases.status(.stoppedByProblem)) }
      if let start = sessionStartedAt, let summary = ScanRecord.spokenSummary(history.filter({ $0.date >= start })) {
        announcer.say(summary)
      }
      sessionStartedAt = nil
      endSession()
    default:
      break
    }
  }

  private func sessionFailed(_ error: DeviceSessionError) {
    switch error {
    case .thermalCritical, .thermalEmergency:
      announcer.sayNow(Phrases.status(.glassesHot))
    case .batteryCritical:
      announcer.sayNow(Phrases.status(.batteryLow))
    default:
      // The alert is on a phone nobody is looking at. If this ends the
      // session, that is said too.
      sessionProblem = true
    }
    reportText(error.localizedDescription)
  }

  /// A full phone loses the photos of an inspection that cannot be repeated.
  private func warnIfStorageIsLow() {
    let home = URL(fileURLWithPath: NSHomeDirectory())
    let values = try? home.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
    guard let free = values?.volumeAvailableCapacityForImportantUsage, free < Int64(Tuning.minFreeBytes) else { return }
    announcer.say(Phrases.status(.storageLow))
  }

  private func phoneBatteryChanged() {
    let device = UIDevice.current
    // The level is -1 when it is not known.
    guard sessionStartedAt != nil, !warnedPhoneBattery, device.batteryState == .unplugged,
      device.batteryLevel >= 0, Double(device.batteryLevel) <= Tuning.phoneBatteryLow + 0.001
    else { return }
    warnedPhoneBattery = true
    announcer.say(Phrases.status(.phoneBatteryLow))
  }

  private func endSession() {
    endStream()
    sessionTokens.clear()
    deviceSession = nil
    sessionProblem = false
    activity =
      history.isEmpty
      ? "Not running" : "Stopped. \(Phrases.sessionSummary(scans: history.count, dollars: sessionCost))"
  }

  // MARK: Camera

  private func startCameraIfAllowed() async {
    guard camera == nil else { return }
    do {
      if try await wearables.checkPermissionStatus(.camera) == .granted {
        startCamera()
      } else {
        // Asking switches to the Meta AI app, so confirm first.
        askBeforeCameraPermission = true
      }
    } catch {
      report(error)
    }
  }

  func requestCameraPermission() async {
    do {
      guard try await wearables.requestPermission(.camera) == .granted else {
        reportText("Camera access was not granted, so the frame cannot be seen.")
        stop()
        return
      }
      startCamera()
    } catch {
      report(error)
    }
  }

  private func startCamera() {
    guard camera == nil, let session = deviceSession, session.state == .started else { return }
    // HEVC keeps streaming with the phone locked; the raw codec pauses in the background.
    let config = StreamConfiguration(
      videoCodec: VideoCodec.hvc1,
      resolution: StreamingResolution.high,
      frameRate: Tuning.streamFrameRate)
    do {
      guard let newCamera = try session.addCamera(config: config) else {
        reportText("The glasses camera could not be started. Try again.")
        return
      }
      camera = newCamera
      listen(to: newCamera)
      streamState = .starting
      newCamera.stream.start()
    } catch {
      report(error)
    }
  }

  private func listen(to camera: MWDATCamera.Camera) {
    let stream = camera.stream
    stream.statePublisher.listen { [weak self] state in
      Task { @MainActor in self?.streamChanged(to: state) }
    }.store(in: streamTokens)

    stream.errorPublisher.listen { [weak self] error in
      Task { @MainActor in self?.streamFailed(error) }
    }.store(in: streamTokens)

    // The simple photo path answers on the stream's own photo publisher.
    stream.photoDataPublisher.listen { [weak self] photo in
      let data = photo.data
      Task { @MainActor in self?.photoArrived(.streamPhoto, data) }
    }.store(in: streamTokens)

    // The controlled photo path has its own state, data, error and progress publishers.
    let photo = camera.photo
    photo.statePublisher.listen { [weak self] state in
      Task { @MainActor in self?.photoState = state }
    }.store(in: streamTokens)
    photo.photoDataPublisher.listen { [weak self] capture in
      let data = capture.imageData
      Task { @MainActor in self?.photoArrived(.fullPhoto, data) }
    }.store(in: streamTokens)
    photo.errorPublisher.listen { [weak self] error in
      let text = error.localizedDescription
      Task { @MainActor in self?.fullPhotoFailed(text) }
    }.store(in: streamTokens)
    photo.transferProgressPublisher.listen { [weak self] progress in
      let fraction = progress.fraction
      Task { @MainActor in self?.photoProgressed(fraction) }
    }.store(in: streamTokens)

    // Runs off the main thread. Every frame is decoded (HEVC frames depend on
    // the ones before); the gate then decides which decoded frames are
    // analysed, and only those are copied into a PixelImage.
    let decoder = self.decoder
    let frameGate = self.frameGate
    let pipeline = self.pipeline!
    stream.videoFramePublisher.listen { frame in
      guard let pixelBuffer = decoder.decode(frame.sampleBuffer), frameGate.tryEnter() else { return }
      guard let image = PixelBridge.pixelImage(from: pixelBuffer) else {
        frameGate.leave()
        return
      }
      Task {
        await pipeline.analyze(image)
        frameGate.leave()
      }
    }.store(in: streamTokens)
  }

  private func streamChanged(to state: StreamState) {
    streamState = state
    switch state {
    case .streaming:
      activity = "Watching"
      // Once a session: the wearer has put the phone away and has no other
      // way to know that the camera came on.
      if !saidWatching {
        saidWatching = true
        announcer.say(Phrases.status(.watching))
      }
      tellPipeline { await $0.streamStarted() }
    case .paused:
      activity = "Paused by the glasses"
    case .stopped:
      // Taking a full photo may stop the stream (phase 0 will tell). That is
      // not the end of the session: the stream is restarted after the photo.
      // The stop can also be reported just after the photo has arrived.
      //
      // A stop the photo did not cause must still end the stream: the session
      // paused, or the glasses were folded or taken off, mid-capture. Left
      // alone, the camera would stay in place with its stream stopped and
      // nothing would ever start it again.
      if capturingPhoto {
        // `capturePhoto` restarts the stream when it is done, and ends it
        // properly if it cannot be restarted.
        break
      } else if Date().timeIntervalSince(lastPhotoActivity) < Self.photoStreamStopWindow {
        if !restoreStreamAfterPhoto() { endStream() }
      } else {
        endStream()
      }
    default:
      break
    }
  }

  private func streamFailed(_ error: StreamError) {
    switch error {
    case .photoCaptureFailed:
      // The simple photo path failed; the scan moves on to the next path.
      photoArrived(.streamPhoto, nil)
    case .thermalHot:
      announcer.sayNow(Phrases.status(.glassesHot))
      activity = Phrases.status(.glassesHot)
      stop()
    case .batteryLow:
      if !warnedBatteryLow {
        warnedBatteryLow = true
        announcer.say(Phrases.status(.batteryLow))
      }
    default:
      reportText(error.localizedDescription)
    }
  }

  private func endStream() {
    // A scan waiting for a photo gets its answer now: there will be none.
    if let pending = pendingPhoto {
      pendingPhoto = nil
      pending.continuation.resume(returning: nil)
    }
    streamTokens.clear()
    camera?.stop()
    camera = nil
    streamState = .stopped
    photoState = .stopped
    // The listeners are gone, so nothing late can arrive from this camera.
    unsettledUntil = [:]
    preview = nil
    gate = nil
    dots = []
    isScanning = false
    scanStartedAt = nil
    tellPipeline { await $0.streamStopped() }
  }

  /// Sends the pipeline a message about the stream, after any sent before it.
  /// Separate unordered tasks could deliver "stopped" ahead of the "started"
  /// that came first and leave the pipeline believing the stream is running.
  private func tellPipeline(_ message: @escaping @Sendable (ScanPipeline) async -> Void) {
    let previous = pipelineOrder
    let pipeline = self.pipeline!
    pipelineOrder = Task {
      await previous?.value
      await message(pipeline)
    }
  }

  // MARK: Photo capture

  /// Asks the glasses for a still photo, trying the paths in the spec's order:
  /// `Camera.photo` at full resolution, then `Stream.capturePhoto`. Returns
  /// nil when both fail (or the chosen path is "stream frame only"); the
  /// pipeline then falls back to its sharpest recent stream frame.
  func capturePhoto() async -> CapturedPhoto? {
    guard let camera, !capturingPhoto else { return nil }
    capturingPhoto = true
    defer {
      capturingPhoto = false
      lastPhotoActivity = Date()
      // Hand the camera back to the stream if the photo stopped it. If the
      // stream is down and cannot be restarted (the session paused or ended
      // meanwhile), that stop was real and was only held back while the
      // photo was in progress: end the stream properly now.
      if self.camera != nil, !restoreStreamAfterPhoto() { endStream() }
    }
    let choice = photoPath

    // A failure is only counted when the path was really asked for a photo
    // and timed out or reported an error. A path that was skipped, or that
    // lost the camera while waiting, has not shown that it does not work.
    let tryFull =
      choice == .fullPhoto || (choice == .automatic && fullPhotoFailures < Self.skipPathAfterFailures)
    if tryFull {
      switch await captureFullPhoto(camera.photo) {
      case .photo(let data):
        fullPhotoFailures = 0
        return CapturedPhoto(data: data, source: .fullPhoto)
      case .failed:
        fullPhotoFailures += 1
      case .notTried:
        break
      }
    }

    let tryStream =
      choice == .streamPhoto || (choice == .automatic && streamPhotoFailures < Self.skipPathAfterFailures)
    if tryStream, self.camera != nil {
      switch await captureStreamPhoto(camera.stream) {
      case .photo(let data):
        streamPhotoFailures = 0
        return CapturedPhoto(data: data, source: .streamPhoto)
      case .failed:
        streamPhotoFailures += 1
      case .notTried:
        break
      }
    }
    return nil
  }

  /// The camera is there and its session is running. When it is not, a photo
  /// that did not arrive says nothing about the path it was asked on: the
  /// wait also ends empty-handed when the stream goes away, the session
  /// pauses or the glasses are taken off.
  private var cameraIsUsable: Bool {
    camera != nil && deviceSession?.state == .started
  }

  /// Whether a path is free of a timed-out capture whose photo may still arrive.
  private func isSettled(_ source: PhotoSource) -> Bool {
    guard let until = unsettledUntil[source] else { return true }
    if until > Date() { return false }
    unsettledUntil[source] = nil
    return true
  }

  /// `Camera.photo`: start it if needed, wait until it reports started, ask
  /// for a full-resolution photo and wait for the data.
  private func captureFullPhoto(_ photo: MWDATCamera.Photo) async -> PathResult {
    guard isSettled(.fullPhoto) else { return .notTried }
    if photoState != .started {
      photo.start()
      let deadline = Date().addingTimeInterval(Self.photoStartTimeout)
      while photoState != .started, Date() < deadline, camera != nil {
        try? await Task.sleep(nanoseconds: 50_000_000)
      }
      guard photoState == .started else { return cameraIsUsable ? .failed : .notTried }
    }
    let data = await awaitPhoto(.fullPhoto, timeout: Self.fullPhotoTimeout) {
      photo.capturePhoto(resolution: .full, quality: .high)
      return true
    }
    if let data { return .photo(data) }
    return cameraIsUsable ? .failed : .notTried
  }

  /// `Stream.capturePhoto`: the result arrives on the stream's photo publisher.
  private func captureStreamPhoto(_ stream: MWDATCamera.Stream) async -> PathResult {
    guard isSettled(.streamPhoto) else { return .notTried }
    // This path needs the stream running, and a full photo attempt just
    // before may have stopped it. Bring it back first; if it does not come
    // back, the path was not tried.
    if streamState == .stopped, !restoreStreamAfterPhoto() { return .notTried }
    let deadline = Date().addingTimeInterval(Self.streamRestartTimeout)
    while streamState != .streaming, Date() < deadline, camera != nil {
      try? await Task.sleep(nanoseconds: 50_000_000)
    }
    guard camera != nil, streamState == .streaming else { return .notTried }
    let data = await awaitPhoto(.streamPhoto, timeout: Self.streamPhotoTimeout) {
      stream.capturePhoto(format: .jpeg)
    }
    if let data { return .photo(data) }
    return cameraIsUsable ? .failed : .notTried
  }

  /// Runs `trigger` and waits for the photo it asks for: until the data
  /// arrives, the path reports an error, or the deadline passes.
  private func awaitPhoto(_ source: PhotoSource, timeout: TimeInterval, trigger: () -> Bool) async -> Data? {
    photoWaitID += 1
    let id = photoWaitID
    photoDeadline = Date().addingTimeInterval(timeout)
    return await withCheckedContinuation { continuation in
      pendingPhoto = PendingPhoto(id: id, source: source, continuation: continuation)
      guard trigger() else {
        // The glasses did not take the request, so nothing is on its way.
        pendingPhoto = nil
        continuation.resume(returning: nil)
        return
      }
      Task { @MainActor [weak self] in
        while let self, self.pendingPhoto?.id == id, Date() < self.photoDeadline {
          try? await Task.sleep(nanoseconds: 200_000_000)
        }
        // Still waiting when the deadline passed: give up on this path.
        self?.photoTimedOut(id)
      }
    }
  }

  /// A photo (or, with nil, an error) arrived from the glasses on this path.
  private func photoArrived(_ source: PhotoSource, _ data: Data?) {
    guard let pending = pendingPhoto, pending.source == source else {
      // Nobody is waiting on this path, so this is the late answer to a
      // capture that timed out. It is not any newer scan's photo; it only
      // means the path has nothing outstanding any more.
      unsettledUntil[source] = nil
      return
    }
    pendingPhoto = nil
    pending.continuation.resume(returning: data)
  }

  /// The wait with this id ran out of time. Its photo may still turn up, so
  /// the path is left alone for a while (see `unsettledUntil`).
  private func photoTimedOut(_ id: Int) {
    guard let pending = pendingPhoto, pending.id == id else { return }
    pendingPhoto = nil
    unsettledUntil[pending.source] = Date().addingTimeInterval(Self.latePhotoWindow)
    pending.continuation.resume(returning: nil)
  }

  private func fullPhotoFailed(_ message: String) {
    NSLog("[QueenSpotter] Full photo failed: \(message)")
    photoArrived(.fullPhoto, nil)
  }

  /// A large photo takes a while to transfer; progress keeps the wait alive.
  private func photoProgressed(_ fraction: Double) {
    guard pendingPhoto?.source == .fullPhoto else { return }
    photoDeadline = Date().addingTimeInterval(Self.fullPhotoTimeout)
    activity = "Receiving the photo, \(Int((fraction * 100).rounded())) percent"
  }

  /// If taking the photo stopped the stream, hand the camera back to it.
  ///
  /// - Returns: false when the stream is stopped and cannot be restarted
  ///   (there is no camera, or the session is not running). The caller then
  ///   ends the stream, because the stop was not the photo's doing.
  @discardableResult
  private func restoreStreamAfterPhoto() -> Bool {
    guard let camera else { return false }
    guard streamState == .stopped else { return true }
    guard deviceSession?.state == .started else { return false }
    if photoState == .started || photoState == .starting { camera.photo.stop() }
    streamState = .starting
    camera.stream.start()
    return true
  }

  // MARK: Pipeline events

  private func handle(_ event: PipelineEvent) {
    switch event {
    case .frame(let state, let found, let image):
      // A frame that was in flight when the stream ended: `endStream` has
      // already cleared the preview and the gate, and they stay cleared.
      guard camera != nil else { return }
      framesAnalyzed += 1
      gate = state
      gateStats.add(state)
      gateSummary = gateStats.summary
      dots = found
      if let image, let converted = PixelBridge.cgImage(from: image) {
        preview = UIImage(cgImage: converted)
      }
    case .status(let text):
      activity = text
    case .say(let text, let urgent):
      if urgent { announcer.sayNow(text) } else { announcer.say(text) }
    case .coach(let text):
      if speakHints { announcer.hint(text) }
    case .tick:
      announcer.tick()
    case .found:
      announcer.found()
    case .progress:
      if workingSound { announcer.progress() }
    case .scanning(let running):
      if running, !isScanning { scanStartedAt = Date() }
      if !running { scanStartedAt = nil }
      isScanning = running
    case .requestsSent(let count):
      claudeRequests += count
    case .spent:
      // Read back reply by reply, so a scan that was abandoned or dropped
      // after some replies had arrived is still in the total. The tables in
      // Settings wait for the end of the scan: they go through every reply
      // ever made.
      refreshTotals()
    case .scanFinished(let record):
      history.insert(record, at: 0)
      refreshSpending()
      measureSavedScans()
    case .idleTimeout:
      stop()
    }
  }

  /// The preview is only rendered while the app is on screen.
  func setOnScreen(_ onScreen: Bool) {
    tellPipeline { await $0.setWantsPreview(onScreen) }
    if !onScreen { saveKeys() }
  }

  /// The Scan now button: a scan whatever the gate says.
  func scanNow() {
    Task { await pipeline.requestScan() }
  }

  /// Test mode: any saved picture through the real analysis.
  func scanLibraryPhoto(_ data: Data) {
    announcer.prepare()
    Task { await pipeline.scanLibraryPhoto(data) }
  }

  func testAnnouncement() {
    announcer.prepare()
    announcer.tick()
    announcer.say(Phrases.status(.testAnnouncement))
  }

  /// The wearer's judgement of a scan, saved beside its photo for the evaluation set.
  func mark(_ id: ScanRecord.ID, as mark: ScanRecord.Mark?) {
    change(id) {
      $0.mark = mark
      if mark != .wrong { $0.wrongBecause = nil }
    }
  }

  /// What was really there, for a scan marked wrong.
  func setWrongReason(_ id: ScanRecord.ID, to reason: WrongReason?) {
    change(id) { $0.wrongBecause = reason }
  }

  /// Searches a saved photo again: one that found no signal, or to hear what
  /// another model says. It makes a scan of its own; the first is kept.
  func searchAgain(_ record: ScanRecord) {
    guard let url = ScanStore.photoURL(for: record) else { return }
    announcer.prepare()
    let pipeline = self.pipeline!
    Task {
      guard let data = await Task.detached(operation: { try? Data(contentsOf: url) }).value else {
        reportText("That photo is no longer on the phone.")
        return
      }
      await pipeline.scanLibraryPhoto(data, again: record)
    }
  }

  /// The wearer's own words about a scan.
  func setNote(_ id: ScanRecord.ID, to note: String) {
    let note = note.trimmingCharacters(in: .whitespacesAndNewlines)
    guard note != scan(id)?.note ?? "" else { return }
    change(id) { $0.note = note.isEmpty ? nil : note }
  }

  func scan(_ id: ScanRecord.ID) -> ScanRecord? {
    history.first { $0.id == id } ?? earlier.first { $0.id == id }
  }

  private func change(_ id: ScanRecord.ID, _ body: (inout ScanRecord) -> Void) {
    if let index = history.firstIndex(where: { $0.id == id }) {
      body(&history[index])
    } else if let index = earlier.firstIndex(where: { $0.id == id }) {
      body(&earlier[index])
    }
    guard let record = scan(id) else { return }
    onDisk { ScanStore.saveRecord(record) }
  }

  // MARK: Saved scans

  /// Runs work on the scans folder, after any asked for before it.
  private func onDisk(_ work: @escaping @Sendable () -> Void) {
    let previous = diskOrder
    diskOrder = Task.detached(priority: .utility) {
      await previous?.value
      work()
    }
  }

  private func loadEarlierScans() {
    Task {
      let loaded = await Task.detached(priority: .utility) { ScanStore.load() }.value
      // A scan made while the folder was being read is in `history` already.
      let current = Set(history.map(\.id))
      earlier = loaded.records.filter { !current.contains($0.id) }
      unreadableScans = loaded.unreadable
      findStrayPhotos()
      delete(retention.expired(allScans))
      measureSavedScans()
    }
  }

  /// Deletes scans, photo and record, from the phone for good.
  func delete(_ records: [ScanRecord]) {
    guard !records.isEmpty else { return }
    let ids = Set(records.map(\.id))
    history.removeAll { ids.contains($0.id) }
    earlier.removeAll { ids.contains($0.id) }
    onDisk { records.forEach { ScanStore.delete($0) } }
    measureSavedScans()
  }

  private func measureSavedScans() {
    let previous = diskOrder
    Task {
      await previous?.value
      savedBytes = await Task.detached(priority: .utility) { ScanStore.bytes() }.value
    }
  }

  private func findStrayPhotos() {
    Task {
      strayPhotos = await Task.detached(priority: .utility) { ScanStore.strayPhotos() }.value
    }
  }

  /// Deletes the photos that have no record.
  func deleteStrayPhotos() {
    let urls = strayPhotos
    strayPhotos = []
    onDisk { urls.forEach { try? FileManager.default.removeItem(at: $0) } }
    measureSavedScans()
  }

  // MARK: Keys

  private func keyTyped() {
    keyCheck = nil
    applySettings()
    // The Keychain is written when typing pauses, not at every character.
    keySave?.cancel()
    keySave = Task { [weak self] in
      try? await Task.sleep(nanoseconds: 600_000_000)
      if !Task.isCancelled { self?.saveKeys() }
    }
  }

  /// Also called when the app leaves the screen, in case typing had not paused.
  private func saveKeys() {
    guard keySave != nil else { return }
    keySave?.cancel()
    keySave = nil
    KeyStore.save(KeyText.clean(apiKey))
    KeyStore.save(KeyText.clean(openRouterKey), account: KeyStore.openRouterAccount)
  }

  /// Asks the provider whether the key works. Free.
  func testKey() {
    let key = activeKey, backend = scanSettings.backend
    checkingKey = true
    keyCheck = nil
    Task {
      let result = await ClaudeClient().check(apiKey: key, backend: backend)
      checkingKey = false
      // The key or the model may have been changed while this was out.
      if key == activeKey, backend == scanSettings.backend { keyCheck = result }
    }
  }

  // MARK: Asked for by hand

  /// Says the last answer again, for when it was drowned out.
  func repeatLastAnswer() {
    guard let spoken = lastRecord?.spoken else { return }
    announcer.prepare()
    announcer.sayNow(spoken)
  }

  func startNewSpendingSession() {
    ledger.resetSession()
    applySettings()
    refreshSpending()
  }

  /// Every setting as on a new install, apart from the keys and how long
  /// scans are kept (resetting should neither lock the app out nor delete),
  /// and the hive's name, which is not a preference.
  func resetSettings() {
    provider = .anthropic
    openRouterModel = Tuning.openRouterDefaultModel
    claudeModel = Tuning.defaultModel
    queenMarked = true
    markColour = .any
    automaticCapture = true
    photoPath = .automatic
    checkPhotoQuality = true
    speakHints = true
    workingSound = true
    briefSpeech = false
    speechSpeed = .normal
    sessionBudget = Tuning.defaultSessionBudget
    monthBudget = Tuning.defaultMonthBudget
  }

  private var scanSettings: ScanSettings {
    ScanSettings(
      apiKey: activeKey, model: claudeModel, provider: provider, openRouterModel: openRouterModel,
      queenMarked: queenMarked, markColour: markColour, automaticCapture: automaticCapture,
      checkPhotoQuality: checkPhotoQuality,
      budget: BudgetLimits(sessionDollars: max(sessionBudget, 0), monthDollars: max(monthBudget, 0)),
      hive: hive, brief: briefSpeech)
  }

  /// Hands the settings to the pipeline, after any sent before: separate
  /// tasks could arrive out of order and leave it on an older key or limit.
  private func applySettings() {
    let settings = scanSettings
    tellPipeline { await $0.apply(settings) }
    refreshSearchCost()
  }

  /// Reads the month and the days back from the ledger.
  private func refreshSpending() {
    refreshTotals()
    dayCosts = ledger.dayTotals().map { DayCost(day: $0.day, dollars: $0.dollars) }
    monthCosts = ledger.monthTotals().map { DayCost(day: $0.month, dollars: $0.dollars) }
    passCosts = ledger.sessionTotals()
    modelCosts = ledger.modelTotals().map { ModelCost(name: $0.backend, dollars: $0.dollars) }
    projectedMonth = Budget.projectedMonth(monthCost, at: Date())
    nextMonth = Budget.nextMonth(after: Date())
  }

  private func refreshTotals() {
    monthCost = ledger.monthTotal
    sessionCost = ledger.sessionTotal
    refreshSearchCost()
  }

  /// This session's gate readings as CSV, for choosing the thresholds.
  func measurementsCSV() -> String { gateStats.csv() }

  /// What a search is expected to cost is the pipeline's to say, and has to be
  /// asked after the settings it was last sent.
  private func refreshSearchCost() {
    let order = pipelineOrder, pipeline = self.pipeline!
    Task {
      await order?.value
      searchCost = await pipeline.typicalSearchDollars()
      searchesLeft = Budget.searchesLeft(
        limits: scanSettings.budget, session: sessionCost, month: monthCost, perSearch: searchCost)
    }
  }

  /// Dollars spent this session, month and day as CSV, reply by reply.
  func spendingCSV() -> String { ledger.csv() }

  // MARK: Test mode (phone camera stands in for the glasses)

  func setTestMode(_ on: Bool) async {
    let kit = MockDeviceKit.shared
    guard on else {
      stop()
      await kit.disable()
      testModeOn = false
      return
    }
    guard await AVCaptureDevice.requestAccess(for: .video) else {
      reportText("Test mode needs the phone camera. Allow it in iOS Settings.")
      return
    }
    do {
      kit.enable()
      let glasses = try kit.pairGlasses(model: .rayBanMeta)
      glasses.powerOn()
      glasses.unfold()
      glasses.don()
      glasses.services.camera.setCameraFeed(cameraFacing: .back)
      testModeOn = true
    } catch {
      await kit.disable()
      report(error)
    }
  }

  // MARK: Errors

  private func report(_ error: Error) {
    reportText(error.localizedDescription)
  }

  func reportText(_ message: String) {
    errorMessage = message
    showError = true
  }
}
