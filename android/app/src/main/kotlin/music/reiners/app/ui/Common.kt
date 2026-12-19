package music.reiners.app.ui

import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowBack
import androidx.compose.material.icons.automirrored.rounded.PlaylistAdd
import androidx.compose.material.icons.automirrored.rounded.PlaylistPlay
import androidx.compose.material.icons.automirrored.rounded.QueueMusic
import androidx.compose.material.icons.rounded.CheckCircle
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.Delete
import androidx.compose.material.icons.rounded.Download
import androidx.compose.material.icons.rounded.Favorite
import androidx.compose.material.icons.rounded.GraphicEq
import androidx.compose.material.icons.rounded.MoreVert
import androidx.compose.material.icons.rounded.MusicNote
import androidx.compose.material.icons.rounded.RemoveCircleOutline
import androidx.compose.material.icons.rounded.Search
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TextField
import androidx.compose.material3.TextFieldDefaults
import androidx.compose.material3.darkColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import coil3.compose.AsyncImage
import kotlinx.coroutines.delay
import music.reiners.app.model.AppModel
import music.reiners.link.Song

// The screens use only what Compose has on every platform: what's Android's is behind `Host`.

/** What the screens ask of the activity they're in. */
interface Host {
    /** The system's back gesture does `back` while `enabled`. */
    @Composable fun Back(enabled: Boolean, back: () -> Unit)

    /** Scans a code, and gives it to the model. */
    fun scan()

    /** Opens a sign-in page in the browser. */
    fun open(url: String)
}

val LocalModel = staticCompositionLocalOf<AppModel> { error("no model") }
val LocalHost = staticCompositionLocalOf<Host> { error("no host") }

val Accent = Color(0xFFFF453A)
val Orange = Color(0xFFFF9F0A)
val Green = Color(0xFF30D158)
val Blue = Color(0xFF0A84FF)
val Dim = Color(0x99EBEBF5)
val Raised = Color.White.copy(alpha = 0.08f)

private val colors = darkColorScheme(
    primary = Accent,
    onPrimary = Color.White,
    secondary = Accent,
    background = Color.Black,
    onBackground = Color.White,
    surface = Color.Black,
    onSurface = Color.White,
    onSurfaceVariant = Dim,
    surfaceContainer = Color(0xFF1C1C1E),
    surfaceContainerLow = Color(0xFF1C1C1E),
    surfaceContainerHigh = Color(0xFF2C2C2E),
    surfaceContainerHighest = Color(0xFF3A3A3C),
    secondaryContainer = Accent.copy(alpha = 0.22f),
    onSecondaryContainer = Accent,
    outlineVariant = Color.White.copy(alpha = 0.1f),
    error = Accent,
)

@Composable
fun AppTheme(content: @Composable () -> Unit) = MaterialTheme(colorScheme = colors, content = content)

/** Goes up every `ms`, for what moves on its own, as a song's position does. */
@Composable
fun tick(ms: Long): Int {
    val n by produceState(0) {
        while (true) {
            delay(ms)
            value++
        }
    }
    return n
}

fun clock(seconds: Double): String {
    val s = seconds.coerceAtLeast(0.0).toInt()
    return "${s / 60}:${(s % 60).toString().padStart(2, '0')}"
}

@Composable
fun Cover(url: String?, songId: String? = null, modifier: Modifier = Modifier, corner: Dp = 6.dp) {
    val store = LocalModel.current.store
    if (url?.contains("/images/pbg/liked-music") == true) return LikedArt(modifier.clip(RoundedCornerShape(corner)))
    Box(modifier.clip(RoundedCornerShape(corner)).background(Color(0xFF2C2C2E)), contentAlignment = Alignment.Center) {
        Icon(Icons.Rounded.MusicNote, null, tint = Dim)
        AsyncImage(songId?.let(store::cover) ?: url, null, Modifier.matchParentSize(), contentScale = ContentScale.Crop)
    }
}

/** The app's own colors, the same as on the computer. */
val LikedColors = listOf(Color(0xFFFF3D55), Color(0xFFFF8A3D))
val DownloadColors = listOf(Color(0xFF5856D6), Color(0xFF409CFF))

/** Liked Music's cover, as the computer draws it: a heart echoing outward. */
@Composable
private fun LikedArt(modifier: Modifier) =
    Box(modifier.background(Brush.linearGradient(LikedColors)), contentAlignment = Alignment.Center) {
        for ((size, alpha) in listOf(0.95f to 0.1f, 0.72f to 0.16f, 0.46f to 1f)) {
            Icon(Icons.Rounded.Favorite, null, Modifier.fillMaxSize(size), tint = Color.White.copy(alpha = alpha))
        }
    }

