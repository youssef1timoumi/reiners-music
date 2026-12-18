package music.reiners.app.ui

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.PlaylistAdd
import androidx.compose.material.icons.automirrored.rounded.PlaylistPlay
import androidx.compose.material.icons.automirrored.rounded.QueueMusic
import androidx.compose.material.icons.rounded.Add
import androidx.compose.material.icons.rounded.CheckCircle
import androidx.compose.material.icons.rounded.Delete
import androidx.compose.material.icons.rounded.Download
import androidx.compose.material.icons.rounded.DownloadForOffline
import androidx.compose.material.icons.rounded.Edit
import androidx.compose.material.icons.rounded.History
import androidx.compose.material.icons.rounded.MoreVert
import androidx.compose.material.icons.rounded.PlayArrow
import androidx.compose.material.icons.rounded.Shuffle
import androidx.compose.material.icons.rounded.Stop
import androidx.compose.material.icons.rounded.Sync
import androidx.compose.material.icons.rounded.WifiOff
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilledTonalIconButton
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.IconButtonDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch
import music.reiners.app.model.AppModel
import music.reiners.app.model.SavedList
import music.reiners.app.model.songs
import music.reiners.link.LinkClient
import music.reiners.link.LinkError
import music.reiners.link.ListCard
import music.reiners.link.Song
import music.reiners.link.SongList

/** A list's songs: kept, so they show offline too, and asked for again when it opens. */
private class Songs(private val model: AppModel, val page: Page) {
    private val store = model.store
    val card: ListCard? = (page as? Page.Songs)?.card
    var list by mutableStateOf((card?.let { store.savedList(it.id)?.songs } ?: store.remembered<List<Song>>(page.key))?.let { SongList(songs = it) })
    var failed by mutableStateOf<String?>(null)

    /** The name it was given here. */
    var title by mutableStateOf(card?.title ?: "Songs on your computer")

    /** Changes made here: a load begun before one is out of date. */
    private var edits = 0

    /** One of your playlists, with the computer there to change it. */
    val editable: Boolean get() = list?.owned == true && card != null && model.connected

    private suspend fun fetch(from: LinkClient): SongList = when (page) {
        is Page.Songs -> if (page.onPC) {
            SongList(songs = from.offline().firstOrNull { it.id == page.card.id }?.songs ?: list?.songs.orEmpty())
        } else {
            from.list(page.card)
        }
        else -> SongList(songs = from.downloads())
    }

    suspend fun load() {
        val from = model.source ?: return
        val before = edits
        try {
            val got = fetch(from)
            if (before != edits) return
            list = got
            val new = got.songs
            store.remember(new, page.key)
            failed = null
            if (card == null || new.isEmpty()) return
            if (store.savedList(card.id) == null) {
                // Every song here already: it's a downloaded playlist.
                store.adopt(card, new)
            } else {
                // Kept downloaded: what's been added since comes too.
                store.keepList(card.copy(title = title), new)
                val more = new.filter { !store.isDownloaded(it) }
                if (more.isNotEmpty()) model.download(more)
            }
        } catch (e: LinkError) {
            if (list == null) failed = e.message
        }
    }

