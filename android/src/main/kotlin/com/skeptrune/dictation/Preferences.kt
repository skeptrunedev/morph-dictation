package com.skeptrune.dictation

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

fun vocabularyTerms(value: String) =
    value.split(',', '\n').map { it.trim() }.filter { it.isNotEmpty() }.distinct()

fun validVocabulary(value: String): Boolean {
    if (value.any { it == '<' || it == '>' || (it.isISOControl() && it != '\n') }) return false
    val terms = vocabularyTerms(value)
    // Cloud vocabulary counts context after joining terms with a comma and space.
    return terms.size <= 100 && cloudTerms(terms).joinToString(", ").length <= 2000
}

class Preferences(context: Context) {
    private val prefs = context.getSharedPreferences("dictation", Context.MODE_PRIVATE)

    // Insets are physical pixels. Only reuse a measurement for the same display
    // configuration, never across rotations or changes to Android display size.
    private val heightKey = context.resources.run {
        "keyboardHeight.${configuration.orientation}.${displayMetrics.widthPixels}.${displayMetrics.densityDpi}"
    }
    var keyboardHeightPx: Int
        get() = prefs.getInt(heightKey, 0)
        set(value) {
            if (value > 0 && value != keyboardHeightPx) prefs.edit().putInt(heightKey, value).apply()
        }

    var localOnly: Boolean
        get() = prefs.getBoolean("localOnly", false)
        set(value) = prefs.edit().putBoolean("localOnly", value).apply()

    var vocabulary: String
        get() = prefs.getString("terms", "Morph")!!
        set(value) = prefs.edit().putString("terms", value).apply()

    val terms get() = vocabularyTerms(vocabulary)
    val hasKey get() = prefs.contains("key")

    private fun secret(): SecretKey {
        val alias = "morph.dictation"
        val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (store.getKey(alias, null) as? SecretKey)?.let { return it }
        val generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
        generator.init(KeyGenParameterSpec.Builder(alias,
            KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE).build())
        return generator.generateKey()
    }

    fun saveKey(value: String) {
        if (value.isBlank()) {
            check(prefs.edit().remove("key").commit())
            return
        }
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, secret())
        val blob = cipher.iv + cipher.doFinal(value.trim().toByteArray())
        check(prefs.edit().putString("key", Base64.encodeToString(blob, Base64.NO_WRAP)).commit())
    }

    fun readKey(): String? {
        val blob = Base64.decode(prefs.getString("key", null) ?: return null, Base64.NO_WRAP)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, secret(), GCMParameterSpec(128, blob, 0, 12))
        return String(cipher.doFinal(blob, 12, blob.size - 12), Charsets.UTF_8)
    }
}
