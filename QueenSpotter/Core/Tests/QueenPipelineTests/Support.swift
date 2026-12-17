import Foundation
import QueenCore
import XCTest

@testable import QueenPipeline

/// A value several tasks may read and change.
final class Locked<Value>: @unchecked Sendable {
  private let lock = NSLock()
  private var value: Value

  init(_ value: Value) { self.value = value }

  func get() -> Value {
    lock.lock()
    defer { lock.unlock() }
    return value
  }

  func set(_ new: Value) {
    lock.lock()
    value = new
    lock.unlock()
  }

  @discardableResult
  func change<Result>(_ body: (inout Value) -> Result) -> Result {
    lock.lock()
    defer { lock.unlock() }
    return body(&value)
  }
}

/// What kind of request the pipeline sent, read back from its body.
enum SentRequest {
  /// Pass 1 for the tile at this rectangle of the photo.
  case locate(PixelRect)
  case verify
  case confirmDot
}

/// The real `ScanPipeline` actor with a fake camera, a fake JPEG codec, a
/// fake network and a clock the test steps. Nothing touches the disk or the
/// network.
final class Rig: @unchecked Sendable {
  static let key = "test-key"

  let clock = Locked<TimeInterval>(1000)
  let events = Locked<[PipelineEvent]>([])
  /// Photos the fake codec can "decode", by the bytes that stand for them.
  let photos = Locked<[Data: PixelImage]>([:])
  /// What the glasses hand over when asked for a photo; nil is "both paths failed".
  let nextCapture = Locked<CapturedPhoto?>(nil)
  let captures = Locked(0)
  /// Every request the pipeline sent, in order.
  let sent = Locked<[ClaudeRequest]>([])
  /// The fake network.
  let answer = Locked<@Sendable (SentRequest) async -> TransportOutcome>({ _ in .offline })

  /// Real seconds the fake glasses take to hand over a photo.
  let captureDelay = Locked<TimeInterval>(0)
  /// The phone is full: photos cannot be written.
  let saveFails = Locked(false)
  /// What the pipeline has spent, as it keeps count.
  let ledger: SpendLedger

  private(set) var pipeline: ScanPipeline!

  init(
    apiKey: String = Rig.key, queenMarked: Bool = true, automaticCapture: Bool = true,
    budget: BudgetLimits = .none, ledger: SpendLedger = SpendLedger(file: nil),
    jpegFails: @escaping @Sendable (PixelRect) -> Bool = { _ in false }
  ) async {
    self.ledger = ledger
    let photos = self.photos
    let codec = ImageCodec(
      decode: { photos.get()[$0] },
      jpeg: { image, crop, _ in
        guard crop.clamped(to: image.size) == crop, !jpegFails(crop) else { return nil }
        return Data("jpeg \(crop.x) \(crop.y) \(crop.width) \(crop.height)".utf8)
      })
    let sent = self.sent, answer = self.answer
    var client = ClaudeClient(transport: { request in
      sent.change { $0.append(request) }
      return await answer.get()(Rig.kind(of: request))
    })
    client.retryPause = 0.02
    client.busyPause = 0.01
    let clock = self.clock, events = self.events, nextCapture = self.nextCapture, captures = self.captures
    let captureDelay = self.captureDelay, saveFails = self.saveFails
    pipeline = ScanPipeline(
      codec: codec, client: client,
      save: { record, photo in
        var record = record
        record.photoFile = photo == nil || saveFails.get() ? nil : "saved"
        return record
      },
      clock: { clock.get() },
      ledger: ledger,
      capture: {
        captures.change { $0 += 1 }
        let delay = captureDelay.get()
        if delay > 0 { try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
        return nextCapture.get()
      },
      emit: { event in events.change { $0.append(event) } })
    await pipeline.apply(
      ScanSettings(
        apiKey: apiKey, model: .opus, queenMarked: queenMarked, markColour: .any,
        automaticCapture: automaticCapture, budget: budget))
    await pipeline.setWantsPreview(false)
  }

  // MARK: Driving it

  /// Registers a picture and returns the bytes that stand for it.
  func photoData(_ image: PixelImage, name: String) -> Data {
    let data = Data(name.utf8)
    photos.change { $0[data] = image }
    return data
  }

  /// One analysed stream frame, `Tuning.analysisInterval` after the last.
  func frame(_ image: PixelImage) async {
    clock.change { $0 += Tuning.analysisInterval }
    await pipeline.analyze(image)
  }

  /// Feeds frames until the pipeline asks the glasses for another photo.
  func framesUntilCapture(_ image: PixelImage, limit: Int = 10) async -> Bool {
    let before = captures.get(), ticksBefore = ticks
    for _ in 0..<limit {
      await frame(image)
      // The tick is emitted before `analyze` returns; the scan itself runs as
      // its own task on the actor and asks for the photo a moment later.
      if ticks > ticksBefore { return await wait { self.captures.get() > before } }
    }
    return false
  }

  /// Polls until `condition` holds or `seconds` have passed.
  @discardableResult
  func wait(_ seconds: TimeInterval = 5, _ condition: @escaping () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
      if condition() { return true }
      try? await Task.sleep(nanoseconds: 5_000_000)
    }
    return condition()
  }

