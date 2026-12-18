package music.reiners.app.ui

import androidx.compose.animation.Crossfade
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectDragGestures
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.gestures.detectVerticalDragGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.systemBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.PlaylistAdd
import androidx.compose.material.icons.automirrored.rounded.QueueMusic
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.Computer
import androidx.compose.material.icons.rounded.Download
import androidx.compose.material.icons.rounded.DownloadForOffline
import androidx.compose.material.icons.rounded.DragHandle
import androidx.compose.material.icons.rounded.KeyboardArrowDown
import androidx.compose.material.icons.rounded.Lyrics
import androidx.compose.material.icons.rounded.Pause
import androidx.compose.material.icons.rounded.PlayArrow
import androidx.compose.material.icons.rounded.RepeatOne
import androidx.compose.material.icons.rounded.Shuffle
import androidx.compose.material.icons.rounded.SkipNext
import androidx.compose.material.icons.rounded.SkipPrevious
import androidx.compose.material.icons.rounded.Smartphone
import androidx.compose.material.icons.rounded.Tune
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.Slider
import androidx.compose.material3.SliderDefaults
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.blur
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.draw.scale
import androidx.compose.ui.graphics.BlendMode
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.CompositingStrategy
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.zIndex
import coil3.compose.AsyncImage
import coil3.compose.LocalPlatformContext
import coil3.request.ImageRequest
import music.reiners.app.model.Output
import music.reiners.app.model.attempt
import music.reiners.app.model.songs
import music.reiners.link.Lyrics
import music.reiners.link.Song
import kotlin.math.roundToInt

/** The song's cover, stretched and blurred to a wash of its colors. */
@Composable
private fun Wash(modifier: Modifier, alpha: Float, blur: Dp) {
    val model = LocalModel.current
    val song = model.current
    val context = LocalPlatformContext.current
    val cover = song?.let { model.store.cover(it.id) ?: it.cover }
    Crossfade(cover, modifier) { of ->
        // Asked for tiny: it's soft even where the system can't blur (before Android 12).
        val tiny = remember(of) { ImageRequest.Builder(context).data(of).size(24).build() }
        AsyncImage(tiny, null, Modifier.fillMaxSize().blur(blur).alpha(alpha), contentScale = ContentScale.Crop)
    }
}

