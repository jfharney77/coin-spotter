import Foundation

/// What the gate measured over a session, for setting its thresholds: every
/// one is a guess until it has been compared with real frames, and one live
/// reading at a time is hard to learn from.
public struct GateStats: Sendable {
  /// Frames counted, and how many were open.
  public private(set) var frames = 0
  public private(set) var open = 0
  /// Frames each test failed. A frame can fail several.
  public private(set) var failures: [GateReason: Int] = [:]
  /// The latest readings, oldest first. About half an hour at two a second.
  private var kept: [GateMetrics] = []
  private var next = 0
  private static let limit = 3600

  public init() {}

  public mutating func add(_ state: GateState) {
    frames += 1
    if state.isOpen { open += 1 }
    for reason in state.failures { failures[reason, default: 0] += 1 }
    guard let metrics = state.metrics else { return }
    if kept.count < Self.limit {
      kept.append(metrics)
    } else {
      kept[next] = metrics
      next = (next + 1) % Self.limit
    }
  }

  /// "Ready 40 percent of the time. Most often held up by movement (35 percent)."
  public var summary: String? {
    guard frames > 0 else { return nil }
    func percent(_ count: Int) -> String { "\(Int((Double(count) / Double(frames) * 100).rounded())) percent" }
    let ready = "Ready \(percent(open)) of the time."
    // In the order they are listed when two are level.
    guard let worst = GateReason.allCases.filter({ failures[$0] != nil })
      .max(by: { failures[$0, default: 0] < failures[$1, default: 0] }) else { return ready }
    return "\(ready) Most often held up by \(Self.name(worst)) (\(percent(failures[worst, default: 0])))."
  }

  static func name(_ reason: GateReason) -> String {
    switch reason {
    case .comb: return "no comb in view"
    case .sharp: return "blur"
    case .steady: return "movement"
    case .close: return "distance"
    case .dark: return "too little light"
    case .bright: return "too much light"
    }
  }

  /// The readings as CSV, oldest first.
  public func csv() -> String {
    func number(_ value: Double) -> String { String(format: "%.3f", value) }
    let rows = (kept[next...] + kept[..<next]).map { m in
      CSV.row([
        number(m.combFraction), number(m.sharpness), m.motion.map(number), number(m.beeTexture), number(m.meanLuma),
        SceneGate.failures(for: m).map(\.rawValue).joined(separator: " "),
      ])
    }
    return (["comb_fraction,sharpness,motion,bee_texture,mean_luma,failed"] + rows).joined(separator: "\n") + "\n"
  }
}
