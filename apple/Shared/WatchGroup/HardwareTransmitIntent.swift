import AppIntents
import Foundation

/// Connects the hardware transmit intent with the running watch app.
///
/// The app registers `handler` at launch. When the intent runs inside the
/// app process (the system foregrounds the app, see `supportedModes`), the
/// handler starts/stops the transmission directly. When it runs in the widget
/// extension process (no handler), the request is stored in the App Group
/// and executed when the app becomes active.
@MainActor
enum HardwareTransmitBridge {
    static var handler: ((Bool) async -> Void)?
}

/// Toggle for transmitting to the hardware button group (ARCHITECTURE 1:
/// Action button control and Double Tap act as a toggle with auto-stop).
///
/// Member of the watch app and of the widget extension target (Apple: a
/// control's intent must be part of both targets to run in the app).
struct HardwareTransmitIntent: SetValueIntent {
    static var title: LocalizedStringResource { "Hardware group transmit" }
    static var description: IntentDescription {
        IntentDescription("Starts or stops transmitting to the hardware button group.")
    }

    /// Run in the foreground app: audio capture and the radio connection only
    /// exist in the watch app process.
    static var supportedModes: IntentModes { .foreground(.immediate) }

    @Parameter(title: "Transmit")
    var value: Bool

    init() {}

    init(value: Bool) {
        self.value = value
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        if let handler = HardwareTransmitBridge.handler {
            await handler(value)
        } else {
            SharedRadioState.storePendingHardwareRequest(value)
        }
        return .result()
    }
}
