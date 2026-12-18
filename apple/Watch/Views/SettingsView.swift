import SwiftUI
import WatchPTTKit

/// Settings (ARCHITECTURE 4.2): hardware group, volume, tones, server URL,
/// sign out of this watch.
struct SettingsView: View {
    @Environment(WatchAppModel.self) private var model
    @State private var editingHardwareGroup = false
    @State private var confirmSignOut = false
    @State private var signingOut = false

    var body: some View {
        let radio = model.radio
        let settings = model.settings
        List {
            Section {
                Button {
                    editingHardwareGroup = true
                } label: {
                    HStack {
                        Text("HW group")
                        Spacer()
                        Text(verbatim: UserMessages.number(radio.configuration.hardwareGroup))
                            .font(.body.monospaced())
                            .foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text("Hardware button")
            } footer: {
                Text("Listened to while the radio is on. Transmit with the Action button (add the Watch-PTT control) or Double Tap; stops automatically after 60 seconds.")
            }

            Section {
                VStack(alignment: .leading) {
                    Text("Volume")
                    Slider(
                        value: Binding(
                            get: { settings.volume },
                            set: { radio.setVolume($0) }
                        ),
                        in: 0...1,
                        step: 0.1
                    )
                    .accessibilityLabel(Text("Volume"))
                }
                Toggle(isOn: Binding(
                    get: { settings.tonesEnabled },
                    set: { settings.tonesEnabled = $0 }
                )) {
                    Text("Tones")
                }
            } header: {
                Text("Audio")
            }

            Section {
                if let name = settings.userName {
                    LabeledContent {
                        Text(verbatim: UserMessages.number(settings.callNumber))
                            .font(.body.monospaced())
                    } label: {
                        Text(verbatim: name)
                    }
                }
                VStack(alignment: .leading) {
                    Text("Server")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text(verbatim: model.serverURLString)
                        .font(.caption2)
                }
                Button(role: .destructive) {
                    confirmSignOut = true
                } label: {
                    if signingOut {
                        ProgressView()
                    } else {
                        Text("Sign out this watch")
                    }
                }
                .disabled(signingOut)
            } header: {
                Text("Account")
            } footer: {
                Text("To use another server, sign out first and change it during setup.")
            }

            Section {
                LabeledContent {
                    Text(verbatim: AppConstants.appVersion)
                } label: {
                    Text("Version")
                }
                NavigationLink {
                    LicensesView()
                } label: {
                    Text("Open source licenses")
                }
            }
        }
        .navigationTitle(Text("Settings"))
        .sheet(isPresented: $editingHardwareGroup) {
            NumberEntryView(title: String(localized: "HW group"), initial: radio.configuration.hardwareGroup, allowsClear: true) { value in
                radio.setHardwareGroup(value)
            }
        }
        .confirmationDialog(Text("Sign out this watch?"), isPresented: $confirmSignOut) {
            Button(role: .destructive) {
                signingOut = true
                Task {
                    await model.signOut()
                    signingOut = false
                }
            } label: {
                Text("Sign out")
            }
        } message: {
            Text("The watch is removed from your devices. Connect it again with the phone app.")
        }
    }
}

/// Third party notices (libopus, BSD 3-clause).
struct LicensesView: View {
    var body: some View {
        ScrollView {
            Text(verbatim: ThirdPartyNotices.text)
                .font(.system(size: 10))
        }
        .navigationTitle(Text("Licenses"))
    }
}
