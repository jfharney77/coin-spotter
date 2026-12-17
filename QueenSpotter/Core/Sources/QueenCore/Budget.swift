import Foundation

/// The wearer's limits on spending, in US dollars. Zero means no limit.
public struct BudgetLimits: Sendable, Hashable, Codable {
  /// For one session: from opening the app to closing it.
  public var sessionDollars: Double
  /// For one calendar month.
  public var monthDollars: Double

  public init(sessionDollars: Double = Tuning.defaultSessionBudget, monthDollars: Double = Tuning.defaultMonthBudget) {
    self.sessionDollars = Self.usable(sessionDollars)
    self.monthDollars = Self.usable(monthDollars)
  }

  /// A limit typed as nonsense (negative, or not a number) means no limit,
  /// as zero does; a comparison with it would otherwise never be true.
  private static func usable(_ dollars: Double) -> Double {
    dollars.isFinite && dollars > 0 ? dollars : 0
  }

  public static let none = BudgetLimits(sessionDollars: 0, monthDollars: 0)
}

/// How far through the budget the app is, in order of severity.
public enum BudgetLevel: Int, Sendable, Hashable, Comparable, CaseIterable {
  case ok
  /// `Tuning.budgetWarnFraction` of a limit is used. Said once.
  case warned
  /// A limit is reached, or the next full search would cross it. Full
  /// searches stop; a paint dot, at under a cent, is still confirmed.
  case dotsOnly
  /// `Tuning.budgetStopFraction` of a limit is used. Nothing more is sent.
  case stopped

  public static func < (a: BudgetLevel, b: BudgetLevel) -> Bool { a.rawValue < b.rawValue }
}

/// One reply's cost, as the ledger keeps it.
public struct SpendEntry: Sendable, Hashable, Codable {
  public var date: Date
  /// Provider and model, such as "Anthropic claude-opus-5-5".
  public var backend: String
  public var pass: ScanPass
  public var dollars: Double

  public init(date: Date, backend: String, pass: ScanPass, dollars: Double) {
    self.date = date
    self.backend = backend
    self.pass = pass
    self.dollars = dollars
  }
}

/// The spending rules, as pure functions. The app keeps the ledger and the
/// clock; these say what the totals mean.
///
/// Scans start by themselves with the phone zipped inside a bee suit, so
/// without a cap the only brakes are the scan interval and the hourly count,
/// which on the largest model allow about 15 dollars an hour.
public enum Budget {

  /// The share of the tightest limit that is used; 0 with no limits set.
  public static func fraction(limits: BudgetLimits, session: Double, month: Double) -> Double {
    var worst = 0.0
    if limits.sessionDollars > 0 { worst = max(worst, session / limits.sessionDollars) }
    if limits.monthDollars > 0 { worst = max(worst, month / limits.monthDollars) }
    return worst
  }

  /// Whether spending `more` on top of the totals would pass a limit.
  public static func wouldCross(limits: BudgetLimits, session: Double, month: Double, adding more: Double) -> Bool {
    (limits.sessionDollars > 0 && session + more > limits.sessionDollars)
      || (limits.monthDollars > 0 && month + more > limits.monthDollars)
  }

  /// Where the totals put the app.
  ///
  /// - Parameter nextSearch: what one more full search is expected to cost.
  ///   A search that would cross a limit is not started, so the app moves to
  ///   `dotsOnly` a search early instead of a search late.
  public static func level(
    limits: BudgetLimits, session: Double, month: Double, nextSearch: Double = 0
  ) -> BudgetLevel {
    let used = fraction(limits: limits, session: session, month: month)
    if used >= Tuning.budgetStopFraction { return .stopped }
    if used >= 1 || wouldCross(limits: limits, session: session, month: month, adding: nextSearch) {
      return .dotsOnly
    }
    if used >= Tuning.budgetWarnFraction { return .warned }
    return .ok
  }

  /// Dollars spent in the calendar month `now` falls in.
  public static func monthTotal(_ entries: [SpendEntry], at now: Date, calendar: Calendar = .current) -> Double {
    entries.reduce(0) { total, entry in
      calendar.isDate(entry.date, equalTo: now, toGranularity: .month) ? total + entry.dollars : total
    }
  }

