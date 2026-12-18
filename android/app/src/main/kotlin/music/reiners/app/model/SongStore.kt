package music.reiners.app.model

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Semaphore
import kotlinx.coroutines.sync.withPermit
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString
import music.reiners.link.Library
import music.reiners.link.LinkClient
import music.reiners.link.LinkError
import music.reiners.link.ListCard
import music.reiners.link.Lyrics
import music.reiners.link.OfflineList
import music.reiners.link.Song
import music.reiners.link.json
import okhttp3.OkHttpClient
import okhttp3.Request
import java.io.File
import java.io.IOException

/** A playlist or album downloaded here: it stays one in Downloads, and plays offline. */
@Serializable
data class SavedList(val card: ListCard, val songs: List<Song>) {
    val id: String get() = card.id
}

/**
 * Songs on the phone: downloaded ones, kept until deleted, and ones only played, which make
 * room for newer ones. Also the library's lists as last seen, for offline.
 *
 * Everything here runs on the main thread, but for the files and the network.
 */
class SongStore(private val platform: Platform, private val scope: CoroutineScope) {
    private val kept = File(platform.files, "songs").apply { mkdirs() }
    private val cache = File(platform.cache, "songs").apply { mkdirs() }
    private val seen = File(platform.files, "lists").apply { mkdirs() }

    private val downloadedIds = mutableStateMapOf<String, Unit>()

    /** Newest first. */
    val downloaded = mutableStateListOf<Song>()

    /** Being fetched now. */
    val downloading = mutableStateListOf<Song>()

    /**
     * Waiting their turn. Kept on disk with those being fetched, so closing the app loses
     * none: they carry on once the computer is reached again.
     */
    val waiting = mutableStateListOf<Song>()

    /** Playlists and albums downloaded, newest first. */
    val lists = mutableStateListOf<SavedList>()

    /** Bytes the downloads take. */
    var used by mutableStateOf(0L)
        private set

    /** Stopped for the computer being out of reach: the rest wait for it. */
    private var held = false
    private val workers = mutableSetOf<Job>()
    private val workerOf = mutableMapOf<String, Job>()
    private var lastSource: LinkClient? = null
    private var lastFailed: (Song, Throwable) -> Unit = { _, _ -> }
    private class Load(val file: Deferred<File>, var users: Int = 0)

    private val loads = mutableMapOf<String, Load>()

    init {
        read<List<Song>>(File(kept, "index.json"))?.filter { file(it.id, kept).exists() }?.let { songs ->
            downloaded += songs
            songs.forEach { downloadedIds[it.id] = Unit }
        }
        read<List<SavedList>>(File(kept, "playlists.json"))?.let { lists += it }
        read<List<Song>>(File(kept, "queue.json"))?.let { songs -> waiting += songs.filter { !isDownloaded(it) } }
        measure()
    }

    // Files

    private fun file(id: String, folder: File) = File(folder, safe(id) + ".m4a")

    private fun safe(name: String) = name.map { if (it.isLetterOrDigit() || it == '-' || it == '_') it else '_' }.joinToString("")

    private inline fun <reified T> read(file: File): T? = runCatching { json.decodeFromString<T>(file.readText()) }.getOrNull()

    private inline fun <reified T> write(value: T, file: File) {
        // Whole or not at all: the app can be closed at any time.
        val part = File(file.path + ".part")
        runCatching {
            part.writeText(json.encodeToString(value))
            part.renameTo(file)
        }
    }

    private fun save() = write(downloaded.toList(), File(kept, "index.json"))
    private fun saveLists() = write(lists.toList(), File(kept, "playlists.json"))
    private fun saveQueue() = write(downloading + waiting, File(kept, "queue.json"))

    private fun measure() {
        used = kept.listFiles().orEmpty().sumOf { it.length() }
    }

    fun isDownloaded(song: Song) = song.id in downloadedIds
    fun isWaiting(song: Song) = downloading.any { it.id == song.id } || waiting.any { it.id == song.id }

