import SwiftUI
import WatchPTTKit

/// Main screen (ARCHITECTURE 4.2): group row, private row, big PTT button,
/// receive indicators; hardware group toggle in the bottom bar (Double Tap).
struct RadioView: View {
    @Environment(WatchAppModel.self) private var model
    @State private var editing: NumberField?

    enum NumberField: String, Identifiable {
        case group
        case privateCall
        var id: String { rawValue }
    }

    var body: some View {
        let radio = model.radio
        NavigationStack {
            VStack(spacing: 4) {
                StatusLine(radio: radio)
                TargetRow(
                    kind: .group,
                    radio: radio,
                    onSelect: { radio.select(.group) },
                    onEdit: { editing = .group }
                )
                TargetRow(
                    kind: .privateCall,
                    radio: radio,
                    onSelect: { radio.select(.privateCall) },
                    onEdit: { editing = .privateCall }
                )
                if radio.isOn {
                    PTTButton(radio: radio)
                } else {
                    PowerButton(radio: radio)
                }
            }
            .padding(.horizontal, 2)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        Task { await radio.toggleRadio() }
                    } label: {
                        Image(systemName: radio.isOn ? "power.circle.fill" : "power.circle")
                            .foregroundStyle(radio.isOn ? .green : .secondary)
                    }
                    .accessibilityLabel(radio.isOn ? Text("Turn radio off") : Text("Turn radio on"))
                }
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink {
                        SettingsView()
                    } label: {
                        Image(systemName: "gearshape")
                    }
                    .accessibilityLabel(Text("Settings"))
                }
                ToolbarItemGroup(placement: .bottomBar) {
                    HardwareToggleButton(radio: radio)
                }
            }
            .sheet(item: $editing) { field in
                switch field {
                case .group:
                    NumberEntryView(title: String(localized: "Group"), initial: radio.configuration.group, allowsClear: false) { value in
                        radio.setGroup(value)
                    }
                case .privateCall:
                    NumberEntryView(title: String(localized: "Private call"), initial: radio.configuration.privateNumber, allowsClear: true) { value in
                        radio.setPrivateNumber(value)
                    }
                }
            }
        }
    }
}

// MARK: - Status

private struct StatusLine: View {
    let radio: RadioController

    var body: some View {
        HStack(spacing: 4) {
            Circle()
                .fill(color)
                .frame(width: 6, height: 6)
            Text(text)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(2)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }

    private var color: Color {
        switch radio.connection {
        case .online: return .green
        case .connecting, .reconnecting: return .orange
        case .stopped: return .red
        case .off: return .gray
        }
    }

    private var text: String {
        if let problem = radio.audioProblem, case .microphonePermissionDenied = problem {
            return String(localized: "Microphone access denied. Allow it in the Settings app.")
        }
        if radio.isStarting {
            return String(localized: "Starting…")
        }
        switch radio.connection {
        case .off:
            return String(localized: "Radio off")
        case .connecting:
            return String(localized: "Connecting…")
        case .online(let kind):
            return kind == .webSocket ? String(localized: "Online") : String(localized: "Online (HTTPS)")
        case .reconnecting:
            return String(localized: "Reconnecting…")
        case .stopped(let reason):
            return UserMessages.text(for: reason)
        }
    }
}

// MARK: - Target rows

private struct TargetRow: View {
    enum Kind {
        case group
        case privateCall
    }

    let kind: Kind
    let radio: RadioController
    let onSelect: () -> Void
    let onEdit: () -> Void

