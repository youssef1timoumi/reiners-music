package music.reiners.link

import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json

val json = Json {
    ignoreUnknownKeys = true
    explicitNulls = false
    coerceInputValues = true
}

@Serializable
data class Song(
    val id: String,
    val title: String,
    val artist: String,
    val album: String? = null,
    /** Seconds. */
    val duration: Int? = null,
    val cover: String? = null,
)

/** What plays on the computer: `State` in the desktop app's `phone.rs`. */
@Serializable
data class PCState(
    val title: String = "",
    val artist: String = "",
    val album: String? = null,
    val cover_url: String? = null,
    val playing: Boolean = false,
    /** Seconds. */
    val duration: Double = 0.0,
    val position_ms: Double = 0.0,
    val queue: List<Song> = emptyList(),
    val index: Int? = null,
    /** Songs of the computer's queue that come before `queue`'s first. */
    val offset: Int = 0,
    val computer: String? = null,
    /** Goes up each time the computer sends the music to the phone. */
    val handoff: Int? = null,
    /** Asked of the phone by the computer's buttons, while the music plays there. */
    val asks: List<Ask> = emptyList(),
) {
    val current: Song? get() = index?.let { queue.getOrNull(it) }
}

/**
 * A button pressed on the computer for the phone: `toggle`, `next`, `prev`, `seek` (to `value`
 * seconds), `give` (the music back) or `release` (the computer took it back: it stops here).
 */
@Serializable
data class Ask(val n: Long, val cmd: String, val value: Double? = null)

/** Where the computer can play. */
@Serializable
data class Outputs(val outputs: List<Output>, val current: String) {
    /** `kind` is "default", "card", "airplay" or "chromecast"; the default's `id` is empty. */
    @Serializable
    data class Output(val id: String, val name: String, val kind: String)
}

/** An album or a playlist. */
@Serializable
data class ListCard(val kind: String, val id: String, val title: String, val subtitle: String = "", val cover: String? = null) {
    /** One songs can be added to, as far as its id tells. */
    val isOwnPlaylist: Boolean get() = kind == "playlist" && id.startsWith("PL")
    val isLiked: Boolean get() = id == "LM" || id == "VLLM"
    val key: String get() = "$kind-$id"
}

@Serializable
data class Library(val playlists: List<ListCard> = emptyList(), val albums: List<ListCard> = emptyList())

@Serializable
data class SongList(
    val title: String = "",
    val songs: List<Song> = emptyList(),
    /** The account's own playlist, which can be changed. */
    val owned: Boolean = false,
    /** Each song's entry in it, to take that one out. */
    val entries: List<String?> = emptyList(),
) {
    fun entry(i: Int): String? = if (entries.size == songs.size) entries.getOrNull(i) else null

    /** Without the song at `i`, nor its entry. */
    fun without(i: Int) = copy(
        songs = songs.filterIndexed { at, _ -> at != i },
        entries = if (entries.size == songs.size) entries.filterIndexed { at, _ -> at != i } else emptyList(),
    )
}

/** A playlist or album downloaded on the computer, with its songs. */
@Serializable
data class OfflineList(val kind: String, val id: String, val title: String, val subtitle: String = "", val cover: String? = null, val songs: List<Song> = emptyList()) {
    val card: ListCard get() = ListCard(kind, id, title, subtitle, cover)
}

@Serializable
data class Lyrics(val lines: List<Line> = emptyList(), val synced: Boolean = false, val source: String? = null) {
    /** `t` and `d`: start and length, in milliseconds; `gap`, a break nobody sings over. */
    @Serializable
    data class Line(val t: Long, val d: Long = 0, val text: String = "", val gap: Boolean = false)

    /** The line sung at `seconds`: the last one started. */
    fun lineAt(seconds: Double): Int? {
        if (!synced) return null
        val ms = (seconds * 1000).toLong()
        return lines.indexOfLast { it.t <= ms }.takeIf { it >= 0 }
    }
}

/** What a device of the account says it plays. */
@Serializable
data class DeviceNow(val id: String? = null, val title: String? = null, val artist: String? = null, val playing: Boolean? = null, val position_ms: Double? = null)

@Serializable
data class AccountDevice(val id: String, val name: String, val kind: String = "", val me: Boolean = false, val online: Boolean = false, val now: DeviceNow? = null) {
    val isPhone: Boolean get() = kind == "iphone" || kind == "android"
}

@Serializable
data class AccountDevices(val email: String = "", val name: String = "", val devices: List<AccountDevice> = emptyList())

/** A command another device sent this one: as a linked computer's, or music to play. */
@Serializable
data class DeviceCommand(val cmd: String, val value: Double? = null, val songs: List<Song>? = null, val index: Int? = null, val position_ms: Double? = null)

@Serializable
data class Delivered(val from: String = "", val cmd: DeviceCommand)
