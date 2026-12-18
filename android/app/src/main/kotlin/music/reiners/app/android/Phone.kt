package music.reiners.app.android

import android.content.Context
import android.media.MediaMetadataRetriever
import android.os.Build
import android.provider.Settings
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import music.reiners.app.model.Platform
import java.io.File
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/** What the model needs of the phone, from Android. */
class Phone(private val context: Context) : Platform {
    private val settings = context.getSharedPreferences("settings", Context.MODE_PRIVATE)
    private val secrets = context.getSharedPreferences("secrets", Context.MODE_PRIVATE)

    override val files: File get() = context.filesDir
    override val cache: File get() = context.cacheDir
    override val deviceName: String
        get() = Settings.Global.getString(context.contentResolver, Settings.Global.DEVICE_NAME)?.takeIf { it.isNotBlank() } ?: Build.MODEL

    override fun setting(name: String): String? = settings.getString(name, null)
    override fun saveSetting(name: String, value: String?) = settings.edit().putString(name, value).apply()

    // Links hold keys: written with one the system keeps, and never gives out.

    private fun key(): SecretKey {
        val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (store.getKey("links", null) as? SecretKey)?.let { return it }
        val spec = KeyGenParameterSpec.Builder("links", KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .build()
        return KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore").apply { init(spec) }.generateKey()
    }

    override fun secret(name: String): String? = runCatching {
        val (iv, kept) = secrets.getString(name, null)!!.split(' ').map { Base64.decode(it, Base64.NO_WRAP) }
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, key(), GCMParameterSpec(128, iv))
        cipher.doFinal(kept).decodeToString()
    }.getOrNull()

    override fun saveSecret(name: String, value: String?) {
        val kept = value?.let {
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.ENCRYPT_MODE, key())
            listOf(cipher.iv, cipher.doFinal(it.toByteArray())).joinToString(" ") { part -> Base64.encodeToString(part, Base64.NO_WRAP) }
        }
        secrets.edit().putString(name, kept).apply()
    }

    override fun plays(file: File): Boolean = runCatching {
        val about = MediaMetadataRetriever()
        try {
            about.setDataSource(file.path)
            about.extractMetadata(MediaMetadataRetriever.METADATA_KEY_HAS_AUDIO) == "yes"
        } finally {
            about.release()
        }
    }.getOrDefault(false)
}
