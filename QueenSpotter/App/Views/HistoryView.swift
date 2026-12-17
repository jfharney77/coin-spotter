import QueenCore
import SwiftUI

/// Every scan on the phone, newest first, by day. This is how the wearer
/// learns whether to trust the app: each scan shows the photo, where the app
/// looked and what Claude said about it, and can be marked right or wrong.
struct HistoryView: View {
  @Bindable var model: SpotterModel
  @Environment(\.dismiss) private var dismiss
  @State private var filter = ScanFilter.all
  /// Empty for every hive.
  @State private var hive = ""
  @State private var search = ""
  /// Scans waiting for "Delete" to be confirmed.
  @State private var deleting: [ScanRecord] = []

  private var shown: [ScanRecord] {
    model.allScans.filter { filter.includes($0) && (hive.isEmpty || $0.hive == hive) && $0.matches(search) }
  }

  var body: some View {
    NavigationStack {
      list
        .searchable(text: $search, prompt: "Notes, hives and answers")
        .navigationTitle("History")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(for: ScanRecord.ID.self) { id in
          ScanDetailView(model: model, first: id)
        }
        .toolbar {
          ToolbarItem(placement: .topBarLeading) { menu }
          ToolbarItem(placement: .topBarTrailing) {
            Button("Done") { dismiss() }
          }
        }
        .confirmationDialog(
          deleting.count == 1 ? "Delete this scan?" : "Delete \(deleting.count) scans?",
          isPresented: Binding(get: { !deleting.isEmpty }, set: { if !$0 { deleting = [] } }),
          titleVisibility: .visible
        ) {
          Button("Delete", role: .destructive) {
            model.delete(deleting)
            deleting = []
          }
        } message: {
          Text("The photo and its record are removed from this phone. This cannot be undone.")
        }
    }
  }

  private var list: some View {
    List {
      Section {
        Picker("Show", selection: $filter) {
          ForEach(ScanFilter.allCases) { Text($0.label).tag($0) }
        }
        if !hives.isEmpty {
          Picker("Hive", selection: $hive) {
            Text("All hives").tag("")
            ForEach(hives, id: \.self) { Text($0).tag($0) }
          }
        }
        accuracy
      } footer: {
        footer
      }
      ForEach(ScanRecord.byDay(shown)) { day in
        Section {
          ForEach(day.records) { row($0) }
        } header: {
          Text(day.day.formatted(date: .abbreviated, time: .omitted))
        } footer: {
          Text(ScanRecord.daySummary(day.records))
        }
      }
    }
    .overlay {
      if shown.isEmpty {
        Text(model.allScans.isEmpty ? "No scans yet" : "No scans like that")
          .foregroundStyle(.secondary)
      }
    }
  }

  private var hives: [String] { ScanRecord.hives(model.allScans) }

  /// How far the answers can be trusted, going by the marks on the scans shown.
  @ViewBuilder private var accuracy: some View {
    let lines = ScanRecord.accuracy(shown)
    if !lines.isEmpty {
      DisclosureGroup("How often it was right") {
        ForEach(lines, id: \.self) { Text($0) }
        ForEach(ScanRecord.accuracyByModel(shown), id: \.self) { line in
          Text(line).foregroundStyle(.secondary)
        }
      }
    }
  }

  private var footer: some View {
    VStack(alignment: .leading) {
      if let summary = ScanRecord.markSummary(model.allScans) { Text(summary) }
      if model.unreadableScans > 0 {
        Text("\(model.unreadableScans) saved scans could not be read. Their files are still in the Scans folder.")
      }
    }
  }

  private var menu: some View {
    Menu("More") {
      ShareLink("Export scans as CSV", item: ScanRecord.scanCSV(shown))
      ShareLink("Export timings as CSV", item: ScanRecord.timingCSV(shown))
      // What the list shows, so a filter chooses what goes.
      Button("Delete the scans shown", role: .destructive) { deleting = shown }
    }
    .disabled(shown.isEmpty)
  }

  private func row(_ record: ScanRecord) -> some View {
    NavigationLink(value: record.id) {
      HStack(spacing: 12) {
        ScanPhotoView(record: record, maxPixelSize: 240)
          .frame(width: 64, height: 64)
        VStack(alignment: .leading, spacing: 4) {
          Text(record.assessment.verdict.title)
            .font(.headline)
          if let position = record.assessment.verdict.position {
            Text(Phrases.place(position))
              .font(.subheadline)
          }
          Text(
            "\(record.date.formatted(date: .omitted, time: .shortened)), \(record.costDollars.formatted(.currency(code: "USD")))"
          )
          .font(.subheadline)
          .foregroundStyle(.secondary)
        }
        Spacer()
        if let mark = record.mark {
          Text(mark == .right ? "Right" : "Wrong")
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }
      }
    }
    .swipeActions(edge: .leading, allowsFullSwipe: false) {
      Button("Right") { model.mark(record.id, as: .right) }
        .tint(.green)
      Button("Wrong") { model.mark(record.id, as: .wrong) }
        .tint(.orange)
    }
    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
      Button("Delete") { deleting = [record] }
        .tint(.red)
    }
  }
}

