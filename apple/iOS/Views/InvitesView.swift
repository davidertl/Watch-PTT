import SwiftUI
import UIKit
import WatchPTTKit

/// Invitations (moderator/admin, PROTOCOL 7): create according to the rank
/// rule (moderator: `user`; admin: every role), share, list, revoke.
struct InvitesView: View {
    @Environment(PhoneAppModel.self) private var model

    @State private var role: Role = .user
    @State private var expiresInHours = CreateInviteRequest.defaultExpiresInHours
    @State private var note = ""
    @State private var created: CreatedInvite?
    @State private var invites: [InviteListEntry] = []
    @State private var busy = false
    @State private var error: String?
    @State private var revoking: InviteListEntry?

    private var creatableRoles: [Role] { model.user?.role.creatableInviteRoles ?? [] }

    var body: some View {
        List {
            Section {
                if creatableRoles.count > 1 {
                    Picker(selection: $role) {
                        ForEach(creatableRoles, id: \.self) { role in
                            Text(verbatim: UserMessages.text(for: role)).tag(role)
                        }
                    } label: {
                        Text("Role")
                    }
                } else {
                    LabeledContent {
                        Text(verbatim: UserMessages.text(for: role))
                    } label: {
                        Text("Role")
                    }
                }
                Stepper(value: $expiresInHours, in: CreateInviteRequest.expiresInHoursRange) {
                    Text("Valid for \(expiresInHours) hours")
                }
                TextField(text: Binding(
                    get: { note },
                    set: { note = String($0.prefix(CreateInviteRequest.maxNoteLength)) }
                )) {
                    Text("Note (optional)")
                }
                Button {
                    Task { await create() }
                } label: {
                    HStack {
                        Text("Create invitation")
                        if busy {
                            Spacer()
                            ProgressView()
                        }
                    }
                }
                .disabled(busy || creatableRoles.isEmpty)
            } header: {
                Text("New invitation")
            } footer: {
                Text("Each code can be used once to create one account.")
            }

            if let created {
                Section {
                    Text(verbatim: InviteCode.format(created.code) ?? created.code)
                        .font(.title2.monospaced().weight(.semibold))
                        .textSelection(.enabled)
                    Text("Valid until \(Timestamp.text(created.expiresAt))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    ShareLink(item: shareText(for: created)) {
                        Label("Share", systemImage: "square.and.arrow.up")
                    }
                    Button {
                        UIPasteboard.general.string = InviteCode.format(created.code) ?? created.code
                    } label: {
                        Label("Copy code", systemImage: "doc.on.doc")
                    }
                } header: {
                    Text("New code")
                } footer: {
                    Text("The code is shown only now. Share it with the new member.")
                }
            }

            if let error {
                Section {
                    Text(verbatim: error)
                        .foregroundStyle(.red)
                }
            }

            Section {
                if invites.isEmpty {
                    Text("No invitations")
                        .foregroundStyle(.secondary)
                }
                ForEach(invites) { invite in
                    InviteRow(invite: invite)
                        .swipeActions {
                            if invite.status(nowMs: Self.nowMs) == .active {
                                Button(role: .destructive) {
                                    revoking = invite
                                } label: {
                                    Text("Revoke")
                                }
                            }
                        }
                }
            } header: {
                Text("Invitations")
            }
        }
        .navigationTitle(Text("Invitations"))
        .refreshable { await load() }
        .task {
            if let first = creatableRoles.first, !creatableRoles.contains(role) { role = first }
            await load()
        }
        .confirmationDialog(
            Text("Revoke this invitation?"),
            isPresented: Binding(get: { revoking != nil }, set: { if !$0 { revoking = nil } }),
            titleVisibility: .visible,
            presenting: revoking
        ) { invite in
            Button(role: .destructive) {
                Task { await revoke(invite) }
            } label: {
                Text("Revoke")
            }
        }
    }

    static var nowMs: Int64 { Int64(Date().timeIntervalSince1970 * 1_000) }

    private func shareText(for invite: CreatedInvite) -> String {
        let code = InviteCode.format(invite.code) ?? invite.code
        let server = model.serverURLString
        let until = Timestamp.text(invite.expiresAt)
        return String(localized: "Invitation to Watch-PTT\nServer: \(server)\nCode: \(code)\nValid until: \(until)")
    }

    private func load() async {
        guard let api = model.api else { return }
        do {
            invites = try await api.invites()
            error = nil
        } catch {
            model.handle(error)
            self.error = UserMessages.text(for: error)
        }
    }

    private func create() async {
        guard let api = model.api else { return }
        busy = true
        defer { busy = false }
        error = nil
        let trimmedNote = Validation.normalizeInviteNote(note) ?? nil
        let request = CreateInviteRequest(role: role, expiresInHours: expiresInHours, note: trimmedNote)
        do {
            created = try await api.createInvite(request)
            note = ""
            await load()
        } catch {
            model.handle(error)
            self.error = UserMessages.text(for: error)
        }
    }

    private func revoke(_ invite: InviteListEntry) async {
        guard let api = model.api else { return }
        do {
            try await api.revokeInvite(id: invite.id)
            await load()
        } catch {
            model.handle(error)
            self.error = UserMessages.text(for: error)
        }
    }
}

private struct InviteRow: View {
    let invite: InviteListEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(verbatim: UserMessages.text(for: invite.role))
                    .font(.body.weight(.medium))
                Spacer()
                statusText
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(statusColor)
            }
            if let note = invite.note, !note.isEmpty {
                Text(verbatim: note)
                    .font(.callout)
            }
            if let usedBy = invite.usedByName {
                Text("Used by \(usedBy)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let creator = invite.createdByName {
                Text("Created by \(creator)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Text("Valid until \(Timestamp.text(invite.expiresAt))")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    private var status: InviteListEntry.Status { invite.status(nowMs: InvitesView.nowMs) }

    private var statusText: Text {
        switch status {
        case .active: return Text("Active")
        case .used: return Text("Used")
        case .expired: return Text("Expired")
        case .revoked: return Text("Revoked")
        }
    }

    private var statusColor: Color {
        switch status {
        case .active: return .green
        case .used: return .secondary
        case .expired: return .orange
        case .revoked: return .red
        }
    }
}