/** What marks something downloaded: an arrow landing in its tray. */
@Composable
fun DownloadBadge(size: Dp = 14.dp) =
    Box(Modifier.size(size).background(Brush.linearGradient(LikedColors.reversed()), RoundedCornerShape(size * 0.32f)), contentAlignment = Alignment.Center) {
        Icon(Icons.Rounded.Download, "Downloaded", Modifier.fillMaxSize(0.86f), tint = Color.White)
    }

@Composable
fun Small(text: String, modifier: Modifier = Modifier, color: Color = Dim, align: TextAlign? = null, lines: Int = Int.MAX_VALUE) =
    Text(text, modifier, color = color, fontSize = 13.sp, lineHeight = 17.sp, textAlign = align, maxLines = lines, overflow = TextOverflow.Ellipsis)

@Composable
fun Heading(text: String, modifier: Modifier = Modifier) =
    Text(text, modifier, fontSize = 19.sp, fontWeight = FontWeight.Bold)

@Composable
fun Spinner(modifier: Modifier = Modifier, size: Dp = 22.dp) =
    CircularProgressIndicator(modifier.size(size), color = Accent, strokeWidth = 2.5.dp)

@Composable
fun Waiting() = Box(Modifier.fillMaxWidth().padding(24.dp), contentAlignment = Alignment.Center) { Spinner() }

/** Nothing to show, and why. */
@Composable
fun Empty(icon: ImageVector, title: String, text: String, modifier: Modifier = Modifier) {
    Column(modifier.fillMaxSize().padding(32.dp), Arrangement.Center, Alignment.CenterHorizontally) {
        Icon(icon, null, Modifier.size(48.dp), tint = Dim)
        Text(title, Modifier.padding(top = 12.dp, bottom = 4.dp), fontSize = 20.sp, fontWeight = FontWeight.Bold, textAlign = TextAlign.Center)
        Small(text, align = TextAlign.Center)
    }
}

/** A screen's top: its name, the way back, and its buttons. */
@Composable
fun TopBar(title: String, back: (() -> Unit)? = null, close: Boolean = false, actions: @Composable RowScope.() -> Unit = {}) {
    Row(Modifier.fillMaxWidth().heightIn(min = 56.dp).padding(horizontal = 4.dp), verticalAlignment = Alignment.CenterVertically) {
        if (back != null) {
            IconButton(back) {
                if (close) Icon(Icons.Rounded.Close, "Close") else Icon(Icons.AutoMirrored.Rounded.ArrowBack, "Back")
            }
        } else {
            Spacer(Modifier.width(12.dp))
        }
        Text(title, Modifier.weight(1f), fontSize = 20.sp, fontWeight = FontWeight.Bold, maxLines = 1, overflow = TextOverflow.Ellipsis)
        actions()
    }
}

/** A pill to type in. */
@Composable
fun Field(text: String, hint: String, modifier: Modifier = Modifier, icon: ImageVector = Icons.Rounded.Search, done: () -> Unit = {}, change: (String) -> Unit) {
    TextField(
        text, change, modifier.fillMaxWidth(),
        placeholder = { Text(hint) },
        leadingIcon = { Icon(icon, null) },
        trailingIcon = if (text.isEmpty()) null else ({ IconButton({ change("") }) { Icon(Icons.Rounded.Close, "Clear") } }),
        singleLine = true,
        shape = RoundedCornerShape(14.dp),
        keyboardOptions = KeyboardOptions(imeAction = if (icon == Icons.Rounded.Search) ImeAction.Search else ImeAction.Done),
        keyboardActions = KeyboardActions(onSearch = { done() }, onDone = { done() }),
        colors = TextFieldDefaults.colors(
            focusedContainerColor = Raised, unfocusedContainerColor = Raised,
            focusedIndicatorColor = Color.Transparent, unfocusedIndicatorColor = Color.Transparent,
        ),
    )
}

/** Asks before doing something that can't be taken back lightly. */
@Composable
fun Confirm(title: String, text: String, yes: String, close: () -> Unit, color: Color = Accent, act: () -> Unit) {
    AlertDialog(
        close,
        confirmButton = {
            TextButton({
                close()
                act()
            }) { Text(yes, color = color) }
        },
        dismissButton = { TextButton(close) { Text("Cancel", color = Color.White) } },
        title = { Text(title) },
        text = { Text(text) },
    )
}

/** Asks for a playlist's name. */
@Composable
fun NameDialog(title: String, yes: String, was: String = "", note: String? = null, close: () -> Unit, act: (String) -> Unit) {
    var name by remember { mutableStateOf(was) }
    val done = {
        val said = name.trim()
        close()
        if (said.isNotEmpty() && said != was) act(said)
    }
    AlertDialog(
        close,
        confirmButton = { TextButton(done) { Text(yes) } },
        dismissButton = { TextButton(close) { Text("Cancel", color = Color.White) } },
        title = { Text(title) },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                TextField(name, { name = it }, singleLine = true, placeholder = { Text("Name") }, keyboardActions = KeyboardActions(onDone = { done() }))
                note?.let { Small(it) }
            }
        },
    )
}

