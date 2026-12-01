package com.example.aegislock

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * Stockage de la `psk` d'appairage (protocole v2, 32 octets).
 *
 * La psk est lue dans le QR du PC (`AegisLock-<host>:<PIN>:<psk base64url>`) et ne
 * transite JAMAIS en BLE. Elle authentifie la Phase 1 ECIES (TAG HMAC + sel HKDF) et
 * l'enrôlement pubKey Windows — cf. desktop `src/gatt/ecies_crypto.py`.
 *
 * Chiffrée au repos par une clé AES-256-GCM de l'AndroidKeyStore (non exportable),
 * sans exigence d'authentification utilisateur : le service de fond doit pouvoir s'en
 * servir écran verrouillé. Stockée dans des SharedPreferences dédiées (`iv(12) || ct`).
 *
 * Accessible sans Flutter engine (utilisé par [LockForegroundService]).
 */
object PskStore {
    const val PSK_LEN = 32

    private const val ANDROID_KEYSTORE = "AndroidKeyStore"
    private const val WRAP_ALIAS = "aegislock_psk_wrap"
    private const val PREFS = "aegislock_secure"
    private const val KEY_PSK = "psk_wrapped"
    private const val IV_LEN = 12

    /** Décode la psk telle qu'affichée dans le QR (base64url sans padding). */
    fun fromQrText(text: String): ByteArray {
        val raw = try {
            Base64.decode(text.trim(), Base64.URL_SAFE or Base64.NO_PADDING or Base64.NO_WRAP)
        } catch (e: IllegalArgumentException) {
            throw IllegalArgumentException("psk illisible dans le QR")
        }
        require(raw.size == PSK_LEN) { "psk invalide (${raw.size} octets, attendu $PSK_LEN)" }
        return raw
    }

    @Synchronized
    fun store(context: Context, psk: ByteArray) {
        require(psk.size == PSK_LEN) { "psk invalide" }
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, wrapKey())
        val ct = cipher.doFinal(psk)
        val blob = cipher.iv + ct
        prefs(context).edit()
            .putString(KEY_PSK, Base64.encodeToString(blob, Base64.NO_WRAP))
            .commit()
        // Nouvelle psk : toute session ECIES en cache est dérivée de l'ancienne.
        EciesBleClient.invalidateSession()
    }

    /** psk courante (copie, à effacer par l'appelant), ou null si absente/illisible. */
    @Synchronized
    fun load(context: Context): ByteArray? {
        val encoded = prefs(context).getString(KEY_PSK, null) ?: return null
        return try {
            val blob = Base64.decode(encoded, Base64.NO_WRAP)
            if (blob.size <= IV_LEN) return null
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(
                Cipher.DECRYPT_MODE,
                existingWrapKey() ?: return null,
                GCMParameterSpec(128, blob.copyOfRange(0, IV_LEN)),
            )
            cipher.doFinal(blob.copyOfRange(IV_LEN, blob.size)).takeIf { it.size == PSK_LEN }
        } catch (_: Exception) {
            null // clé Keystore perdue (restauration de sauvegarde…) → re-appairage
        }
    }

    /** True si une psk UTILISABLE est enregistrée (blob restauré sans sa clé Keystore → false). */
    fun has(context: Context): Boolean = load(context)?.also { it.fill(0) } != null

    @Synchronized
    fun clear(context: Context) {
        prefs(context).edit().remove(KEY_PSK).commit()
        EciesBleClient.invalidateSession()
    }

    private fun prefs(context: Context) =
        context.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    private fun existingWrapKey(): SecretKey? {
        val ks = KeyStore.getInstance(ANDROID_KEYSTORE).apply { load(null) }
        return (ks.getEntry(WRAP_ALIAS, null) as? KeyStore.SecretKeyEntry)?.secretKey
    }

    private fun wrapKey(): SecretKey {
        existingWrapKey()?.let { return it }
        val kg = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, ANDROID_KEYSTORE)
        kg.init(
            KeyGenParameterSpec.Builder(
                WRAP_ALIAS,
                KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
            )
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setKeySize(256)
                .build()
        )
        return kg.generateKey()
    }
}
