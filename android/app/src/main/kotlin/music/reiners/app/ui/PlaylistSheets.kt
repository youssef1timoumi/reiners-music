package music.reiners.app.ui

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Add
import androidx.compose.material.icons.rounded.AddCircleOutline
import androidx.compose.material.icons.rounded.CheckCircle
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.launch
import music.reiners.app.model.attempt
import music.reiners.link.Library
import music.reiners.link.LinkError
import music.reiners.link.ListCard
import music.reiners.link.Song

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun Sheet(close: () -> Unit, tall: Boolean = false, content: @Composable ColumnScope.() -> Unit) {
    ModalBottomSheet(close, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)) {
        Column(if (tall) Modifier.fillMaxHeight(0.92f) else Modifier, content = content)
    }
}

@Composable
fun NewPlaylist(close: () -> Unit, make: (String) -> Unit) =
    NameDialog("New playlist", "Create", note = "It's private, and shows on your computer too.", close = close, act = make)

@Composable
fun RenamePlaylist(card: ListCard, close: () -> Unit, renamed: (String) -> Unit = {}) {
    val model = LocalModel.current
    NameDialog("Rename playlist", "Save", card.title, close = close) { title ->
        model.doing {
            model.rename(card, title)
            renamed(title)
        }
    }
}

@Composable
fun DeletePlaylist(card: ListCard, close: () -> Unit, deleted: () -> Unit = {}) {
    val model = LocalModel.current
    Confirm(
        "Delete ${card.title}?",
        "It goes from your YouTube Music account and your computer too, and can't be undone. Songs you downloaded stay on this phone.",
        "Delete", close,
    ) {
        model.doing {
            model.delete(card)
            deleted()
        }
    }
}

/** Which of your playlists these songs go in, or a new one. */
@Composable
fun AddToPlaylist(songs: List<Song>, close: () -> Unit) {
    val model = LocalModel.current
    val store = model.store
    val scope = rememberCoroutineScope()
    var cards by remember { mutableStateOf(store.remembered<Library>("library")?.playlists?.filter { it.isOwnPlaylist }) }
    var filter by remember { mutableStateOf("") }
    var naming by remember { mutableStateOf(false) }
    var busy by remember { mutableStateOf(false) }
    /** The playlist that has them already: added again only on a yes. */
    var twice by remember { mutableStateOf<ListCard?>(null) }

    LaunchedEffect(Unit) {
        val new = model.computer?.let { pc -> attempt { pc.library() } }
        if (new != null) {
            cards = new.playlists.filter { it.isOwnPlaylist }
            store.remember(new, "library")
        } else if (cards == null) {
            cards = emptyList()
        }
    }

    /** Closes once it's done. */
    fun run(what: suspend () -> Boolean) {
        if (busy) return
        busy = true
        scope.launch {
            try {
                if (what()) close()
            } catch (e: LinkError) {
                model.error = e.message
            } finally {
                busy = false
            }
        }
    }

    Sheet(close, tall = true) {
        TopBar(if (songs.size == 1) "Add to playlist" else "Add ${songs.size} songs", close, close = true) { if (busy) Spinner(Modifier.padding(end = 16.dp)) }
        Field(filter, "Find a playlist", Modifier.padding(horizontal = 16.dp)) { filter = it }
        LazyColumn(Modifier.fillMaxSize()) {
            item {
                Row(
                    Modifier.fillMaxWidth().clickable(!busy) { naming = true }.padding(16.dp, 8.dp),
                    Arrangement.spacedBy(12.dp), Alignment.CenterVertically,
                ) {
                    Box(Modifier.size(48.dp).card(Raised, RoundedCornerShape(6.dp)), contentAlignment = Alignment.Center) { Icon(Icons.Rounded.Add, null) }
                    Text("New playlist", fontWeight = FontWeight.SemiBold)
                }
            }
            val text = filter.trim()
            items(cards.orEmpty().filter { text.isEmpty() || it.title.contains(text, true) }) { card ->
                Row(
                    Modifier.fillMaxWidth().clickable(!busy) {
                        run {
                            val done = model.add(songs, card)
                            if (!done) twice = card
                            done
                        }
                    }.padding(16.dp, 8.dp),
                    Arrangement.spacedBy(12.dp), Alignment.CenterVertically,
                ) {
                    Cover(card.cover, modifier = Modifier.size(48.dp))
                    Column {
                        Text(card.title, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        if (card.subtitle.isNotEmpty()) Small(card.subtitle, lines = 1)
                    }
                }
            }
            if (cards == null) item { Waiting() }
        }
    }

    if (naming) NewPlaylist({ naming = false }) { title ->
        run {
            model.makePlaylist(title, songs)
            true
        }
    }
    twice?.let { card ->
        Confirm(
            "Already in ${card.title}",
            if (songs.size == 1) "This song is in the playlist already." else "Some of these songs are in the playlist already.",
            "Add anyway", { twice = null },
        ) { run { model.add(songs, card, again = true) } }
    }
}

/** Search, with a plus on each song: straight into the playlist this was opened from. */
@Composable
fun AddSongs(card: ListCard, has: Set<String>, close: () -> Unit) {
    val model = LocalModel.current
    val focus = LocalFocusManager.current
    val scope = rememberCoroutineScope()
    var there by remember { mutableStateOf(has) }
    var going by remember { mutableStateOf(emptySet<String>()) }
    var text by remember { mutableStateOf("") }
    var found by remember { mutableStateOf(emptyList<Song>()) }
    var searching by remember { mutableStateOf(false) }

    fun search() {
        val query = text.trim()
        val from = model.source
        if (query.isEmpty() || from == null) return
        focus.clearFocus()
        searching = true
        scope.launch {
            try {
                val songs = from.search(query)
                if (query == text.trim()) found = songs
            } catch (e: LinkError) {
                model.error = e.message
            } finally {
                searching = false
            }
        }
    }

    fun add(song: Song) {
        going += song.id
        scope.launch {
            try {
                // There already, though not listed here: ticked just the same.
                model.add(listOf(song), card)
                there += song.id
            } catch (e: LinkError) {
                model.error = e.message
            } finally {
                going -= song.id
            }
        }
    }

    Sheet(close, tall = true) {
        TopBar("Add to ${card.title}", close, close = true)
        Field(text, "Songs, artists", Modifier.padding(horizontal = 16.dp), done = ::search) { text = it }
        LazyColumn(Modifier.fillMaxSize()) {
            if (searching) item { Waiting() }
            else if (found.isEmpty()) item { Small("Search for a song, then tap + to add it.", Modifier.padding(16.dp)) }
            items(found) { song ->
                Row(Modifier.fillMaxWidth().padding(16.dp, 8.dp), Arrangement.spacedBy(12.dp), Alignment.CenterVertically) {
                    Cover(song.cover, modifier = Modifier.size(48.dp))
                    Column(Modifier.weight(1f)) {
                        Text(song.title, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        Small(song.artist, lines = 1)
                    }
                    Box(Modifier.size(48.dp), contentAlignment = Alignment.Center) {
                        when (song.id) {
                            in going -> Spinner()
                            in there -> Icon(Icons.Rounded.CheckCircle, "In the playlist", tint = Accent)
                            else -> IconButton({ add(song) }) { Icon(Icons.Rounded.AddCircleOutline, "Add ${song.title}") }
                        }
                    }
                }
            }
        }
    }
}