@Composable
fun MenuItem(text: String, icon: ImageVector, color: Color = Color.White, act: () -> Unit) =
    DropdownMenuItem({ Text(text, color = color) }, act, leadingIcon = { Icon(icon, null, tint = color) })

@Composable
fun Round(icon: ImageVector, color: Color = Raised, size: Dp = 52.dp) =
    Box(Modifier.size(size).background(color, CircleShape), contentAlignment = Alignment.Center) { Icon(icon, null, tint = Color.White) }

fun Modifier.card(color: Color = Color.White.copy(alpha = 0.06f), shape: Shape = RoundedCornerShape(16.dp), act: (() -> Unit)? = null): Modifier =
    clip(shape).background(color).then(if (act != null) Modifier.clickable(onClick = act) else Modifier)

/** `remove` takes it out of the playlist it's shown in, when that's one of yours. */
@OptIn(ExperimentalFoundationApi::class)
@Composable
fun SongRow(song: Song, modifier: Modifier = Modifier, remove: (() -> Unit)? = null, end: (@Composable () -> Unit)? = null, play: () -> Unit) {
    val model = LocalModel.current
    val store = model.store
    var menu by remember { mutableStateOf(false) }
    val now = song.id.isNotEmpty() && model.current?.id == song.id
    val here = store.isDownloaded(song)
    // Offline, a song that isn't on the phone can't play: it's dimmed.
    val playable = model.online || store.isHere(song)
    Row(
        modifier.fillMaxWidth()
            .combinedClickable(onLongClick = { menu = true }, onLongClickLabel = "Song options", onClick = play)
            .heightIn(min = 64.dp).padding(start = 16.dp, end = 4.dp).alpha(if (playable) 1f else 0.4f),
        Arrangement.spacedBy(12.dp), Alignment.CenterVertically,
    ) {
        Box(Modifier.size(48.dp), contentAlignment = Alignment.Center) {
            Cover(song.cover, song.id, Modifier.fillMaxSize())
            if (now) {
                Box(Modifier.fillMaxSize().background(Color.Black.copy(alpha = 0.5f), RoundedCornerShape(6.dp)))
                Icon(Icons.Rounded.GraphicEq, "Playing", tint = Accent)
            }
        }
        Column(Modifier.weight(1f)) {
            Text(song.title, color = if (now) Accent else Color.White, maxLines = 1, overflow = TextOverflow.Ellipsis)
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                if (here) DownloadBadge()
                Small(song.artist, lines = 1)
            }
        }
        if (store.isWaiting(song)) Spinner(size = 18.dp) else song.duration?.let { Small(clock(it.toDouble())) }
        if (end != null) {
            end()
        } else {
            Box {
                IconButton({ menu = true }) { Icon(Icons.Rounded.MoreVert, "Song options", tint = Dim) }
                DropdownMenu(menu, { menu = false }) {
                    fun pick(act: () -> Unit) = {
                        menu = false
                        act()
                    }
                    MenuItem("Play next", Icons.AutoMirrored.Rounded.PlaylistPlay, act = pick { model.playNext(listOf(song)) })
                    MenuItem("Add to queue", Icons.AutoMirrored.Rounded.QueueMusic, act = pick { model.addToQueue(listOf(song)) })
                    if (song.id.isNotEmpty()) {
                        MenuItem("Add to playlist…", Icons.AutoMirrored.Rounded.PlaylistAdd, act = pick { model.adding = listOf(song) })
                    }
                    if (remove != null) MenuItem("Remove from this playlist", Icons.Rounded.RemoveCircleOutline, Accent, pick(remove))
                    HorizontalDivider()
                    if (here) {
                        MenuItem("Remove download", Icons.Rounded.Delete, Accent, pick { store.delete(listOf(song)) })
                    } else {
                        MenuItem("Download", Icons.Rounded.Download, act = pick { model.download(listOf(song)) })
                    }
                }
            }
        }
    }
}

fun LazyListScope.songRows(model: AppModel, songs: List<Song>, remove: ((Int) -> Unit)? = null) {
    items(songs.size) { i ->
        SongRow(songs[i], remove = remove?.let { { it(i) } }) { model.play(songs, i) }
    }
}

/** What was just done, for a moment. */
@Composable
fun Said(text: String, modifier: Modifier = Modifier) {
    Row(
        modifier.background(Color(0xFF2C2C2E), CircleShape).padding(horizontal = 14.dp, vertical = 9.dp),
        Arrangement.spacedBy(8.dp), Alignment.CenterVertically,
    ) {
        Icon(Icons.Rounded.CheckCircle, null, Modifier.size(16.dp), tint = Accent)
        Text(text, fontSize = 13.sp, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
    }
}