/** Above the tabs while something plays: the song, play and next, how far it's got, and where it plays when that's the computer. */
@Composable
fun MiniPlayer(open: () -> Unit) {
    val model = LocalModel.current
    val song = model.current ?: return
    Box(Modifier.fillMaxWidth().padding(start = 8.dp, end = 8.dp, bottom = 6.dp).clip(RoundedCornerShape(12.dp)).background(Color(0xFF1C1C1E))) {
        // Tinted by the song's cover, as on the big music apps.
        Wash(Modifier.matchParentSize(), 0.5f, 30.dp)
        Column(Modifier.background(Color.Black.copy(alpha = 0.25f))) {
            Row(Modifier.clickable(onClickLabel = "Open the player", onClick = open).padding(start = 10.dp, end = 4.dp, top = 8.dp, bottom = 8.dp), verticalAlignment = Alignment.CenterVertically) {
                Cover(song.cover, song.id, Modifier.size(44.dp))
                Column(Modifier.weight(1f).padding(horizontal = 12.dp)) {
                    Text(song.title, fontSize = 15.sp, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    val moving = model.moving
                    when {
                        moving != null -> Small(if (moving == Output.Phone) "Moving to this phone…" else "Moving to ${model.computerName}…", color = Accent, lines = 1)
                        model.output == Output.Computer -> Small("Playing on ${model.computerName}", color = Accent, lines = 1)
                        else -> Small(song.artist, lines = 1)
                    }
                }
                PlayButton(30.dp)
                IconButton(model::next) { Icon(Icons.Rounded.SkipNext, "Next", Modifier.size(28.dp)) }
            }
            tick(1000)
            val part = if (model.duration > 0) (model.position / model.duration).toFloat().coerceIn(0f, 1f) else 0f
            Box(Modifier.fillMaxWidth().height(2.dp).background(Color.White.copy(alpha = 0.12f))) {
                Box(Modifier.fillMaxWidth(part).height(2.dp).background(Color.White.copy(alpha = 0.85f)))
            }
        }
    }
}

@Composable
private fun PlayButton(size: Dp, color: Color = Color.White, modifier: Modifier = Modifier) {
    val model = LocalModel.current
    IconButton(model::toggle, modifier, enabled = !model.loading) {
        if (model.loading) {
            Spinner()
        } else {
            Icon(if (model.playing) Icons.Rounded.Pause else Icons.Rounded.PlayArrow, if (model.playing) "Pause" else "Play", Modifier.size(size), tint = color)
        }
    }
}

@Composable
fun PlayerScreen(close: () -> Unit) {
    val model = LocalModel.current
    val song = model.current
    var showQueue by remember { mutableStateOf(false) }
    var showEffects by remember { mutableStateOf(false) }
    var showDevices by remember { mutableStateOf(false) }
    var showLyrics by rememberSaveable { mutableStateOf(model.showLyrics) }

    Box(
        // Nothing behind it is tapped through it.
        Modifier.fillMaxSize().background(Color.Black).pointerInput(Unit) { detectTapGestures { } },
    ) {
        Wash(Modifier.matchParentSize(), 0.7f, 60.dp)
        Box(Modifier.matchParentSize().background(Brush.verticalGradient(listOf(Color.Black.copy(alpha = 0.15f), Color.Black.copy(alpha = 0.8f)))))
        Column(Modifier.fillMaxSize().systemBarsPadding().padding(horizontal = 24.dp), Arrangement.spacedBy(12.dp), Alignment.CenterHorizontally) {
            // Pulled down, the player closes.
            var pulled by remember { mutableFloatStateOf(0f) }
            val pull = Modifier.pointerInput(Unit) {
                detectVerticalDragGestures(onDragStart = { pulled = 0f }) { _, by ->
                    pulled += by
                    if (pulled > 80.dp.toPx()) {
                        pulled = Float.NEGATIVE_INFINITY
                        close()
                    }
                }
            }
            Box(Modifier.fillMaxWidth().then(pull), contentAlignment = Alignment.Center) {
                IconButton(close) { Icon(Icons.Rounded.KeyboardArrowDown, "Close the player", Modifier.size(32.dp)) }
            }
            if (showLyrics && song != null && song.id.isNotEmpty()) {
                LyricsView(song, Modifier.weight(1f).fillMaxWidth())
            } else {
                Box(Modifier.weight(1f).fillMaxWidth().then(pull), contentAlignment = Alignment.Center) {
                    val scale by animateFloatAsState(if (model.playing || model.output == Output.Computer) 1f else 0.9f)
                    Cover(song?.cover, song?.id, Modifier.scale(scale).aspectRatio(1f, matchHeightConstraintsFirst = false), corner = 14.dp)
                }
            }
            Row(verticalAlignment = Alignment.CenterVertically) {
                Column(Modifier.weight(1f)) {
                    Text(song?.title ?: "Nothing playing", fontSize = 22.sp, lineHeight = 27.sp, fontWeight = FontWeight.Bold, maxLines = 2, overflow = TextOverflow.Ellipsis)
                    Text(song?.artist.orEmpty(), color = Dim, maxLines = 1, overflow = TextOverflow.Ellipsis)
                }
                if (song != null && song.id.isNotEmpty()) {
                    IconButton({ model.adding = listOf(song) }) { Icon(Icons.AutoMirrored.Rounded.PlaylistAdd, "Add to playlist") }
                    DownloadButton(song)
                }
            }
            SeekBar()
            Row(Modifier.fillMaxWidth(), Arrangement.SpaceBetween, Alignment.CenterVertically) {
                val here = model.output == Output.Phone
                Toggle(Icons.Rounded.Shuffle, "Shuffle", model.shuffle, here) { model.shuffle = !model.shuffle }
                IconButton(model::previous, Modifier.size(56.dp)) { Icon(Icons.Rounded.SkipPrevious, "Previous", Modifier.size(40.dp)) }
                PlayButton(42.dp, Color.Black, Modifier.size(72.dp).background(Color.White, CircleShape))
                IconButton(model::next, Modifier.size(56.dp)) { Icon(Icons.Rounded.SkipNext, "Next", Modifier.size(40.dp)) }
                Toggle(Icons.Rounded.RepeatOne, "Repeat this song", model.repeatOne, here) { model.repeatOne = !model.repeatOne }
            }
            Row(Modifier.fillMaxWidth().padding(bottom = 8.dp), verticalAlignment = Alignment.CenterVertically) {
                val away = model.output == Output.Computer
                val color = if (away) Accent else Color.White
                Row(
                    Modifier.weight(1f, fill = false).card(if (away) Accent.copy(alpha = 0.25f) else Color.White.copy(alpha = 0.1f), CircleShape) { showDevices = true }
                        .padding(horizontal = 14.dp, vertical = 10.dp),
                    Arrangement.spacedBy(8.dp), Alignment.CenterVertically,
                ) {
                    Icon(if (away) Icons.Rounded.Computer else Icons.Rounded.Smartphone, "Play on", Modifier.size(18.dp), tint = color)
                    Text(
                        if (model.moving != null) "Moving…" else if (away) model.computerName else "This phone",
                        color = color, fontSize = 13.sp, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis,
                    )
                }
                Row(Modifier.weight(1f), Arrangement.End) {
                    if (!away) {
                        val changed = model.player.speed != 1f || model.player.reverb > 0
                        IconButton({ showEffects = true }) { Icon(Icons.Rounded.Tune, "Slowed and reverb", tint = if (changed) Accent else Color.White) }
                    }
                    IconButton({
                        showLyrics = !showLyrics
                        model.showLyrics = showLyrics
                    }) { Icon(Icons.Rounded.Lyrics, if (showLyrics) "Hide lyrics" else "Lyrics", tint = if (showLyrics) Accent else Color.White) }
                    IconButton({ showQueue = true }) { Icon(Icons.AutoMirrored.Rounded.QueueMusic, "Queue") }
                }
            }
        }
    }
    if (showQueue) QueueSheet { showQueue = false }
    if (showEffects) EffectsSheet { showEffects = false }
    if (showDevices) PlayOnSheet { showDevices = false }
}

@Composable
private fun Toggle(icon: ImageVector, name: String, on: Boolean, shown: Boolean, act: () -> Unit) {
    IconButton(act, Modifier.alpha(if (shown) 1f else 0f), enabled = shown) {
        Icon(icon, "$name: ${if (on) "on" else "off"}", tint = if (on) Accent else Color.White)
    }
}

/** Download, the progress of one, or that it's done; done, a tap offers to delete it. */
@Composable
private fun DownloadButton(song: Song) {
    val model = LocalModel.current
    val store = model.store
    var asking by remember(song.id) { mutableStateOf(false) }
    when {
        store.isWaiting(song) -> Box(Modifier.size(48.dp), contentAlignment = Alignment.Center) { Spinner() }
        store.isDownloaded(song) -> IconButton({ asking = true }) { Icon(Icons.Rounded.DownloadForOffline, "Downloaded", tint = Accent) }
        else -> IconButton({ model.download(listOf(song)) }) { Icon(Icons.Rounded.Download, "Download") }
    }
    if (asking) Confirm("Remove the download?", "${song.title} won't play without your computer anymore.", "Remove download", { asking = false }) { store.delete(listOf(song)) }
}

@Composable
private fun SeekBar() {
    val model = LocalModel.current
    var drag by remember { mutableStateOf<Float?>(null) }
    tick(500)
    val length = model.duration.coerceAtLeast(1.0).toFloat()
    val at = (drag ?: model.position.toFloat()).coerceIn(0f, length)
    Column {
        Slider(
            at, { drag = it }, valueRange = 0f..length,
            onValueChangeFinished = {
                drag?.let { model.seek(it.toDouble()) }
                drag = null
            },
            colors = SliderDefaults.colors(thumbColor = Color.White, activeTrackColor = Color.White, inactiveTrackColor = Color.White.copy(alpha = 0.2f)),
        )
        Row(Modifier.fillMaxWidth(), Arrangement.SpaceBetween) {
            Small(clock(at.toDouble()))
            Small("-" + clock(model.duration - at))
        }
    }
}

private val ROW = 64.dp

@Composable
private fun QueueSheet(close: () -> Unit) {
    val model = LocalModel.current
    Sheet(close, tall = true) {
        val mine = model.queueEditable
        val songs = model.shownQueue
        val now = model.shownIndex
        TopBar(if (mine) "Queue" else "Queue on ${model.computerName}", close, close = true) {
            if (mine && now != null && now < songs.lastIndex) TextButton(model::clearUpNext) { Text("Clear") }
        }
        if (!mine || now == null) {
            // The computer's queue, as it is there.
            val list = rememberLazyListState((now ?: 0).coerceAtLeast(2) - 2)
            LazyColumn(state = list) {
                itemsIndexed(songs) { i, song ->
                    SongRow(song, Modifier.background(if (i == now) Raised else Color.Transparent)) { model.jump(i) }
                }
            }
        } else {
            Mine(songs, now)
        }
    }
}

/** The phone's queue: what plays, then what's next, which moves and goes as you like. */
@Composable
private fun Mine(songs: List<Song>, now: Int) {
    val model = LocalModel.current
    var showPlayed by remember { mutableStateOf(false) }
    /** The one being moved, where it is in the queue, and how far it's from its place there. */
    var held by remember { mutableStateOf<Int?>(null) }
    var off by remember { mutableFloatStateOf(0f) }
    val row = with(LocalDensity.current) { ROW.toPx() }
    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(bottom = 24.dp)) {
        if (now > 0) {
            item { TextButton({ showPlayed = !showPlayed }) { Text(if (showPlayed) "Hide played ($now)" else "Show played ($now)") } }
            if (showPlayed) items(now) { i -> SongRow(songs[i], Modifier.alpha(0.6f)) { model.jump(i) } }
        }
        item { Heading("Now playing", Modifier.padding(16.dp, 8.dp)) }
        item { songs.getOrNull(now)?.let { SongRow(it, Modifier.background(Raised)) { model.jump(now) } } }
        item {
            Row(Modifier.fillMaxWidth().padding(16.dp, 12.dp), Arrangement.SpaceBetween, Alignment.CenterVertically) {
                Heading(if (model.shuffle) "Up next (shuffled)" else "Up next")
                if (now < songs.lastIndex) Small(songs(songs.lastIndex - now))
            }
        }
        if (now >= songs.lastIndex) item { Small("Nothing next. Long-press a song to add it here.", Modifier.padding(horizontal = 16.dp)) }
        items((songs.size - now - 1).coerceAtLeast(0)) { n ->
            val i = now + 1 + n
            val moving = held == i
            SongRow(
                songs[i],
                Modifier.height(ROW).zIndex(if (moving) 1f else 0f).offset { IntOffset(0, if (moving) off.roundToInt() else 0) }
                    .background(if (moving) Color(0xFF3A3A3C) else Color.Transparent),
                end = {
                    IconButton({ model.removeUpNext(i) }) { Icon(Icons.Rounded.Close, "Remove from the queue", Modifier.size(20.dp), tint = Dim) }
                    Icon(
                        Icons.Rounded.DragHandle, "Move", tint = Dim,
                        // The rows stay where they are and the songs change places, so this one
                        // has the finger from start to end.
                        modifier = Modifier.padding(end = 12.dp).size(32.dp).pointerInput(i) {
                            detectDragGestures(
                                onDragStart = {
                                    held = i
                                    off = 0f
                                },
                                onDragEnd = { held = null },
                                onDragCancel = { held = null },
                            ) { change, by ->
                                change.consume()
                                off += by.y
                                val at = held ?: return@detectDragGestures
                                val to = at + if (off > row / 2) 1 else if (off < -row / 2) -1 else 0
                                if (to != at && to in (model.index ?: 0) + 1..model.queue.lastIndex) {
                                    model.moveUpNext(at, to)
                                    off -= (to - at) * row
                                    held = to
                                }
                            }
                        },
                    )
                },
            ) { model.jump(i) }
        }
    }
}

