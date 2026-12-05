import AVFoundation

/// Speaks verdicts and coaching, and plays the capture tick and the soft
/// "still working" sound. While the glasses are worn they are the phone's
/// Bluetooth audio output, so everything comes out of the glasses' speakers.
///
/// The sounds are short generated tones played through `AVAudioPlayer`, not
/// system sounds, because system sounds follow the ringer switch and do not
/// reliably go to a Bluetooth output.
///
/// The phone is locked in a pocket for the whole inspection, so nobody is
/// there to notice if the audio session is lost. A phone call, Siri or an
/// alarm interrupts it and leaves it inactive; this class takes it back when
/// the interruption ends, and again before every announcement in case that
/// notice never came.
@MainActor
final class Announcer {
  private let synthesizer = AVSpeechSynthesizer()
  private var tickPlayer = Announcer.player(frequency: 1320, seconds: 0.07, volume: 0.6)
  private var progressPlayer = Announcer.player(frequency: 520, seconds: 0.14, volume: 0.2)

  /// `prepare()` has been called, so the session is this app's to keep alive.
  private var wanted = false
  /// The session was interrupted, or activating it failed, and it has not
  /// been taken back yet.
  private var needsActivation = true

  /// The announcer lives as long as the app, so its observers are never removed.
  init() {
    let center = NotificationCenter.default
    let session = AVAudioSession.sharedInstance()
    _ = center.addObserver(forName: AVAudioSession.interruptionNotification, object: session, queue: .main) {
      [weak self] note in
      // Only plain values cross into the main-actor task: true when the
      // interruption has ended, false when it has begun.
      let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
      let ended = raw == AVAudioSession.InterruptionType.ended.rawValue
      Task { @MainActor in self?.interrupted(ended: ended) }
    }
    _ = center.addObserver(
      forName: AVAudioSession.mediaServicesWereResetNotification, object: session, queue: .main
    ) { [weak self] _ in
      Task { @MainActor in self?.mediaServicesWereReset() }
    }
  }

  /// Call before streaming starts so speech keeps working with the phone locked.
  func prepare() {
    wanted = true
    activate()
  }

  /// Sets the category and makes the session active. Cheap when it already is.
  private func activate() {
    let audio = AVAudioSession.sharedInstance()
    do {
      try audio.setCategory(.playback, mode: .voicePrompt, options: [.duckOthers])
      try audio.setActive(true)
      needsActivation = false
    } catch {
      // Still interrupted (a call in progress, say). Try again at the next
      // announcement.
      needsActivation = true
    }
  }

  /// Takes the session back before a sound if it was lost.
  private func ensureActive() {
    if wanted, needsActivation { activate() }
  }

  private func interrupted(ended: Bool) {
    needsActivation = true
    // Taken back whether or not the system says playback "should resume":
    // this app only ever plays short prompts, and the next one must be heard.
    // If it cannot be taken back yet, the next announcement tries again.
    if ended { ensureActive() }
  }

  /// The audio server restarted: the session's settings and the players are gone.
  private func mediaServicesWereReset() {
    needsActivation = true
    tickPlayer = Announcer.player(frequency: 1320, seconds: 0.07, volume: 0.6)
    progressPlayer = Announcer.player(frequency: 520, seconds: 0.14, volume: 0.2)
    ensureActive()
  }

  func say(_ text: String) {
    guard !text.isEmpty else { return }
    ensureActive()
    let utterance = AVSpeechUtterance(string: text)
    utterance.rate = AVSpeechUtteranceDefaultSpeechRate
    synthesizer.speak(utterance)
  }

  /// Drops anything still waiting to be spoken, then speaks. For verdicts,
  /// which should not queue behind stale coaching.
  func sayNow(_ text: String) {
    if synthesizer.isSpeaking { synthesizer.stopSpeaking(at: .word) }
    say(text)
  }

  func stopSpeaking() {
    synthesizer.stopSpeaking(at: .immediate)
  }

  /// The short tick that marks the moment a photo is taken.
  func tick() {
    play(tickPlayer)
  }

  /// The soft sound that says a search is still running.
  func progress() {
    play(progressPlayer)
  }

  private func play(_ player: AVAudioPlayer?) {
    guard let player else { return }
    ensureActive()
    player.currentTime = 0
    if !player.play() {
      // The player refuses when the session was taken away without notice.
      needsActivation = true
      ensureActive()
      _ = player.play()
    }
  }

  // MARK: Tone generation

  private static func player(frequency: Double, seconds: Double, volume: Float) -> AVAudioPlayer? {
    guard let player = try? AVAudioPlayer(data: tone(frequency: frequency, seconds: seconds)) else { return nil }
    player.volume = volume
    player.prepareToPlay()
    return player
  }

  /// A sine tone with a short fade in and out, as a 16-bit mono WAV file in memory.
  private static func tone(frequency: Double, seconds: Double) -> Data {
    let sampleRate = 44_100
    let count = Int(Double(sampleRate) * seconds)
    let fade = max(count / 8, 1)
    var samples = Data(capacity: count * 2)
    for i in 0..<count {
      let envelope = min(1, Double(min(i, count - 1 - i)) / Double(fade))
      let value = sin(2 * Double.pi * frequency * Double(i) / Double(sampleRate)) * envelope
      let sample = Int16(max(-1, min(1, value)) * 32_000)
      samples.append(UInt8(truncatingIfNeeded: sample))
      samples.append(UInt8(truncatingIfNeeded: sample >> 8))
    }

    func le32(_ value: Int) -> [UInt8] { (0..<4).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) } }
    func le16(_ value: Int) -> [UInt8] { (0..<2).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) } }

    var wav = Data()
    wav.append(contentsOf: Array("RIFF".utf8))
    wav.append(contentsOf: le32(36 + samples.count))
    wav.append(contentsOf: Array("WAVE".utf8))
    wav.append(contentsOf: Array("fmt ".utf8))
    wav.append(contentsOf: le32(16))  // size of the format block
    wav.append(contentsOf: le16(1))  // PCM
    wav.append(contentsOf: le16(1))  // mono
    wav.append(contentsOf: le32(sampleRate))
    wav.append(contentsOf: le32(sampleRate * 2))  // bytes per second
    wav.append(contentsOf: le16(2))  // bytes per sample frame
    wav.append(contentsOf: le16(16))  // bits per sample
    wav.append(contentsOf: Array("data".utf8))
    wav.append(contentsOf: le32(samples.count))
    wav.append(samples)
    return wav
  }
}