    /** Out of the playlist at once, here; back if the computer couldn't do it. */
    fun remove(i: Int) {
        val card = card ?: return
        val was = list ?: return
        val song = was.songs.getOrNull(i) ?: return
        edits++
        list = was.without(i)
        model.doing {
            try {
                model.take(song, was.entry(i), card)
                val left = list?.songs.orEmpty()
                store.remember(left, page.key)
                if (store.savedList(card.id) != null) store.keepList(card.copy(title = title), left)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                edits++
                list = was
                throw e
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun SongsScreen(page: Page) {
    val model = LocalModel.current
    val nav = LocalNav.current
    val scope = rememberCoroutineScope()
    val here = remember(page) { Songs(model, page) }
    var menu by remember { mutableStateOf(false) }
    var adding by remember { mutableStateOf(false) }
    var renaming by remember { mutableStateOf<ListCard?>(null) }
    var deleting by remember { mutableStateOf<ListCard?>(null) }
    var refreshing by remember { mutableStateOf(false) }
    LaunchedEffect(page, model.online) { here.load() }

    val songs = here.list?.songs
    Column {
        TopBar(here.title, nav::back) {
            if (here.editable) {
                Box {
                    IconButton({ menu = true }) { Icon(Icons.Rounded.MoreVert, "Playlist options") }
                    DropdownMenu(menu, { menu = false }) {
                        fun pick(act: () -> Unit) = {
                            menu = false
                            act()
                        }
                        MenuItem("Add songs", Icons.Rounded.Add, act = pick { adding = true })
                        MenuItem("Rename", Icons.Rounded.Edit, act = pick { renaming = here.card?.copy(title = here.title) })
                        MenuItem("Delete playlist", Icons.Rounded.Delete, Accent, pick { deleting = here.card?.copy(title = here.title) })
                    }
                }
            }
        }
        OfflinePill()
        PullToRefreshBox(refreshing, {
            refreshing = true
            scope.launch {
                try {
                    here.load()
                } finally {
                    refreshing = false
                }
            }
        }) {
            LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(bottom = 16.dp)) {
                item { Header(here) }
                when {
                    songs != null -> {
                        if (here.editable) item {
                            Row(Modifier.fillMaxWidth().clickable { adding = true }.padding(16.dp), Arrangement.spacedBy(10.dp)) {
                                Icon(Icons.Rounded.Add, null, tint = Accent)
                                Text("Add songs", color = Accent, fontWeight = FontWeight.SemiBold)
                            }
                        }
                        songRows(model, songs, if (here.editable) here::remove else null)
                    }
                    here.failed != null -> item { Small(here.failed.orEmpty(), Modifier.padding(24.dp)) }
                    else -> item { Waiting() }
                }
            }
        }
    }

    if (adding) here.card?.let { card ->
        AddSongs(card.copy(title = here.title), songs.orEmpty().map { it.id }.toSet()) {
            adding = false
            scope.launch { here.load() }
        }
    }
    renaming?.let { RenamePlaylist(it, { renaming = null }) { title -> here.title = title } }
    deleting?.let { card -> DeletePlaylist(card, { deleting = null }) { if (nav.page == page) nav.back() } }
}

@Composable
private fun Header(here: Songs) {
    val model = LocalModel.current
    val store = model.store
    val songs = here.list?.songs.orEmpty()
    var more by remember { mutableStateOf(false) }
    Column(Modifier.fillMaxWidth().padding(16.dp), Arrangement.spacedBy(12.dp), Alignment.CenterHorizontally) {
        here.card?.cover?.let { Cover(it, modifier = Modifier.size(190.dp), corner = 12.dp) }
        Column(horizontalAlignment = Alignment.CenterHorizontally) {
            Text(here.title, fontSize = 21.sp, fontWeight = FontWeight.Bold, textAlign = TextAlign.Center)
            val down = songs.count(store::isDownloaded)
            Small(
                listOfNotNull(
                    // "30 songs" is said once, with how many there are now.
                    here.card?.subtitle?.takeIf { it.isNotEmpty() && !(here.list != null && it.matches(Regex("[\\d,.]+ songs?"))) },
                    here.list?.let { songs(songs.size) },
                    "$down downloaded".takeIf { down > 0 },
                ).joinToString(" · "),
                align = TextAlign.Center,
            )
        }
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
            PlayButtons(songs)
            if (songs.isNotEmpty()) {
                DownloadAll(here.card?.copy(title = here.title), songs)
                Box {
                    IconButton({ more = true }) { Icon(Icons.Rounded.MoreVert, "More") }
                    DropdownMenu(more, { more = false }) {
                        fun pick(act: () -> Unit) = {
                            more = false
                            act()
                        }
                        MenuItem("Play next", Icons.AutoMirrored.Rounded.PlaylistPlay, act = pick { model.playNext(songs) })
                        MenuItem("Add to queue", Icons.AutoMirrored.Rounded.QueueMusic, act = pick { model.addToQueue(songs) })
                        if (songs.size <= 200) {
                            MenuItem("Add to playlist…", Icons.AutoMirrored.Rounded.PlaylistAdd, act = pick { model.adding = songs })
                        }
                    }
                }
            }
        }
    }
}

/** Play and Shuffle, for all of `songs`. */
@Composable
private fun RowScope.PlayButtons(songs: List<Song>) {
    val model = LocalModel.current
    Big("Play", Icons.Rounded.PlayArrow, Accent, songs.isNotEmpty()) { model.play(songs, 0) }
    Big("Shuffle", Icons.Rounded.Shuffle, Color.White.copy(alpha = 0.12f), songs.isNotEmpty()) { model.playShuffled(songs) }
}

@Composable
private fun RowScope.Big(text: String, icon: ImageVector, color: Color, enabled: Boolean, act: () -> Unit) {
    Button(
        act, Modifier.weight(1f).height(48.dp), enabled,
        colors = ButtonDefaults.buttonColors(containerColor = color, contentColor = Color.White), contentPadding = PaddingValues(horizontal = 10.dp),
    ) {
        Icon(icon, null, Modifier.padding(end = 6.dp).size(20.dp))
        Text(text, maxLines = 1, fontWeight = FontWeight.SemiBold)
    }
}

/** Downloads them all; tapped while it does, stops. */
@Composable
private fun DownloadAll(card: ListCard?, songs: List<Song>) {
    val model = LocalModel.current
    val store = model.store
    val coming = (store.downloading + store.waiting).map { it.id }.toSet()
    val going = songs.count { it.id in coming }
    // Every song here already, but not kept as a playlist yet: a tap keeps it as one.
    val done = songs.all(store::isDownloaded) && (card == null || store.savedList(card.id) != null)
    FilledTonalIconButton(
        {
            if (going > 0) store.stop(songs) else if (card != null) model.download(card, songs) else model.download(songs)
        },
        Modifier.size(48.dp), enabled = !done,
        colors = IconButtonDefaults.filledTonalIconButtonColors(
            containerColor = Raised, contentColor = Color.White, disabledContainerColor = Raised, disabledContentColor = Accent,
        ),
    ) {
        when {
            going > 0 -> Box(contentAlignment = Alignment.Center) {
                Spinner(size = 30.dp)
                Icon(Icons.Rounded.Stop, "Stop downloading ${songs(going)}", Modifier.size(16.dp))
            }
            done -> Icon(Icons.Rounded.CheckCircle, "Downloaded")
            else -> Icon(Icons.Rounded.Download, "Download all")
        }
    }
}

@Composable
fun SearchScreen() {
    val model = LocalModel.current
    val focus = LocalFocusManager.current
    val scope = rememberCoroutineScope()
    var text by rememberSaveable { mutableStateOf("") }
    var found by remember { mutableStateOf(model.lastFound) }
    var searching by remember { mutableStateOf(false) }

    fun search(query: String) {
        val from = model.source
        if (query.isEmpty() || from == null) return
        focus.clearFocus()
        model.searched(query)
        searching = true
        scope.launch {
            try {
                val songs = from.search(query)
                if (query == text.trim()) {
                    found = songs
                    model.lastFound = songs
                }
            } catch (e: LinkError) {
                model.error = e.message
            } finally {
                searching = false
            }
        }
    }
    Column {
        TopBar("Search")
        when {
            !model.linked -> LinkFirst()
            !model.online -> Empty(Icons.Rounded.WifiOff, "Search needs your computer or server", "Your downloads still play from the Library tab.")
            else -> {
                Field(text, "Songs, artists", Modifier.padding(horizontal = 16.dp), done = { search(text.trim()) }) { text = it }
                LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(vertical = 8.dp)) {
                    if (searching) item { Waiting() }
                    if (found.isEmpty() && !searching && model.recent.isNotEmpty()) {
                        item { Heading("Recent", Modifier.padding(16.dp)) }
                        items(model.recent) { query ->
                            Row(
                                Modifier.fillMaxWidth().clickable {
                                    text = query
                                    search(query)
                                }.padding(16.dp, 12.dp),
                                Arrangement.spacedBy(12.dp),
                            ) {
                                Icon(Icons.Rounded.History, null, tint = Dim)
                                Text(query)
                            }
                        }
                        item { TextButton(model::clearRecent, Modifier.padding(horizontal = 4.dp)) { Text("Clear") } }
                    }
                    songRows(model, found)
                }
            }
        }
    }
}

@Composable
fun DownloadsScreen(back: (() -> Unit)? = null) {
    val model = LocalModel.current
    val store = model.store
    val nav = LocalNav.current
    var filter by rememberSaveable { mutableStateOf("") }
    var menu by remember { mutableStateOf(false) }
    var clearing by remember { mutableStateOf(false) }
    var removing by remember { mutableStateOf<SavedList?>(null) }
    val text = filter.trim()
    val shown = store.downloaded.filter { text.isEmpty() || it.title.contains(text, true) || it.artist.contains(text, true) }
    val left = store.downloading.size + store.waiting.size

    Column {
        TopBar("Downloads", back) {
            if (store.downloaded.isNotEmpty()) {
                Box {
                    IconButton({ menu = true }) { Icon(Icons.Rounded.MoreVert, "Download options") }
                    DropdownMenu(menu, { menu = false }) {
                        MenuItem("Resync", Icons.Rounded.Sync) {
                            menu = false
                            model.resync()
                        }
                        MenuItem("Remove all downloads", Icons.Rounded.Delete, Accent) {
                            menu = false
                            clearing = true
                        }
                    }
                }
            }
        }
        if (store.downloaded.isEmpty() && left == 0) {
            return@Column Empty(
                Icons.Rounded.DownloadForOffline, "No downloads yet",
                "Tap the download button on a song, album or playlist to keep it on this phone. It plays without Wi-Fi or your computer.",
            )
        }
        LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(bottom = 16.dp)) {
            item { Field(filter, "Find in downloads", Modifier.padding(horizontal = 16.dp)) { filter = it } }
            item { Progress(left) }
            if (store.lists.isNotEmpty() && text.isEmpty()) {
                item { Heading("Playlists and albums", Modifier.padding(16.dp)) }
                item {
                    LazyRow(contentPadding = PaddingValues(horizontal = 16.dp), horizontalArrangement = Arrangement.spacedBy(14.dp)) {
                        items(store.lists) { list ->
                            ListTile(list.card, Modifier.width(130.dp), delete = { removing = list }, deleteName = "Remove download") {
                                nav.open(Page.Songs(list.card))
                            }
                        }
                    }
                }
                item { Heading("All songs", Modifier.padding(start = 16.dp, top = 20.dp)) }
            }
            item { Row(Modifier.padding(16.dp), Arrangement.spacedBy(8.dp)) { PlayButtons(shown) } }
            songRows(model, shown)
            item { Small("${songs(store.downloaded.size)} · ${size(store.used)} on this phone", Modifier.padding(16.dp)) }
        }
    }

