package music.reiners.app.ui

import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.GridItemSpan
import androidx.compose.foundation.lazy.grid.LazyGridScope
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Add
import androidx.compose.material.icons.rounded.Cloud
import androidx.compose.material.icons.rounded.Computer
import androidx.compose.material.icons.rounded.Delete
import androidx.compose.material.icons.rounded.Devices
import androidx.compose.material.icons.rounded.Download
import androidx.compose.material.icons.rounded.DownloadForOffline
import androidx.compose.material.icons.rounded.Edit
import androidx.compose.material.icons.rounded.Favorite
import androidx.compose.material.icons.rounded.Link
import androidx.compose.material.icons.rounded.QrCodeScanner
import androidx.compose.material.icons.rounded.WifiOff
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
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
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.launch
import music.reiners.app.model.AppModel
import music.reiners.app.model.attempt
import music.reiners.app.model.songs
import music.reiners.link.Library
import music.reiners.link.LinkError
import music.reiners.link.ListCard
import music.reiners.link.OfflineList
import java.util.Calendar

private enum class Kind(val title: String) { Playlists("Playlists"), Albums("Albums"), OnPC("On PC") }

/** The library as last given, kept while the app is open: the model's, seen from its screen. */
private class Loaded(private val model: AppModel) {
    var library by mutableStateOf(model.store.remembered<Library>("library"))
    var onPC by mutableStateOf(model.store.remembered<List<OfflineList>>("pc-lists"))
    var failed by mutableStateOf<String?>(null)

    suspend fun load() {
        val from = model.source ?: return
        val store = model.store
        val lists = attempt { from.offline() }
        if (lists != null) {
            onPC = lists
            store.remember(lists, "pc-lists")
            store.adoptOffline(lists)
        } else if (onPC == null) {
            onPC = emptyList()
        }
        try {
            val new = from.library()
            library = new
            store.remember(new, "library")
            failed = null
            store.adopt(new.playlists + new.albums, from)
        } catch (e: LinkError) {
            failed = e.message
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun LibraryScreen() {
    val model = LocalModel.current
    val store = model.store
    val nav = LocalNav.current
    val scope = rememberCoroutineScope()
    val loaded = remember { Loaded(model) }
    var kind by rememberSaveable { mutableStateOf(Kind.Playlists) }
    var filter by rememberSaveable { mutableStateOf("") }
    var naming by remember { mutableStateOf(false) }
    var renaming by remember { mutableStateOf<ListCard?>(null) }
    var deleting by remember { mutableStateOf<ListCard?>(null) }
    var refreshing by remember { mutableStateOf(false) }

    Column {
        TopBar("Library") {
            if (model.link != null) IconButton({ naming = true }) { Icon(Icons.Rounded.Add, "New playlist") }
        }
        OfflinePill()
        if (!model.linked) return@Column LinkFirst()
        LaunchedEffect(Unit) {
            // With the computer off too: lists seen before whose songs are all here.
            loaded.library?.let { store.adopt(it.playlists + it.albums, null) }
            loaded.onPC?.let(store::adoptOffline)
        }
        LaunchedEffect(model.link, model.serverLink, model.online, model.listsChanged) { loaded.load() }
        PullToRefreshBox(refreshing, {
            refreshing = true
            scope.launch {
                try {
                    loaded.load()
                } finally {
                    refreshing = false
                }
            }
        }) {
            LazyVerticalGrid(
                GridCells.Adaptive(150.dp), Modifier.fillMaxSize(),
                contentPadding = PaddingValues(start = 16.dp, end = 16.dp, bottom = 20.dp),
                horizontalArrangement = Arrangement.spacedBy(14.dp), verticalArrangement = Arrangement.spacedBy(18.dp),
            ) {
                wide { Field(filter, "Find in your library") { filter = it } }
                if (filter.isBlank()) {
                    wide { Text(greeting(), fontSize = 28.sp, fontWeight = FontWeight.Bold) }
                    wide { Shortcuts(loaded.library) }
                    if (store.lists.isNotEmpty()) wide {
                        Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                            Heading("Downloaded")
                            LazyRow(horizontalArrangement = Arrangement.spacedBy(14.dp)) {
                                items(store.lists) { list -> ListTile(list.card, Modifier.width(140.dp)) { nav.open(Page.Songs(list.card)) } }
                            }
                        }
                    }
                }
                wide { Chips(kind) { kind = it } }
                val text = filter.trim()
                fun fits(card: ListCard) = text.isEmpty() || card.title.contains(text, true) || card.subtitle.contains(text, true)
                val library = loaded.library
                val cards = when (kind) {
                    Kind.Playlists -> library?.playlists?.filter { !it.isLiked }
                    Kind.Albums -> library?.albums
                    Kind.OnPC -> loaded.onPC?.map { it.card }
                }?.filter(::fits)
                when {
                    cards == null && loaded.failed != null -> wide { Small(loaded.failed.orEmpty()) }
                    cards == null -> wide { Waiting() }
                    cards.isEmpty() -> wide {
                        Small(
                            when {
                                text.isNotEmpty() -> "None match."
                                kind == Kind.OnPC -> "Playlists and albums you download in Reiner's Music on your computer show here, ready to download on this phone too."
                                else -> "Nothing here yet."
                            },
                            Modifier.fillMaxWidth(), align = TextAlign.Center,
                        )
                    }
                    else -> items(cards) { card ->
                        val own = kind == Kind.Playlists && card.isOwnPlaylist
                        ListTile(card, rename = { renaming = card }.takeIf { own }, delete = { deleting = card }.takeIf { own }) {
                            nav.open(Page.Songs(card, onPC = kind == Kind.OnPC))
                        }
                    }
                }
            }
        }
    }

    if (naming) NewPlaylist({ naming = false }) { title ->
        model.doing {
            model.makePlaylist(title)
            kind = Kind.Playlists
        }
    }
    renaming?.let { RenamePlaylist(it, { renaming = null }) }
    deleting?.let { DeletePlaylist(it, { deleting = null }) }
}

private fun LazyGridScope.wide(content: @Composable () -> Unit) = item(span = { GridItemSpan(maxLineSpan) }) { content() }

/** Good morning, afternoon or evening, as the hour goes. */
private fun greeting() = when (Calendar.getInstance().get(Calendar.HOUR_OF_DAY)) {
    in 5..11 -> "Good morning"
    in 12..17 -> "Good afternoon"
    else -> "Good evening"
}

@Composable
private fun Chips(kind: Kind, pick: (Kind) -> Unit) {
    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        for (k in Kind.entries) {
            Text(
                k.title,
                Modifier.clip(CircleShape).background(if (k == kind) Accent else Raised).clickable { pick(k) }.padding(horizontal = 16.dp, vertical = 9.dp),
                fontSize = 14.sp, fontWeight = FontWeight.SemiBold,
            )
        }
    }
}

/** Liked music, downloads, the computer's songs and the first lists: the quick way back to what's played most. */
@Composable
private fun Shortcuts(library: Library?) {
    val nav = LocalNav.current
    val store = LocalModel.current.store
    val tiles = buildList<@Composable (Modifier) -> Unit> {
        add { Shortcut("Liked music", it, Icons.Rounded.Favorite, listOf(Color(0xFFBF5AF2), Blue)) { nav.open(Page.Songs(ListCard("playlist", "LM", "Liked music"))) } }
        add { Shortcut("Downloads", it, Icons.Rounded.Download, listOf(Accent, Orange), count = store.downloaded.size) { nav.open(Page.Downloads) } }
        add { Shortcut("On your computer", it, Icons.Rounded.Computer, listOf(Color(0xFF40C8E0), Green)) { nav.open(Page.PCDownloads) } }
        library?.playlists.orEmpty().filter { !it.isLiked }.take(3).forEach { card ->
            add { Shortcut(card.title, it, cover = card.cover) { nav.open(Page.Songs(card)) } }
        }
    }
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        for (two in tiles.chunked(2)) {
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                two.forEach { it(Modifier.weight(1f)) }
                if (two.size == 1) Box(Modifier.weight(1f))
            }
        }
    }
}

