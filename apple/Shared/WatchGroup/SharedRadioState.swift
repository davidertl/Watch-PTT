import Foundation

/// Radio state shared between the watch app and its widget extension via the
/// App Group (complication display, hardware control value, and a pending
/// hardware request when the control ran in the extension process).
enum SharedRadioState {
    private static let radioOnKey = "radioOn"
    private static let groupKey = "group"
    private static let hardwareGroupKey = "hardwareGroup"
    private static let hardwareTransmittingKey = "hardwareTransmitting"
    private static let pendingValueKey = "pendingHardwareRequest"
    private static let pendingTimeKey = "pendingHardwareRequestTime"

    /// A pending request older than this is ignored (the user pressed the
    /// button long ago; starting to transmit now would be surprising).
    static let pendingRequestLifetime: TimeInterval = 10

    private static var defaults: UserDefaults {
        UserDefaults(suiteName: AppConstants.appGroup) ?? .standard
    }

    struct Snapshot: Equatable, Sendable {
        var radioOn: Bool
        var group: Int?
        var hardwareGroup: Int?
        var hardwareTransmitting: Bool
    }

    static func read() -> Snapshot {
        let d = defaults
        return Snapshot(
            radioOn: d.bool(forKey: radioOnKey),
            group: d.object(forKey: groupKey) as? Int,
            hardwareGroup: d.object(forKey: hardwareGroupKey) as? Int,
            hardwareTransmitting: d.bool(forKey: hardwareTransmittingKey)
        )
    }

    static func write(_ snapshot: Snapshot) {
        let d = defaults
        d.set(snapshot.radioOn, forKey: radioOnKey)
        d.set(snapshot.group, forKey: groupKey)
        d.set(snapshot.hardwareGroup, forKey: hardwareGroupKey)
        d.set(snapshot.hardwareTransmitting, forKey: hardwareTransmittingKey)
    }

    /// Stores a hardware transmit request that the app has to execute.
    static func storePendingHardwareRequest(_ transmit: Bool, at date: Date = Date()) {
        let d = defaults
        d.set(transmit, forKey: pendingValueKey)
        d.set(date.timeIntervalSince1970, forKey: pendingTimeKey)
    }

    /// Returns and removes a pending, still fresh hardware request.
    static func takePendingHardwareRequest(now: Date = Date()) -> Bool? {
        let d = defaults
        guard d.object(forKey: pendingValueKey) != nil else { return nil }
        let value = d.bool(forKey: pendingValueKey)
        let time = d.double(forKey: pendingTimeKey)
        d.removeObject(forKey: pendingValueKey)
        d.removeObject(forKey: pendingTimeKey)
        guard now.timeIntervalSince1970 - time <= pendingRequestLifetime else { return nil }
        return value
    }
}
