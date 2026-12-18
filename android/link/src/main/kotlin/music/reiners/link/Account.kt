package music.reiners.link

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import java.io.IOException
import java.net.URI
import java.net.URLDecoder
import java.net.URLEncoder
import java.security.MessageDigest
import java.security.SecureRandom
import java.util.Base64

/** Signing in with Google to a Reiner's Music server: see `accounts.rs` in the desktop app. */
object Account {
    @Serializable
    data class Config(val google: Boolean = false, val ios_client_id: String? = null)

    @Serializable
    data class SignedIn(val key: String, val device: String = "", val email: String = "", val name: String? = null)

    /** A sign-in under way in the browser. */
    data class Pending(val base: String, val url: String, val redirect: String, val verifier: String, val state: String)

    /** A server address as typed. HTTPS only: the device's key must never cross in the clear. */
    fun normalize(text: String): String? {
        var s = text.trim().trimEnd('/')
        if ("://" !in s) s = "https://$s"
        val url = runCatching { URI(s) }.getOrNull() ?: return null
        return s.takeIf { url.scheme == "https" && !url.host.isNullOrEmpty() && url.rawQuery == null && url.rawFragment == null && url.rawUserInfo == null }
    }

    /** Google's redirect: the client's id turned around, as Google gives it. */
    fun redirectScheme(clientId: String) = "com.googleusercontent.apps." + clientId.removeSuffix(".apps.googleusercontent.com")

    /** Where to send the browser to sign in for the server at `text`. */
    suspend fun prepare(text: String): Pending {
        val base = normalize(text) ?: throw LinkError.Refused("That server address doesn't look right.")
        val (code, body) = request(Request.Builder().url("$base/v1/account/config").build())
        val config = if (code == 200) runCatching { json.decodeFromString<Config>(body.decodeToString()) }.getOrNull() else null
        config ?: throw LinkError.Refused("That address isn't a Reiner's Music server.")
        val client = config.ios_client_id?.takeIf { config.google && it.isNotEmpty() }
            ?: throw LinkError.Refused("That server doesn't offer signing in with Google. Scan its code instead.")
        val redirect = redirectScheme(client) + ":/oauth2redirect"
        val verifier = randomText()
        val state = randomText()
        val challenge = base64(MessageDigest.getInstance("SHA-256").digest(verifier.toByteArray()))
        val query = listOf(
            "client_id" to client,
            "redirect_uri" to redirect,
            "response_type" to "code",
            "scope" to "openid email profile",
            "code_challenge" to challenge,
            "code_challenge_method" to "S256",
            "state" to state,
            "prompt" to "select_account",
        ).joinToString("&") { (k, v) -> "$k=${URLEncoder.encode(v, "UTF-8")}" }
        return Pending(base, "https://accounts.google.com/o/oauth2/v2/auth?$query", redirect, verifier, state)
    }

    /** The code in Google's `callback`; null when it isn't this sign-in's, or was turned down. */
    fun codeIn(callback: String, pending: Pending): String? {
        if (callback.substringBefore('?') != pending.redirect) return null
        val values = callback.substringAfter('?', "").substringBefore('#').split('&').associate {
            it.substringBefore('=') to runCatching { URLDecoder.decode(it.substringAfter('=', ""), "UTF-8") }.getOrDefault("")
        }
        return values["code"]?.takeIf { it.isNotEmpty() && values["state"] == pending.state }
    }

    /** The code Google gave back, traded by the server: this phone's key. */
    suspend fun signIn(pending: Pending, code: String, deviceName: String): SignedIn {
        val body = json.encodeToString(
            mapOf(
                "code" to code, "code_verifier" to pending.verifier, "redirect_uri" to pending.redirect, "client" to "ios",
                "device_name" to deviceName, "device_kind" to "android",
            ),
        )
        val (status, said) = request(
            Request.Builder().url("${pending.base}/v1/account/google").post(body.toRequestBody("application/json".toMediaType())).build(),
        )
        if (status != 200) throw LinkError.Refused(why(said, "The server turned that sign-in down."))
        val signed = runCatching { json.decodeFromString<SignedIn>(said.decodeToString()) }.getOrNull()
        return signed?.takeIf { PairLink.isKey(it.key) } ?: throw LinkError.Refused("The server sent no key.")
    }

    private suspend fun request(request: Request): Pair<Int, ByteArray> = try {
        val response = LinkClient.http.newCall(request).answer()
        withContext(Dispatchers.IO) { response.use { it.code to it.body!!.bytes() } }
    } catch (_: IOException) {
        throw LinkError.Refused("Can't reach that server. Check its address and your connection.")
    }

    private fun randomText() = base64(ByteArray(32).also { SecureRandom().nextBytes(it) })

    private fun base64(bytes: ByteArray): String = Base64.getUrlEncoder().withoutPadding().encodeToString(bytes)
}
