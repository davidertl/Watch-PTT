package com.example.watchptt.core.radio

import com.example.watchptt.core.audio.FrameKind
import com.example.watchptt.core.crypto.AudioCrypto
import java.util.Base64

/**
 * Audio keys per group / private pair, keyed by `keyId` (PROTOCOL.md 9.5).
 *
 * Group keys are stored under the group number, private keys under the peer's call number
 * (server->client private frames carry the sender's number in `channel`). A few previous keys are
 * retained so that frames in flight during a key change still decrypt. Thread-safe.
 */
class KeyRing(private val keepPerChannel: Int = 3) {

    private data class Slot(val kind: FrameKind, val channel: Int)

    private class Entry {
        val keys = LinkedHashMap<Int, ByteArray>()
        var currentId: Int = -1
    }

    private val entries = HashMap<Slot, Entry>()

    /** Stores a key received as base64 (`joined`, `group_key`, `call_ready`). Invalid keys are ignored. */
    @Synchronized
    fun putBase64(kind: FrameKind, channel: Int, keyId: Int, keyBase64: String): Boolean {
        val key = try {
            Base64.getDecoder().decode(keyBase64)
        } catch (e: IllegalArgumentException) {
            return false
        }
        return put(kind, channel, keyId, key)
    }

    @Synchronized
    fun put(kind: FrameKind, channel: Int, keyId: Int, key: ByteArray): Boolean {
        if (key.size != AudioCrypto.KEY_SIZE || keyId !in 0..255) return false
        val entry = entries.getOrPut(Slot(kind, channel)) { Entry() }
        entry.keys.remove(keyId)
        entry.keys[keyId] = key.copyOf()
        entry.currentId = keyId
        while (entry.keys.size > keepPerChannel) {
            val oldest = entry.keys.keys.first()
            entry.keys.remove(oldest)
        }
        return true
    }

    /** Current (latest) key for sending: `keyId` and key bytes. */
    @Synchronized
    fun current(kind: FrameKind, channel: Int): Pair<Int, ByteArray>? {
        val entry = entries[Slot(kind, channel)] ?: return null
        val key = entry.keys[entry.currentId] ?: return null
        return entry.currentId to key
    }

    /** Key for decrypting a received frame, or null for an unknown `keyId`. */
    @Synchronized
    fun get(kind: FrameKind, channel: Int, keyId: Int): ByteArray? = entries[Slot(kind, channel)]?.keys?.get(keyId)

    @Synchronized
    fun has(kind: FrameKind, channel: Int): Boolean = current(kind, channel) != null

    @Synchronized
    fun remove(kind: FrameKind, channel: Int) {
        entries.remove(Slot(kind, channel))
    }

    @Synchronized
    fun clear() {
        entries.clear()
    }
}
