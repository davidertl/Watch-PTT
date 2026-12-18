package com.example.watchptt.core.util

/**
 * Invite codes: 12 characters Crockford Base32 (`0-9A-HJKMNP-TV-Z`), displayed as `XXXX-XXXX-XXXX`.
 * Input is case-insensitive; `-` and whitespace are removed; `O` -> `0`, `I`/`L` -> `1`
 * (PROTOCOL.md section 1).
 */
object InviteCode {
    const val ALPHABET: String = "0123456789ABCDEFGHJKMNPQRSTVWXYZ"
    const val LENGTH: Int = 12
    private const val GROUP: Int = 4

    /** Maps one input character to its canonical code character, or null if invalid/ignored. */
    private fun canonical(c: Char): Char? {
        val u = c.uppercaseChar()
        val mapped = when (u) {
            'O' -> '0'
            'I', 'L' -> '1'
            else -> u
        }
        return if (ALPHABET.indexOf(mapped) >= 0) mapped else null
    }

    private fun isSeparator(c: Char): Boolean = c == '-' || c.isWhitespace()

    /** Returns the 12 canonical characters without separators, or null if the input is not a valid code. */
    fun normalize(input: String): String? {
        val sb = StringBuilder(LENGTH)
        for (c in input) {
            if (isSeparator(c)) continue
            val k = canonical(c) ?: return null
            sb.append(k)
        }
        return if (sb.length == LENGTH) sb.toString() else null
    }

    /** Formats canonical characters as `XXXX-XXXX-XXXX` (also works for partial input). */
    fun format(canonical: String): String =
        canonical.chunked(GROUP).joinToString("-")

    /** Normalizes and formats; null if invalid. This is the form sent to the server. */
    fun normalizeForDisplay(input: String): String? = normalize(input)?.let(::format)

    /**
     * Live formatting for a text field: drops invalid characters, applies the character mapping,
     * truncates to 12 characters and inserts dashes.
     */
    fun formatPartial(input: String): String {
        val sb = StringBuilder(LENGTH)
        for (c in input) {
            if (sb.length == LENGTH) break
            if (isSeparator(c)) continue
            canonical(c)?.let(sb::append)
        }
        return format(sb.toString())
    }
}
