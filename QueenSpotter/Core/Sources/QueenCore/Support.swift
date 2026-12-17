import Foundation

/// Seconds that only ever go forward, on the same scale as
/// `Date().timeIntervalSinceReferenceDate`.
///
/// The phone corrects its own clock from the network, and a step of a few
/// seconds in the middle of a scan would show up in its timings, stretch the
/// wait between scans or end an offline queue early. This reads the date once
/// and then counts on a clock nobody sets.
public struct SteadyClock: Sendable {
  private let base: TimeInterval
  private let start = ContinuousClock.now

  public init(base: TimeInterval = Date().timeIntervalSinceReferenceDate) {
    self.base = base
  }

  public var now: TimeInterval {
    let elapsed = start.duration(to: .now).components
    return base + Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
  }
}

/// Comma-separated values, as spreadsheets read them.
public enum CSV {
  /// One value, quoted when it holds anything that would break the row.
  public static func field(_ text: String?) -> String {
    guard let text else { return "" }
    let special: Set<Unicode.Scalar> = [",", "\"", "\n", "\r"]
    guard text.unicodeScalars.contains(where: special.contains) else { return text }
    return "\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\""
  }

  public static func row(_ values: [String?]) -> String {
    values.map(field).joined(separator: ",")
  }
}
