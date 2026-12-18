import SwiftUI
import WatchPTTKit

/// First start (ARCHITECTURE 5): server URL, privacy policy (show + accept),
/// invitation code, name, call number (availability check) → device token.
struct OnboardingView: View {
    @Environment(PhoneAppModel.self) private var model

    private enum Step {
        case server
        case policy
        case registration
    }

    @State private var step: Step = .server
    @State private var serverText = ""
    @State private var serverURL: URL?
    @State private var policy: PrivacyPolicy?
    @State private var policyAccepted = false
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Group {
                switch step {
                case .server:
                    serverStep
                case .policy:
                    policyStep
                case .registration:
                    if let serverURL, let policy {
                        RegistrationForm(serverURL: serverURL, policyVersion: policy.version)
                    }
                }
            }
            .navigationTitle(Text(verbatim: "Watch-PTT"))
            .toolbar {
                if step != .server {
                    ToolbarItem(placement: .topBarLeading) {
                        Button {
                            step = step == .registration ? .policy : .server
                        } label: {
                            Text("Back")
                        }
                    }
                }
            }
        }
        .onAppear {
            if serverText.isEmpty { serverText = model.serverURLString }
        }
    }

    // MARK: Step 1: server

    private var serverStep: some View {
        Form {
            if let notice = model.signedOutNotice {
                Section {
                    Text(verbatim: notice)
                        .foregroundStyle(.orange)
                }
            }
            Section {
                TextField(text: $serverText) {
                    Text(verbatim: AppConstants.defaultServerURL)
                }
                .keyboardType(.URL)
                .textContentType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            } header: {
                Text("Server")
            } footer: {
                Text("The address of your Watch-PTT server, for example https://ptt.example.com")
            }
            if let error {
                Section {
                    Text(verbatim: error)
                        .foregroundStyle(.red)
                }
            }
            Section {
                Button {
                    Task { await loadServer() }
                } label: {
                    HStack {
                        Text("Continue")
                        if busy {
                            Spacer()
                            ProgressView()
                        }
                    }
                }
                .disabled(busy || serverText.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
    }

    private func loadServer() async {
        error = nil
        guard let url = ServerURL.normalize(serverText) else {
            error = UserMessages.text(for: APIError.invalidServerURL)
            return
        }
        busy = true
        defer { busy = false }
        let api = APIClient(baseURL: url)
        do {
            let status = try await api.serverStatus()
            guard status.protocolVersion == WatchPTTProtocol.version else {
                error = UserMessages.text(forCode: APIErrorCode.protocolUnsupported)
                return
            }
            policy = try await api.privacyPolicy()
            serverURL = url
            policyAccepted = false
            step = .policy
        } catch {
            self.error = UserMessages.text(for: error)
        }
    }

    // MARK: Step 2: privacy policy

    private var policyStep: some View {
        VStack(spacing: 0) {
            ScrollView {
                if let policy {
                    PolicyText(markdown: policy.text)
                        .padding()
                }
            }
            Divider()
            VStack(spacing: 12) {
                Toggle(isOn: $policyAccepted) {
                    Text("I have read and accept the privacy policy.")
                }
                Button {
                    step = .registration
                } label: {
                    Text("Continue")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(!policyAccepted)
            }
            .padding()
        }
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Renders the policy (Markdown) as text.
struct PolicyText: View {
    let markdown: String

    var body: some View {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        if let attributed = try? AttributedString(markdown: markdown, options: options) {
            Text(attributed)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            Text(verbatim: markdown)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: - Step 3: registration

private struct RegistrationForm: View {
    @Environment(PhoneAppModel.self) private var model

    let serverURL: URL
    let policyVersion: String

    @State private var code = ""
    @State private var name = ""
    @State private var numberText = ""
    @State private var availability: Bool?
    @State private var busy = false
    @State private var error: String?

    private var normalizedCode: String? { InviteCode.normalize(code) }
    private var normalizedName: String? { Validation.normalizeDisplayName(name) }
    private var callNumber: Int? { Validation.parseThreeDigit(numberText) }

    var body: some View {
        Form {
            Section {
                TextField(text: Binding(
                    get: { code },
                    set: { code = InviteCode.formatPartial($0) }
                )) {
                    Text(verbatim: "XXXX-XXXX-XXXX")
                }
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
                .font(.body.monospaced())
            } header: {
                Text("Invitation code")
            } footer: {
                Text("You get the code from a moderator or admin of your server.")
            }

            Section {
                TextField(text: $name) {
                    Text("Display name")
                }
                .textContentType(.nickname)
            } header: {
                Text("Name")
            } footer: {
                Text("Shown to others when you talk (max. 32 characters).")
            }

            Section {
                HStack {
                    TextField(text: Binding(
                        get: { numberText },
                        set: {
                            numberText = String($0.filter(\.isNumber).prefix(3))
                            availability = nil
                        }
                    )) {
                        Text(verbatim: "100–999")
                    }
                    .keyboardType(.numberPad)
                    .font(.body.monospaced())
                    Button {
                        Task { await checkNumber() }
                    } label: {
                        Text("Check")
                    }
                    .disabled(busy || callNumber == nil || normalizedCode == nil)
                }
                if let availability {
                    Label {
                        availability ? Text("Available") : Text("Already taken")
                    } icon: {
                        Image(systemName: availability ? "checkmark.circle.fill" : "xmark.circle.fill")
                    }
                    .foregroundStyle(availability ? .green : .red)
                }
            } header: {
                Text("Call number")
            } footer: {
                Text("Your personal number for private calls (3 digits). Group numbers are separate.")
            }

            if let error {
                Section {
                    Text(verbatim: error)
                        .foregroundStyle(.red)
                }
            }

            Section {
                Button {
                    Task { await register() }
                } label: {
                    HStack {
                        Text("Register")
                        if busy {
                            Spacer()
                            ProgressView()
                        }
                    }
                }
                .disabled(busy || normalizedCode == nil || normalizedName == nil || callNumber == nil || availability == false)
            }
        }
    }

    private func checkNumber() async {
        guard let normalizedCode, let callNumber else { return }
        busy = true
        defer { busy = false }
        error = nil
        do {
            let result = try await APIClient(baseURL: serverURL).checkNumber(code: normalizedCode, callNumber: callNumber)
            availability = result.available
        } catch {
            availability = nil
            self.error = UserMessages.text(for: error)
        }
    }

    private func register() async {
        guard let normalizedCode, let normalizedName, let callNumber else { return }
        busy = true
        defer { busy = false }
        error = nil
        let request = RedeemRequest(
            code: normalizedCode,
            displayName: normalizedName,
            callNumber: callNumber,
            policyVersion: policyVersion,
            device: PhoneAppModel.deviceDescriptor
        )
        do {
            let result = try await APIClient(baseURL: serverURL).redeem(request)
            try model.completeRegistration(serverURL: serverURL, result: result)
        } catch let apiError as APIError {
            if apiError.code == APIErrorCode.numberTaken { availability = false }
            error = UserMessages.text(for: apiError)
        } catch {
            self.error = String(localized: "The sign-in could not be stored on this device.")
        }
    }
}