    /** Whether it plays without the computer. */
    fun isHere(song: Song) = local(song.id) != null

    fun local(id: String): File? = if (id.isEmpty()) null else listOf(kept, cache).map { file(id, it) }.firstOrNull { it.exists() }

    /** The downloaded song's cover, for offline. */
    fun cover(id: String): File? = if (id in downloadedIds) File(kept, safe(id) + ".jpg").takeIf { it.exists() } else null

    // Playlists kept

    fun savedList(id: String) = lists.firstOrNull { it.id == id }

    /** Kept as a playlist, with its songs as they are now: first, as the newest. */
    fun keepList(card: ListCard, songs: List<Song>) {
        lists.removeAll { it.id == card.id }
        lists.add(0, SavedList(card, songs))
        saveLists()
    }

    /** No longer kept; its songs go too, but for those another kept list has. */
    fun removeList(id: String) {
        val list = savedList(id) ?: return
        lists.remove(list)
        val others = lists.flatMap { l -> l.songs.map { it.id } }.toSet()
        delete(list.songs.filter { it.id !in others })
        saveLists()
    }

    /** No longer kept as a playlist; its songs stay in Downloads. */
    fun forgetList(id: String) {
        lists.removeAll { it.id == id }
        saveLists()
    }

    fun renameList(id: String, title: String) = change(id) { it.copy(card = it.card.copy(title = title)) }

    private fun change(id: String, how: (SavedList) -> SavedList) {
        val i = lists.indexOfFirst { it.id == id }
        if (i < 0) return
        lists[i] = how(lists[i])
        saveLists()
    }

    /**
     * Playlists and albums whose every song is already here become downloaded playlists. Their
     * songs are as last seen, else asked of the computer, when there's one.
     */
    suspend fun adopt(cards: List<ListCard>, from: LinkClient?) {
        for (card in cards) {
            if (savedList(card.id) != null || downloaded.isEmpty()) continue
            val songs = remembered<List<Song>>(card.key) ?: from?.let { pc ->
                attempt { pc.list(card).songs }?.also { remember(it, card.key) }
            } ?: continue
            adopt(card, songs)
        }
    }

    /** The computer's downloaded lists, whose songs come with them. */
    fun adoptOffline(offline: List<OfflineList>) = offline.forEach { adopt(it.card, it.songs) }

    fun adopt(card: ListCard, songs: List<Song>) {
        if (savedList(card.id) != null || songs.isEmpty() || !songs.all(::isDownloaded)) return
        lists += SavedList(card, songs)
        saveLists()
    }

    // Fetching

    /** The song's file, from the computer unless it's here. Asked for twice, it's fetched once. */
    suspend fun fetch(song: Song, from: LinkClient?): File {
        local(song.id)?.let { return it }
        val load = loads.getOrPut(song.id) {
            from ?: throw LinkError.NotFound()
            val to = file(song.id, cache)
            Load(
                scope.async {
                    from.song(song.id, to)
                    to
                },
            )
        }
        load.users++
        try {
            return load.file.await().also { prune(it) }
        } finally {
            // Its request stops with the last one waiting for it.
            if (--load.users == 0) {
                loads.remove(song.id)
                load.file.cancel()
            }
        }
    }

    /** Kept on the phone, a few at a time. A problem with one is given to `failed`. */
    fun download(songs: List<Song>, from: LinkClient?, failed: (Song, Throwable) -> Unit) {
        waiting += songs.filter { it.id.isNotEmpty() && !isDownloaded(it) && !isWaiting(it) }.distinctBy { it.id }
        saveQueue()
        held = false
        lastSource = from
        lastFailed = failed
        startWorkers()
    }

    val hasLeft: Boolean get() = waiting.isNotEmpty()