  /// Dollars per day, newest day first.
  public static func dayTotals(_ entries: [SpendEntry], calendar: Calendar = .current) -> [(day: Date, dollars: Double)] {
    var totals: [Date: Double] = [:]
    for entry in entries {
      totals[calendar.startOfDay(for: entry.date), default: 0] += entry.dollars
    }
    return totals.map { (day: $0.key, dollars: $0.value) }.sorted { $0.day > $1.day }
  }

  /// Dollars per calendar month, newest first. Each month is given by its
  /// first instant.
  public static func monthTotals(
    _ entries: [SpendEntry], calendar: Calendar = .current
  ) -> [(month: Date, dollars: Double)] {
    var totals: [Date: Double] = [:]
    for entry in entries {
      let parts = calendar.dateComponents([.year, .month], from: entry.date)
      totals[calendar.date(from: parts) ?? entry.date, default: 0] += entry.dollars
    }
    return totals.map { (month: $0.key, dollars: $0.value) }.sorted { $0.month > $1.month }
  }

  /// What the month will come to if spending carries on as it has; nil in its
  /// first two days, when there is too little to go by.
  public static func projectedMonth(_ total: Double, at now: Date, calendar: Calendar = .current) -> Double? {
    guard total > 0, let month = calendar.dateInterval(of: .month, for: now) else { return nil }
    let gone = now.timeIntervalSince(month.start)
    guard gone >= 2 * 86_400 else { return nil }
    return total * month.duration / gone
  }

  /// When the month's count starts again.
  public static func nextMonth(after now: Date, calendar: Calendar = .current) -> Date? {
    calendar.dateInterval(of: .month, for: now)?.end
  }

  /// Dollars in the month `now` falls in for each provider and model, most first.
  public static func modelTotals(
    _ entries: [SpendEntry], at now: Date, calendar: Calendar = .current
  ) -> [(backend: String, dollars: Double)] {
    guard let month = calendar.dateInterval(of: .month, for: now) else { return [] }
    var totals: [String: Double] = [:]
    for entry in entries where month.contains(entry.date) { totals[entry.backend, default: 0] += entry.dollars }
    return totals.map { (backend: $0.key, dollars: $0.value) }
      .sorted { ($1.dollars, $0.backend) < ($0.dollars, $1.backend) }
  }

  /// How many more full searches fit under the tighter limit; nil when there
  /// is no limit, or no idea what a search costs.
  public static func searchesLeft(
    limits: BudgetLimits, session: Double, month: Double, perSearch: Double
  ) -> Int? {
    guard perSearch > 0 else { return nil }
    var left: Double?
    if limits.sessionDollars > 0 { left = limits.sessionDollars - session }
    if limits.monthDollars > 0 { left = min(left ?? .infinity, limits.monthDollars - month) }
    // The tiny allowance keeps 0.3 / 0.1 from coming out as 2.
    return left.map { Int(min(max($0 / perSearch + 1e-9, 0), 1_000_000)) }
  }

  /// A rough price for one full search of a photo cut into `tiles`, from the
  /// backend's price table; nil when the backend has none (the app then goes
  /// by what its searches have actually cost).
  public static func estimatedSearchDollars(tiles: [PixelSize], backend: LLMBackend) -> Double? {
    guard case .anthropic(let model) = backend, !tiles.isEmpty else { return nil }
    let perPixel = 1.0 / Double(Tuning.visualTokenPixels * Tuning.visualTokenPixels)
    var input = 0.0
    for tile in tiles {
      input += Double(tile.width * tile.height) * perPixel + Double(Tuning.estimateTextTokens)
    }
    // One second look: the close crop as sent (already enlarged to
    // `verifyCropSide`), the context crop, and the prompt.
    let close = Double(Tuning.verifyCropSide)
    let context = Double(Tuning.contextCropSide)
    input += (close * close + context * context) * perPixel + Double(Tuning.estimateTextTokens)
    let output = Double(Tuning.estimateOutputTokens * (tiles.count + 1))
    return model.dollars(
      for: TokenUsage(inputTokens: Int(input), outputTokens: Int(output), requests: tiles.count + 1))
  }
}
