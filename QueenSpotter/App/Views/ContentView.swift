import MWDATCamera
import MWDATCore
import QueenCore
import SwiftUI

struct ContentView: View {
  @Bindable var model: SpotterModel
  @State private var showSettings = false
  @State private var showHistory = false

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: 20) {
          if model.isRegistered {
            spotter
          } else {
            connect
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
      }
      .navigationTitle("Queen Spotter")
      .toolbar {
        ToolbarItem(placement: .topBarLeading) {
          Button("History") { showHistory = true }
            .disabled(model.history.isEmpty)
        }
        ToolbarItem(placement: .topBarTrailing) {
          Button("Settings") { showSettings = true }
        }
      }
      .sheet(isPresented: $showSettings) {
        SettingsView(model: model)
      }
      .sheet(isPresented: $showHistory) {
        HistoryView(model: model)
      }
      .alert("Allow camera access", isPresented: $model.askBeforeCameraPermission) {
        Button("Continue") { Task { await model.requestCameraPermission() } }
        Button("Cancel", role: .cancel) { model.stop() }
      } message: {
        Text("The Meta AI app will open so you can let Queen Spotter use the glasses camera.")
      }
    }
  }

  private var connect: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Connect your Meta glasses to begin. The Meta AI app will open and ask you to approve Queen Spotter.")
      Button(model.registrationState == .registering ? "Connecting" : "Connect glasses") {
        model.connectGlasses()
      }
      .buttonStyle(.borderedProminent)
      .disabled(model.registrationState == .registering)

      Text("No glasses to hand? Settings has a test mode, and can scan a photo from your library.")
        .foregroundStyle(.secondary)
      if let record = model.lastRecord {
        lastScan(record)
      }
    }
  }

  private var spotter: some View {
    VStack(alignment: .leading, spacing: 20) {
      VStack(alignment: .leading, spacing: 4) {
        Text(connection)
          .font(.subheadline)
          .foregroundStyle(.secondary)
        Text(model.activity)
          .font(.headline)
        if model.streamState == .streaming, !model.isScanning, let reason = model.gate?.reason {
          Text(Phrases.coaching(for: reason))
            .foregroundStyle(.secondary)
        }
      }

      if model.needsApiKey {
        Text("Add your Anthropic API key in Settings. Until then only paint dots are spotted, as a possible marked queen.")
          .foregroundStyle(.secondary)
      }
      if !model.hasActiveDevice && !model.isRunning {
        Text("Put on your glasses and make sure they are connected in the Meta AI app.")
          .foregroundStyle(.secondary)
      }

      HStack(spacing: 12) {
        Button(model.isRunning ? "Stop" : "Start") {
          if model.isRunning { model.stop() } else { model.start() }
        }
        .buttonStyle(.borderedProminent)
        .tint(model.isRunning ? .red : .accentColor)

        if model.streamState == .streaming {
          Button("Scan now") { model.scanNow() }
            .buttonStyle(.bordered)
            .disabled(model.isScanning)
        }
      }
      .controlSize(.large)

      if let record = model.lastRecord {
        lastScan(record)
      } else if let preview = model.preview {
        Image(uiImage: preview)
          .resizable()
          .aspectRatio(contentMode: .fit)
          .clipShape(RoundedRectangle(cornerRadius: 12))
          .accessibilityLabel("Live view from the glasses")
      }

      if model.isRunning || model.framesAnalyzed > 0 || !model.history.isEmpty {
        Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 6) {
          GridRow { Text("Frames checked"); Text("\(model.framesAnalyzed)") }
          GridRow { Text("Scans"); Text("\(model.history.count)") }
          GridRow { Text("Requests to Claude"); Text("\(model.claudeRequests)") }
          GridRow { Text("Cost this session"); Text(model.sessionCost, format: .currency(code: "USD")) }
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
      }
    }
  }

  private func lastScan(_ record: ScanRecord) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      ScanPhotoView(record: record)
      Text(record.spoken)
        .font(.headline)
      Text("\(record.date.formatted(date: .omitted, time: .standard)), \(record.source.label.lowercased())")
        .font(.subheadline)
        .foregroundStyle(.secondary)
    }
  }

  /// The connection state in words.
  private var connection: String {
    switch model.sessionState {
    case .idle, .stopped:
      return model.hasActiveDevice ? "Glasses connected" : "Glasses not connected"
    case .starting:
      return "Connecting"
    case .stopping:
      return "Stopping"
    case .paused:
      return "Paused"
    case .started:
      switch model.streamState {
      case .streaming: return "Streaming"
      case .paused: return "Paused"
      case .stopped, .stopping: return "Camera off"
      case .waitingForDevice: return "Waiting for the glasses"
      case .starting: return "Starting the camera"
      }
    }
  }
}
