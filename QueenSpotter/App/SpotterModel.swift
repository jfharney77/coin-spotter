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
    guard !busy, now.timeIntervalSince(lastEntry) >= Tuning.analysisInterval else { return false }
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
  var framesAnalyzed = 0
  var claudeRequests = 0
  /// Dollars spent on Claude this session.
  var sessionCost = 0.0

  // MARK: Settings

  /// Which service photos are sent to.
  var provider: LLMProvider {
    didSet { UserDefaults.standard.set(provider.rawValue, forKey: "llmProvider"); applySettings() }
  }
  /// The Anthropic API key.
  var apiKey: String { didSet { KeyStore.save(apiKey); applySettings() } }
  var openRouterKey: String {
    didSet { KeyStore.save(openRouterKey, account: KeyStore.openRouterAccount); applySettings() }
  }
  /// The OpenRouter model id, such as "anthropic/claude-opus-5.5".
  var openRouterModel: String {
    didSet { UserDefaults.standard.set(openRouterModel, forKey: "openRouterModel"); applySettings() }
  }
  /// The key for the chosen provider.
  var activeKey: String { provider == .openRouter ? openRouterKey : apiKey }
  var claudeModel: ClaudeModel {
    didSet { UserDefaults.standard.set(claudeModel.rawValue, forKey: "claudeModel"); applySettings() }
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
  var needsApiKey: Bool { activeKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
  var lastRecord: ScanRecord? { history.first }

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

    let codec = ImageCodec(
      decode: { PixelBridge.pixelImage(fromEncoded: $0) },
      jpeg: { image, crop, outputSize in PixelBridge.jpeg(from: image, crop: crop, outputSize: outputSize) })
    self.pipeline = ScanPipeline(
      codec: codec,
      capture: { [weak self] in await self?.capturePhoto() },
      emit: { [weak self] event in
        Task { @MainActor in self?.handle(event) }
      })
    applySettings()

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
      break
    }
    reportText(error.localizedDescription)
  }

  private func endSession() {
    endStream()
    sessionTokens.clear()
    deviceSession = nil
    activity = "Not running"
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
      dots = found
      if let image, let converted = PixelBridge.cgImage(from: image) {
        preview = UIImage(cgImage: converted)
      }
    case .status(let text):
      activity = text
    case .say(let text, let urgent):
      if urgent { announcer.sayNow(text) } else { announcer.say(text) }
    case .tick:
      announcer.tick()
    case .progress:
      announcer.progress()
    case .scanning(let running):
      isScanning = running
    case .requestsSent(let count):
      claudeRequests += count
    case .spent(let dollars):
      // Counted reply by reply, so a scan that was abandoned or dropped
      // after some replies had arrived is still in the total.
      sessionCost += dollars
    case .scanFinished(let record):
      history.insert(record, at: 0)
    case .idleTimeout:
      stop()
    }
  }

  /// The preview is only rendered while the app is on screen.
  func setOnScreen(_ onScreen: Bool) {
    Task { await pipeline.setWantsPreview(onScreen) }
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
    guard let index = history.firstIndex(where: { $0.id == id }) else { return }
    history[index].mark = mark
    let record = history[index]
    Task.detached { ScanStore.saveRecord(record) }
  }

  private func applySettings() {
    let settings = ScanSettings(
      apiKey: activeKey, model: claudeModel, provider: provider, openRouterModel: openRouterModel,
      queenMarked: queenMarked, markColour: markColour, automaticCapture: automaticCapture)
    Task { await pipeline.apply(settings) }
  }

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

  private func reportText(_ message: String) {
    errorMessage = message
    showError = true
  }
}
