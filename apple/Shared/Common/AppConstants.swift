import Foundation

/// Identifiers shared by the iOS app, the watch app and the watch widgets.
///
/// The bundle identifiers and the App Group are placeholders
/// (`com.example.watchptt`) and must be replaced before a release.
enum AppConstants {
    /// App Group of the watch app and its widget extension (radio state for
    /// the complication and the hardware group control).
    static let appGroup = "group.com.example.watchptt"

    /// Keychain service of the device token.
    static let keychainService = "com.example.watchptt.device"

    /// Default server (PROTOCOL 5.2: build configuration, editable in settings).
    static let defaultServerURL = "https://ptt.example.com"

    /// URL scheme used by the complication ("quick start").
    static let urlScheme = "watchptt"

    /// `watchptt://radio/on`: open the app and turn the radio on.
    static let radioOnURL = URL(string: "watchptt://radio/on")!

    /// Kind of the hardware group transmit control (Action button / Control Center).
    static let hardwareControlKind = "com.example.watchptt.hardware-transmit"

    /// Kind of the quick start complication.
    static let quickStartWidgetKind = "com.example.watchptt.quick-start"

    /// Auto-stop of a hardware group transmission (toggle, ARCHITECTURE 1).
    static let hardwareTransmitLimit: TimeInterval = 60

    /// Safety time-out of a press-and-hold screen transmission (like the
    /// time-out timer of a radio): ends a transmission whose release was
    /// never delivered, so the microphone can never stay open indefinitely.
    static let screenTransmitLimit: TimeInterval = 60

    /// App version sent in `client.app` (PROTOCOL 9.1).
    static var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0.0"
    }
}
