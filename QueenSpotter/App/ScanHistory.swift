import Foundation
import QueenCore

// Foundation and QueenCore only, like ScanPipeline.swift, so it is tested on
// Linux beside the Core package.

// MARK: - Saved scans, read back

extension ScanStore {

  /// Scans read from the folder.
  struct Loaded: Sendable {
    /// Newest first.
    var records: [ScanRecord] = []
    /// Record files that could not be read. They are left where they are.
    var unreadable = 0
  }

  private static func files(in folder: URL) -> [URL] {
    (try? FileManager.default.contentsOfDirectory(
      at: folder, includingPropertiesForKeys: [.fileSizeKey], options: [.skipsHiddenFiles])) ?? []
  }

  /// Every scan in the folder. A damaged file costs that scan only.
  static func load(from folder: URL = ScanStore.folder) -> Loaded {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    var loaded = Loaded()
    var seen: Set<UUID> = []
    for url in files(in: folder) where url.pathExtension == "json" {
      guard let data = try? Data(contentsOf: url), let record = try? decoder.decode(ScanRecord.self, from: data) else {
        loaded.unreadable += 1
        continue
      }
      if seen.insert(record.id).inserted { loaded.records.append(record) }
    }
    loaded.records.sort { $0.date > $1.date }
    return loaded
  }

  /// Where a record's file is. Its name holds the local time of the scan, so
  /// after a change of time zone the name worked out again would be another
  /// one, and marking the scan would leave two records of it. The file already
  /// there, found by the id in its name, is used first.
  static func recordURL(for record: ScanRecord, in folder: URL = ScanStore.folder) -> URL {
    let expected = folder.appendingPathComponent("\(stem(for: record)).json")
    if FileManager.default.fileExists(atPath: expected.path) { return expected }
    let ending = "-\(record.id.uuidString.prefix(8)).json"
    return files(in: folder).first { $0.lastPathComponent.hasSuffix(ending) } ?? expected
  }

  /// Removes a scan's photo and record.
  static func delete(_ record: ScanRecord, in folder: URL = ScanStore.folder) {
    // `lastPathComponent`, so a record edited by hand cannot name a file elsewhere.
    if let photo = record.photoFile.map({ URL(fileURLWithPath: $0).lastPathComponent }), !photo.isEmpty {
      try? FileManager.default.removeItem(at: folder.appendingPathComponent(photo))
    }
    try? FileManager.default.removeItem(at: recordURL(for: record, in: folder))
  }

  /// Photos with no record beside them, left by a version that could not write
  /// one. They are in no list, so nothing else would ever remove them.
  static func strayPhotos(in folder: URL = ScanStore.folder) -> [URL] {
    let all = files(in: folder)
    let recorded = Set(all.filter { $0.pathExtension == "json" }.map { $0.deletingPathExtension().lastPathComponent })
    return all.filter {
      ["jpg", "heic"].contains($0.pathExtension) && !recorded.contains($0.deletingPathExtension().lastPathComponent)
    }
  }

  /// Bytes the folder holds.
  static func bytes(in folder: URL = ScanStore.folder) -> Int {
    files(in: folder).reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) }
  }
}

/// How long scans are kept on the phone. For ever unless the wearer says otherwise.
enum ScanRetention: Int, CaseIterable, Identifiable, Sendable {
  case forever = 0
  case month = 30
  case quarter = 90

  var id: Int { rawValue }

  var label: String {
    switch self {
    case .forever: return "Until I delete them"
    case .month: return "30 days"
    case .quarter: return "90 days"
    }
  }

  /// The scans due to go. One the wearer marked or wrote a note on is work
  /// done for the evaluation set, so it is never among them.
  func expired(_ records: [ScanRecord], now: Date = Date()) -> [ScanRecord] {
    guard self != .forever else { return [] }
    let limit = now.addingTimeInterval(-Double(rawValue) * 86_400)
    return records.filter { $0.date < limit && $0.mark == nil && ($0.note ?? "").isEmpty }
  }
}

// MARK: - Looking through them

/// Which scans the History list shows.
enum ScanFilter: String, CaseIterable, Identifiable, Sendable {
  case all, queen, unmarked, right, wrong, noted, notSearched

  var id: String { rawValue }

