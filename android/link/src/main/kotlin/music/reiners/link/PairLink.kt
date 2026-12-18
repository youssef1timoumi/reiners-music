package music.reiners.link

import kotlinx.serialization.Serializable
import java.net.URI
import java.net.URLDecoder
import java.net.URLEncoder

/**
 * What the QR code on the computer says: `reinersmusic://pair?host=a,b&port=…&token=…`, and a
 * server's, with `&server=1`.
 */
@Serializable
data class PairLink(
    val hosts: List<String>,
    val port: Int,
    val token: String,
    /** A server's: it searches and gives songs, and plays nothing. */
    val server: Boolean = false,
    /** A server on the internet: its HTTPS address. A computer is always on the home network. */
    val base: String? = null,
) {
    companion object {
        /**
         * Null for anything but a code for a computer on the home network, or an HTTPS server:
         * a web page can open such a link too, and mustn't point the app elsewhere.
         */
        fun parse(text: String): PairLink? {
            val start = "reinersmusic://pair?"
            if (!text.startsWith(start)) return null
            val values = mutableMapOf<String, String>()
            for (part in text.removePrefix(start).split('&')) {
                val at = part.indexOf('=')
                if (at < 0) continue
                val value = runCatching { URLDecoder.decode(part.substring(at + 1), "UTF-8") }.getOrNull() ?: return null
                values.putIfAbsent(part.substring(0, at), value)
            }
            val token = values["token"]?.takeIf(::isKey)?.lowercase() ?: return null
            val server = values["server"] == "1"
            val url = values["url"]
            if (server && url != null) {
                val base = checkedBase(url) ?: return null
                val at = URI(base)
                return PairLink(listOf(at.host), if (at.port > 0) at.port else 443, token, true, base)
            }
            val hosts = values["host"].orEmpty().split(',').filter(::isLocal)
            val port = values["port"]?.toIntOrNull()?.takeIf { it in 1..65535 } ?: return null
            if (hosts.isEmpty()) return null
            return PairLink(hosts, port, token, server)
        }

        fun isKey(text: String) = text.length == 64 && text.all { it in '0'..'9' || it in 'a'..'f' || it in 'A'..'F' }

        /** HTTPS only, a plain host and path. */
        private fun checkedBase(text: String): String? {
            val url = runCatching { URI(text) }.getOrNull() ?: return null
            val host = url.host?.takeIf { h -> h.isNotEmpty() && h.all { it.isPlain() || it == '.' || it == '-' } } ?: return null
            if (url.scheme != "https" || url.rawUserInfo != null || url.rawQuery != null || url.rawFragment != null) return null
            val path = url.rawPath.orEmpty()
            if (!path.all { it.isPlain() || it in "/-_" }) return null
            return "https://$host${if (url.port > 0) ":${url.port}" else ""}${path.trimEnd('/')}"
        }

        private fun Char.isPlain() = this in 'a'..'z' || this in 'A'..'Z' || this in '0'..'9'

        fun isLocal(host: String): Boolean {
            if (host.endsWith(".local")) {
                val name = host.removeSuffix(".local")
                return name.isNotEmpty() && name.all { it.isPlain() || it == '-' || it == '_' }
            }
            val parts = host.split('.').map { p ->
                p.takeIf { it.length in 1..3 && it.all { c -> c in '0'..'9' } }?.toInt()?.takeIf { it <= 255 } ?: return false
            }
            if (parts.size != 4) return false
            val (a, b) = parts
            // The last, Tailscale's: they reach the computer from anywhere.
            return a == 10 || a == 127 || (a == 192 && b == 168) || (a == 172 && b in 16..31) || (a == 100 && b in 64..127)
        }

        /** The link a sign-in makes: the server at `base`, with this device's own key. */
        fun ofServer(base: String, key: String): PairLink? =
            parse("reinersmusic://pair?url=${URLEncoder.encode(base, "UTF-8")}&token=$key&server=1")
    }
}
