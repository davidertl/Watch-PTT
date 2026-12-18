import SwiftUI
import WatchPTTKit

/// Main screen after sign-in (ARCHITECTURE 5).
struct HomeView: View {
    @Environment(PhoneAppModel.self) private var model
    @State private var confirmSignOut = false
    @State private var confirmDelete = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                if let user = model.user {
                    Section {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: user.displayName)
                                .font(.title2.weight(.semibold))
                            HStack {
                                Text("Call number")
                                Text(verbatim: UserMessages.number(user.callNumber))
                                    .font(.body.monospaced().weight(.semibold))
                                Spacer()
                                Text(verbatim: UserMessages.text(for: user.role))
                                    .font(.caption)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 2)
                                    .background(Capsule().fill(Color.accentColor.opacity(0.15)))
                            }
                            .foregroundStyle(.secondary)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }

                if let policy = model.policy, !policy.accepted {
                    Section {
                        NavigationLink {
                            PolicyView(requiresAcceptance: true)
                        } label: {
                            Label {
                                Text("Please accept the updated privacy policy.")
                            } icon: {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundStyle(.orange)
                            }
                        }
                    }
                }

                Section {
                    NavigationLink {
                        WatchConnectView()
                    } label: {
                        Label("Connect watch", systemImage: "applewatch")
                    }
                } footer: {
                    Text("The watch works on its own (Wi-Fi or cellular). The phone is only needed to sign in.")
                }

                Section {
                    NavigationLink {
                        ProfileEditView()
                    } label: {
                        Label("Edit profile", systemImage: "person.crop.circle")
                    }
                    NavigationLink {
                        DevicesView()
                    } label: {
                        Label("Devices", systemImage: "laptopcomputer.and.iphone")
                    }
                    if model.user?.role.canManageInvites == true {
                        NavigationLink {
                            InvitesView()
                        } label: {
                            Label("Invitations", systemImage: "envelope.badge.person.crop")
                        }
                    }
                    NavigationLink {
                        PolicyView(requiresAcceptance: false)
                    } label: {
                        Label("Privacy policy", systemImage: "hand.raised")
                    }
                } header: {
                    Text("Account")
                }

                if let error {
                    Section {
                        Text(verbatim: error)
                            .foregroundStyle(.red)
                    }
                }

                Section {
                    Button {
                        confirmSignOut = true
                    } label: {
                        Text("Sign out")
                    }
                    Button(role: .destructive) {
                        confirmDelete = true
                    } label: {
                        Text("Delete account")
                    }
                }

                Section {
                    LabeledContent {
                        Text(verbatim: AppConstants.appVersion)
                    } label: {
                        Text("Version")
                    }
                    LabeledContent {
                        Text(verbatim: model.serverURLString)
                    } label: {
                        Text("Server")
                    }
                    NavigationLink {
                        ScrollView {
                            Text(verbatim: ThirdPartyNotices.text)
                                .font(.footnote.monospaced())
                                .padding()
                        }
                        .navigationTitle(Text("Licenses"))
                    } label: {
                        Text("Open source licenses")
                    }
                }
            }
            .navigationTitle(Text(verbatim: "Watch-PTT"))
            .refreshable { await model.refresh() }
            .task { await model.refresh() }
            .confirmationDialog(Text("Sign out on this iPhone?"), isPresented: $confirmSignOut, titleVisibility: .visible) {
                Button(role: .destructive) {
                    Task { await model.signOut() }
                } label: {
                    Text("Sign out")
                }
            } message: {
                Text("This iPhone is removed from your devices. Your watches stay signed in.")
            }
            .confirmationDialog(Text("Delete your account?"), isPresented: $confirmDelete, titleVisibility: .visible) {
                Button(role: .destructive) {
                    Task {
                        do {
                            try await model.deleteAccount()
                        } catch {
                            self.error = UserMessages.text(for: error)
                        }
                    }
                } label: {
                    Text("Delete account and all data")
                }
            } message: {
                Text("Your name, call number, devices and radio history are deleted on the server. All devices are signed out. This cannot be undone.")
            }
        }
    }
}

/// Privacy policy (display, optionally accept).
struct PolicyView: View {
    @Environment(PhoneAppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let requiresAcceptance: Bool

    @State private var policy: PrivacyPolicy?
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let policy {
                    PolicyText(markdown: policy.text)
                    if requiresAcceptance {
                        Button {
                            Task { await accept(policy.version) }
                        } label: {
                            Text("Accept")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(busy)
                    }
                } else if error == nil {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                }
                if let error {
                    Text(verbatim: error)
                        .foregroundStyle(.red)
                }
            }
            .padding()
        }
        .navigationTitle(Text("Privacy policy"))
        .task { await load() }
    }

    private func load() async {
        guard let credentials = model.credentials else { return }
        do {
            policy = try await APIClient(baseURL: credentials.serverURL).privacyPolicy()
        } catch {
            self.error = UserMessages.text(for: error)
        }
    }

    private func accept(_ version: String) async {
        busy = true
        defer { busy = false }
        do {
            try await model.acceptPolicy(version: version)
            dismiss()
        } catch {
            self.error = UserMessages.text(for: error)
        }
    }
}
