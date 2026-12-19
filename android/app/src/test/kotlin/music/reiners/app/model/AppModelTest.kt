package music.reiners.app.model

import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.asCoroutineDispatcher
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeout
import music.reiners.link.ListCard
import music.reiners.link.PairLink
import music.reiners.link.Song
import okhttp3.mockwebserver.Dispatcher
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import okhttp3.mockwebserver.RecordedRequest
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.net.InetAddress
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.Executors

private class FakePlayer : Player {
    override var playing = false
    override var loading = false
    override var isLoaded = false
    override var duration = 0.0
    override var position = 0.0
    override var speed = 1f
    override var reverb = 0f
    override var onFinished: () -> Unit = {}
    override var onFailed: (String) -> Unit = {}
    var song: Song? = null

    override fun play(song: Song, at: Double) {
        this.song = song
        position = at
        playing = true
        isLoaded = true
    }

    override fun pause() { playing = false }
    override fun resume() { playing = true }
    override fun seek(seconds: Double) { position = seconds }
    override fun stop() {
        playing = false
        isLoaded = false
        song = null
        position = 0.0
    }
}

private class FakePhone(root: File) : Platform {
    override val files = File(root, "files").apply { mkdirs() }
    override val cache = File(root, "cache").apply { mkdirs() }
    override val deviceName = "Test phone"
    private val kept = mutableMapOf<String, String>()
    override fun secret(name: String) = kept[name]
    override fun saveSecret(name: String, value: String?) { if (value == null) kept.remove(name) else kept[name] = value }
    override fun setting(name: String) = kept["s$name"]
    override fun saveSetting(name: String, value: String?) = saveSecret("s$name", value)
    override fun plays(file: File) = file.length() > 0
}

class AppModelTest {
    private val key = "ab".repeat(32)
    private val songs = List(4) { Song("song$it", "Title $it", "Artist") }
    private val root = File.createTempFile("phone", "").apply { delete(); mkdirs() }
    private val thread = Executors.newSingleThreadExecutor().asCoroutineDispatcher()
    private val scope = CoroutineScope(SupervisorJob() + thread)
    private val phone = FakePhone(root)
    private val player = FakePlayer()
    private val asked = CopyOnWriteArrayList<String>()

    @Volatile private var state = """{"title":"","queue":[],"asks":[],"handoff":0,"computer":"PC"}"""

    @Volatile private var songTakes = 0L
    // Android's own classes have no HttpServer, which the tests compile against too.
    private val pc = MockWebServer().apply {
        dispatcher = object : Dispatcher() {
            override fun dispatch(request: RecordedRequest) = answer(request.requestUrl!!.encodedPath, request.body.readUtf8())
        }
        start(InetAddress.getByName("127.0.0.1"), 0)
    }

    private fun answer(path: String, body: String): MockResponse {
        if (path != "/v1/state") asked += "$path $body"
        if (path.startsWith("/v1/song/")) Thread.sleep(songTakes)
        val said = when {
            path == "/v1/state" -> state
            path.startsWith("/v1/song/") -> "0000ftypM4A "
            path == "/v1/lyrics" -> """{"lines":[{"t":0,"d":1,"text":"la"}],"synced":true}"""
            path == "/v1/outputs" -> """{"outputs":[{"id":"","name":"Default speaker","kind":"default"},{"id":"hp","name":"Headphones","kind":"card"}],"current":""}"""
            else -> """{"ok":true}"""
        }
        return MockResponse().setBody(said)
    }

    @After fun end() {
        scope.cancel()
        thread.close()
        pc.shutdown()
        root.deleteRecursively()
    }

    private fun model() = AppModel(phone, scope) { player }

    private fun test(what: suspend (AppModel) -> Unit) = runBlocking {
        withTimeout(20_000) { withContext(thread) { what(model()) } }
    }

    private suspend fun link(m: AppModel) {
        m.accept(PairLink(listOf("127.0.0.1"), pc.port, key))
        until { m.connected }
    }

    private suspend fun until(what: () -> Boolean) {
        while (!what()) delay(10)
    }