  // MARK: Reading what happened

  var spoken: [String] {
    events.get().compactMap {
      switch $0 {
      case .say(let text, _), .coach(let text): return text
      default: return nil
      }
    }
  }

  var statuses: [String] {
    events.get().compactMap {
      if case .status(let text) = $0 { return text }
      return nil
    }
  }

  var records: [ScanRecord] {
    events.get().compactMap {
      if case .scanFinished(let record) = $0 { return record }
      return nil
    }
  }

  var ticks: Int {
    events.get().filter {
      if case .tick = $0 { return true }
      return false
    }.count
  }

  var frameEvents: Int {
    events.get().filter {
      if case .frame = $0 { return true }
      return false
    }.count
  }

  var requestsAnnounced: Int {
    events.get().reduce(0) {
      if case .requestsSent(let count) = $1 { return $0 + count }
      return $0
    }
  }

  var dollarsSpent: Double {
    events.get().reduce(0) {
      if case .spent(let dollars) = $1 { return $0 + dollars }
      return $0
    }
  }

  /// The last "is a scan running" the screens were told.
  var scanning: Bool? {
    events.get().reversed().lazy.compactMap { event -> Bool? in
      if case .scanning(let value) = event { return value }
      return nil
    }.first
  }

  var sentKinds: [SentRequest] { sent.get().map(Rig.kind(of:)) }

  // MARK: Requests and replies

  /// Reads a request body back: how many images, and for pass 1 which tile.
  static func kind(of request: ClaudeRequest) -> SentRequest {
    guard let body = try? JSONSerialization.jsonObject(with: request.body) as? [String: Any],
      let messages = body["messages"] as? [[String: Any]],
      let content = messages.first?["content"] as? [[String: Any]]
    else { return .verify }
    let images = content.filter { $0["type"] as? String == "image" }
    let text = content.last?["text"] as? String ?? ""
    if images.count == 2 { return .verify }
    if text.hasPrefix(Prompts.confirmDot) { return .confirmDot }
    // The fake codec wrote the tile's rectangle into the "JPEG".
    let source = images.first?["source"] as? [String: Any]
    let jpeg = (source?["data"] as? String).flatMap { Data(base64Encoded: $0) } ?? Data()
    let numbers = String(decoding: jpeg, as: UTF8.self).split(separator: " ").compactMap { Int($0) }
    guard numbers.count == 4 else { return .verify }
    return .locate(PixelRect(x: numbers[0], y: numbers[1], width: numbers[2], height: numbers[3]))
  }

  /// A 200 Messages reply whose text block holds `answer`.
  static func message(_ answer: [String: Any], stopReason: String = "end_turn") -> TransportOutcome {
    let text = String(decoding: try! JSONSerialization.data(withJSONObject: answer), as: UTF8.self)
    let object: [String: Any] = [
      "id": "msg_test", "type": "message", "role": "assistant", "model": "claude-opus-5-5",
      "content": [["type": "text", "text": text]],
      "stop_reason": stopReason, "stop_details": NSNull(),
      "usage": ["input_tokens": 4200, "output_tokens": 100],
    ]
    return .reply(
      ClaudeHTTPReply(status: 200, body: try! JSONSerialization.data(withJSONObject: object), retryAfter: nil))
  }

