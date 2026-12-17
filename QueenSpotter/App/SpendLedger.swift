import Foundation
import QueenCore

// Foundation and QueenCore only, like ScanPipeline.swift, so it is tested on
// Linux beside the Core package.

/// What has been spent, reply by reply: one JSON line each in a file, so the
/// month's total survives the app being closed. `Budget` in QueenCore says
/// what the totals mean; this class only keeps them.
///
/// Safe to use from any thread: replies are priced on the network's tasks.
final class SpendLedger: @unchecked Sendable {
  private let lock = NSLock()
  private let file: URL?
  private let now: @Sendable () -> Date
  private let calendar: Calendar
  private var entries: [SpendEntry]
  /// Where this session's entries begin.
  private var sessionStart: Int
  private var session = 0.0
  /// Lines that could not be written yet, oldest first.
  private var unwritten: [Data] = []
  /// The last line of the file is known to end with a newline.
  private var endsClean = false
  /// The month's total so far, kept so it is not added up again from every
  /// entry ever made each time a scan asks.
  private var month: (first: Date, dollars: Double)?

  /// - Parameter file: where the lines are kept; nil keeps them in memory
  ///   only (tests, and a device whose Documents folder cannot be found).
  init(file: URL?, now: @escaping @Sendable () -> Date = { Date() }, calendar: Calendar = .current) {
    self.file = file
    self.now = now
    self.calendar = calendar
    self.entries = file.map(SpendLedger.read) ?? []
    self.sessionStart = entries.count
  }

  /// The ledger file in the app's Documents folder.
  static var defaultFile: URL? {
    FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?
      .appendingPathComponent("spend.jsonl")
  }

  /// Records one reply's cost. Costs of zero are not kept.
  func add(pass: ScanPass, backend: String, dollars: Double) {
    guard dollars > 0 else { return }
    let entry = SpendEntry(date: now(), backend: backend, pass: pass, dollars: dollars)
    // Written under the lock: the tiles of one photo are answered on several
    // threads at once, and two that both looked for the end of the file would
    // write over each other.
    lock.lock()
    defer { lock.unlock() }
    entries.append(entry)
    session += dollars
    if let known = month, known.first == startOfMonth(entry.date) {
      month = (known.first, known.dollars + dollars)
    }
    guard file != nil, var line = try? SpendLedger.encoder.encode(entry) else { return }
    line.append(0x0A)
    unwritten.append(line)
    writeOut()
  }

  /// Appends what is waiting to the file. When the file cannot be opened the
  /// lines stay waiting for the next call; an existing file is never replaced,
  /// because it holds the month.
  private func writeOut() {
    guard let file, !unwritten.isEmpty else { return }
    let waiting = Data(unwritten.joined())
    do {
      if FileManager.default.fileExists(atPath: file.path) {
        let handle = try FileHandle(forUpdating: file)
        defer { try? handle.close() }
        let end = try handle.seekToEnd()
        if !endsClean, end > 0 {
          // The app was killed half way through a line: start a new one, so
          // only the broken line is lost and not this one with it.
          try handle.seek(toOffset: end - 1)
          let last = try handle.read(upToCount: 1)
          try handle.seekToEnd()
          if last != Data([0x0A]) { try handle.write(contentsOf: Data([0x0A])) }
        }
        try handle.write(contentsOf: waiting)
      } else {
        try waiting.write(to: file, options: .atomic)
      }
      endsClean = true
      unwritten = []
    } catch {
      endsClean = false
    }
  }

  private func startOfMonth(_ date: Date) -> Date {
    calendar.date(from: calendar.dateComponents([.year, .month], from: date)) ?? date
  }

  /// Starts the session's count again from zero. The month is not touched.
  func resetSession() {
    lock.lock()
    defer { lock.unlock() }
    session = 0
    sessionStart = entries.count
  }

  /// Dollars since this ledger was opened, which is since the app was.
  var sessionTotal: Double {
    lock.lock()
    defer { lock.unlock() }
    return session
  }

  /// Dollars in the current calendar month, from the file, so it includes
  /// earlier sessions.
  var monthTotal: Double {
    lock.lock()
    defer { lock.unlock() }
    let now = now()
    let first = startOfMonth(now)
    if let month, month.first == first { return month.dollars }
    let total = Budget.monthTotal(entries, at: now, calendar: calendar)
    month = (first, total)
    return total
  }

  /// Dollars per day, newest first.
  func dayTotals(limit: Int = 31) -> [(day: Date, dollars: Double)] {
    lock.lock()
    defer { lock.unlock() }
    return Array(Budget.dayTotals(entries, calendar: calendar).prefix(limit))
  }

  /// Dollars per calendar month, newest first.
  func monthTotals(limit: Int = 12) -> [(month: Date, dollars: Double)] {
    lock.lock()
    defer { lock.unlock() }
    return Array(Budget.monthTotals(entries, calendar: calendar).prefix(limit))
  }

  /// This month's dollars for each provider and model, most first.
  func modelTotals() -> [(backend: String, dollars: Double)] {
    lock.lock()
    defer { lock.unlock() }
    return Budget.modelTotals(entries, at: now(), calendar: calendar)
  }

  /// This session's dollars for each pass.
  func sessionTotals() -> [ScanPass: Double] {
    lock.lock()
    defer { lock.unlock() }
    var totals: [ScanPass: Double] = [:]
    for entry in entries[sessionStart...] { totals[entry.pass, default: 0] += entry.dollars }
    return totals
  }

  /// Every reply's cost as CSV, oldest first.
  func csv() -> String {
    lock.lock()
    defer { lock.unlock() }
    let dates = ISO8601DateFormatter()
    let rows = entries.map {
      CSV.row([dates.string(from: $0.date), $0.backend, $0.pass.rawValue, String(format: "%.6f", $0.dollars)])
    }
    return (["date,backend,pass,dollars"] + rows).joined(separator: "\n") + "\n"
  }

  // MARK: The file

  private static let encoder: JSONEncoder = {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    encoder.outputFormatting = [.sortedKeys]
    return encoder
  }()

  private static let decoder: JSONDecoder = {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    return decoder
  }()

  /// Reads the lines that parse; a damaged line loses one reply's cost, not the file.
  static func read(_ file: URL) -> [SpendEntry] {
    guard let data = try? Data(contentsOf: file) else { return [] }
    return data.split(separator: 0x0A).compactMap { try? decoder.decode(SpendEntry.self, from: Data($0)) }
  }
}