    private var selected: Bool {
        switch kind {
        case .group: return radio.configuration.selection == .group
        case .privateCall: return radio.configuration.selection == .privateCall
        }
    }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: kind == .group ? "person.3.fill" : "person.fill")
                .font(.footnote)
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 0) {
                (kind == .group ? Text("Group") : Text("Private"))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text(verbatim: UserMessages.number(number))
                    .font(.system(.title3, design: .monospaced).weight(.semibold))
            }
            Spacer(minLength: 0)
            detail
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(selected ? Color.accentColor.opacity(0.35) : Color.gray.opacity(0.2))
        )
        .contentShape(Rectangle())
        .onTapGesture(perform: onSelect)
        .onLongPressGesture(minimumDuration: 0.5, perform: onEdit)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityHint(Text("Tap to select as transmit target. Touch and hold to change the number."))
        .accessibilityAction(named: Text("Change number"), onEdit)
    }

    private var number: Int? {
        switch kind {
        case .group: return radio.configuration.group
        case .privateCall: return radio.configuration.privateNumber
        }
    }

    @ViewBuilder
    private var detail: some View {
        switch kind {
        case .group:
            if let listeners = radio.groupStatus(radio.configuration.group)?.listeners {
                Label {
                    Text(verbatim: "\(listeners)")
                } icon: {
                    Image(systemName: "ear")
                }
                .font(.caption2)
                .accessibilityLabel(Text("\(listeners) listeners"))
            }
        case .privateCall:
            if let status = radio.privateStatus {
                VStack(alignment: .trailing, spacing: 0) {
                    if let problem = status.problem {
                        Text(problemText(problem))
                            .font(.caption2)
                            .foregroundStyle(.orange)
                    } else {
                        if let name = status.name {
                            Text(verbatim: name)
                                .font(.caption2)
                                .lineLimit(1)
                        }
                        if let online = status.online {
                            HStack(spacing: 2) {
                                Circle().fill(online ? Color.green : Color.gray).frame(width: 5, height: 5)
                                (online ? Text("reachable") : Text("not reachable"))
                                    .font(.system(size: 9))
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
    }

    private func problemText(_ problem: PrivateStatus.Problem) -> String {
        switch problem {
        case .unknownNumber: return String(localized: "unknown")
        case .ownNumber: return String(localized: "own number")
        case .invalidNumber: return String(localized: "invalid")
        }
    }
}

// MARK: - PTT

private struct PTTButton: View {
    let radio: RadioController
    /// True while a finger is on the button. SwiftUI resets a `@GestureState`
    /// when the gesture ends *and* when it is cancelled (system overlay,
    /// wrist down, navigation, view removed), so the transmission always
    /// stops when the press stops (ARCHITECTURE 1: send only while held).
    @GestureState private var pressing = false

    private var transmitting: Bool { radio.transmitting != nil }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 18)
                .fill(transmitting ? Color.red : (pressing ? Color.orange : Color.accentColor.opacity(0.8)))
            VStack(spacing: 2) {
                if let rejection = radio.lastRejection {
                    Text(rejectionText(rejection))
                        .font(.footnote.weight(.semibold))
                        .multilineTextAlignment(.center)
                } else if let tx = radio.transmitting {
                    Image(systemName: "mic.fill")
                    Text(targetText(tx.target, hardware: tx.source == .hardware))
                        .font(.footnote.weight(.semibold))
                    if let listeners = radio.txListeners {
                        Text("\(listeners) listening")
                            .font(.caption2)
                    }
                } else if !radio.rxSpeakers.isEmpty {
                    ForEach(radio.rxSpeakers.prefix(3)) { speaker in
                        HStack(spacing: 3) {
                            Image(systemName: "speaker.wave.2.fill")
                                .font(.caption2)
                            Text(verbatim: "\(speaker.name) (\(UserMessages.number(speaker.number)))")
                                .font(.caption2.weight(.semibold))
                                .lineLimit(1)
                        }
                        Text(sourceText(speaker.source))
                            .font(.system(size: 9))
                            .foregroundStyle(.white.opacity(0.8))
                    }
                } else {
                    Text("PTT")
                        .font(.title2.weight(.bold))
                    Text("Hold to talk")
                        .font(.caption2)
                }
            }
            .foregroundStyle(.white)
            .padding(4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .updating($pressing) { _, state, _ in
                    state = true
                }
                .onEnded { _ in
                    // Redundant with the reset of `pressing`; a second
                    // release is a no-op.
                    radio.pttReleased()
                }
        )
        .onChange(of: pressing) { _, isPressing in
            if isPressing {
                radio.pttPressed()
            } else {
                radio.pttReleased()
            }
        }
        .onDisappear {
            radio.pttReleased()
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(Text("Push to talk"))
        .accessibilityAction(named: Text("Start or stop transmitting")) {
            if radio.transmitting?.source == .screen {
                radio.pttReleased()
            } else {
                radio.pttPressed()
            }
        }
    }

    private func targetText(_ target: TxTarget, hardware: Bool) -> String {
        switch target {
        case .group(let group):
            let number = UserMessages.number(group)
            return hardware ? String(localized: "HW group \(number)") : String(localized: "Group \(number)")
        case .privateCall(let callNumber):
            return String(localized: "Private \(UserMessages.number(callNumber))")
        }
    }

    private func sourceText(_ source: RxSpeaker.Source) -> String {
        switch source {
        case .group(let group): return String(localized: "Group \(UserMessages.number(group))")
        case .hardwareGroup(let group): return String(localized: "HW group \(UserMessages.number(group))")
        case .privateCall: return String(localized: "Private call")
        }
    }

    private func rejectionText(_ rejection: TransmitRejection) -> String {
        switch rejection {
        case .noTarget: return String(localized: "No number set")
        case .offline: return String(localized: "Not connected")
        case .notReady: return String(localized: "Not ready yet")
        }
    }
}

private struct PowerButton: View {
    let radio: RadioController

    var body: some View {
        Button {
            Task { await radio.turnOn() }
        } label: {
            VStack(spacing: 2) {
                Image(systemName: "power")
                    .font(.title2)
                Text("Turn radio on")
                    .font(.footnote)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .buttonStyle(.bordered)
        .disabled(radio.isStarting)
    }
}

// MARK: - Hardware group toggle

/// Toggle for the hardware group: Double Tap (primary action) starts and
/// stops transmitting, auto-stop after 60 s (ARCHITECTURE 1).
private struct HardwareToggleButton: View {
    let radio: RadioController

    private var active: Bool { radio.transmitting?.source == .hardware }

    var body: some View {
        Button {
            Task { await radio.toggleHardwareTransmit() }
        } label: {
            HStack(spacing: 3) {
                Image(systemName: active ? "stop.circle.fill" : "hand.tap")
                if let group = radio.configuration.hardwareGroup {
                    Text(verbatim: "HW \(UserMessages.number(group))")
                        .font(.caption2.monospaced())
                    if active, let end = radio.hardwareTransmitEndsAt, end > Date() {
                        Text(timerInterval: Date()...end, countsDown: true)
                            .font(.caption2.monospacedDigit())
                    }
                } else {
                    Text("HW off")
                        .font(.caption2)
                }
            }
        }
        .tint(active ? .red : nil)
        .disabled(radio.configuration.hardwareGroup == nil)
        .handGestureShortcut(.primaryAction)
        .accessibilityLabel(active ? Text("Stop transmitting to the hardware group") : Text("Transmit to the hardware group"))
    }
}