    /** Carries on with those left, as when the app opened, or after the computer was away. */
    fun resume(from: LinkClient?, failed: (Song, Throwable) -> Unit) {
        if (waiting.isNotEmpty() && workers.isEmpty()) download(emptyList(), from, failed)
    }

    private fun startWorkers() {
        val source = lastSource
        val failed = lastFailed
        repeat((AT_ONCE - workers.size).coerceIn(0, waiting.size)) {
            val worker = scope.launch(start = CoroutineStart.LAZY) { work(source, failed) }
            workers += worker
            worker.invokeOnCompletion { scope.launch { workers -= worker } }
            worker.start()
        }
    }

    private suspend fun work(from: LinkClient?, failed: (Song, Throwable) -> Unit) {
        while (!held && waiting.isNotEmpty()) {
            currentCoroutineContext().ensureActive()
            val song = waiting.removeAt(0)
            downloading += song
            currentCoroutineContext()[Job]?.let { workerOf[song.id] = it }
            try {
                keep(song, from)
            } catch (e: CancellationException) {
                throw e
            } catch (_: LinkError.Unlinked) {
                hold(song)
            } catch (e: LinkError.NotFound) {
                // Out of reach, or only this song too slow? If the computer answers, it's the
                // song: it fails alone and the rest go on, rather than it being tried for ever.
                if (from != null && attempt { from.state() } != null) failed(song, e) else hold(song)
            } catch (e: Exception) {
                failed(song, e)
            } finally {
                downloading.removeAll { it.id == song.id }
                workerOf.remove(song.id)
                saveQueue()
            }
        }
    }

    private fun hold(song: Song) {
        waiting.add(0, song)
        held = true
    }

    /** Stops every download, those under way too. */
    fun stopAll() = stop(downloading + waiting)

    /** Stops these songs' downloads, under way or waiting; the others go on. */
    fun stop(songs: List<Song>) {
        val ids = songs.map { it.id }.toSet()
        waiting.removeAll { it.id in ids }
        for (id in ids) {
            workerOf.remove(id)?.let {
                it.cancel()
                workers -= it
            }
        }
        saveQueue()
        // The stopped workers' share of what's left goes to new ones.
        if (!held) startWorkers()
    }

    private suspend fun keep(song: Song, from: LinkClient?) {
        val got = fetch(song, from)
        val to = file(song.id, kept)
        withContext(Dispatchers.IO) {
            // Copied: the player may be reading the one it was played from.
            if (got != to && !to.exists()) {
                val part = File(to.path + ".part")
                got.copyTo(part, overwrite = true)
                if (!part.renameTo(to)) throw IOException("There's no room for this song.")
            }
            song.cover?.let { saveCover(it, File(kept, safe(song.id) + ".jpg")) }
        }
        // Its lyrics too, so they show offline: none is no reason to fail the song.
        if (from != null && lyricsKept(song.id) == null) attempt { from.lyrics(song) }?.let { keepLyrics(it, song.id) }
        if (!isDownloaded(song)) {
            downloaded.add(0, song)
            downloadedIds[song.id] = Unit
        }
        save()
        measure()
    }

    private fun saveCover(url: String, to: File) {
        runCatching {
            web.newCall(Request.Builder().url(url).build()).execute().use { r ->
                if (r.isSuccessful) to.writeBytes(r.body!!.bytes())
            }
        }
    }

    fun delete(songs: List<Song>) {
        for (song in songs) {
            downloaded.removeAll { it.id == song.id }
            downloadedIds.remove(song.id)
            for (end in listOf(".m4a", ".jpg", ".lyrics.json")) File(kept, safe(song.id) + end).delete()
        }
        save()
        measure()
    }

    fun deleteAll() {
        delete(downloaded.toList())
        lists.clear()
        saveLists()
    }

    /** The oldest songs only played go once there's too much of them. */
    private fun prune(keep: File) {
        val files = cache.listFiles().orEmpty().sortedBy { it.lastModified() }
        var total = files.sumOf { it.length() }
        for (old in files) {
            if (total <= CACHE_LIMIT) break
            if (old == keep || old.name.endsWith(".part")) continue
            total -= old.length()
            old.delete()
        }
    }

