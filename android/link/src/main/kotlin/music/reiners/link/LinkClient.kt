package music.reiners.link

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.launch
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import okhttp3.Call
import okhttp3.Callback
import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody
import okhttp3.RequestBody.Companion.toRequestBody
import okhttp3.Response
import java.io.File
import java.io.IOException
import java.net.URLEncoder
import java.util.concurrent.TimeUnit
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException

sealed class LinkError(message: String) : IOException(message) {
    class NotFound : LinkError("Can't reach your computer. Is Reiner's Music open, with Phone link on, on the same Wi-Fi?")
    class Unlinked : LinkError("Your computer has a new code. Scan it to link again.")
    class Refused(why: String) : LinkError(why)
}

/** Waits for the answer; cancelled, the request is too. */
internal suspend fun Call.answer(): Response = suspendCancellableCoroutine { waiting ->
    waiting.invokeOnCancellation { cancel() }
    enqueue(object : Callback {
        override fun onFailure(call: Call, e: IOException) {
            if (waiting.isActive) waiting.resumeWithException(e)
        }

        override fun onResponse(call: Call, response: Response) {
            if (waiting.isActive) waiting.resume(response) else response.close()
        }
    })
}

/** What a computer or server said went wrong. */
internal fun why(body: ByteArray, otherwise: String): String =
    runCatching { json.parseToJsonElement(body.decodeToString()).jsonObject["error"]!!.jsonPrimitive.content }.getOrDefault(otherwise)

/** Talks to Reiner's Music on the computer, or to a server. */
class LinkClient(val link: PairLink, private val name: String? = null) {
    /** What plays on the phone, told with each request. */
    @Volatile private var now: String? = null

    /** The address that answered last. */
    @Volatile private var found: String? = null

    suspend fun state(): PCState = get("/v1/state", timeout = 5)

    // A server's account

    suspend fun devices(): AccountDevices = get("/v1/devices", timeout = 10)

    suspend fun presence(now: DeviceNow) {
        ask("POST", "/v1/presence", body = json.encodeToString(now), timeout = 10)
    }

    /** Commands sent to this device, waiting up to `wait` seconds for one. */
    suspend fun inbox(wait: Int): List<Delivered> = get("/v1/inbox", mapOf("wait" to "$wait"), timeout = wait + 15L)

    suspend fun send(command: DeviceCommand, device: String) {
        if (device.isEmpty() || !device.all { it.isLetterOrDigit() }) throw LinkError.NotFound()
        ask("POST", "/v1/devices/$device/cmd", body = json.encodeToString(command), timeout = 15)
    }

    suspend fun signOut() {
        ask("POST", "/v1/account/signout", body = "", timeout = 10)
    }

    // Music

    suspend fun library(): Library = get("/v1/library")
    suspend fun downloads(): List<Song> = get("/v1/downloads")
    suspend fun offline(): List<OfflineList> = get("/v1/offline")
    suspend fun search(text: String): List<Song> = get("/v1/search", mapOf("q" to text))
    suspend fun list(card: ListCard): SongList = get("/v1/list", mapOf("kind" to card.kind, "id" to card.id))
    suspend fun outputs(): Outputs = get("/v1/outputs", timeout = 10)

    suspend fun lyrics(song: Song): Lyrics = get(
        "/v1/lyrics",
        buildMap {
            put("id", song.id)
            put("title", song.title)
            put("artist", song.artist)
            song.album?.let { put("album", it) }
            song.duration?.let { put("duration", "$it") }
        },
        timeout = 40,
    )

    /** The song's .m4a, into `to`: whole, or not at all. */
    suspend fun song(id: String, to: File) {
        if (id.isEmpty() || !id.all { it.isLetterOrDigit() || it == '-' || it == '_' }) throw LinkError.Refused("That isn't a song.")
        val part = File(to.path + ".part")
        answered("GET", "/v1/song/$id", timeout = 600) { response ->
            try {
                response.body!!.byteStream().use { from -> part.outputStream().use { from.copyTo(it) } }
                val head = ByteArray(8)
                val read = part.inputStream().use { it.read(head) }
                if (read < 8 || head.decodeToString(4, 8) != "ftyp") throw LinkError.Refused("That isn't a song.")
                if (!part.renameTo(to)) throw LinkError.Refused("This song couldn't be saved. Is there room for it?")
            } finally {
                part.delete()
            }
        }
    }

    // Playlists

    @Serializable private data class New(val title: String, val songs: List<Song>)

    @Serializable private data class Add(val songs: List<Song>, val again: Boolean)

    @Serializable private data class Remove(val id: String, val entry: String?)

    /** A new private playlist on the computer's account. */
    suspend fun makePlaylist(title: String, songs: List<Song>) {
        change("", json.encodeToString(New(title, songs)))
    }

    /** False when some are in it already, and none were added; `again` adds them anyway. */
    suspend fun add(songs: List<Song>, list: String, again: Boolean): Boolean {
        val said = change("/${safe(list)}/add", json.encodeToString(Add(songs, again)))
        return json.parseToJsonElement(said.decodeToString()).jsonObject["duplicates"]?.jsonPrimitive?.content != "true"
    }

    suspend fun remove(song: Song, entry: String?, list: String) {
        change("/${safe(list)}/remove", json.encodeToString(Remove(song.id, entry)))
    }

    suspend fun rename(list: String, title: String) {
        change("/${safe(list)}/rename", json.encodeToString(mapOf("title" to title)))
    }

    suspend fun delete(list: String) {
        change("/${safe(list)}/delete", "{}")
    }

