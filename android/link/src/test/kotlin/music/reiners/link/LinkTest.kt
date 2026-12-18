package music.reiners.link

import com.sun.net.httpserver.HttpServer
import kotlinx.coroutines.runBlocking
import java.io.File
import java.net.InetSocketAddress
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

class LinkTest {
    private val key = "ab".repeat(32)

    @Test fun `a code is read`() {
        val link = PairLink.parse("reinersmusic://pair?host=192.168.1.2%2Cmy-pc.local&port=26541&token=$key")
        assertEquals(listOf("192.168.1.2", "my-pc.local"), link?.hosts)
        assertEquals(26541, link?.port)
        assertEquals(false, link?.server)
    }

    @Test fun `anything else isn't`() {
        for (text in listOf(
            "https://pair?host=192.168.1.2&port=1&token=$key",
            "reinersmusic://pair?host=8.8.8.8&port=1&token=$key",
            "reinersmusic://pair?host=evil.com&port=1&token=$key",
            "reinersmusic://pair?host=evil.com/.local&port=1&token=$key",
            "reinersmusic://pair?host=192.168.1.2.5&port=1&token=$key",
            "reinersmusic://pair?host=192.168.1.2&port=1&token=abc",
            "reinersmusic://pair?host=192.168.1.2&port=0&token=$key",
            "reinersmusic://pair?url=http://a.com&token=$key&server=1",
            "reinersmusic://pair?url=https://me@a.com&token=$key&server=1",
            "reinersmusic://pair?url=https://a.com/?x=1&token=$key&server=1",
        )) assertNull(PairLink.parse(text), text)
    }

    @Test fun `a server's code has its address`() {
        val link = assertNotNull(PairLink.ofServer("https://example.com/music/", key))
        assertEquals("https://example.com/music", link.base)
        assertTrue(link.server)
    }

    @Test fun `a server address is https`() {
        assertEquals("https://a.com/music", Account.normalize(" a.com/music/ "))
        assertNull(Account.normalize("http://a.com"))
        assertNull(Account.normalize("https://a.com?x=1"))
    }

    @Test fun `only this sign-in's answer counts`() {
        val p = Account.Pending("https://a.com", "", "com.x:/oauth2redirect", "v", "st")
        assertEquals("4/a b", Account.codeIn("com.x:/oauth2redirect?state=st&code=4%2Fa%20b", p))
        assertNull(Account.codeIn("com.x:/oauth2redirect?state=no&code=4", p))
        assertNull(Account.codeIn("com.y:/oauth2redirect?state=st&code=4", p))
        assertNull(Account.codeIn("com.x:/oauth2redirect?state=st&error=access_denied", p))
    }

    @Test fun `songs go with their entries`() {
        val list = json.decodeFromString<SongList>("""{"title":"A","songs":[{"id":"a","title":"","artist":""},{"id":"b","title":"","artist":""}],"owned":true,"entries":["s1",null]}""")
        assertEquals("s1", list.entry(0))
        assertNull(list.entry(1))
        assertEquals(listOf("b"), list.without(0).songs.map { it.id })
        assertEquals(1, list.without(0).entries.size)
    }

    @Test fun `lyrics follow the song`() {
        val l = Lyrics(listOf(Lyrics.Line(1000), Lyrics.Line(3000)), synced = true)
        assertNull(l.lineAt(0.5))
        assertEquals(0, l.lineAt(2.9))
        assertEquals(1, l.lineAt(100.0))
        assertNull(l.copy(synced = false).lineAt(2.0))
    }

    @Test fun `the computer is asked, and its refusals told`() {
        val seen = mutableListOf<String>()
        val pc = HttpServer.create(InetSocketAddress("127.0.0.1", 0), 0)
        pc.createContext("/") { x ->
            val body = x.requestBody.readBytes().decodeToString()
            seen += "${x.requestMethod} ${x.requestURI} $body ${x.requestHeaders.getFirst("X-Phone-Name")} ${x.requestHeaders.getFirst("X-Phone-Now")}"
            val (code, said) = when {
                x.requestHeaders.getFirst("Authorization") != "Bearer $key" -> 401 to "{}"
                x.requestURI.path == "/v1/state" -> 200 to """{"title":"T","queue":[{"id":"a","title":"T","artist":"A"}],"index":0,"new":[1]}"""
                x.requestURI.path == "/v1/song/good" -> 200 to "0000ftypM4A "
                x.requestURI.path == "/v1/song/bad" -> 200 to "<html></html>"
                x.requestURI.path.endsWith("/add") -> 200 to """{"duplicates":true}"""
                x.requestURI.path.endsWith("/rename") -> 400 to """{"error":"a playlist needs a name"}"""
                else -> 200 to "[]"
            }
            x.sendResponseHeaders(code, said.length.toLong())
            x.responseBody.use { it.write(said.toByteArray()) }
        }
        pc.start()
        try {
            runBlocking {
                // The first address doesn't answer: the second is used.
                val client = LinkClient(PairLink(listOf("127.0.0.2", "127.0.0.1"), pc.address.port, key), "Reiner's phone")
                client.report(true, Song("a", "One + one", "B&C"), 61.5, true)
                assertEquals("a", client.state().current?.id)
                assertTrue(seen.last().endsWith("Reiner%27s%20phone out=phone&id=a&title=One+%2B+one&artist=B%26C&pos=61500&play=1"), seen.last())
                client.search("a + b")
                assertTrue("q=a%20%2B%20b" in seen.last(), seen.last())
                assertFalse(client.add(listOf(Song("a", "", "")), "PL1", false))
                assertEquals("a playlist needs a name", assertFailsWith<LinkError.Refused> { client.rename("PL1", " ") }.message)
                val file = File.createTempFile("song", ".m4a")
                client.song("good", file)
                assertEquals(12, file.length())
                assertFailsWith<LinkError.Refused> { client.song("bad", file) }
                assertEquals(12, file.length())
                assertFailsWith<LinkError.Unlinked> { LinkClient(PairLink(listOf("127.0.0.1"), pc.address.port, "00".repeat(32))).state() }
                assertFailsWith<LinkError.NotFound> { LinkClient(PairLink(listOf("127.0.0.1"), 1, key)).state() }
            }
        } finally {
            pc.stop(0)
        }
    }
}