  static func apiError(_ status: Int, type: String = "api_error") -> TransportOutcome {
    let object: [String: Any] = ["type": "error", "error": ["type": type, "message": "test"]]
    return .reply(
      ClaudeHTTPReply(status: status, body: try! JSONSerialization.data(withJSONObject: object), retryAfter: nil))
  }

  /// A pass 1 reply for a tile: `bee` (in photo coordinates) when it lies in the tile.
  static func locate(
    _ tile: PixelRect, bee: Box? = nil, confidence: String = "high", comb: String = "brood"
  ) -> TransportOutcome {
    var candidates: [[String: Any]] = []
    if let bee, tile.box.intersection(bee) == bee {
      candidates.append([
        "x": Int(bee.x) - tile.x, "y": Int(bee.y) - tile.y, "width": Int(bee.width), "height": Int(bee.height),
        "kind": "queen", "confidence": confidence, "reason": "Long abdomen.",
      ])
    }
    return message(["view": "bees_on_comb", "comb": comb, "candidates": candidates])
  }

  static func verify(
    _ label: String, _ confidence: String, markVisible: Bool = false, markColour: String = "none"
  ) -> TransportOutcome {
    message([
      "label": label, "confidence": confidence, "mark_visible": markVisible, "mark_colour": markColour,
      "reason": "Seen in the close crop.",
    ])
  }
}

// MARK: - Pictures

enum Pictures {
  static let wax = RGB(205, 150, 60)
  static let beeBrown = RGB(45, 28, 12)
  static let thoraxBlack = RGB(26, 22, 20)
  static let bluePaint = RGB(45, 95, 225)

  /// A stream frame of bees on comb, at half stream size to keep a debug build quick.
  static let combFrame: PixelImage = {
    var image = PixelImage.solid(width: 360, height: 640, colour: wax)
    var generator = SeededGenerator(seed: 1)
    for _ in 0..<1400 {
      let x = generator.unit() * 440 - 40
      let y = generator.unit() * 640
      let angle = generator.unit() * Double.pi
      image.fillEllipse(centreX: x, centreY: y, radiusX: 10, radiusY: 3.5, angle: angle, beeBrown)
    }
    image.addNoise(amplitude: 6, seed: 101)
    return image
  }()

  /// A stream frame of grass: the gate is closed for want of comb.
  static let grassFrame: PixelImage = {
    var image = PixelImage.solid(width: 360, height: 640, colour: RGB(60, 140, 50))
    var generator = SeededGenerator(seed: 7)
    for _ in 0..<1400 {
      let x = generator.unit() * 360
      let y = generator.unit() * 640
      let angle = Double.pi / 2 + (generator.unit() - 0.5) * 0.6
      image.fillEllipse(centreX: x, centreY: y, radiusX: 12, radiusY: 3, angle: angle, RGB(120, 210, 90))
    }
    image.addNoise(amplitude: 6, seed: 8)
    return image
  }()

  /// A photo of bees on wax: dark ellipses about the size of a worker, dense
  /// enough that every part of it has sharp edges for the photo check.
  static func comb(width: Int, height: Int) -> PixelImage {
    var image = PixelImage(width: width, height: height, fill: wax)
    var generator = SeededGenerator(seed: UInt64(width * 31 + height))
    for _ in 0..<(width * height / 1500) {
      let x = generator.unit() * Double(width)
      let y = generator.unit() * Double(height)
      let angle = generator.unit() * Double.pi
      image.fillEllipse(centreX: x, centreY: y, radiusX: 26, radiusY: 9, angle: angle, beeBrown)
    }
    return image
  }

  /// The same photo with nothing in it to focus on: plain wax, which the
  /// photo check reads as blurred.
  static func blurredComb(width: Int, height: Int) -> PixelImage {
    PixelImage(width: width, height: height, fill: wax)
  }

  /// A wax-coloured photo with a blue paint dot on a dark thorax.
  static func combWithDot(width: Int = 1200, height: Int = 1600) -> PixelImage {
    var photo = comb(width: width, height: height)
    photo.fillDisc(centreX: 900, centreY: 1300, radius: 24, thoraxBlack)
    photo.fillDisc(centreX: 900, centreY: 1300, radius: 9, bluePaint)
    return photo
  }
}
