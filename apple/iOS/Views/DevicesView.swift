import SwiftUI
import WatchPTTKit

/// Signed-in devices (`GET /v1/me/devices`), revoke (`DELETE /v1/me/devices/:id`).
struct DevicesView: View {
    @Environment(PhoneAppModel.self) private var model

    @State private var devices: [Device] = []
    @State private var loading = false
    @State private var error: String?
    @State private var revoking: Device?

    var body: some View {
        List {
            if let error {
                Section {
                    Text(verbatim: error)
                        .foregroundStyle(.red)
                }
            }
            Section {
                ForEach(devices) { device in
                    DeviceRow(device: device)
                        .swipeActions {
                            Button(role: .destructive) {
                                revoking = device
                            } label: {
                                Text("Revoke")
                            }
                        }
                }
            } footer: {
                Text("Devices are signed out automatically after 30 days without use.")
            }
        }
        .overlay {
            if loading && devices.isEmpty {
                ProgressView()
            }
        }
        .navigationTitle(Text("Devices"))
        .refreshable { await load() }
        .task { await load() }
        .confirmationDialog(
            Text("Revoke this device?"),
            isPresented: Binding(get: { revoking != nil }, set: { if !$0 { revoking = nil } }),
            titleVisibility: .visible,
            presenting: revoking
        ) { device in
            Button(role: .destructive) {
                Task { await revoke(device) }
            } label: {
                Text("Revoke")
            }
        } message: { device in
            if device.current {
                Text("This is the device you are using. You will be signed out.")
            } else {
                Text("The device is signed out immediately and has to be connected again.")
            }
        }
    }

    private func load() async {
        guard let api = model.api else { return }
        loading = true
        defer { loading = false }
        do {
            devices = try await api.devices()
            error = nil
        } catch {
            model.handle(error)
            self.error = UserMessages.text(for: error)
        }
    }

    private func revoke(_ device: Device) async {
        guard let api = model.api else { return }
        do {
            try await api.revokeDevice(id: device.id)
            if device.current {
                model.signOutLocally(notice: nil)
                return
            }
            devices.removeAll { $0.id == device.id }
        } catch {
            model.handle(error)
            self.error = UserMessages.text(for: error)
        }
    }
}

private struct DeviceRow: View {
    let device: Device

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.title3)
                .frame(width: 28)
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(verbatim: device.name)
                        .font(.body.weight(.medium))
                    if device.current {
                        Text("This device")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Text("Added \(Timestamp.text(device.createdAt))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let lastUsedAt = device.lastUsedAt {
                    Text("Last used \(Timestamp.text(lastUsedAt))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var icon: String {
        switch device.platform {
        case .ios: return "iphone"
        case .android: return "candybarphone"
        case .watchos: return "applewatch"
        case .wearos: return "watch.analog"
        }
    }
}