    private suspend fun change(path: String, body: String): ByteArray = try {
        ask("POST", "/v1/playlists$path", body = body, timeout = 30)
    } catch (e: LinkError.Refused) {
        throw if (e.message == "no such thing") LinkError.Refused("Update Reiner's Music on your computer to change playlists from here.") else e
    }

    private fun safe(id: String) = id.filter { it in 'a'..'z' || it in 'A'..'Z' || it in '0'..'9' || it == '-' || it == '_' }

    // Playing

    /** Where the music plays and what it is: while it's this phone, the computer's buttons work the phone. */
    fun report(here: Boolean, song: Song?, seconds: Double, playing: Boolean) {
        now = listOf(
            "out" to if (here) "phone" else "computer",
            "id" to song?.id.orEmpty(),
            "title" to song?.title.orEmpty().take(200),
            "artist" to song?.artist.orEmpty().take(200),
            "pos" to "${(seconds.coerceAtLeast(0.0) * 1000).toLong()}",
            "play" to if (playing) "1" else "0",
        ).joinToString("&") { (k, v) -> "$k=${URLEncoder.encode(v, "UTF-8")}" }
    }

    /** `cmd` as the desktop app's `phone.rs` lists them. */
    suspend fun send(cmd: String, value: JsonPrimitive? = null) {
        val body = JsonObject(
            buildMap {
                put("cmd", JsonPrimitive(cmd))
                value?.let { put("value", it) }
            },
        )
        ask("POST", "/v1/cmd", body = body.toString(), timeout = 5)
    }

    @Serializable private data class Play(val songs: List<Song>, val index: Int, val position_ms: Long)

    suspend fun play(songs: List<Song>, index: Int, seconds: Double) {
        ask("POST", "/v1/play", body = json.encodeToString(Play(songs, index, (seconds.coerceAtLeast(0.0) * 1000).toLong())), timeout = 10)
    }

    // Requests

    private suspend inline fun <reified T> get(path: String, query: Map<String, String> = emptyMap(), timeout: Long = 30): T {
        val said = ask("GET", path, query, timeout = timeout)
        return try {
            json.decodeFromString<T>(said.decodeToString())
        } catch (_: IllegalArgumentException) {
            throw LinkError.Refused("Your computer said something this app doesn't understand. Update both.")
        }
    }

    private suspend fun ask(method: String, path: String, query: Map<String, String> = emptyMap(), body: String? = null, timeout: Long): ByteArray =
        answered(method, path, query, body, timeout) { it.body!!.bytes() }

    private suspend fun <T> answered(method: String, path: String, query: Map<String, String> = emptyMap(), body: String? = null, timeout: Long, read: (Response) -> T): T {
        val host = host()
        try {
            return to(host, method, path, query, body, timeout, read)
        } catch (e: LinkError) {
            throw e
        } catch (_: IOException) {
            // It may be at another address now: looked for again next time.
            found = null
            throw LinkError.NotFound()
        }
    }

    private suspend fun <T> to(host: String, method: String, path: String, query: Map<String, String>, body: String?, timeout: Long, read: (Response) -> T): T {
        val url = (link.base?.toHttpUrlOrNull()?.newBuilder() ?: HttpUrl.Builder().scheme("http").host(host).port(link.port))
            .addPathSegments(path.removePrefix("/"))
            .apply { query.toSortedMap().forEach { (k, v) -> addQueryParameter(k, v) } }
            .build()
        val sent: RequestBody? = if (method == "POST") body.orEmpty().toByteArray().toRequestBody() else null
        val request = Request.Builder().url(url).method(method, sent)
            .header("Authorization", "Bearer ${link.token}")
            .apply {
                name?.let { header("X-Phone-Name", URLEncoder.encode(it, "UTF-8").replace("+", "%20")) }
                now?.let { header("X-Phone-Now", it) }
            }
            .build()
        val client = http.newBuilder().callTimeout(timeout, TimeUnit.SECONDS).readTimeout(timeout.coerceAtMost(120), TimeUnit.SECONDS).build()
        val response = client.newCall(request).answer()
        // Reading waits on the network too.
        return withContext(Dispatchers.IO) {
            response.use {
                when (it.code) {
                    200 -> read(it)
                    401 -> throw LinkError.Unlinked()
                    else -> throw LinkError.Refused(why(it.body!!.bytes(), "Your computer couldn't do that."))
                }
            }
        }
    }

    /** The first of the computer's addresses to answer, all asked at once. */
    private suspend fun host(): String {
        found?.let { return it }
        if (link.base != null) return link.hosts.first()
        return coroutineScope {
            val answers = Channel<Result<String>>(link.hosts.size)
            val asking = launch {
                for (host in link.hosts) {
                    launch {
                        val answer = try {
                            to(host, "GET", "/v1/state", emptyMap(), null, 4) { }
                            Result.success(host)
                        } catch (e: CancellationException) {
                            throw e
                        } catch (e: Exception) {
                            Result.failure(e as? LinkError ?: LinkError.NotFound())
                        }
                        answers.send(answer)
                    }
                }
            }
            var why: Throwable = LinkError.NotFound()
            repeat(link.hosts.size) {
                val answer = answers.receive()
                answer.onSuccess { host ->
                    found = host
                    asking.cancel()
                    return@coroutineScope host
                }
                answer.onFailure { if (it !is LinkError.NotFound) why = it }
            }
            throw why
        }
    }

    companion object {
        // No redirects: the key goes to the address linked, and nowhere else.
        internal val http: OkHttpClient = OkHttpClient.Builder()
            .connectTimeout(8, TimeUnit.SECONDS)
            .followRedirects(false)
            .build()
    }
}
