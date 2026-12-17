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
            .disabled(model.allScans.isEmpty)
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
        if model.isScanning, let started = model.scanStartedAt {
          TimelineView(.periodic(from: started, by: 1)) { context in
            Text("\(max(Int(context.date.timeIntervalSince(started)), 0)) s")
              .monospacedDigit()
              .foregroundStyle(.secondary)
          }
          .accessibilityHidden(true)
        }
        if model.streamState == .streaming, !model.isScanning, let reason = model.gate?.reason {
          Text(Phrases.coaching(for: reason))
            .foregroundStyle(.secondary)
        }
      }

      if model.needsApiKey {
        Text("Add your API key in Settings. Photos cannot be searched without one.")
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

      // The last answer first, and the live view under it, so the aim can
      // still be checked after the first scan.
      if let record = model.lastRecord {
        lastScan(record)
      }
      if let line = lastSeen {
        Text(line)
          .foregroundStyle(.secondary)
      }
      if let preview = model.preview {
        LivePreview(image: preview, dots: model.dots)
      }
      if let metrics = model.gate?.metrics {
        DisclosureGroup("Measurements") {
          if let summary = model.gateSummary {
            Text(summary)
              .frame(maxWidth: .infinity, alignment: .leading)
          }
          ForEach(SceneGate.readings(metrics)) { reading in
            LabeledContent(reading.name) {
              Text("\(reading.value), needs \(reading.needs)")
                .foregroundStyle(reading.passes ? Color.secondary : Color.orange)
            }
          }
        }
        .font(.subheadline)
        .monospacedDigit()
      }

      if model.isRunning || model.framesAnalyzed > 0 || !model.history.isEmpty {
        Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 6) {
          GridRow { Text("Frames checked"); Text("\(model.framesAnalyzed)") }
          GridRow { Text("Scans"); Text("\(model.history.count)") }
          GridRow { Text("Requests to \(model.provider.displayName)"); Text("\(model.claudeRequests)") }
          GridRow { Text("Cost this session"); Text(model.sessionCost, format: .currency(code: "USD")) }
          if let left = model.searchesLeft {
            GridRow { Text("Full searches left"); Text("\(left)") }
          }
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
      Text(caption(record))
        .font(.subheadline)
        .foregroundStyle(.secondary)
      HStack(spacing: 12) {
        Button("Say it again") { model.repeatLastAnswer() }
        if ScanFilter.notSearched.includes(record), record.photoFile != nil {
          Button("Search this photo again") { model.searchAgain(record) }
            .disabled(model.isScanning)
        }
      }
      .buttonStyle(.bordered)
    }
  }

  private func caption(_ record: ScanRecord) -> String {
    var line = "\(record.date.formatted(date: .omitted, time: .standard)), \(record.source.label.lowercased())"
    if let side = record.side { line += ", frame side \(side)" }
    return line
  }

  /// Where she was last seen this session, when the newest scan is not it.
  private var lastSeen: String? {
    guard let sighting = ScanRecord.lastSighting(model.history), sighting.id != model.lastRecord?.id,
      let position = sighting.assessment.verdict.position
    else { return nil }
    let time = sighting.date.formatted(date: .omitted, time: .shortened)
    var line = "She was last seen at \(time), \(Phrases.place(position))"
    if let side = sighting.side { line += ", on frame side \(side)" }
    return line + "."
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

/// The live view from the glasses, with a ring round each paint dot seen in it.
private struct LivePreview: View {
  let image: UIImage
  let dots: [DotCandidate]

  var body: some View {
    Image(uiImage: image)
      .resizable()
      .aspectRatio(contentMode: .fit)
      .overlay {
        GeometryReader { geometry in
          ForEach(dots.indices, id: \.self) { index in
            ring(for: dots[index], in: geometry.size)
          }
        }
      }
      .clipShape(RoundedRectangle(cornerRadius: 12))
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(
        dots.isEmpty ? "Live view from the glasses" : "Live view from the glasses, with a paint dot in it")
  }

  private func ring(for dot: DotCandidate, in size: CGSize) -> some View {
    let sx = size.width / CGFloat(max(dot.imageSize.width, 1))
    let sy = size.height / CGFloat(max(dot.imageSize.height, 1))
    let side = CGFloat(dot.diameter) * sx + 20
    return Circle()
      .stroke(Color.cyan, lineWidth: 2)
      .frame(width: side, height: side)
      .position(x: CGFloat(dot.x) * sx, y: CGFloat(dot.y) * sy)
  }
}
