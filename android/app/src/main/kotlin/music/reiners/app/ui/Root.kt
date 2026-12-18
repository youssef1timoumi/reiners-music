package music.reiners.app.ui

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutVertically
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Devices
import androidx.compose.material.icons.rounded.DownloadForOffline
import androidx.compose.material.icons.rounded.LibraryMusic
import androidx.compose.material.icons.rounded.Search
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Icon
import androidx.compose.material3.NavigationBar
import androidx.compose.material3.NavigationBarItem
import androidx.compose.material3.NavigationBarItemDefaults
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveableStateHolder
import androidx.compose.runtime.setValue
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.delay
import music.reiners.app.model.AppModel
import music.reiners.link.ListCard

enum class Tab(val title: String, val icon: ImageVector) {
    Library("Library", Icons.Rounded.LibraryMusic),
    Search("Search", Icons.Rounded.Search),
    Downloads("Downloads", Icons.Rounded.DownloadForOffline),
    Devices("Devices", Icons.Rounded.Devices),
}

/** A screen opened from a tab's own. */
sealed interface Page {
    val key: String

    /** A playlist or album; `onPC`, as downloaded on the computer. */
    data class Songs(val card: ListCard, val onPC: Boolean = false) : Page {
        override val key get() = (if (onPC) "pc-" else "") + card.key
    }

    /** Every song downloaded on the computer. */
    data object PCDownloads : Page {
        override val key = "pc-downloads"
    }

    data object Downloads : Page {
        override val key = "downloads"
    }
}

class Nav {
    var tab by mutableStateOf(Tab.Library)
    private val pages = Tab.entries.associateWith { mutableStateListOf<Page>() }
    val page: Page? get() = pages.getValue(tab).lastOrNull()
    val depth: Int get() = pages.getValue(tab).size

    fun open(page: Page) {
        pages.getValue(tab) += page
    }

    fun back() {
        pages.getValue(tab).removeLastOrNull()
    }

    /** Tapped again, a tab goes back to its own screen. */
    fun pick(to: Tab) {
        if (tab == to) pages.getValue(to).clear() else tab = to
    }

    private fun <T> MutableList<T>.removeLastOrNull(): T? = if (isEmpty()) null else removeAt(lastIndex)
}

val LocalNav = staticCompositionLocalOf<Nav> { error("no nav") }

@Composable
fun App(model: AppModel, host: Host, nav: Nav = remember { Nav() }) {
    AppTheme {
        CompositionLocalProvider(LocalModel provides model, LocalHost provides host, LocalNav provides nav) {
            Surface(Modifier.fillMaxSize(), color = Color.Black) { Screens() }
        }
    }
}

@Composable
private fun Screens() {
    val model = LocalModel.current
    val host = LocalHost.current
    val nav = LocalNav.current
    var showPlayer by remember { mutableStateOf(false) }
    val kept = rememberSaveableStateHolder()

    host.Back(nav.depth > 0 || nav.tab != Tab.Library) { if (nav.depth > 0) nav.back() else nav.tab = Tab.Library }
    Box(Modifier.fillMaxSize()) {
        Column(Modifier.fillMaxSize().statusBarsPadding()) {
            Box(Modifier.weight(1f)) {
                val page = nav.page
                kept.SaveableStateProvider("${nav.tab}/${nav.depth}/${page?.key}") {
                    when (page) {
                        is Page.Songs, Page.PCDownloads -> SongsScreen(page)
                        Page.Downloads -> DownloadsScreen(back = nav::back)
                        null -> when (nav.tab) {
                            Tab.Library -> LibraryScreen()
                            Tab.Search -> SearchScreen()
                            Tab.Downloads -> DownloadsScreen()
                            Tab.Devices -> DevicesScreen()
                        }
                    }
                }
            }
            if (model.current != null) MiniPlayer { showPlayer = true }
            NavigationBar(containerColor = Color(0xFF0C0C0E)) {
                for (tab in Tab.entries) {
                    NavigationBarItem(
                        nav.tab == tab, { nav.pick(tab) }, { Icon(tab.icon, null) }, label = { Text(tab.title) },
                        colors = NavigationBarItemDefaults.colors(selectedTextColor = Accent, indicatorColor = Accent.copy(alpha = 0.18f)),
                    )
                }
            }
        }
        AnimatedVisibility(showPlayer, enter = slideInVertically { it }, exit = slideOutVertically { it }) {
            host.Back(true) { showPlayer = false }
            PlayerScreen { showPlayer = false }
        }
        AnimatedVisibility(
            model.added != null, Modifier.align(Alignment.TopCenter).statusBarsPadding().padding(8.dp),
            enter = slideInVertically { -it } + fadeIn(), exit = slideOutVertically { -it } + fadeOut(),
        ) {
            // The last one said, while it slides away.
            val text = remember { arrayOf("") }
            model.added?.let { text[0] = it }
            Said(text[0])
        }
    }
    LaunchedEffect(model.added) {
        if (model.added != null) {
            delay(2000)
            model.added = null
        }
    }

    model.adding?.let { AddToPlaylist(it) { model.adding = null } }
    model.offered?.let { link ->
        val at = link.hosts.firstOrNull().orEmpty()
        Confirm(
            if (link.server) "Link with this server?" else "Link with this computer?",
            if (link.server) {
                "Only link if someone you trust gave you this code for their Reiner's Music server ($at)."
            } else {
                "Only link if you just scanned this code from Reiner's Music on your own computer ($at)."
            },
            "Link", { model.offered = null },
        ) { model.accept(link) }
    }
    // Last, so it's in front of whatever else is open.
    model.error?.let { text ->
        AlertDialog(
            { model.error = null },
            confirmButton = { TextButton({ model.error = null }) { Text("OK") } },
            title = { Text("Something went wrong") },
            text = { Text(text) },
        )
    }
}
