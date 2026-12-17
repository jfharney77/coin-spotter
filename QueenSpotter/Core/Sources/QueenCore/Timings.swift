import Foundation

/// Which of the three kinds of request a scan makes.
public enum ScanPass: String, Sendable, Hashable, Codable, CaseIterable {
  case confirmDot
  case locate
  case verify
}

/// One request's times, in seconds from the start of its scan.
public struct RequestTiming: Sendable, Hashable, Codable {
  public var pass: ScanPass
  /// Which pass 1 tile (counted from 1, in the order sent); nil for the other passes.
  public var tile: Int?
  public var sent: TimeInterval
  public var finished: TimeInterval
  /// The HTTP status, or nil when no answer came.
  public var status: Int?
  /// Times the request was tried; more than one means it waited for a connection.
  public var tries: Int
  public var inputTokens: Int
  public var outputTokens: Int
  /// The model that wrote the answer, when the reply names it.
  public var servedBy: String?
  /// Why the request was no use, in a word or two; nil when its answer was read.
  public var failure: String?
  /// The provider's own name for the request, to quote when asking them about it.
  public var requestID: String?

  public init(
    pass: ScanPass, tile: Int? = nil, sent: TimeInterval, finished: TimeInterval, status: Int? = nil,
    tries: Int = 1, inputTokens: Int = 0, outputTokens: Int = 0, servedBy: String? = nil, failure: String? = nil,
    requestID: String? = nil
  ) {
    self.pass = pass
    self.tile = tile
    self.sent = sent
    self.finished = finished
    self.status = status
    self.tries = tries
    self.inputTokens = inputTokens
    self.outputTokens = outputTokens
    self.servedBy = servedBy
    self.failure = failure
    self.requestID = requestID
  }

  public var seconds: TimeInterval { max(finished - sent, 0) }
}

/// Where one scan's time went. Every time is in seconds from the capture
/// tick, on the pipeline's one clock, and a stage the scan never reached is nil.
public struct ScanTimings: Sendable, Hashable, Codable {
  /// The photo arrived from the glasses (0 for a library picture).
  public var photoArrived: TimeInterval
  /// Size of the photo as it arrived.
  public var photoBytes: Int
  /// The phone's own check of the photo was done.
  public var checked: TimeInterval?
  /// The paint dot check was answered.
  public var dotDone: TimeInterval?
  /// The tiles were cut and encoded.
  public var tilesReady: TimeInterval?
  /// Every pass 1 tile was answered.
  public var pass1Done: TimeInterval?
  /// Every pass 2 check was answered.
  public var pass2Done: TimeInterval?
  /// The verdict was ready to speak.
  public var verdictReady: TimeInterval
  public var requests: [RequestTiming]

  public init(
    photoArrived: TimeInterval = 0, photoBytes: Int = 0, checked: TimeInterval? = nil, dotDone: TimeInterval? = nil,
    tilesReady: TimeInterval? = nil, pass1Done: TimeInterval? = nil, pass2Done: TimeInterval? = nil,
    verdictReady: TimeInterval = 0, requests: [RequestTiming] = []
  ) {
    self.photoArrived = photoArrived
    self.photoBytes = photoBytes
    self.checked = checked
    self.dotDone = dotDone
    self.tilesReady = tilesReady
    self.pass1Done = pass1Done
    self.pass2Done = pass2Done
    self.verdictReady = verdictReady
    self.requests = requests
  }

  /// A named stretch of the scan.
  public struct Step: Sendable, Hashable {
    public var name: String
    public var seconds: TimeInterval
  }

  /// The scan as consecutive steps, in order, leaving out stages it skipped.
  /// Each runs from the stage before it, so they add up to `verdictReady`.
  public var steps: [Step] {
    var out: [Step] = []
    var last: TimeInterval = 0
    func add(_ name: String, _ end: TimeInterval?) {
      guard let end else { return }
      out.append(Step(name: name, seconds: max(end - last, 0)))
      last = max(end, last)
    }
    add("Getting the photo", photoArrived)
    add("Checking the photo", checked)
    add("Paint dot check", dotDone)
    add("Cutting tiles", tilesReady)
    add("Searching the tiles", pass1Done)
    add("Second look", pass2Done)
    add("Deciding", verdictReady)
    return out
  }

  /// "Slowest step: waiting for tile 4, 7.2 s." When the slowest step is one
  /// of the passes, the request that took longest in it is named.
  public var slowestStep: String? {
    guard let slowest = steps.max(by: { $0.seconds < $1.seconds }), slowest.seconds > 0 else { return nil }
    let pass: ScanPass?
    switch slowest.name {
    case "Searching the tiles": pass = .locate
    case "Second look": pass = .verify
    case "Paint dot check": pass = .confirmDot
    default: pass = nil
    }
    if let pass, let request = requests.filter({ $0.pass == pass }).max(by: { $0.seconds < $1.seconds }) {
      let what: String
      switch pass {
      case .locate: what = "waiting for tile \(request.tile ?? 0)"
      case .verify: what = "waiting for the second look"
      case .confirmDot: what = "waiting for the paint dot check"
      }
      return "Slowest step: \(what), \(Timings.seconds(request.seconds))."
    }
    let name = slowest.name.prefix(1).lowercased() + slowest.name.dropFirst()
    return "Slowest step: \(name), \(Timings.seconds(slowest.seconds))."
  }
}

/// Small sums over timings.
public enum Timings {
  /// The middle value; nil for an empty list.
  public static func median(_ values: [Double]) -> Double? {
    guard !values.isEmpty else { return nil }
    let sorted = values.sorted()
    let middle = sorted.count / 2
    return sorted.count % 2 == 1 ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2
  }

  /// The value nine in ten are at or under; nil for an empty list.
  public static func ninetieth(_ values: [Double]) -> Double? {
    guard !values.isEmpty else { return nil }
    let sorted = values.sorted()
    return sorted[min(Int((Double(sorted.count) * 0.9).rounded(.up)), sorted.count) - 1]
  }

  /// "7.2 s"
  public static func seconds(_ value: TimeInterval) -> String {
    String(format: "%.1f s", value)
  }

  /// "Full search: median 10.4 s (target 12)." or nil when there is nothing to report.
  public static func line(_ name: String, seconds values: [Double], target: TimeInterval) -> String? {
    guard let median = median(values) else { return nil }
    return "\(name): median \(seconds(median)) (target \(Int(target)))."
  }
}