private struct ScanDetailView: View {
  @Bindable var model: SpotterModel
  /// The scan that was opened.
  let first: ScanRecord.ID
  /// The one moved on to with "Next not marked".
  @State private var later: ScanRecord.ID?
  @State private var note = ""
  @State private var showZoomed = false

  private var id: ScanRecord.ID { later ?? first }

  var body: some View {
    if let record = model.scan(id) {
      List {
        Section {
          ScanPhotoView(record: record, maxPixelSize: 2400)
            .listRowInsets(EdgeInsets())
            .onTapGesture { showZoomed = true }
            .accessibilityAddTraits(.isButton)
            .accessibilityHint("Opens the photo to enlarge it")
          Text(record.spoken)
            .font(.headline)
        }

        Section {
          Picker("Was this right?", selection: markBinding(record)) {
            Text("Not marked").tag(ScanRecord.Mark?.none)
            Text("Right").tag(ScanRecord.Mark?.some(.right))
            Text("Wrong").tag(ScanRecord.Mark?.some(.wrong))
          }
          .pickerStyle(.segmented)
          if record.mark == .wrong {
            Picker("What was it?", selection: wrongBinding(record)) {
              Text("Not said").tag(WrongReason?.none)
              ForEach(WrongReason.allCases) { Text($0.label).tag(WrongReason?.some($0)) }
            }
          }
          if let next = ScanRecord.nextUnmarked(after: id, in: model.allScans) {
            Button("Next not marked") { later = next }
          }
          TextField("Note, such as where she really was", text: $note, axis: .vertical)
            .onSubmit { model.setNote(id, to: note) }
          if record.photoFile != nil {
            Button("Search this photo again") { model.searchAgain(record) }
              .disabled(model.isScanning || model.needsApiKey)
          }
          if let url = ScanStore.photoURL(for: record) {
            ShareLink("Share the photo", item: url)
          }
          ShareLink("Share the record", item: ScanStore.recordURL(for: record))
        } footer: {
          Text("The photo and this record are saved in the Files app, under Queen Spotter, Scans. Marked scans can be copied from there into the evaluation set.")
        }

        if let dot = record.result.dot {
          Section("Paint dot") {
            LabeledContent("Colour", value: dot.dot.colour.rawValue.capitalized)
            LabeledContent("Where", value: Phrases.place(dot.position))
            if let answer = dot.result {
              VerifyRows(answer: answer)
            } else {
              Text("The model was not asked, or did not answer.")
                .foregroundStyle(.secondary)
            }
          }
        }

        ForEach(record.result.candidates.indices, id: \.self) { index in
          let candidate = record.result.candidates[index]
          Section("Candidate \(index + 1), \(Phrases.place(candidate.position))") {
            LabeledContent("First look", value: "\(candidate.kind.rawValue), \(candidate.confidence.rawValue)")
            if !candidate.reason.isEmpty {
              Text(candidate.reason)
            }
            if let answer = candidate.verify {
              VerifyRows(answer: answer)
            } else {
              Text("Not checked a second time.")
                .foregroundStyle(.secondary)
            }
          }
        }

        if let timings = record.timings {
          Section {
            if let slowest = timings.slowestStep {
              Text(slowest)
            }
            DisclosureGroup("Step by step") {
              ForEach(Array(timings.steps.enumerated()), id: \.offset) { _, step in
                LabeledContent(step.name, value: seconds(step.seconds))
              }
            }
            if !timings.requests.isEmpty {
              DisclosureGroup("Requests") {
                ForEach(Array(timings.requests.enumerated()), id: \.offset) { _, request in
                  LabeledContent(name(of: request), value: outcome(of: request))
                }
              }
            }
          } header: {
            Text("Where the time went")
          }
        }

        Section("Details") {
          LabeledContent("Time", value: record.date.formatted(date: .abbreviated, time: .standard))
          LabeledContent("Photo", value: record.source.label)
          if let hive = record.hive {
            LabeledContent("Hive", value: hive)
          }
          if let side = record.side {
            LabeledContent("Frame side of the session", value: "\(side)")
          }
          if let original = record.searchAgainOf.flatMap({ model.scan($0) }) {
            LabeledContent("First search said", value: original.spoken)
          }
          LabeledContent("Size", value: "\(record.result.photoSize.width) x \(record.result.photoSize.height)")
          LabeledContent("Photo arrived after", value: seconds(record.captureSeconds))
          LabeledContent("Answer after", value: seconds(record.totalSeconds))
          LabeledContent("Tiles sent", value: "\(record.tiles)")
          if let check = record.result.photoCheck {
            LabeledContent("Photo check", value: describe(check))
          }
          if record.result.softTilesDropped > 0 {
            LabeledContent("Blurred tiles left out", value: "\(record.result.softTilesDropped)")
          }
          if record.result.unclearTiles > 0 {
            LabeledContent("Tiles too unclear to read", value: "\(record.result.unclearTiles)")
          }
          if let failure = record.result.verifyFailure {
            LabeledContent("Second look failed", value: describe(failure))
          }
          if record.result.skippedForBudget {
            LabeledContent("Search", value: "Not run: spending limit reached")
          }
          LabeledContent("View", value: record.result.view.rawValue.replacingOccurrences(of: "_", with: " "))
          LabeledContent("Comb", value: record.result.comb.rawValue)
          if record.result.droppedCandidates > 0 {
            LabeledContent("Unusable boxes", value: "\(record.result.droppedCandidates)")
          }
          LabeledContent("Model", value: record.model)
          LabeledContent("Tokens", value: "\(record.result.usage.inputTokens) in, \(record.result.usage.outputTokens) out")
          LabeledContent("Cost") { Text(record.costDollars, format: .currency(code: "USD").precision(.fractionLength(3))) }
          if let version = record.appVersion {
            LabeledContent("App version", value: version)
          }
          if let version = record.promptVersion {
            LabeledContent("Prompt version", value: version)
          }
          if let requestID = record.timings?.requests.last(where: { $0.failure != nil })?.requestID {
            LabeledContent("Failed request", value: requestID)
              .textSelection(.enabled)
          }
          if let failure = record.result.failure {
            LabeledContent("Problem", value: describe(failure))
          }
        }
      }
      .navigationTitle(record.assessment.verdict.title)
      .navigationBarTitleDisplayMode(.inline)
      .onAppear { note = record.note ?? "" }
      .onDisappear { model.setNote(id, to: note) }
      .onChange(of: id) { old, new in
        model.setNote(old, to: note)
        note = model.scan(new)?.note ?? ""
      }
      .fullScreenCover(isPresented: $showZoomed) {
        ZoomedPhotoView(record: record)
      }
    } else {
      Text("This scan is no longer in the history.")
        .foregroundStyle(.secondary)
    }
  }

