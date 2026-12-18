package com.example.watchptt.core.util

import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull

/** Server base URL handling: TLS only, cleartext only for loopback during debugging. */
object ServerUrl {
    /** Placeholder default server (must be replaced for a real deployment). */
    const val DEFAULT: String = "https://ptt.example.com"

    private val LOOPBACK_HOSTS = setOf("localhost", "127.0.0.1", "::1", "10.0.2.2")

    /**
     * Normalizes user input to `https://host[:port]` (no path). A missing scheme defaults to https.
     * `http://` is only accepted for loopback hosts when [allowCleartextLoopback] is true.
     * Returns null for invalid or disallowed input.
     */
    fun normalize(input: String, allowCleartextLoopback: Boolean = false): String? {
        val trimmed = input.trim().trimEnd('/')
        if (trimmed.isEmpty()) return null
        val withScheme = if ("://" in trimmed) trimmed else "https://$trimmed"
        val url = withScheme.toHttpUrlOrNull() ?: return null
        if (url.scheme == "http") {
            if (!allowCleartextLoopback || url.host !in LOOPBACK_HOSTS) return null
        }
        if (url.username.isNotEmpty() || url.password.isNotEmpty()) return null
        return base(url)
    }

    private fun base(url: HttpUrl): String {
        val defaultPort = HttpUrl.defaultPort(url.scheme)
        val host = if (url.host.contains(':')) "[${url.host}]" else url.host
        val port = if (url.port == defaultPort) "" else ":${url.port}"
        return "${url.scheme}://$host$port"
    }

    /** WebSocket endpoint for the radio connection (PROTOCOL.md 9). */
    fun radioUrl(base: String): String {
        val url = requireNotNull(base.toHttpUrlOrNull()) { "invalid base url" }
        // OkHttp accepts http(s) URLs for WebSockets and upgrades them; keep the https scheme.
        return url.newBuilder().encodedPath("/v1/radio").build().toString()
    }
}
