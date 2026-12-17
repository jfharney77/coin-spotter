import AppIntents
import QueenCore

// What can be asked of the app by voice. The phone is in a pocket under a bee
// suit and the gloves are sticky, so "Scan now" on the screen is out of reach
// just when it is wanted.

struct ScanNowIntent: AppIntent {
  static let title: LocalizedStringResource = "Scan now"
  static let description = IntentDescription("Takes a photo through the glasses and looks for the queen.")

  @MainActor
  func perform() async throws -> some IntentResult & ProvidesDialog {
    guard let model = SpotterModel.current, model.isStreaming else {
      return .result(dialog: "Queen Spotter is not watching. Open it and press Start.")
    }
    model.scanNow()
    return .result(dialog: "Scanning")
  }
}

struct LastAnswerIntent: AppIntent {
  static let title: LocalizedStringResource = "Repeat the last answer"
  static let description = IntentDescription("Says again what the last scan found.")

  @MainActor
  func perform() async throws -> some IntentResult & ProvidesDialog {
    let spoken = SpotterModel.current?.lastRecord?.spoken ?? "Nothing has been scanned yet."
    return .result(dialog: IntentDialog(stringLiteral: spoken))
  }
}

struct LastSightingIntent: AppIntent {
  static let title: LocalizedStringResource = "Where was the queen?"
  static let description = IntentDescription("Says when and where the queen was last seen.")

  @MainActor
  func perform() async throws -> some IntentResult & ProvidesDialog {
    let summary = SpotterModel.current.flatMap { ScanRecord.spokenSummary($0.history) }
    return .result(dialog: IntentDialog(stringLiteral: summary ?? "Nothing has been scanned yet."))
  }
}

struct SpotterShortcuts: AppShortcutsProvider {
  static var appShortcuts: [AppShortcut] {
    AppShortcut(
      intent: ScanNowIntent(),
      phrases: ["Scan with \(.applicationName)", "\(.applicationName) scan now"],
      shortTitle: "Scan now", systemImageName: "viewfinder")
    AppShortcut(
      intent: LastAnswerIntent(),
      phrases: ["Repeat \(.applicationName)", "What did \(.applicationName) say"],
      shortTitle: "Repeat", systemImageName: "repeat")
    AppShortcut(
      intent: LastSightingIntent(),
      phrases: ["Where was the queen in \(.applicationName)"],
      shortTitle: "Last seen", systemImageName: "clock")
  }
}
