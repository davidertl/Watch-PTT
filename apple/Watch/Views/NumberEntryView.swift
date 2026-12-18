import SwiftUI
import WatchPTTKit

/// 3-digit entry (100-999) with the Digital Crown on a focusable view;
/// touch alternatives: -/+ buttons and a keypad (ARCHITECTURE 4.2).
struct NumberEntryView: View {
    let title: String
    let allowsClear: Bool
    let onDone: (Int?) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var value: Double
    @State private var showKeypad = false
    @FocusState private var crownFocused: Bool

    init(title: String, initial: Int?, allowsClear: Bool, onDone: @escaping (Int?) -> Void) {
        self.title = title
        self.allowsClear = allowsClear
        self.onDone = onDone
        let start = initial.flatMap { Validation.isValidCallNumber($0) ? $0 : nil } ?? 100
        _value = State(initialValue: Double(start))
    }

    private var number: Int {
        min(999, max(100, Int(value.rounded())))
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 6) {
                Text(verbatim: title)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                HStack(spacing: 4) {
                    Button {
                        step(-1)
                    } label: {
                        Image(systemName: "minus")
                    }
                    .buttonStyle(.bordered)
                    .frame(width: 40)
                    .accessibilityLabel(Text("Decrease"))

                    Text(verbatim: UserMessages.number(number))
                        .font(.system(size: 34, weight: .semibold, design: .monospaced))
                        .minimumScaleFactor(0.6)
                        .frame(maxWidth: .infinity)
                        .focusable(true)
                        .focused($crownFocused)
                        .digitalCrownRotation(
                            detent: $value,
                            from: 100,
                            through: 999,
                            by: 1,
                            sensitivity: .medium,
                            isContinuous: true,
                            isHapticFeedbackEnabled: true
                        )
                        .accessibilityLabel(Text(verbatim: UserMessages.number(number)))
                        .accessibilityHint(Text("Turn the Digital Crown to change the number."))

                    Button {
                        step(1)
                    } label: {
                        Image(systemName: "plus")
                    }
                    .buttonStyle(.bordered)
                    .frame(width: 40)
                    .accessibilityLabel(Text("Increase"))
                }
                Button {
                    onDone(number)
                    dismiss()
                } label: {
                    Text("OK")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                Button {
                    showKeypad = true
                } label: {
                    Label("Keypad", systemImage: "circle.grid.3x3")
                }
                if allowsClear {
                    Button(role: .destructive) {
                        onDone(nil)
                        dismiss()
                    } label: {
                        Text("Remove")
                    }
                }
            }
        }
        .onAppear { crownFocused = true }
        .sheet(isPresented: $showKeypad) {
            KeypadView { entered in
                value = Double(entered)
            }
        }
    }

    private func step(_ delta: Int) {
        var next = number + delta
        if next > 999 { next = 100 }
        if next < 100 { next = 999 }
        value = Double(next)
    }
}

/// Digit keypad for a 3-digit number 100-999.
struct KeypadView: View {
    let onEnter: (Int) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var digits = ""

    private let rows = [["1", "2", "3"], ["4", "5", "6"], ["7", "8", "9"]]

    private var parsed: Int? { Validation.parseThreeDigit(digits) }

    var body: some View {
        VStack(spacing: 3) {
            Text(verbatim: digits.padding(toLength: 3, withPad: "_", startingAt: 0))
                .font(.system(.title3, design: .monospaced).weight(.semibold))
                .foregroundStyle(digits.count == 3 && parsed == nil ? .red : .primary)
            ForEach(rows, id: \.self) { row in
                HStack(spacing: 3) {
                    ForEach(row, id: \.self) { digit in
                        key(digit)
                    }
                }
            }
            HStack(spacing: 3) {
                Button {
                    if !digits.isEmpty { digits.removeLast() }
                } label: {
                    Image(systemName: "delete.left")
                        .frame(maxWidth: .infinity)
                }
                .accessibilityLabel(Text("Delete"))
                key("0")
                Button {
                    if let parsed {
                        onEnter(parsed)
                        dismiss()
                    }
                } label: {
                    Image(systemName: "checkmark")
                        .frame(maxWidth: .infinity)
                }
                .disabled(parsed == nil)
                .accessibilityLabel(Text("OK"))
            }
        }
        .buttonStyle(.bordered)
    }

    private func key(_ digit: String) -> some View {
        Button {
            if digits.count < 3 { digits.append(digit) }
        } label: {
            Text(verbatim: digit)
                .font(.body.monospacedDigit())
                .frame(maxWidth: .infinity)
        }
    }
}
