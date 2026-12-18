package com.example.watchptt.core.crypto

import com.example.watchptt.core.audio.AudioFrame
import com.example.watchptt.core.audio.FrameCodec
import com.example.watchptt.core.audio.FrameHeader
import java.security.GeneralSecurityException
import java.security.SecureRandom
import javax.crypto.Cipher
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

/**
 * AES-256-GCM encryption of Opus packets (PROTOCOL.md 9.4).
 *
 * Payload layout: `nonce(12) || ciphertext || tag(16)`, AAD = `version || kind || keyId || seq(4, BE)`.
 * Thread-safe: a new [Cipher] instance is used per operation (the JCE forbids re-initialising a
 * GCM encryptor with the same key and nonce, and Cipher objects are not thread-safe).
 */
class AudioCrypto(private val random: SecureRandom = SecureRandom()) {

    fun newNonce(): ByteArray = ByteArray(FrameCodec.NONCE_SIZE).also { random.nextBytes(it) }

    /** Encrypts [opus] and returns the complete binary frame (header + payload). */
    fun seal(key: ByteArray, header: FrameHeader, opus: ByteArray, nonce: ByteArray = newNonce()): ByteArray =
        FrameCodec.encode(header, encryptPayload(key, header, opus, nonce))

    /** Returns `nonce || ciphertext || tag`. */
    fun encryptPayload(key: ByteArray, header: FrameHeader, opus: ByteArray, nonce: ByteArray): ByteArray {
        require(key.size == KEY_SIZE) { "key must be 32 bytes" }
        require(nonce.size == FrameCodec.NONCE_SIZE) { "nonce must be 12 bytes" }
        val cipher = Cipher.getInstance(TRANSFORMATION)
        cipher.init(Cipher.ENCRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(TAG_BITS, nonce))
        cipher.updateAAD(FrameCodec.aad(header))
        val sealed = cipher.doFinal(opus) // ciphertext || tag
        val out = ByteArray(nonce.size + sealed.size)
        nonce.copyInto(out, 0)
        sealed.copyInto(out, nonce.size)
        return out
    }

    /** Decrypts a received frame. Returns null on authentication failure or malformed payload. */
    fun open(key: ByteArray, frame: AudioFrame): ByteArray? = decryptPayload(key, frame.header, frame.payload)

    fun decryptPayload(key: ByteArray, header: FrameHeader, payload: ByteArray): ByteArray? {
        if (key.size != KEY_SIZE) return null
        if (payload.size < FrameCodec.NONCE_SIZE + 1 + FrameCodec.TAG_SIZE) return null
        return try {
            val cipher = Cipher.getInstance(TRANSFORMATION)
            cipher.init(
                Cipher.DECRYPT_MODE,
                SecretKeySpec(key, "AES"),
                GCMParameterSpec(TAG_BITS, payload, 0, FrameCodec.NONCE_SIZE),
            )
            cipher.updateAAD(FrameCodec.aad(header))
            cipher.doFinal(payload, FrameCodec.NONCE_SIZE, payload.size - FrameCodec.NONCE_SIZE)
        } catch (e: GeneralSecurityException) {
            null
        }
    }

    companion object {
        const val KEY_SIZE: Int = 32
        private const val TAG_BITS: Int = FrameCodec.TAG_SIZE * 8
        private const val TRANSFORMATION = "AES/GCM/NoPadding"
    }
}
