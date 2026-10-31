import MochiKit
import SwiftUI

/// Developer settings: which broker mints sessions, and the voice mode.
struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""

    var body: some View {
        @Bindable var model = model
        NavigationStack {
            Form {
                Section {
                    TextField("Session URL", text: $address)
                        .keyboardType(.URL)
                        .textContentType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onSubmit(save)
                    Button("Use default") { address = AppModel.defaultSessionURL.absoluteString }
                } header: {
                    Text("Session broker")
                } footer: {
                    Text("A backend that holds the API key and returns a short-lived voice session. On a device, use your Mac's address instead of localhost.")
                }

                Section {
                    Picker("Voice mode", selection: $model.voiceMode) {
                        Text("Standard").tag(VoiceMode.standard)
                        Text("Realtime").tag(VoiceMode.realtime)
                    }
                } footer: {
                    Text("Standard sends emotion cues with each reply. Takes effect from the next call.")
                }
            }
            .navigationTitle(Text("Developer settings"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        save()
                        dismiss()
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .onAppear { address = model.sessionURL.absoluteString }
    }

    private func save() {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), let scheme = url.scheme, ["http", "https"].contains(scheme), url.host() != nil else { return }
        model.sessionURL = url
    }
}