  private func markBinding(_ record: ScanRecord) -> Binding<ScanRecord.Mark?> {
    Binding(
      get: { model.scan(record.id)?.mark },
      set: { model.mark(record.id, as: $0) })
  }

  private func wrongBinding(_ record: ScanRecord) -> Binding<WrongReason?> {
    Binding(
      get: { model.scan(record.id)?.wrongBecause },
      set: { model.setWrongReason(record.id, to: $0) })
  }

  private func seconds(_ value: TimeInterval) -> String {
    "\(value.formatted(.number.precision(.fractionLength(1)))) s"
  }

  private func name(of request: RequestTiming) -> String {
    switch request.pass {
    case .locate: return "Tile \(request.tile ?? 0)"
    case .verify: return "Second look"
    case .confirmDot: return "Paint dot check"
    }
  }

  /// "4.1 s", with what went wrong or how many tries it took when that is worth saying.
  private func outcome(of request: RequestTiming) -> String {
    var text = seconds(request.seconds)
    if let failure = request.failure { text += ", \(failure)" }
    if request.tries > 1 { text += ", \(request.tries) tries" }
    return text
  }

  /// The phone's own judgement of the photo, with the sharpness figure it went by.
  private func describe(_ check: PhotoAssessment) -> String {
    let figure = "sharpness \(Int(check.sharpness)), needs \(Int(Tuning.photoMinSharpness))"
    switch check.quality {
    case .good: return "Good (\(figure))"
    case .blurred: return "Blurred (\(figure))"
    case .tooDark: return "Too dark"
    case .tooBright: return "Too bright"
    case .notComb: return "No comb in view"
    }
  }

  private func describe(_ failure: ClaudeFailure) -> String {
    switch failure {
    case .badKey: return "API key missing or rejected"
    case .rateLimited: return "Rate limited"
    case .http(402, let message): return "Out of credit: \(message)"
    case .http(let status, let message): return "Error \(status): \(message)"
    case .refused: return "The model declined"
    case .truncated: return "Answer cut short"
    case .unreadable(let why): return "Unreadable answer: \(why)"
    case .noConnection: return "No signal"
    case .timedOut: return "The answer took too long"
    }
  }
}

/// Claude's second-look answer, as rows of a list section.
private struct VerifyRows: View {
  let answer: VerifyResult

  var body: some View {
    LabeledContent(
      "Second look",
      value: "\(answer.label.rawValue.replacingOccurrences(of: "_", with: " ")), \(answer.confidence.rawValue)")
    if answer.markVisible {
      LabeledContent("Paint mark", value: answer.markColour?.rawValue.capitalized ?? "Seen, colour unclear")
    }
    if !answer.reason.isEmpty {
      Text(answer.reason)
    }
  }
}
