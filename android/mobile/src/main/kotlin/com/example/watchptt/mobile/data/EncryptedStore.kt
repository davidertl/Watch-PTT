package com.example.watchptt.mobile.data

import android.content.Context
import androidx.datastore.core.CorruptionException
import androidx.datastore.core.DataStore
import androidx.datastore.core.DataStoreFactory
import androidx.datastore.core.Serializer
import androidx.datastore.core.handlers.ReplaceFileCorruptionHandler
import androidx.datastore.dataStoreFile
import androidx.datastore.tink.AeadSerializer
import com.google.crypto.tink.Aead
import com.google.crypto.tink.KeyTemplates
import com.google.crypto.tink.RegistryConfiguration
import com.google.crypto.tink.aead.AeadConfig
import com.google.crypto.tink.integration.android.AndroidKeysetManager
import kotlinx.coroutines.CoroutineScope
import kotlinx.serialization.KSerializer
import kotlinx.serialization.SerializationException
import kotlinx.serialization.json.Json
import java.io.InputStream
import java.io.OutputStream

/**
 * DataStore whose file is encrypted with Tink AES-256-GCM ([AeadSerializer]); the Tink keyset is
 * wrapped by a key in the Android Keystore. The files are excluded from backups (see
 * res/xml/data_extraction_rules.xml), and a restored file without its Keystore key is treated as
 * corrupt and replaced by the default value.
 */
object EncryptedStore {
    private const val KEYSET_NAME = "watchptt_keyset"
    private const val KEYSET_PREFS = "watchptt_keyset_prefs"
    private const val MASTER_KEY_URI = "android-keystore://watchptt_master_key"

    private val json = Json { ignoreUnknownKeys = true; encodeDefaults = true; explicitNulls = false }

    @Volatile
    private var aead: Aead? = null

    private fun aead(context: Context): Aead = aead ?: synchronized(this) {
        aead ?: run {
            AeadConfig.register()
            AndroidKeysetManager.Builder()
                .withSharedPref(context, KEYSET_NAME, KEYSET_PREFS)
                .withKeyTemplate(KeyTemplates.get("AES256_GCM"))
                .withMasterKeyUri(MASTER_KEY_URI)
                .build()
                .keysetHandle
                .getPrimitive(RegistryConfiguration.get(), Aead::class.java)
                .also { aead = it }
        }
    }

    fun <T> create(
        context: Context,
        fileName: String,
        serializer: KSerializer<T>,
        defaultValue: T,
        scope: CoroutineScope,
    ): DataStore<T> {
        val appContext = context.applicationContext
        val plain = JsonSerializer(serializer, defaultValue)
        // The Aead is created lazily on DataStore's IO scope (Keystore access is slow).
        val encrypted = object : Serializer<T> {
            private val delegate by lazy { AeadSerializer(aead(appContext), plain, fileName.encodeToByteArray()) }
            override val defaultValue: T = defaultValue
            override suspend fun readFrom(input: InputStream): T = delegate.readFrom(input)
            override suspend fun writeTo(t: T, output: OutputStream) = delegate.writeTo(t, output)
        }
        return DataStoreFactory.create(
            serializer = encrypted,
            corruptionHandler = ReplaceFileCorruptionHandler { defaultValue },
            scope = scope,
            produceFile = { appContext.dataStoreFile(fileName) },
        )
    }

    private class JsonSerializer<T>(private val serializer: KSerializer<T>, override val defaultValue: T) : Serializer<T> {
        override suspend fun readFrom(input: InputStream): T {
            val bytes = input.readBytes()
            if (bytes.isEmpty()) return defaultValue
            return try {
                json.decodeFromString(serializer, bytes.decodeToString())
            } catch (e: SerializationException) {
                throw CorruptionException("unreadable data", e)
            } catch (e: IllegalArgumentException) {
                throw CorruptionException("unreadable data", e)
            }
        }

        override suspend fun writeTo(t: T, output: OutputStream) {
            output.write(json.encodeToString(serializer, t).encodeToByteArray())
        }
    }
}