@Composable
private fun EffectsSheet(close: () -> Unit) {
    val player = LocalModel.current.player
    Sheet(close) {
        TopBar("Slowed and reverb", close, close = true)
        Column(Modifier.padding(horizontal = 20.dp).padding(bottom = 24.dp), Arrangement.spacedBy(8.dp)) {
            fun set(speed: Float, reverb: Float) {
                player.speed = speed
                player.reverb = reverb
            }
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text("Slowed + reverb", Modifier.weight(1f), fontWeight = FontWeight.SemiBold)
                Switch(player.speed < 1 && player.reverb > 0, { if (it) set(0.85f, 30f) else set(1f, 0f) })
            }
            Text("Speed ${(player.speed * 100).roundToInt()}%")
            Slider(player.speed, { player.speed = (it * 100).roundToInt() / 100f }, valueRange = 0.5f..1.5f)
            Text("Reverb ${player.reverb.roundToInt()}%")
            Slider(player.reverb, { player.reverb = it.roundToInt().toFloat() }, valueRange = 0f..100f)
            TextButton({ set(1f, 0f) }) { Text("Back to normal") }
            Small("The pitch goes with the speed, like a record. It stays on for every song until you turn it off.")
        }
    }
}

/**
 * The song's lyrics in the player, in place of the cover. Timed ones follow the song: the line
 * sung stands out and stays in view, and a tap on a line plays from there.
 */
