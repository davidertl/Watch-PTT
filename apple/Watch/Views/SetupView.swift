import SwiftUI
import WatchPTTKit

/// Setup (PROTOCOL 5): automatic transfer from the iPhone or pairing code.
struct SetupView: View {
    @Environment(WatchAppModel.self) private var model
    @State private var editingServer = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    if let reason = model.signOutReason {
                        Text(verbatim: UserMessages.text(for: reason))
                            .font(.footnote)
                            .foregroundStyle(.orange)
                    }
                    content
                    if let error = model.setup.error {
                        Text(verbatim: error)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                    Divider()
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Server")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Text(verbatim: model.serverURLString)
                            .font(.caption2)
                        Button {
                            editingServer = true
                        } label: {
                            Text("Change server")
                        }
                        .font(.footnote)
                    }
                }
            }
            .navigationTitle(Text(verbatim: "Watch-PTT"))
            .sheet(isPresented: $editingServer) {
                ServerEntryView(initial: model.serverURLString) { input in
                    model.setServer(input)
                }
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch model.setup.step {
        case .waiting:
            Text("On your iPhone, open Watch-PTT and tap “Connect watch”. The watch signs in automatically.")
                .font(.footnote)
            Button {
                model.startPairing()
            } label: {
                Label("Pairing code", systemImage: "number")
            }
            Text("Without an iPhone (or with an Android phone): show a pairing code and enter it in the phone app.")
                .font(.caption2)
                .foregroundStyle(.secondary)
        case .enrolling:
            HStack {
                ProgressView()
                Text("Signing in…")
            }
        case .pairing(let code, let expiresAt):
            Text("Pairing code")
                .font(.footnote)
                .foregroundStyle(.secondary)
            Text(verbatim: formatted(code))
                .font(.system(size: 30, weight: .bold, design: .monospaced))
                .frame(maxWidth: .infinity)
                .accessibilityLabel(Text(verbatim: code.map(String.init).joined(separator: " ")))
            Text("Enter this code in the phone app: Connect watch → Pairing code.")
                .font(.caption2)
            if expiresAt > Date() {
                HStack(spacing: 4) {
                    Text("Valid for")
                    Text(timerInterval: Date()...expiresAt, countsDown: true)
                        .monospacedDigit()
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
            Button(role: .cancel) {
                model.cancelPairing()
            } label: {
                Text("Cancel")
            }
        case .pairingExpired:
            Text("The code has expired.")
                .font(.footnote)
            Button {
                model.startPairing()
            } label: {
                Text("New code")
            }
        }
    }

    private func formatted(_ code: String) -> String {
        guard code.count == 6 else { return code }
        return "\(code.prefix(3)) \(code.suffix(3))"
    }
}

/// Server address input (watch text input).
struct ServerEntryView: View {
    let onSave: (String) -> Bool

    @Environment(\.dismiss) private var dismiss
    @State private var text: String
    @State private var invalid = false

    init(initial: String, onSave: @escaping (String) -> Bool) {
        self.onSave = onSave
        _text = State(initialValue: initial)
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 6) {
                TextField(text: $text) {
                    Text(verbatim: AppConstants.defaultServerURL)
                }
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                if invalid {
                    Text("Invalid server address. Use https://")
                        .font(.caption2)
                        .foregroundStyle(.red)
                }
                Button {
                    if onSave(text) {
                        dismiss()
                    } else {
                        invalid = true
                    }
                } label: {
                    Text("Save")
                }
                Button {
                    text = AppConstants.defaultServerURL
                } label: {
                    Text("Default server")
                }
                .font(.footnote)
            }
        }
    }
}