  var label: String {
    switch self {
    case .all: return "All"
    case .queen: return "Queen"
    case .unmarked: return "Not marked"
    case .right: return "Right"
    case .wrong: return "Wrong"
    case .noted: return "With a note"
    case .notSearched: return "Not searched"
    }
  }

  func includes(_ record: ScanRecord) -> Bool {
    switch self {
    case .all: return true
    case .queen: return record.assessment.verdict.level > 0
    case .unmarked: return record.mark == nil
    case .right: return record.mark == .right
    case .wrong: return record.mark == .wrong
    case .noted: return !(record.note ?? "").isEmpty
    case .notSearched: return record.result.failure != nil || record.result.skippedForBudget
    }
  }
}

/// What was really there, for a scan marked wrong. The answer to "why" decides
/// what to change: drones point at the prompt, a missed queen at the photo.
enum WrongReason: String, CaseIterable, Identifiable, Codable, Sendable {
  case worker, drone, notABee, elsewhere, missed

  var id: String { rawValue }

  var label: String {
    switch self {
    case .worker: return "It was a worker"
    case .drone: return "It was a drone"
    case .notABee: return "It was not a bee"
    case .elsewhere: return "She was somewhere else"
    case .missed: return "She was there and not seen"
    }
  }
}

extension ScanRecord {

