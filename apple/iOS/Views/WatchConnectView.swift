import SwiftUI
import WatchPTTKit

/// "Uhr verbinden" (PROTOCOL 5): automatic transfer to the Apple Watch or
/// confirmation of a pairing code shown on any watch.
struct WatchConnectView: View {
    @Environment(PhoneAppModel.self) private var model

    @State private var sending = false
    @State private var sentUntil: Date?
    @State private var sendError: String?

    @State private var pairingCode = ""
    @State private var confirming = false
    @State private var confirmedDevice: DeviceDescriptor?
    @State private var pairingError: String?

    var body: some View {
        let watch = model.watch
        Form {
            Section {
                if !watch.isSupported {
                    Text("This iPhone does not support Apple Watch.")
                } else if !watch.isActivated {
                    HStack {
                        ProgressView()
                        Text("Connecting to Apple Watch…")
                    }
                } else if !watch.isPaired {
                    Text("No Apple Watch is paired with this iPhone. Use the pairing code instead.")
                } else if !watch.isWatchAppInstalled {
                    Text("Install Watch-PTT on your Apple Watch first (Watch app on the iPhone → Available apps).")
                } else {
                    Button {
                        Task { await send() }
                    } label: {
                        HStack {
                            Label("Sign in on Apple Watch", systemImage: "applewatch.radiowaves.left.and.right")
                            if sending {
                                Spacer()
                                ProgressView()
                            }
                        }
                    }
                    .disabled(sending)
                }
                if let sentUntil {
                    Text("Sent. The watch signs in as soon as it receives the data. Open Watch-PTT on the watch. The code is valid until \(sentUntil.formatted(date: .omitted, time: .shortened)).")
                        .font(.callout)
                        .foregroundStyle(.green)
                }
                if let sendError {
                    Text(verbatim: sendError)
                        .foregroundStyle(.red)
                }
            } header: {
                Text("Automatic (Apple Watch)")
            } footer: {
                Text("The watch gets its own sign-in that you can revoke separately under Devices.")
            }

            Section {
                TextField(text: Binding(
                    get: { pairingCode },
                    set: { pairingCode = String($0.filter(\.isNumber).prefix(6)) }
                )) {
                    Text(verbatim: "000000")
                }
                .keyboardType(.numberPad)
                .font(.title3.monospaced())
                Button {
                    Task { await confirm() }
                } label: {
                    HStack {
                        Text("Connect")
                        if confirming {
                            Spacer()
                            ProgressView()
                        }
                    }
                }
                .disabled(confirming || Validation.normalizePairingCode(pairingCode) == nil)
                if let confirmedDevice {
                    Text("Connected: \(confirmedDevice.name)")
                        .foregroundStyle(.green)
                }
                if let pairingError {
                    Text(verbatim: pairingError)
                        .foregroundStyle(.red)
                }
            } header: {
                Text("Pairing code")
            } footer: {
                Text("On the watch choose “Pairing code” and enter the 6-digit code here. Works with Apple Watch and Wear OS watches.")
            }
        }
        .navigationTitle(Text("Connect watch"))
    }

    private func send() async {
        sending = true
        defer { sending = false }
        sendError = nil
        sentUntil = nil
        do {
            sentUntil = try await model.sendProvisionToWatch()
        } catch let error as PhoneWatchConnector.SendError {
            switch error {
            case .notSupported, .notActivated:
                sendError = String(localized: "The connection to the Apple Watch is not ready. Please try again.")
            case .notPaired:
                sendError = String(localized: "No Apple Watch is paired with this iPhone. Use the pairing code instead.")
            case .appNotInstalled:
                sendError = String(localized: "Install Watch-PTT on your Apple Watch first (Watch app on the iPhone → Available apps).")
            }
        } catch {
            sendError = UserMessages.text(for: error)
        }
    }

    private func confirm() async {
        guard let code = Validation.normalizePairingCode(pairingCode) else { return }
        confirming = true
        defer { confirming = false }
        pairingError = nil
        confirmedDevice = nil
        do {
            confirmedDevice = try await model.confirmPairing(code: code)
            pairingCode = ""
        } catch {
            pairingError = UserMessages.text(for: error)
        }
    }
}