@Composable
private fun LyricsView(song: Song, modifier: Modifier) {
    val model = LocalModel.current
    val store = model.store
    var lyrics by remember(song.id) { mutableStateOf(store.lyricsKept(song.id)) }
    var looked by remember(song.id) { mutableStateOf(lyrics != null) }
    LaunchedEffect(song.id) {
        if (lyrics == null) {
            model.source?.let { from -> attempt { from.lyrics(song) } }?.let {
                lyrics = it
                if (it.lines.isNotEmpty()) store.keepLyrics(it, song.id)
            }
        }
        looked = true
    }
    val words = lyrics
    Box(modifier, contentAlignment = Alignment.Center) {
        when {
            words != null && words.lines.any { it.text.isNotEmpty() } -> Lines(words)
            !looked -> Spinner()
            else -> Empty(
                Icons.Rounded.Lyrics, "No lyrics",
                if (model.online) "None of the lyrics sources has this song." else "Lyrics come from your computer: play this song once while it's reachable, or download it.",
            )
        }
    }
}

@Composable
private fun Lines(lyrics: Lyrics) {
    val model = LocalModel.current
    tick(250)
    val now = lyrics.lineAt(model.position)
    BoxWithConstraints(
        Modifier.fillMaxSize().graphicsLayer(compositingStrategy = CompositingStrategy.Offscreen).drawWithContent {
            drawContent()
            drawRect(
                Brush.verticalGradient(0f to Color.Transparent, 0.08f to Color.Black, 0.92f to Color.Black, 1f to Color.Transparent),
                blendMode = BlendMode.DstIn,
            )
        },
    ) {
        val middle = maxHeight * 0.4f
        val list = rememberLazyListState(now ?: 0)
        LaunchedEffect(now) { if (now != null) list.animateScrollToItem(now) }
        LazyColumn(
            Modifier.fillMaxSize(), list,
            // The line sung, scrolled to the top, is a little above the middle.
            contentPadding = if (lyrics.synced) PaddingValues(top = middle, bottom = maxHeight - middle) else PaddingValues(vertical = 40.dp),
            verticalArrangement = Arrangement.spacedBy(18.dp),
        ) {
            itemsIndexed(lyrics.lines) { i, line ->
                val alpha by animateFloatAsState(if (!lyrics.synced || i == now) 1f else if (now != null && i < now) 0.45f else 0.3f)
                Text(
                    if (line.gap || line.text.isEmpty()) "♪" else line.text,
                    Modifier.fillMaxWidth().alpha(alpha).then(if (lyrics.synced) Modifier.clickable { model.seek(line.t / 1000.0) } else Modifier),
                    fontSize = 23.sp, lineHeight = 29.sp, fontWeight = FontWeight.Bold,
                )
            }
            lyrics.source?.let { item { Small("Lyrics from $it") } }
        }
    }
}