@Composable
private fun Shortcut(title: String, modifier: Modifier, icon: ImageVector? = null, colors: List<Color> = emptyList(), cover: String? = null, count: Int = 0, open: () -> Unit) {
    Row(modifier.height(56.dp).card(Raised, RoundedCornerShape(6.dp), open), verticalAlignment = Alignment.CenterVertically) {
        if (icon != null) {
            Box(Modifier.size(56.dp).background(Brush.linearGradient(colors)), contentAlignment = Alignment.Center) { Icon(icon, null, tint = Color.White) }
        } else {
            Cover(cover, modifier = Modifier.size(56.dp), corner = 0.dp)
        }
        Column(Modifier.padding(horizontal = 10.dp)) {
            Text(title, fontSize = 13.sp, lineHeight = 16.sp, fontWeight = FontWeight.Bold, maxLines = 2, overflow = TextOverflow.Ellipsis)
            if (count > 0) Text(songs(count), color = Dim, fontSize = 11.sp, lineHeight = 14.sp)
        }
    }
}

/** A big square tile: a list's cover, title and what it is. A long press offers what can be done with it. */
@OptIn(ExperimentalFoundationApi::class)
@Composable
fun ListTile(card: ListCard, modifier: Modifier = Modifier, rename: (() -> Unit)? = null, delete: (() -> Unit)? = null, deleteName: String = "Delete", open: () -> Unit) {
    val store = LocalModel.current.store
    var menu by remember { mutableStateOf(false) }
    val more = rename != null || delete != null
    Column(
        modifier.combinedClickable(onClick = open, onLongClickLabel = "Options", onLongClick = { menu = true }.takeIf { more }),
        Arrangement.spacedBy(3.dp),
    ) {
        Box {
            Cover(card.cover, modifier = Modifier.fillMaxWidth().aspectRatio(1f), corner = 10.dp)
            // Downloaded: a red tick, or how many are here so far.
            store.savedList(card.id)?.let { list ->
                val here = list.songs.count(store::isDownloaded)
                Row(
                    Modifier.align(Alignment.BottomEnd).padding(6.dp).background(Accent, CircleShape).padding(horizontal = 6.dp, vertical = 3.dp),
                    Arrangement.spacedBy(3.dp), Alignment.CenterVertically,
                ) {
                    Icon(Icons.Rounded.DownloadForOffline, "Downloaded", Modifier.size(16.dp), tint = Color.White)
                    if (here < list.songs.size) Text("$here/${list.songs.size}", fontSize = 11.sp, lineHeight = 14.sp, fontWeight = FontWeight.Bold)
                }
            }
            DropdownMenu(menu, { menu = false }) {
                rename?.let {
                    MenuItem("Rename", Icons.Rounded.Edit) {
                        menu = false
                        it()
                    }
                }
                delete?.let {
                    MenuItem(deleteName, Icons.Rounded.Delete, Accent) {
                        menu = false
                        it()
                    }
                }
            }
        }
        Text(card.title, Modifier.padding(top = 3.dp), fontSize = 14.sp, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
        if (card.subtitle.isNotEmpty()) Small(card.subtitle, lines = 1)
    }
}

/** Offline, or on the server: a small pill at the top, not a bar. A tap says more. */
@Composable
fun OfflinePill() {
    val model = LocalModel.current
    var more by remember { mutableStateOf(false) }
    val server = model.link != null && !model.connected && model.serverUp
    if (!model.linked || (model.online && !server)) return
    val color = if (server) Blue else Orange
    Box(Modifier.fillMaxWidth().padding(bottom = 6.dp), contentAlignment = Alignment.Center) {
        Row(
            Modifier.clip(CircleShape).background(color.copy(alpha = 0.18f)).clickable { more = true }.padding(horizontal = 12.dp, vertical = 6.dp),
            Arrangement.spacedBy(6.dp), Alignment.CenterVertically,
        ) {
            Icon(if (server) Icons.Rounded.Cloud else Icons.Rounded.WifiOff, null, Modifier.size(14.dp), tint = color)
            Text(if (server) "On your server" else "Offline", color = color, fontSize = 12.sp, lineHeight = 14.sp, fontWeight = FontWeight.SemiBold)
        }
        DropdownMenu(more, { more = false }) {
            Small(
                if (server) {
                    "Your computer is off, so search, playlists and lyrics come from your server. Music plays on this phone."
                } else {
                    "Your downloads still play. The rest comes back when your computer or server is reachable."
                },
                Modifier.width(260.dp).padding(horizontal = 14.dp, vertical = 6.dp),
            )
        }
    }
}

@Composable
fun LinkFirst() {
    Column(
        Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(24.dp),
        Arrangement.spacedBy(12.dp), Alignment.CenterHorizontally,
    ) {
        Icon(Icons.Rounded.Devices, null, Modifier.padding(top = 24.dp).size(64.dp), tint = Accent)
        Text("Your music, everywhere", fontSize = 24.sp, fontWeight = FontWeight.Bold)
        Text(
            "Sign in with Google here and in Reiner's Music on your computer. Your devices find each other, from anywhere.",
            Modifier.padding(bottom = 12.dp), color = Dim, textAlign = TextAlign.Center,
        )
        SignInCard()
        LinkWithCode(Modifier.padding(top = 12.dp))
    }
}

/** The computer's QR code: scanned, or its link pasted. */
@Composable
fun LinkWithCode(modifier: Modifier = Modifier) {
    val model = LocalModel.current
    val host = LocalHost.current
    var pasting by remember { mutableStateOf(false) }
    Column(modifier.fillMaxWidth(), Arrangement.spacedBy(8.dp), Alignment.CenterHorizontally) {
        Row(
            Modifier.fillMaxWidth().card(act = host::scan).padding(16.dp),
            Arrangement.spacedBy(10.dp, Alignment.CenterHorizontally), Alignment.CenterVertically,
        ) {
            Icon(Icons.Rounded.QrCodeScanner, null)
            Text("Scan your computer's code", fontWeight = FontWeight.SemiBold)
        }
        Small("In Reiner's Music on your computer, open Settings › Connections and turn on Phone link to see the code.", align = TextAlign.Center)
        if (pasting) {
            var text by remember { mutableStateOf("") }
            Field(text, "reinersmusic://…", icon = Icons.Rounded.Link, done = { if (text.isNotBlank()) model.scanned(text) }) { text = it }
        } else {
            TextButton({ pasting = true }) { Text("Paste a link instead", color = Dim) }
        }
    }
}
