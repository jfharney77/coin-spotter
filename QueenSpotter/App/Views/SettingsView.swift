import PhotosUI
import QueenCore
import SwiftUI

struct SettingsView: View {
  @Bindable var model: SpotterModel
  @Environment(\.dismiss) private var dismiss
  @State private var pickedPhoto: PhotosPickerItem?
  @State private var confirmDisconnect = false
  @State private var confirmReset = false
  @State private var confirmStrays = false

  var body: some View {
    NavigationStack {
      Form {
        Section {
          Picker("Provider", selection: $model.provider) {
            ForEach(LLMProvider.allCases, id: \.self) { Text($0.displayName).tag($0) }
          }
          if model.provider == .openRouter {
            SecureField("OpenRouter API key", text: $model.openRouterKey)
              .textInputAutocapitalization(.never)
              .autocorrectionDisabled()
            TextField("Model", text: $model.openRouterModel, prompt: Text(Tuning.openRouterDefaultModel))
              .textInputAutocapitalization(.never)
              .autocorrectionDisabled()
          } else {
            SecureField("Anthropic API key", text: $model.apiKey)
              .textInputAutocapitalization(.never)
              .autocorrectionDisabled()
            Picker("Model", selection: $model.claudeModel) {
              ForEach(ClaudeModel.allCases, id: \.self) { Text($0.displayName).tag($0) }
            }
          }
          keyRows
        } footer: {
          if model.provider == .openRouter {
            Text("Each photo is sent through OpenRouter to the model named here, which must accept images and JSON schema output. Photo tiles are sized for Claude; other models may shrink them and miss the queen. The key is stored in the iOS Keychain. The cost is the figure OpenRouter reports.")
          } else {
            Text("Each photo is sent to Claude to find the queen. The key is stored in the iOS Keychain. The cost is worked out from the tokens each reply reports.")
          }
        }

        hiveSection

        spendingSection

        markSection

        Section {
          Toggle("Take photos automatically", isOn: $model.automaticCapture)
          Picker("Photo", selection: $model.photoPath) {
            ForEach(PhotoPathChoice.allCases) { Text($0.label).tag($0) }
          }
          Toggle("Check each photo before sending", isOn: $model.checkPhotoQuality)
        } footer: {
          Text("Automatic capture takes a photo when the frame is close, sharp and held still. With it off, use Scan now. Automatic photo tries the full-size photo first, then a stream photo, then a video frame, which is only good enough for paint dots. The photo check retakes a blurred, dark or washed-out photo without sending it. Its blur threshold has not been set on real glasses photos: if every photo is called blurred, turn it off.")
        }

        speedSection

        soundSection

        savedScansSection

        Section {
          Toggle(
            "Use phone camera as glasses",
            isOn: Binding(
              get: { model.testModeOn },
              set: { on in Task { await model.setTestMode(on) } }))
          PhotosPicker(selection: $pickedPhoto, matching: .images) {
            Text("Scan a photo from the library")
          }
        } header: {
          Text("Test mode")
        } footer: {
          Text("The first simulates a pair of glasses with the phone's back camera. The second runs any saved picture of a frame through the same search and speaks the result.")
        }

        endSections
      }
      .navigationTitle("Settings")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        Button("Done") { dismiss() }
      }
      .onChange(of: pickedPhoto) { _, item in
        guard let item else { return }
        pickedPhoto = nil
        Task {
          if let data = try? await item.loadTransferable(type: Data.self) {
            model.scanLibraryPhoto(data)
            dismiss()
          } else {
            // Usually a picture kept in iCloud, with no signal to fetch it.
            // The alert belongs to the screen underneath, so it waits until
            // this one has closed.
            dismiss()
            try? await Task.sleep(nanoseconds: 700_000_000)
            model.reportText("That picture could not be opened. If it is in iCloud, try again with a signal.")
          }
        }
      }
    }
  }

  private static var recentYears: [Int] {
    let year = Calendar(identifier: .gregorian).component(.year, from: Date())
    return (0..<5).map { year - $0 }
  }

  /// What looks wrong with the key, a free test of it, and where to get one.
  @ViewBuilder private var keyRows: some View {
    if let problem = model.keyProblem {
      Text(problem)
        .foregroundStyle(.orange)
    }
    if model.needsApiKey {
      if model.provider == .openRouter, let url = URL(string: "https://openrouter.ai/settings/keys") {
        Link("Get an OpenRouter key", destination: url)
      } else if let url = URL(string: "https://platform.claude.com/settings/keys") {
        Link("Get an Anthropic key", destination: url)
      }
    } else {
      Button(model.checkingKey ? "Testing the key" : "Test the key") { model.testKey() }
        .disabled(model.checkingKey)
      if let check = model.keyCheck {
        Text(check.sentence)
          .foregroundStyle(.secondary)
      }
    }
  }

  /// Disconnecting and resetting, each confirmed first.
  @ViewBuilder private var endSections: some View {
    if model.isRegistered && !model.testModeOn {
      Section {
        Button("Disconnect glasses", role: .destructive) { confirmDisconnect = true }
          .confirmationDialog(
            "Disconnect the glasses?", isPresented: $confirmDisconnect, titleVisibility: .visible
          ) {
            Button("Disconnect", role: .destructive) {
              model.disconnectGlasses()
              dismiss()
            }
          } message: {
            Text("To use them again you approve Queen Spotter in the Meta AI app.")
          }
      }
    }

    Section {
      Button("Reset settings", role: .destructive) { confirmReset = true }
        .confirmationDialog("Reset settings?", isPresented: $confirmReset, titleVisibility: .visible) {
          Button("Reset", role: .destructive) { model.resetSettings() }
        }
    } footer: {
      Text("Puts every setting back as it was on a new install. Your API keys and saved scans are kept.")
    }
  }

  private var hiveSection: some View {
    Section {
      TextField("Hive, such as Garden 2", text: $model.hive)
    } footer: {
      Text("Kept with each scan, so History can show one hive at a time.")
    }
  }

  private var markSection: some View {
    Section {
      Toggle("My queen is marked", isOn: $model.queenMarked)
      if model.queenMarked {
        Picker("Mark colour", selection: $model.markColour) {
          Text("Any colour").tag(MarkColour.any)
          ForEach(MarkColour.paints, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
        }
        Menu("Choose by the year she was born") {
          ForEach(Self.recentYears, id: \.self) { year in
            Button("\(String(year)), \(MarkColour.forBirthYear(year).rawValue)") {
              model.markColour = MarkColour.forBirthYear(year)
            }
          }
        }
      }
    } footer: {
      Text("A paint dot is the surest sign. Naming the colour stops other pale or bright specks being mistaken for it.")
    }
  }

  private var soundSection: some View {
    Section {
      Toggle("Speak hints", isOn: $model.speakHints)
      Toggle("Short answers", isOn: $model.briefSpeech)
      Toggle("Sound while searching", isOn: $model.workingSound)
      Picker("Speaking speed", selection: $model.speechSpeed) {
        ForEach(SpeechSpeed.allCases) { Text($0.label).tag($0) }
      }
      Button("Play a test announcement") { model.testAnnouncement() }
      if let output = model.audioOutput {
        LabeledContent("Sound goes to", value: output)
      }
    } header: {
      Text("Sound")
    } footer: {
      Text("Hints say why no photo is being taken, such as \u{201C}Move closer\u{201D}. The test plays a tick and a sentence, which you should hear through the glasses while you are wearing them.")
    }
  }

  private var savedScansSection: some View {
    Section {
      Picker("Keep scans", selection: $model.retention) {
        ForEach(ScanRetention.allCases) { Text($0.label).tag($0) }
      }
      LabeledContent("Saved scans", value: "\(model.allScans.count)")
      LabeledContent("Space used", value: Int64(model.savedBytes).formatted(.byteCount(style: .file)))
      if !model.strayPhotos.isEmpty {
        Button("Delete photos with no record (\(model.strayPhotos.count))", role: .destructive) { confirmStrays = true }
          .confirmationDialog("Delete these photos?", isPresented: $confirmStrays, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { model.deleteStrayPhotos() }
          } message: {
            Text("They are in the Scans folder but belong to no scan, so History cannot show them. This cannot be undone.")
          }
      }
    } header: {
      Text("Saved scans")
    } footer: {
      Text("With 30 or 90 days, older scans are deleted each time the app opens. Scans you marked or wrote a note on are always kept.")
    }
  }

  // The sections below are properties of their own to keep `body` small
  // enough for the compiler to type-check quickly.

  /// Limits, and what has been spent against them.
  @ViewBuilder private var spendingSection: some View {
    Section {
      LabeledContent("Limit for one session, dollars") {
        TextField("0", value: $model.sessionBudget, format: .number.precision(.fractionLength(0...2)))
          .keyboardType(.decimalPad)
          .multilineTextAlignment(.trailing)
      }
      LabeledContent("Limit for one month, dollars") {
        TextField("0", value: $model.monthBudget, format: .number.precision(.fractionLength(0...2)))
          .keyboardType(.decimalPad)
          .multilineTextAlignment(.trailing)
      }
      LabeledContent("Spent this session") {
        Text(model.sessionCost, format: .currency(code: "USD"))
      }
      LabeledContent("Spent this month") {
        Text(model.monthCost, format: .currency(code: "USD"))
      }
      if let projected = model.projectedMonth {
        LabeledContent("This month at this rate") {
          Text(projected, format: .currency(code: "USD"))
        }
      }
      if model.monthBudget > 0, let next = model.nextMonth {
        LabeledContent("Month starts again", value: next.formatted(.dateTime.day().month(.wide)))
      }
      if model.searchCost > 0 {
        LabeledContent("A full search costs about") {
          Text(model.searchCost, format: .currency(code: "USD"))
        }
      }
      if let left = model.searchesLeft {
        LabeledContent("Full searches left", value: "\(left)")
      }
      spendingTables
      if model.sessionCost > 0 {
        Button("Start the session count again") { model.startNewSpendingSession() }
      }
    } header: {
      Text("Spending")
    } footer: {
      Text("You hear a warning at \(Int(Tuning.budgetWarnFraction * 100)) percent of a limit. At the limit, full searches stop and only a paint dot is still checked, which costs under a cent. Past it, scanning stops. Enter 0 for no limit. A session lasts until the app is closed or you start its count again.")
    }
  }

  /// The same money cut four ways, and as a file.
  @ViewBuilder private var spendingTables: some View {
    if !model.passCosts.isEmpty {
      DisclosureGroup("This session by request") {
        passRow("Searching tiles", .locate)
        passRow("Second looks", .verify)
        passRow("Paint dot checks", .confirmDot)
      }
    }
    if !model.dayCosts.isEmpty {
      DisclosureGroup("By day") {
        ForEach(model.dayCosts) { day in
          LabeledContent(day.day.formatted(date: .abbreviated, time: .omitted)) {
            Text(day.dollars, format: .currency(code: "USD"))
          }
        }
      }
      DisclosureGroup("By month") {
        ForEach(model.monthCosts) { month in
          LabeledContent(month.day.formatted(.dateTime.month(.wide).year())) {
            Text(month.dollars, format: .currency(code: "USD"))
          }
        }
      }
      if model.modelCosts.count > 1 {
        DisclosureGroup("This month by model") {
          ForEach(model.modelCosts) { row in
            LabeledContent(row.name) {
              Text(row.dollars, format: .currency(code: "USD"))
            }
          }
        }
      }
      ShareLink("Export spending as CSV", item: model.spendingCSV())
    }
  }

  private func passRow(_ name: String, _ pass: ScanPass) -> some View {
    LabeledContent(name) {
      Text(model.passCosts[pass] ?? 0, format: .currency(code: "USD").precision(.fractionLength(3)))
    }
  }

  /// How long this session's scans took, against the targets.
  @ViewBuilder private var speedSection: some View {
    if !model.history.isEmpty {
      Section {
        ForEach(model.timingLines, id: \.self) { Text($0) }
        ShareLink("Export timings as CSV", item: ScanRecord.timingCSV(model.history))
        ShareLink("Export camera measurements as CSV", item: model.measurementsCSV())
      } header: {
        Text("Speed this session")
      } footer: {
        Text("Seconds from the capture tick to the verdict. Each scan in History shows where its time went.")
      }
    }
  }
}
