import QueenCore
import SwiftUI

/// Every scan of the session, newest first. This is how the wearer learns
/// whether to trust the app: each scan shows the photo, where the app looked
/// and what Claude said about it, and can be marked right or wrong.
struct HistoryView: View {
  @Bindable var model: SpotterModel
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    NavigationStack {
      List(model.history) { record in
        NavigationLink(value: record.id) {
          HStack(spacing: 12) {
            ScanPhotoView(record: record, maxPixelSize: 240)
              .frame(width: 64, height: 64)
            VStack(alignment: .leading, spacing: 4) {
              Text(record.assessment.verdict.title)
                .font(.headline)
              Text(record.date.formatted(date: .omitted, time: .standard))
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
      }
      .overlay {
        if model.history.isEmpty {
          Text("No scans yet")
            .foregroundStyle(.secondary)
        }
      }
      .navigationTitle("History")
      .navigationBarTitleDisplayMode(.inline)
      .navigationDestination(for: ScanRecord.ID.self) { id in
        ScanDetailView(model: model, id: id)
      }
      .toolbar {
        Button("Done") { dismiss() }
      }
    }
  }
}

private struct ScanDetailView: View {
  @Bindable var model: SpotterModel
  let id: ScanRecord.ID

  var body: some View {
    if let record = model.history.first(where: { $0.id == id }) {
      List {
        Section {
          ScanPhotoView(record: record, maxPixelSize: 2400)
            .listRowInsets(EdgeInsets())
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
          if let url = ScanStore.photoURL(for: record) {
            ShareLink("Share the photo", item: url)
          }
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
              Text("Claude was not asked, or did not answer.")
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

        Section("Details") {
          LabeledContent("Time", value: record.date.formatted(date: .abbreviated, time: .standard))
          LabeledContent("Photo", value: record.source.label)
          LabeledContent("Size", value: "\(record.result.photoSize.width) x \(record.result.photoSize.height)")
          LabeledContent("Photo arrived after", value: seconds(record.captureSeconds))
          LabeledContent("Answer after", value: seconds(record.totalSeconds))
          LabeledContent("Tiles sent", value: "\(record.tiles)")
          LabeledContent("View", value: record.result.view.rawValue.replacingOccurrences(of: "_", with: " "))
          LabeledContent("Comb", value: record.result.comb.rawValue)
          LabeledContent("Model", value: record.model)
          LabeledContent("Tokens", value: "\(record.result.usage.inputTokens) in, \(record.result.usage.outputTokens) out")
          LabeledContent("Cost") { Text(record.costDollars, format: .currency(code: "USD").precision(.fractionLength(3))) }
          if let failure = record.result.failure {
            LabeledContent("Problem", value: describe(failure))
          }
        }
      }
      .navigationTitle(record.assessment.verdict.title)
      .navigationBarTitleDisplayMode(.inline)
    } else {
      Text("This scan is no longer in the history.")
        .foregroundStyle(.secondary)
    }
  }

  private func markBinding(_ record: ScanRecord) -> Binding<ScanRecord.Mark?> {
    Binding(
      get: { model.history.first(where: { $0.id == record.id })?.mark },
      set: { model.mark(record.id, as: $0) })
  }

  private func seconds(_ value: TimeInterval) -> String {
    "\(value.formatted(.number.precision(.fractionLength(1)))) s"
  }

  private func describe(_ failure: ClaudeFailure) -> String {
    switch failure {
    case .badKey: return "API key missing or rejected"
    case .rateLimited: return "Rate limited"
    case .http(let status, let message): return "Error \(status): \(message)"
    case .refused: return "Claude declined"
    case .truncated: return "Answer cut short"
    case .unreadable(let why): return "Unreadable answer: \(why)"
    case .noConnection: return "No signal"
    case .timedOut: return "Claude took too long to answer"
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