    if (clearing) Confirm("Remove all downloads?", "They won't play without your computer anymore.", "Remove all", { clearing = false }) { store.deleteAll() }
    removing?.let { list ->
        Confirm(
            "Remove ${list.card.title}?", "Its songs leave this phone, but for those in another downloaded playlist.", "Remove download",
            { removing = null },
        ) { store.removeList(list.id) }
    }
}

private fun size(bytes: Long): String = if (bytes >= 1_000_000_000) "${bytes / 100_000_000 / 10.0} GB" else "${(bytes + 500_000) / 1_000_000} MB"

@Composable
private fun Progress(left: Int) {
    val model = LocalModel.current
    val store = model.store
    Column(Modifier.padding(start = 16.dp, end = 16.dp, top = 12.dp), Arrangement.spacedBy(8.dp)) {
        val going = store.resyncing
        val said = store.resynced
        if (going != null) {
            Row(horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically) {
                Spinner()
                Text("Resyncing · ${going.first} of ${going.second}")
            }
        } else if (said != null) {
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                Icon(Icons.Rounded.CheckCircle, null, tint = Green)
                Text(said, color = Green, fontSize = 14.sp)
            }
        } else if (left == 0 && store.downloaded.isNotEmpty()) {
            Row(Modifier.fillMaxWidth().card(act = model::resync).padding(14.dp), Arrangement.spacedBy(12.dp), Alignment.CenterVertically) {
                Icon(Icons.Rounded.Sync, null, tint = Accent)
                Column {
                    Text("Resync downloads", color = Accent, fontWeight = FontWeight.SemiBold)
                    Small("Fixes broken songs, gets lyrics and new playlist songs.")
                }
            }
        }
        if (left > 0) {
            Row(horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically) {
                Spinner()
                Text("Downloading ${songs(left)}", Modifier.weight(1f))
                TextButton(store::stopAll) { Text("Stop") }
            }
        }
    }
}
