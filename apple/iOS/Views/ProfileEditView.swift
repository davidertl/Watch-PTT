import SwiftUI
import WatchPTTKit

/// Change name and call number (`PATCH /v1/me`).
struct ProfileEditView: View {
    @Environment(PhoneAppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var numberText = ""
    @State private var busy = false
    @State private var error: String?
    @State private var loaded = false

    private var normalizedName: String? { Validation.normalizeDisplayName(name) }
    private var callNumber: Int? { Validation.parseThreeDigit(numberText) }

    var body: some View {
        Form {
            Section {
                TextField(text: $name) {
                    Text("Display name")
                }
            } header: {
                Text("Name")
            }
            Section {
                TextField(text: Binding(
                    get: { numberText },
                    set: { numberText = String($0.filter(\.isNumber).prefix(3)) }
                )) {
                    Text(verbatim: "100–999")
                }
                .keyboardType(.numberPad)
                .font(.body.monospaced())
            } header: {
                Text("Call number")
            } footer: {
                Text("Others reach you with this number in private calls.")
            }
            if let error {
                Section {
                    Text(verbatim: error)
                        .foregroundStyle(.red)
                }
            }
            Section {
                Button {
                    Task { await save() }
                } label: {
                    HStack {
                        Text("Save")
                        if busy {
                            Spacer()
                            ProgressView()
                        }
                    }
                }
                .disabled(busy || normalizedName == nil || callNumber == nil)
            }
        }
        .navigationTitle(Text("Edit profile"))
        .onAppear {
            guard !loaded, let user = model.user else { return }
            loaded = true
            name = user.displayName
            numberText = UserMessages.number(user.callNumber)
        }
    }

    private func save() async {
        guard let user = model.user, let normalizedName, let callNumber else { return }
        busy = true
        defer { busy = false }
        error = nil
        do {
            try await model.updateProfile(
                displayName: normalizedName == user.displayName ? nil : normalizedName,
                callNumber: callNumber == user.callNumber ? nil : callNumber
            )
            dismiss()
        } catch {
            self.error = UserMessages.text(for: error)
        }
    }
}