    // Lyrics

    /** Lyrics fetched before: kept with a download, or from the last time it was played. */
    fun lyricsKept(id: String): Lyrics? = read(File(kept, safe(id) + ".lyrics.json"))

    fun keepLyrics(words: Lyrics, id: String) = write(words, File(kept, safe(id) + ".lyrics.json"))

    // Resync

    /** How far a resync is: songs looked at, of how many. */
    var resyncing by mutableStateOf<Pair<Int, Int>?>(null)
        private set

    /** What the last resync did, in a line. */
    var resynced by mutableStateOf<String?>(null)
        private set

    /**
     * Every download looked over: a song whose file is missing or won't open is fetched again,
     * as are songs a downloaded playlist has gained or lacks; missing lyrics and covers come too.
     */
    suspend fun resync(from: LinkClient, failed: (Song, Throwable) -> Unit) {
        if (resyncing != null) return
        resynced = null
        val all = downloaded.toList()
        resyncing = 0 to all.size
        try {
            val broken = withContext(Dispatchers.IO) { all.filter { !platform.plays(file(it.id, kept)) } }
            delete(broken)
            remembered<Library>("library")?.let { adopt(it.playlists + it.albums, from) }

            // Playlists as they are now on the computer: new songs come too.
            val gained = mutableListOf<Song>()
            for (list in lists.toList()) {
                val songs = attempt { from.list(list.card).songs }?.takeIf { it.isNotEmpty() } ?: list.songs
                if (songs != list.songs) change(list.id) { it.copy(songs = songs) }
                gained += songs.filter { !isDownloaded(it) }
            }
            val again = (broken + gained).distinctBy { it.id }
            download(again, from, failed)

            // Lyrics and covers for the rest, a few at a time.
            val here = downloaded.toList()
            resyncing = 0 to here.size
            var found = 0
            val few = Semaphore(4)
            coroutineScope {
                for (song in here) launch {
                    few.withPermit {
                        val cover = File(kept, safe(song.id) + ".jpg")
                        if (!cover.exists()) song.cover?.let { url -> withContext(Dispatchers.IO) { saveCover(url, cover) } }
                        if (lyricsKept(song.id) == null) {
                            attempt { from.lyrics(song) }?.takeIf { it.lines.isNotEmpty() }?.let {
                                keepLyrics(it, song.id)
                                found++
                            }
                        }
                        resyncing = resyncing?.let { (done, of) -> done + 1 to of }
                    }
                }
            }
            val added = again.size - broken.size
            resynced = listOfNotNull(
                if (broken.isNotEmpty()) "${songs(broken.size)} downloading again" else null,
                if (added > 0) "${songs(added)} new in your playlists" else null,
                if (found > 0) "lyrics for ${songs(found)}" else null,
            ).joinToString(" · ").ifEmpty { "Everything is in sync." }
        } finally {
            resyncing = null
        }
    }

    // Lists, for offline

    /** What the computer last gave under `key`. */
    internal inline fun <reified T> remembered(key: String): T? = read(listFile(key))

    internal inline fun <reified T> remember(value: T, key: String) = write(value, listFile(key))

    private fun listFile(key: String) = File(seen, safe(key) + ".json")

    companion object {
        /** Songs fetched at once: the computer fetches each from the web first, which is slow alone. */
        private const val AT_ONCE = 3
        private const val CACHE_LIMIT = 1_000_000_000L
        private val web = OkHttpClient()
    }
}

fun songs(n: Int) = if (n == 1) "1 song" else "$n songs"

/** What `what` gives, or null when it fails; cancelled, it stays so. */
suspend fun <T> attempt(what: suspend () -> T): T? = try {
    what()
} catch (e: CancellationException) {
    throw e
} catch (_: Exception) {
    null
}