    @Test fun `the queue changes after the song playing`() = test { m ->
        link(m)
        m.play(songs.take(3), 0)
        m.playNext(listOf(songs[3]))
        assertEquals(listOf("song0", "song3", "song1", "song2"), m.queue.map { it.id })
        m.moveUpNext(1, 3)
        assertEquals(listOf("song0", "song1", "song2", "song3"), m.queue.map { it.id })
        // Not the one playing.
        m.moveUpNext(1, 0)
        m.removeUpNext(0)
        m.removeUpNext(1)
        assertEquals(listOf("song0", "song2", "song3"), m.queue.map { it.id })
        player.onFinished()
        assertEquals("song2", player.song?.id)
        m.clearUpNext()
        assertEquals(2, m.queue.size)
        player.onFinished()
        assertFalse(player.playing)
        // As it was, opened again.
        assertEquals(m.queue, model().queue)
        assertEquals(1, model().index)
    }

    @Test fun `offline, only what's here plays`() = test { m ->
        m.play(songs, 0)
        assertTrue(m.error!!.contains("isn't downloaded"))
        assertNull(player.song)
        File(phone.cache, "songs/song2.m4a").writeText("x")
        m.play(songs, 0)
        assertEquals("song2", player.song?.id)
        assertEquals(1, m.queue.size)
    }

    @Test fun `the music goes to the output picked on the computer`() = test { m ->
        link(m)
        m.play(songs, 1)
        player.position = 42.0
        m.loadOutputs()
        m.playOnComputer(m.outputs!!.outputs[1])
        until { m.output == Output.Computer }
        assertEquals("hp", m.outputs?.current)
        assertTrue(asked.any { it == """/v1/cmd {"cmd":"output","value":"hp"}""" })
        assertTrue(asked.any { it.startsWith("/v1/play") && it.endsWith(""""index":1,"position_ms":42000}""") })
        assertFalse(player.isLoaded)
    }

    @Test fun `the computer's buttons work the phone, each once`() = test { m ->
        link(m)
        m.play(songs, 0)
        state = """{"title":"","asks":[{"n":1,"cmd":"next"},{"n":2,"cmd":"seek","value":9.5}]}"""
        m.refresh()
        m.refresh()
        assertEquals("song1", player.song?.id)
        assertEquals(9.5, player.position, 0.0)
        // Taken back there: it stops here.
        state = """{"title":"","asks":[{"n":2,"cmd":"seek","value":9.5},{"n":3,"cmd":"release"}]}"""
        m.refresh()
        assertFalse(player.isLoaded)
        assertEquals(Output.Computer, m.output)
    }

    @Test fun `sent here, the computer's song goes on where it was`() = test { m ->
        link(m)
        state = """{"title":"B","playing":false,"position_ms":61000,"duration":200,"queue":[{"id":"aa","title":"A","artist":""},{"id":"bb","title":"B","artist":""}],"index":1,"handoff":1}"""
        m.refresh()
        until { player.isLoaded && m.moving == null }
        assertEquals("bb", player.song?.id)
        assertEquals(61.0, player.position, 0.0)
        assertTrue(player.playing)
        assertTrue(asked.any { "pause" in it })
        assertEquals(1, m.index)
    }

    @Test fun `a playlist downloads, stays one, and can be forgotten`() = test { m ->
        link(m)
        val card = ListCard("playlist", "PL1", "Road trip")
        m.download(card, songs)
        until { songs.all(m.store::isDownloaded) && m.store.downloading.isEmpty() }
        assertEquals("la", m.store.lyricsKept("song0")?.lines?.first()?.text)
        // Opened again with the computer off.
        val again = SongStore(phone, scope)
        assertEquals(4, again.downloaded.size)
        assertEquals("Road trip", again.savedList("PL1")?.card?.title)
        m.rename(card, "Trip")
        assertEquals("Trip", m.store.savedList("PL1")?.card?.title)
        m.delete(card)
        assertNull(m.store.savedList("PL1"))
        assertEquals(4, m.store.downloaded.size)
        assertEquals(listOf("""/v1/playlists/PL1/rename {"title":"Trip"}""", "/v1/playlists/PL1/delete {}"), asked.takeLast(2))
        m.store.deleteAll()
        assertEquals(0, File(phone.files, "songs").listFiles()!!.count { it.name.endsWith(".m4a") })
    }

    @Test fun `a song skipped while it downloads still downloads`() = test { m ->
        link(m)
        songTakes = 400
        m.download(songs.take(1))
        val playing = scope.launch { m.store.fetch(songs[0], m.source) }
        delay(100)
        playing.cancel()
        until { m.store.isDownloaded(songs[0]) }
        assertEquals(1, asked.count { it.startsWith("/v1/song/") })
    }
}
