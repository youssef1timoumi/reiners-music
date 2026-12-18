package music.reiners.app.model

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.JsonPrimitive
import music.reiners.link.Account
import music.reiners.link.AccountDevice
import music.reiners.link.Ask
import music.reiners.link.DeviceCommand
import music.reiners.link.DeviceNow
import music.reiners.link.LinkClient
import music.reiners.link.LinkError
import music.reiners.link.ListCard
import music.reiners.link.Outputs
import music.reiners.link.PCState
import music.reiners.link.PairLink
import music.reiners.link.Song
import music.reiners.link.json
import java.io.File
import kotlin.coroutines.ContinuationInterceptor

enum class Output { Phone, Computer }

@Serializable
data class AccountInfo(val email: String, val name: String? = null, val base: String)

/**
 * The queue, where it plays, and the link with the computer: the iPhone app's `AppModel`, on
 * Android. `scope` is the main thread's, and lasts as long as the app.
 */
class AppModel(
    private val platform: Platform,
    private val scope: CoroutineScope,
    makePlayer: (fetch: suspend (Song) -> File) -> Player,
) {
    private val main = scope.coroutineContext[ContinuationInterceptor]!!
    val store = SongStore(platform, scope)

    /** Asked for from the player's own thread. */
    val player: Player = makePlayer { song -> withContext(main) { store.fetch(song, source) } }

    var link by mutableStateOf(secretLink("computer"))
        private set

    /** A server of the owner's: with the computer out of reach, search, lists, downloads and lyrics come from it. */
    var serverLink by mutableStateOf(secretLink("server"))
        private set
    var computer: LinkClient? = link?.let { LinkClient(it, platform.deviceName) }
        private set
    private var server: LinkClient? = serverLink?.let { LinkClient(it, platform.deviceName) }

    /** A code just scanned, waiting for a yes. */
    var offered by mutableStateOf<PairLink?>(null)
    var pc by mutableStateOf<PCState?>(null)
        private set
    var connected by mutableStateOf(false)
        private set

    /** Whether the server answered last time it was asked. */
    var serverUp by mutableStateOf(false)
        private set
    var output by mutableStateOf(Output.Phone)
        private set
    var queue by mutableStateOf<List<Song>>(emptyList())
        private set
    var index by mutableStateOf<Int?>(null)
        private set

    /** Where the music is on its way to, while it moves. */
    var moving by mutableStateOf<Output?>(null)
        private set
    var error by mutableStateOf<String?>(null)

    /** What was just done, shown for a moment. */
    var added by mutableStateOf<String?>(null)

    /** Songs a playlist is being picked for. */
    var adding by mutableStateOf<List<Song>?>(null)

    /** Goes up with each change made to playlists here: what shows them loads again. */
    var listsChanged by mutableStateOf(0)
        private set
    var shuffle by mutableStateOf(false)
    var repeatOne by mutableStateOf(false)

    /** Lyrics in place of the cover, as last left. */
    var showLyrics: Boolean
        get() = platform.setting("lyrics") == "1"
        set(on) = platform.saveSetting("lyrics", if (on) "1" else null)

    /** Searches made, newest first. */
    var recent by mutableStateOf(platform.setting("searches")?.lines().orEmpty())
        private set

    /** What the last one found, for when its screen is opened again. */
    var lastFound = emptyList<Song>()

    fun searched(text: String) {
        recent = (listOf(text) + recent.filter { it != text }).take(8)
        platform.saveSetting("searches", recent.joinToString("\n"))
    }

    fun clearRecent() {
        recent = emptyList()
        platform.saveSetting("searches", null)
    }

    /** The app is on screen. */
    var visible = false

    /** When `pc` came, to move its position along between answers. */
    private var heardAt = 0L
    private var move = 0

    /** The computer's handoff count last seen: when it goes up, the music comes here. */
    private var handoff: Int? = null
    private var heardOnce = false

    /** The computer's last ask done: each is done once. */
    private var asked: Long? = null

    /** Asks in a row the computer didn't answer: a blip isn't taken for gone. */
    private var misses = 0

    @Serializable private data class SavedQueue(val songs: List<Song>, val index: Int? = null)
    private val queueFile = File(platform.files, "playing.json")

    init {
        // The queue as it was when the app closed: it plays again from there with Play.
        runCatching { json.decodeFromString<SavedQueue>(queueFile.readText()) }.getOrNull()?.let {
            queue = it.songs
            index = it.index?.takeIf { i -> i in it.songs.indices }
        }
        player.onFinished = ::finished
        player.onFailed = { error = it }
    }

    private fun setQueue(songs: List<Song>, at: Int?) {
        queue = songs
        index = at
        val some = SavedQueue(songs.take(2000), at)
        runCatching {
            val part = File(queueFile.path + ".part")
            part.writeText(json.encodeToString(some))
            part.renameTo(queueFile)
        }
    }

    private fun say(e: Throwable) {
        error = e.message ?: "Something went wrong."
    }

    // Link

    private fun secretLink(name: String): PairLink? = platform.secret(name)?.let { runCatching { json.decodeFromString<PairLink>(it) }.getOrNull() }

    fun scanned(text: String) {
        val link = PairLink.parse(text.trim())
        if (link != null) offered = link else error = "That code isn't from Reiner's Music on your network."
    }

    /** Linked to a computer or a server: there's somewhere to get songs from. */
    val linked: Boolean get() = link != null || serverLink != null

    /** Songs can be had now: from the computer, or else the server. */
    val online: Boolean get() = connected || serverUp

    /** Where songs, lists and lyrics come from: the computer when it's there, else the server. */
    val source: LinkClient? get() = if (connected) computer else (if (serverUp) server else null) ?: computer ?: server

    fun accept(new: PairLink) {
        platform.saveSecret(if (new.server) "server" else "computer", json.encodeToString(new))
        val client = LinkClient(new, platform.deviceName)
        if (new.server) {
            serverLink = new
            server = client
            scope.launch { checkServer() }
        } else {
            link = new
            computer = client
            pc = null
            handoff = null
            asked = null
            outputs = null
            scope.launch { refresh() }
        }
    }

    fun unlink() {
        link = null
        computer = null
        pc = null
        connected = false
        output = Output.Phone
        handoff = null
        asked = null
        outputs = null
        platform.saveSecret("computer", null)
    }

    fun unlinkServer() {
        serverLink = null
        server = null
        serverUp = false
        platform.saveSecret("server", null)
        // The account's key was the server's: signed out with it.
        account = null
        devices = emptyList()
        platform.saveSetting("account", null)
    }

    // Account (signed in with Google to the server)

    var account by mutableStateOf(platform.setting("account")?.let { runCatching { json.decodeFromString<AccountInfo>(it) }.getOrNull() }?.takeIf { server != null })
        private set

    /** The account's other devices, as last heard. */
    var devices by mutableStateOf<List<AccountDevice>>(emptyList())
        private set
    var signingIn by mutableStateOf(false)
        private set
    private var pending: Account.Pending? = null
    private var accountAskedAt = 0L

    /** Where to send the browser to sign in for the server at `address`; null when it can't. */
    suspend fun prepareSignIn(address: String): String? {
        signingIn = true
        return try {
            Account.prepare(address).also { pending = it }.url
        } catch (e: LinkError) {
            say(e)
            null
        } finally {
            signingIn = false
        }
    }

    /** Google came back: the server makes this phone one of the account's devices. */
    fun signInAnswered(callback: String) {
        val asked = pending ?: return
        pending = null
        val code = Account.codeIn(callback, asked) ?: return
        signingIn = true
        scope.launch {
            try {
                val signed = Account.signIn(asked, code, platform.deviceName)
                accept(PairLink.ofServer(asked.base, signed.key) ?: throw LinkError.Refused("That server address doesn't look right."))
                val info = AccountInfo(signed.email, signed.name, asked.base)
                account = info
                platform.saveSetting("account", json.encodeToString(info))
                accountAskedAt = 0
            } catch (e: LinkError) {
                say(e)
            } finally {
                signingIn = false
            }
        }
    }

    fun signOut() {
        val was = server
        scope.launch { attempt { was?.signOut() } }
        unlinkServer()
    }

    /** The account's devices that aren't the computer linked here, which has a card of its own. */
    val otherDevices: List<AccountDevice>
        get() {
            val name = pc?.computer
            return if (link != null && connected && name != null) devices.filter { it.isPhone || it.name != name } else devices
        }

    /** Tells the server what plays here and asks for the other devices, every 5 s at most. */
    private suspend fun syncAccount() {
        val server = server?.takeIf { account != null } ?: return
        if (clock() - accountAskedAt < 5000) return
        accountAskedAt = clock()
        val here = output == Output.Phone
        val song = if (here) current else null
        attempt { server.presence(DeviceNow(song?.id, song?.title, song?.artist, here && player.playing, if (here) player.position * 1000 else null)) }
        try {
            devices = server.devices().devices.filter { !it.me }
        } catch (_: LinkError.Unlinked) {
            unlinkServer()
            error = "This phone was signed out of your Reiner's Music account."
        } catch (_: LinkError) {
        }
    }

    private fun obeyDevice(c: DeviceCommand) {
        val here = output == Output.Phone
        when (c.cmd) {
            "play" -> c.songs?.takeIf { it.isNotEmpty() }?.let { songs ->
                if (!here && connected) tell("pause")
                move++
                moving = null
                output = Output.Phone
                val i = (c.index ?: 0).coerceIn(songs.indices)
                setQueue(songs, i)
                player.play(songs[i], (c.position_ms ?: 0.0) / 1000)
            }
            "pause" -> if (player.playing) player.pause()
            "resume" -> if (!player.playing && player.isLoaded) player.resume()
            "toggle" -> if (here) toggle()
            "next" -> if (here) next()
            "prev" -> if (here) previous()
            "seek" -> c.value?.let { if (here) seek(it) }
        }
    }

    /** What plays (here, or on the computer from here) goes on on another device of the account. */
    fun playOn(device: AccountDevice) {
        val server = server ?: return
        val songs = shownQueue
        val i = shownIndex?.takeIf { it in songs.indices } ?: run {
            error = "Play something first, then send it to another device."
            return
        }
        val first = (i - 20).coerceAtLeast(0)
        val sent = songs.subList(first, (first + 100).coerceAtMost(songs.size)).toList()
        val at = position
        scope.launch {
            try {
                server.send(DeviceCommand("play", songs = sent, index = i - first, position_ms = at * 1000), device.id)
                if (output == Output.Phone) player.pause() else tell("pause")
                added = "Playing on ${device.name}"
            } catch (e: LinkError) {
                say(e)
            }
        }
    }

    // Following the computer

    private var serverAskedAt = 0L

    /** A server that answers stands in for the computer when that's out of reach. */
    private suspend fun checkServer() {
        val server = server ?: return
        serverAskedAt = clock()
        serverUp = attempt { server.state() } != null && server === this.server
        if (serverUp && !connected) resumeDownloads()
    }

    /** Follows the computer and the account while the app is on screen or plays. */
    suspend fun follow() {
        scope.launch { followInbox() }
        while (true) {
            if (awake) {
                refresh()
                syncAccount()
            }
            // Often enough for the computer's "Play on" to be quick to answer.
            delay(if (output == Output.Computer) 1000 else 2000)
        }
    }

    private val awake: Boolean get() = visible || player.playing || player.loading || moving != null

    /** Commands the account's other devices send here, waited for while signed in. */
    private suspend fun followInbox() {
        while (true) {
            val server = server?.takeIf { account != null && awake }
            if (server == null) {
                delay(2000)
                continue
            }
            try {
                for (delivered in server.inbox(20)) obeyDevice(delivered.cmd)
            } catch (_: LinkError) {
                delay(5000)
            }
        }
    }

    internal suspend fun refresh() {
        val computer = computer ?: return checkServer()
        // Here only once there's music here, or on its way: else the computer plays as usual.
        val here = moving == Output.Phone || (moving == null && output == Output.Phone && player.isLoaded)
        computer.report(here, if (here) current else null, player.position, player.playing || player.loading)
        val state = try {
            computer.state()
        } catch (e: LinkError) {
            if (computer !== this.computer) return
            val was = connected
            connected = false
            // Out of reach, what's played is played here: downloads still play.
            misses++
            if (output == Output.Computer && misses >= 3) output = Output.Phone
            if (was && e is LinkError.Unlinked) say(e)
            return checkServer()
        }
        // Linked anew, or unlinked, while it answered.
        if (computer !== this.computer) return
        pc = state
        heardAt = clock()
        connected = true
        misses = 0
        if (server != null && clock() - serverAskedAt > 30_000) scope.launch { checkServer() }
        // Downloads left when the app closed, or when the computer went away.
        resumeDownloads()
        // Opened while the computer plays and nothing plays here: that's what's shown.
        if (!heardOnce) {
            heardOnce = true
            if (output == Output.Phone && !player.isLoaded && state.playing) output = Output.Computer
        }
        // Sent here from the computer's "Play on".
        state.handoff?.let { count ->
            val before = handoff
            handoff = count
            if (before != null && count > before && !player.loading) takeFromComputer(play = true)
        }
        // The computer's buttons, for the music here.
        asked?.let { last -> state.asks.filter { it.n > last }.forEach(::obey) }
        asked = state.asks.maxOfOrNull { it.n } ?: asked ?: 0
    }

    // What plays

    val current: Song?
        get() = when (output) {
            Output.Phone -> index?.let { queue.getOrNull(it) }
            Output.Computer -> pc?.takeIf { it.title.isNotEmpty() }?.let { it.current ?: Song("", it.title, it.artist, it.album, cover = it.cover_url) }
        }
    val playing: Boolean get() = if (output == Output.Phone) player.playing else pc?.playing == true
    val loading: Boolean get() = output == Output.Phone && player.loading
    val duration: Double
        get() = when (output) {
            Output.Phone -> player.duration.takeIf { it > 0 } ?: current?.duration?.toDouble() ?: 0.0
            Output.Computer -> pc?.duration ?: 0.0
        }
    val position: Double
        get() {
            if (output == Output.Phone) return player.position
            val pc = pc ?: return 0.0
            val since = if (pc.playing) (clock() - heardAt) / 1000.0 else 0.0
            return (pc.position_ms / 1000 + since).coerceIn(0.0, pc.duration.coerceAtLeast(0.0))
        }

    /** The computer's name as it gives it. */
    val computerName: String get() = pc?.computer ?: "Computer"
    val shownQueue: List<Song> get() = if (output == Output.Phone) queue else pc?.queue.orEmpty()
    val shownIndex: Int? get() = if (output == Output.Phone) index else pc?.index

    fun play(songs: List<Song>, i: Int) {
        if (i !in songs.indices) return
        if (output == Output.Computer && connected) {
            // A long list goes as far as it'll be heard.
            val first = (i - 20).coerceAtLeast(0)
            val some = songs.subList(first, (i + 480).coerceAtMost(songs.size)).toList()
            return tell { it.play(some, i - first, 0.0) }
        }
        output = Output.Phone
        // Without the computer or the server, only what's on the phone can play.
        if (!online) {
            val here = songs.withIndex().filter { store.isHere(it.value) }
            val at = here.indexOfFirst { it.index >= i }.takeIf { it >= 0 } ?: here.lastIndex
            if (at < 0) {
                error = "This song isn't downloaded. Connect to your computer to play it, or download it first."
                return
            }
            if (here[at].index != i) added = "That one isn't downloaded: playing the next that is"
            setQueue(here.map { it.value }, at)
            return start(at)
        }
        setQueue(songs, i)
        start(i)
    }

    fun playShuffled(songs: List<Song>) {
        if (songs.isEmpty()) return
        shuffle = true
        play(songs.shuffled(), 0)
    }

    // Queue

    /** Whether the queue here can be changed: the computer's is changed on the computer. */
    val queueEditable: Boolean get() = output == Output.Phone

    /** Right after the song playing now, in their order. */
    fun playNext(songs: List<Song>) = queue(songs, next = true)

    /** At the end of the queue. */
    fun addToQueue(songs: List<Song>) = queue(songs, next = false)

    private fun queue(all: List<Song>, next: Boolean) {
        val songs = all.filter { it.id.isNotEmpty() }
        if (songs.isEmpty()) return
        val i = index
        if (!queueEditable || i == null || queue.isEmpty()) return play(songs, 0)
        val at = if (next) i + 1 else queue.size
        setQueue(queue.take(at) + songs + queue.drop(at), i)
        val what = songs.singleOrNull()?.title ?: songs(songs.size)
        added = if (next) "Playing next: $what" else "Added to queue: $what"
    }

    /** The song at `from` of the whole queue goes to `to`; both come after the one playing. */
    fun moveUpNext(from: Int, to: Int) {
        val i = index ?: return
        if (!queueEditable || from == to || from !in i + 1..queue.lastIndex || to !in i + 1..queue.lastIndex) return
        val songs = queue.toMutableList()
        songs.add(to, songs.removeAt(from))
        setQueue(songs, i)
    }

    fun removeUpNext(at: Int) {
        val i = index ?: return
        if (queueEditable && at in i + 1..queue.lastIndex) setQueue(queue.filterIndexed { k, _ -> k != at }, i)
    }

    /** Everything after the song playing now goes. */
    fun clearUpNext() {
        val i = index ?: return
        if (queueEditable) setQueue(queue.take(i + 1), i)
    }

    // Buttons

    fun toggle() {
        if (output == Output.Computer) return tell("toggle")
        if (player.playing) {
            player.pause()
        } else if (player.isLoaded) {
            player.resume()
        } else if (!player.loading) {
            index?.let(::start)
        }
    }

    fun next() {
        if (output == Output.Computer) return tell("next")
        following()?.let(::start)
    }

    fun previous() {
        if (output == Output.Computer) return tell("prev")
        val i = index ?: return
        if (player.position > 3 || i == 0) player.seek(0.0) else start(i - 1)
    }

    fun seek(seconds: Double) {
        if (output == Output.Computer) tell("seek", JsonPrimitive(seconds.coerceAtLeast(0.0))) else player.seek(seconds)
    }

    /** `i` counts in `shownQueue`. */
    fun jump(i: Int) {
        if (output == Output.Computer) tell("jump", JsonPrimitive(i + (pc?.offset ?: 0))) else start(i)
    }

    private fun following(): Int? {
        val i = index ?: return null
        if (shuffle && queue.size > 1) return queue.indices.filter { it != i }.random()
        return (i + 1).takeIf { it in queue.indices }
    }

    private fun finished() {
        val again = if (repeatOne) index else null
        val i = again ?: following()
        if (i != null) start(i) else player.stop()
    }

    private fun start(i: Int) {
        val song = queue.getOrNull(i) ?: return
        move++
        moving = null
        setQueue(queue, i)
        player.play(song)
        // The one after, ready before it's needed.
        val after = if (shuffle) null else queue.getOrNull(i + 1)
        if (after != null) scope.launch {
            delay(3000)
            if (index == i && queue.getOrNull(i + 1) == after) attempt { store.fetch(after, source) }
        }
    }

    // Moving the music

    /** Whether the computer is playing something that could come here. */
    val computerPlaying: Boolean get() = connected && pc?.playing == true && pc?.current != null

    fun moveTo(to: Output) {
        if (moving != null) return
        when (to) {
            // Here already, but the computer plays: it's taken from there.
            Output.Phone -> if (output == Output.Computer || computerPlaying) takeFromComputer()
            Output.Computer -> if (output == Output.Phone) giveToComputer()
        }
    }

    private fun obey(ask: Ask) {
        if (output != Output.Phone) return
        when (ask.cmd) {
            "toggle" -> toggle()
            "next" -> next()
            "prev" -> previous()
            "seek" -> ask.value?.let(::seek)
            "give" -> moveTo(Output.Computer)
            // It plays there already: the computer didn't wait for an answer.
            "release" -> {
                move++
                moving = null
                player.stop()
                output = Output.Computer
            }
        }
    }

    /**
     * What the computer plays goes on here, from where it is; `play`, playing even if it was
     * paused there (a song picked there while the music plays here).
     */
    private fun takeFromComputer(play: Boolean = false) {
        val computer = computer
        val state = pc
        val song = state?.current
        if (computer == null || song == null) {
            if (output == Output.Computer) error = "Nothing from your computer's queue is playing to bring here."
            output = Output.Phone
            return
        }
        val this_ = ++move
        moving = Output.Phone
        scope.launch {
            try {
                // Fetched before the computer stops, so there's no long silence.
                store.fetch(song, source)
                val now = computer.state()
                computer.send("pause")
                if (this_ != move) return@launch
                output = Output.Phone
                setQueue(state.queue, state.index)
                player.play(song, if (now.current?.id == song.id) now.position_ms / 1000 else 0.0)
                // As it was before it moved.
                if (!state.playing && !play) player.pause()
            } catch (e: LinkError) {
                if (this_ == move) say(e)
            } finally {
                if (this_ == move) moving = null
            }
        }
    }

    /** What plays here goes on on the computer. */
    private fun giveToComputer() {
        val computer = computer ?: return say(LinkError.NotFound())
        val i = index
        if (i == null || !player.isLoaded) {
            player.stop()
            output = Output.Computer
            return
        }
        val first = (i - 20).coerceAtLeast(0)
        val songs = queue.subList(first, (i + 480).coerceAtMost(queue.size)).toList()
        val at = player.position
        val was = player.playing || player.loading
        player.pause()
        val this_ = ++move
        moving = Output.Computer
        scope.launch {
            try {
                computer.play(songs, i - first, at)
                if (this_ != move) return@launch
                player.stop()
                output = Output.Computer
                delay(500)
                moving = null
                refresh()
            } catch (e: LinkError) {
                if (this_ == move) {
                    if (was) player.resume()
                    say(e)
                }
            } finally {
                if (this_ == move) moving = null
            }
        }
    }

    /** Where the computer can play, as it last said. */
    var outputs by mutableStateOf<Outputs?>(null)
        private set

    /** Asked while the picker is open: speakers turn up as they answer. */
    suspend fun loadOutputs() {
        val computer = computer?.takeIf { connected } ?: return
        attempt { computer.outputs() }?.let { if (computer === this.computer) outputs = it }
    }

    /** The computer plays on `to`; what plays here goes on there. */
    fun playOnComputer(to: Outputs.Output) {
        val computer = computer?.takeIf { moving == null } ?: return
        outputs = outputs?.copy(current = to.id)
        scope.launch {
            try {
                computer.send("output", JsonPrimitive(to.id))
                if (output == Output.Phone) giveToComputer()
            } catch (e: LinkError) {
                say(e)
                loadOutputs()
            }
        }
    }

    private fun tell(cmd: String, value: JsonPrimitive? = null) = tell { it.send(cmd, value) }

    private fun tell(what: suspend (LinkClient) -> Unit) {
        val computer = computer ?: return say(LinkError.NotFound())
        scope.launch {
            try {
                what(computer)
                // Long enough for the computer to have done it.
                delay(400)
                refresh()
            } catch (e: LinkError) {
                say(e)
            }
        }
    }

    // Playlists: the computer's account's, so it's the one that changes them.

    private fun editor(): LinkClient = computer?.takeIf { connected }
        ?: throw LinkError.Refused("Changing playlists needs your computer. Open Reiner's Music on it, on the same Wi-Fi as this phone.")

    suspend fun makePlaylist(title: String, songs: List<Song> = emptyList()) {
        editor().makePlaylist(title, songs)
        changed("Made $title")
    }

    /** False when the playlist has some of them already, and none were added. */
    suspend fun add(songs: List<Song>, card: ListCard, again: Boolean = false): Boolean {
        if (!editor().add(songs, card.id, again)) return false
        // Kept downloaded: the new ones come too.
        store.savedList(card.id)?.let { download(it.card, it.songs + songs) }
        changed(if (songs.size == 1) "Added to ${card.title}" else "Added ${songs.size} songs to ${card.title}")
        return true
    }

    suspend fun take(song: Song, entry: String?, card: ListCard) {
        editor().remove(song, entry, card.id)
        changed("Removed from ${card.title}")
    }

    suspend fun rename(card: ListCard, title: String) {
        editor().rename(card.id, title)
        store.renameList(card.id, title)
        changed("Renamed to $title")
    }

    /** Gone from the account, and from here; what was downloaded stays in Downloads. */
    suspend fun delete(card: ListCard) {
        editor().delete(card.id)
        store.forgetList(card.id)
        changed("Deleted ${card.title}")
    }

    private fun changed(said: String) {
        listsChanged++
        added = said
    }

    /** Does `what` and shows what went wrong, if anything. */
    fun doing(what: suspend () -> Unit) {
        scope.launch {
            try {
                what()
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                say(e)
            }
        }
    }

    // Downloads

    private val notDownloaded: (Song, Throwable) -> Unit = { song, e -> error = "${song.title} didn't download: ${e.message}" }

    /** The whole of a playlist or album, kept as one: songs added to it later come too when it's opened again. */
    fun download(card: ListCard, songs: List<Song>) {
        store.keepList(card, songs)
        download(songs)
    }

    fun download(songs: List<Song>) {
        val from = source ?: return say(LinkError.NotFound())
        store.download(songs, from, notDownloaded)
    }

    private fun resumeDownloads() {
        if (store.hasLeft) store.resume(source, notDownloaded)
    }

    /** Downloads looked over and set right: see `SongStore.resync`. */
    fun resync() {
        val from = source?.takeIf { online } ?: run {
            error = "Resync needs your computer or your server: open Reiner's Music on it, on the same Wi-Fi or Tailscale."
            return
        }
        doing { store.resync(from, notDownloaded) }
    }

    companion object {
        /** The server people sign in to unless they type another. */
        const val DEFAULT_SERVER = "reinersbot.space/music"

        private fun clock() = System.nanoTime() / 1_000_000
    }
}
