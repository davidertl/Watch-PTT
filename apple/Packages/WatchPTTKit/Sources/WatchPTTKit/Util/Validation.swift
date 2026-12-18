import Foundation

/// Invitation codes (PROTOCOL 1): 12 characters Crockford base32
/// (`0-9A-HJKMNP-TV-Z`), displayed as `XXXX-XXXX-XXXX`. Input is
/// case-insensitive; `-` and whitespace are removed; `O` → `0`, `I`/`L` → `1`.
public enum InviteCode {
    public static let alphabet = Set("0123456789ABCDEFGHJKMNPQRSTVWXYZ")
    public static let length = 12

    /// The canonical 12-character code, or `nil` if the input is malformed.
    public static func normalize(_ input: String) -> String? {
        let candidate = cleaned(input)
        guard candidate.count == length, candidate.allSatisfy({ alphabet.contains($0) }) else { return nil }
        return candidate
    }

    /// `XXXX-XXXX-XXXX` for a valid code, `nil` otherwise.
    public static func format(_ input: String) -> String? {
        guard let code = normalize(input) else { return nil }
        let chars = Array(code)
        return String(chars[0..<4]) + "-" + String(chars[4..<8]) + "-" + String(chars[8..<12])
    }

    /// Formats partial input while typing (uppercase, mapped characters,
    /// dashes after every 4 characters, at most 12 code characters).
    public static func formatPartial(_ input: String) -> String {
        let chars = Array(cleaned(input).filter { alphabet.contains($0) }.prefix(length))
        var out = ""
        for (index, ch) in chars.enumerated() {
            if index > 0 && index % 4 == 0 { out.append("-") }
            out.append(ch)
        }
        return out
    }

    private static func cleaned(_ input: String) -> String {
        var out = ""
        for ch in input.uppercased() {
            switch ch {
            case "-", " ", "\t", "\n", "\r": continue
            case "O": out.append("0")
            case "I", "L": out.append("1")
            default:
                if ch.isWhitespace { continue }
                out.append(ch)
            }
        }
        return out
    }
}

/// Input validation identical to the server rules.
public enum Validation {
    /// Group numbers 100-999 (PROTOCOL 1).
    public static func isValidGroup(_ n: Int) -> Bool {
        WatchPTTProtocol.numberRange.contains(n)
    }

    /// Call numbers 100-999 (PROTOCOL 1, own number range).
    public static func isValidCallNumber(_ n: Int) -> Bool {
        WatchPTTProtocol.numberRange.contains(n)
    }

    /// Parses a 3-digit number 100-999 from text.
    public static func parseThreeDigit(_ text: String) -> Int? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count == 3, trimmed.allSatisfy({ $0.isASCII && $0.isNumber }), let n = Int(trimmed) else { return nil }
        return WatchPTTProtocol.numberRange.contains(n) ? n : nil
    }

    /// Display name (PROTOCOL 1): 1-32 characters after trim (Unicode scalars
    /// of the NFC form, as counted by the server), no control characters.
    /// Returns the normalized name or `nil`.
    public static func normalizeDisplayName(_ input: String) -> String? {
        normalizedText(input, maxLength: 32, allowEmpty: false)
    }

    /// Device name: 1-64 characters, no control characters.
    public static func normalizeDeviceName(_ input: String) -> String? {
        normalizedText(input, maxLength: 64, allowEmpty: false)
    }

    /// Invite note: at most 64 characters, no control characters; empty → `nil`.
    /// Returns `.some(nil)` for "no note", `nil` for invalid input.
    public static func normalizeInviteNote(_ input: String) -> String?? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return .some(nil) }
        guard let note = normalizedText(trimmed, maxLength: 64, allowEmpty: false) else { return nil }
        return .some(note)
    }

    /// Pairing code (PROTOCOL 1): 6 decimal digits; whitespace is removed.
    public static func normalizePairingCode(_ input: String) -> String? {
        let digits = input.filter { !$0.isWhitespace }
        guard digits.count == 6, digits.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return digits
    }

    private static func normalizedText(_ input: String, maxLength: Int, allowEmpty: Bool) -> String? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping
        let count = trimmed.unicodeScalars.count
        guard (allowEmpty || count >= 1), count <= maxLength else { return nil }
        guard !trimmed.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) else { return nil }
        return trimmed
    }
}
