import Foundation
import Observation
import WatchPTTKit

/// Persistent settings of the watch app (user defaults; the token is in the
/// Keychain, see `CredentialStore`).
@MainActor
@Observable
final class WatchSettings {
    private enum Key {
        static let configuration = "radioConfiguration"
        static let volume = "volume"
        static let tones = "tonesEnabled"
        static let deviceId = "deviceId"
        static let userName = "userName"
        static let callNumber = "callNumber"
        static let usedEnrollCodes = "usedEnrollCodes"
    }

    private let defaults: UserDefaults

    /// Group, hardware group, private number and PTT target.
    var configuration: RadioConfiguration {
        didSet { save(configuration) }
    }

    /// Playout volume 0...1.
    var volume: Double {
        didSet { defaults.set(volume, forKey: Key.volume) }
    }

    /// TX start/end beeps.
    var tonesEnabled: Bool {
        didSet { defaults.set(tonesEnabled, forKey: Key.tones) }
    }

    /// Device id of this watch on the server (for signing out).
    var deviceId: String? {
        didSet { defaults.set(deviceId, forKey: Key.deviceId) }
    }

    /// Own display name and call number (shown while the radio is off).
    var userName: String? {
        didSet { defaults.set(userName, forKey: Key.userName) }
    }

    var callNumber: Int? {
        didSet { defaults.set(callNumber, forKey: Key.callNumber) }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Key.configuration),
           let stored = try? JSONDecoder().decode(RadioConfiguration.self, from: data) {
            configuration = stored
        } else {
            configuration = RadioConfiguration()
        }
        volume = defaults.object(forKey: Key.volume) as? Double ?? 0.8
        tonesEnabled = defaults.object(forKey: Key.tones) as? Bool ?? true
        deviceId = defaults.string(forKey: Key.deviceId)
        userName = defaults.string(forKey: Key.userName)
        callNumber = defaults.object(forKey: Key.callNumber) as? Int
    }

    private func save(_ configuration: RadioConfiguration) {
        if let data = try? JSONEncoder().encode(configuration) {
            defaults.set(data, forKey: Key.configuration)
        }
    }

    /// Enroll codes already redeemed (a stale application context must not
    /// be redeemed again after signing out).
    func wasUsed(enrollCode: String) -> Bool {
        (defaults.stringArray(forKey: Key.usedEnrollCodes) ?? []).contains(enrollCode)
    }

    func markUsed(enrollCode: String) {
        var codes = defaults.stringArray(forKey: Key.usedEnrollCodes) ?? []
        codes.append(enrollCode)
        defaults.set(Array(codes.suffix(10)), forKey: Key.usedEnrollCodes)
    }

    /// Clears the account related values (sign out). Radio channels stay.
    func clearAccount() {
        deviceId = nil
        userName = nil
        callNumber = nil
    }
}