  /// Whether the scan has every word of `text` somewhere in what was said, the
  /// note or the hive.
  func matches(_ text: String) -> Bool {
    let words = text.split(whereSeparator: \.isWhitespace)
    let all = [spoken, note ?? "", hive ?? ""].joined(separator: "\n")
    return words.allSatisfy { all.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
  }

  /// The hives that have been named, in order.
  static func hives(_ records: [ScanRecord]) -> [String] {
    Set(records.compactMap(\.hive)).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
  }

  /// The next scan down the list nobody has judged, or the first one from the
  /// top, so a day's scans can be marked one after another.
  static func nextUnmarked(after id: UUID, in records: [ScanRecord]) -> UUID? {
    let start = records.firstIndex { $0.id == id }.map { $0 + 1 } ?? 0
    return (records[start...] + records[..<start]).first { $0.mark == nil && $0.id != id }?.id
  }

  /// The newest scan that saw a queen, marked or likely.
  static func lastSighting(_ records: [ScanRecord]) -> ScanRecord? {
    records.filter { $0.assessment.verdict.level >= 2 }.max { $0.date < $1.date }
  }

  /// "12 scans, 2 sightings, $0.84", for the head of a day.
  static func daySummary(_ records: [ScanRecord]) -> String {
    let seen = records.filter { $0.assessment.verdict.level >= 2 }.count
    let dollars = records.reduce(0) { $0 + $1.costDollars }
    return "\(count(records.count, "scan")), \(count(seen, "sighting")), \(String(format: "$%.2f", dollars))"
  }

  /// Spoken when streaming stops, for someone who is closing the hive and
  /// wants to know whether she was seen. Nil when nothing was scanned.
  static func spokenSummary(_ records: [ScanRecord], now: Date = Date()) -> String? {
    guard !records.isEmpty else { return nil }
    let sides = Set(records.compactMap(\.side)).count
    let looked = sides > 0 ? "\(count(sides, "frame side")) scanned" : "\(count(records.count, "scan"))"
    guard let last = lastSighting(records), let position = last.assessment.verdict.position else {
      return "\(looked). No queen seen."
    }
    let minutes = Int(now.timeIntervalSince(last.date) / 60)
    let when = minutes < 1 ? "just now" : "\(count(minutes, "minute")) ago"
    let what: String
    if case .markedQueen = last.assessment.verdict { what = "Marked queen" } else { what = "Queen, likely," }
    return "\(looked). \(what) seen \(when), \(Phrases.cell(position))."
  }

  private static func count(_ n: Int, _ thing: String) -> String { "\(n) \(thing)\(n == 1 ? "" : "s")" }

  /// How often the scans marked so far were right, for each thing the app
  /// says: "Queen, likely: 7 of 9 right". The answer to "can I trust it?".
  static func accuracy(_ records: [ScanRecord]) -> [String] {
    let kinds: [(String, (Verdict) -> Bool)] = [
      ("Marked queen", { $0.level == 3 }), ("Queen, likely", { $0.level == 2 }),
      ("Possible queen", { $0.level == 1 }), ("No queen seen", { $0 == .notOnThisSide }),
    ]
    return kinds.compactMap { name, isKind in line(name, records.filter { isKind($0.assessment.verdict) }) }
  }

  /// The same by model and prompt version, over the scans that gave an answer.
  static func accuracyByModel(_ records: [ScanRecord]) -> [String] {
    let answered = records.filter {
      if case .cantTell = $0.assessment.verdict { return false }
      return true
    }
    let groups = Dictionary(grouping: answered) { r in
      r.model + (r.promptVersion.map { ", prompts \($0)" } ?? "")
    }
    return groups.keys.sorted().compactMap { line($0, groups[$0] ?? []) }
  }

  private static func line(_ name: String, _ records: [ScanRecord]) -> String? {
    let marked = records.filter { $0.mark != nil }
    guard !marked.isEmpty else { return nil }
    return "\(name): \(marked.filter { $0.mark == .right }.count) of \(marked.count) right"
  }

  /// The scans of one calendar day.
  struct Day: Identifiable, Sendable {
    var day: Date
    var records: [ScanRecord]
    var id: Date { day }
  }

  /// Newest day first, keeping the records' order within each.
  static func byDay(_ records: [ScanRecord], calendar: Calendar = .current) -> [Day] {
    Dictionary(grouping: records) { calendar.startOfDay(for: $0.date) }
      .map { Day(day: $0.key, records: $0.value) }
      .sorted { $0.day > $1.day }
  }

  /// "40 scans. 12 marked, 9 of them right." Nil with no scans.
  static func markSummary(_ records: [ScanRecord]) -> String? {
    guard !records.isEmpty else { return nil }
    let count = records.count == 1 ? "1 scan." : "\(records.count) scans."
    let marked = records.filter { $0.mark != nil }.count
    guard marked > 0 else { return "\(count) None marked." }
    return "\(count) \(marked) marked, \(records.filter { $0.mark == .right }.count) of them right."
  }

  /// One row per scan, for a spreadsheet.
  static func scanCSV(_ records: [ScanRecord]) -> String {
    let dates = ISO8601DateFormatter()
    var lines = [
      "date,source,verdict,position,spoken,mark,note,comb,view,tiles,candidates,photo_seconds,verdict_seconds,"
        + "cost_dollars,model,app_version,prompt_version,photo_file,hive,side,wrong_because,mark_colour,failure,"
        + "id,search_again_of"
    ]
    for record in records {
      let position = record.assessment.verdict.position.map { Phrases.place($0) }
      lines.append(
        CSV.row([
          dates.string(from: record.date), record.source.rawValue, record.verdictWord, position, record.spoken,
          record.mark?.rawValue, record.note, record.result.comb.rawValue, record.result.view.rawValue,
          String(record.tiles), String(record.result.candidates.count), String(format: "%.1f", record.captureSeconds),
          String(format: "%.1f", record.totalSeconds), String(format: "%.4f", record.costDollars), record.model,
          record.appVersion, record.promptVersion, record.photoFile, record.hive, record.side.map(String.init),
          record.wrongBecause?.rawValue,
          (record.result.dot?.result?.markColour ?? record.assessment.candidate?.verify?.markColour)?.rawValue,
          record.result.failure.map { Evidence.reason(for: $0).rawValue }, record.id.uuidString,
          record.searchAgainOf?.uuidString,
        ]))
    }
    return lines.joined(separator: "\n") + "\n"
  }

  private var verdictWord: String {
    switch assessment.verdict {
    case .markedQueen: return "marked_queen"
    case .queenLikely: return "queen_likely"
    case .possibleQueen(_, let marked): return marked ? "possible_marked_queen" : "possible_queen"
    case .notOnThisSide: return "not_seen"
    case .cantTell(let reason): return "cant_tell_\(reason.rawValue)"
    }
  }

  /// The marks on the picture, for someone who cannot see them: "Box 1,
  /// queen, upper right. Paint dot, centre."
  var picturedMarks: String {
    var parts = result.candidates.enumerated().map { index, candidate in
      let what = candidate.verify.map { $0.label.rawValue } ?? candidate.kind.rawValue
      return "Box \(index + 1), \(what.replacingOccurrences(of: "_", with: " ")), \(Phrases.place(candidate.position))."
    }
    if let dot = result.dot { parts.append("Paint dot, \(Phrases.place(dot.position)).") }
    return parts.joined(separator: " ")
  }
}
