import PhotosUI
import QueenCore
import SwiftUI

struct SettingsView: View {
  @Bindable var model: SpotterModel
  @Environment(\.dismiss) private var dismiss
  @State private var pickedPhoto: PhotosPickerItem?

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
          LabeledContent("Cost this session") {
            Text(model.sessionCost, format: .currency(code: "USD"))
          }
        } footer: {
          if model.provider == .openRouter {
            Text("Each photo is sent through OpenRouter to the model named here, which must accept images and JSON schema output. Photo tiles are sized for Claude; other models may shrink them and miss the queen. The key is stored in the iOS Keychain. The cost is the figure OpenRouter reports.")
          } else {
            Text("Each photo is sent to Claude to find the queen. The key is stored in the iOS Keychain. The cost is worked out from the tokens each reply reports.")
          }
        }

        Section {
          Toggle("My queen is marked", isOn: $model.queenMarked)
          if model.queenMarked {
            Picker("Mark colour", selection: $model.markColour) {
              Text("Any colour").tag(MarkColour.any)
              ForEach(MarkColour.paints, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
            }
          }
        } footer: {
          Text("A paint dot is the surest sign. Naming the colour stops other pale or bright specks being mistaken for it.")
        }

        Section {
          Toggle("Take photos automatically", isOn: $model.automaticCapture)
          Picker("Photo", selection: $model.photoPath) {
            ForEach(PhotoPathChoice.allCases) { Text($0.label).tag($0) }
          }
        } footer: {
          Text("Automatic capture takes a photo when the frame is close, sharp and held still. With it off, use Scan now. Automatic photo tries the full-size photo first, then a stream photo, then a video frame, which is only good enough for paint dots.")
        }

        Section {
          Button("Play a test announcement") { model.testAnnouncement() }
        } footer: {
          Text("You should hear a tick and a sentence through the glasses while you are wearing them.")
        }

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

        if model.isRegistered && !model.testModeOn {
          Section {
            Button("Disconnect glasses", role: .destructive) {
              model.disconnectGlasses()
              dismiss()
            }
          }
        }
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
          }
        }
      }
    }
  }
}
