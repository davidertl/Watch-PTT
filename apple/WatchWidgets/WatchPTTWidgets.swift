import AppIntents
import SwiftUI
import WidgetKit

@main
struct WatchPTTWidgetBundle: WidgetBundle {
    var body: some Widget {
        QuickStartWidget()
        HardwareTransmitControl()
    }
}

// MARK: - Quick start complication

/// Complication: shows the radio state and opens the app with
/// `watchptt://radio/on` (turns the radio on; ARCHITECTURE 4.1 quick start).
struct QuickStartWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: AppConstants.quickStartWidgetKind, provider: QuickStartProvider()) { entry in
            QuickStartView(entry: entry)
                .containerBackground(.fill.tertiary, for: .widget)
                .widgetURL(AppConstants.radioOnURL)
        }
        .configurationDisplayName(Text("Radio"))
        .description(Text("Starts the radio with one tap."))
        .supportedFamilies([.accessoryCircular, .accessoryCorner, .accessoryRectangular, .accessoryInline])
    }
}

struct QuickStartEntry: TimelineEntry {
    let date: Date
    let state: SharedRadioState.Snapshot
}

struct QuickStartProvider: TimelineProvider {
    func placeholder(in context: Context) -> QuickStartEntry {
        QuickStartEntry(date: Date(), state: SharedRadioState.Snapshot(radioOn: false, group: 123, hardwareGroup: nil, hardwareTransmitting: false))
    }

    func getSnapshot(in context: Context, completion: @escaping (QuickStartEntry) -> Void) {
        completion(QuickStartEntry(date: Date(), state: SharedRadioState.read()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<QuickStartEntry>) -> Void) {
        // The app reloads the timeline whenever the radio state changes.
        completion(Timeline(entries: [QuickStartEntry(date: Date(), state: SharedRadioState.read())], policy: .never))
    }
}

struct QuickStartView: View {
    @Environment(\.widgetFamily) private var family
    let entry: QuickStartEntry

    private var groupText: String {
        entry.state.group.map { String(format: "%03d", $0) } ?? "---"
    }

    var body: some View {
        switch family {
        case .accessoryInline:
            Label {
                entry.state.radioOn ? Text("Radio on · \(groupText)") : Text("Radio off")
            } icon: {
                Image(systemName: "antenna.radiowaves.left.and.right")
            }
        case .accessoryRectangular:
            VStack(alignment: .leading) {
                Label {
                    Text(verbatim: "Watch-PTT")
                } icon: {
                    Image(systemName: "antenna.radiowaves.left.and.right")
                }
                .font(.headline)
                entry.state.radioOn ? Text("Radio on · \(groupText)") : Text("Tap to turn the radio on")
            }
        case .accessoryCorner:
            Image(systemName: entry.state.radioOn ? "antenna.radiowaves.left.and.right" : "power")
                .font(.title3)
                .widgetLabel {
                    entry.state.radioOn ? Text(verbatim: groupText) : Text("Radio")
                }
        default:
            ZStack {
                AccessoryWidgetBackground()
                VStack(spacing: 0) {
                    Image(systemName: entry.state.radioOn ? "antenna.radiowaves.left.and.right" : "power")
                    if entry.state.radioOn {
                        Text(verbatim: groupText)
                            .font(.caption2.monospaced())
                    }
                }
            }
            .accessibilityLabel(entry.state.radioOn ? Text("Radio on") : Text("Radio off"))
        }
    }
}

// MARK: - Hardware group control (Action button / Control Center)

/// watchOS 26 control: toggle for transmitting to the hardware group.
/// Assign it to the Action button (Apple Watch Ultra) or add it to the
/// Control Center. The intent runs in the watch app (foreground), where the
/// audio and the radio connection live (see `HardwareTransmitIntent`).
struct HardwareTransmitControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: AppConstants.hardwareControlKind, provider: HardwareTransmitValueProvider()) { transmitting in
            ControlWidgetToggle(isOn: transmitting, action: HardwareTransmitIntent()) {
                Text("HW group")
            } valueLabel: { isOn in
                Label {
                    isOn ? Text("Transmitting") : Text("Ready")
                } icon: {
                    Image(systemName: isOn ? "mic.fill" : "mic")
                }
            }
        }
        .displayName("Hardware group PTT")
        .description("Starts transmitting to the hardware group; press again to stop (automatic stop after 60 seconds).")
    }
}

struct HardwareTransmitValueProvider: ControlValueProvider {
    var previewValue: Bool { false }

    func currentValue() async throws -> Bool {
        SharedRadioState.read().hardwareTransmitting
    }
}
