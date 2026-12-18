package music.reiners.app.android

import android.app.Application
import android.app.PendingIntent
import android.content.ComponentName
import android.content.Intent
import android.graphics.Color
import android.net.Uri
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.SystemBarStyle
import androidx.activity.compose.BackHandler
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.browser.customtabs.CustomTabsIntent
import androidx.compose.runtime.Composable
import androidx.media3.session.MediaController
import androidx.media3.session.MediaSession
import androidx.media3.session.MediaSessionService
import androidx.media3.session.SessionToken
import com.google.common.util.concurrent.ListenableFuture
import com.journeyapps.barcodescanner.ScanContract
import com.journeyapps.barcodescanner.ScanOptions
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import music.reiners.app.model.AppModel
import music.reiners.app.ui.App
import music.reiners.app.ui.Host

/** Holds the model, which goes on while music plays with no screen open. */
class MusicApp : Application() {
    lateinit var model: AppModel
        private set
    lateinit var player: SongPlayer
        private set

    override fun onCreate() {
        super.onCreate()
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
        val phone = Phone(this)
        model = AppModel(phone, scope) { fetch -> SongPlayer(this, phone, fetch) { model.store.cover(it) }.also { player = it } }
        player.onNext = { model.next() }
        player.onPrevious = { model.previous() }
        scope.launch { model.follow() }
    }
}

/** Keeps the music playing in the background, with its notification and the lock screen's buttons. */
class PlaybackService : MediaSessionService() {
    private var session: MediaSession? = null

    override fun onCreate() {
        super.onCreate()
        val open = PendingIntent.getActivity(this, 0, Intent(this, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE)
        session = MediaSession.Builder(this, (application as MusicApp).player.shown).setSessionActivity(open).build()
    }

    override fun onGetSession(controllerInfo: MediaSession.ControllerInfo): MediaSession? = session

    override fun onDestroy() {
        session?.release()
        session = null
        super.onDestroy()
    }
}

class MainActivity : ComponentActivity() {
    private val model get() = (application as MusicApp).model

    /** Binds the playback service while the app is open: playing then keeps it going. */
    private var service: ListenableFuture<MediaController>? = null

    private val scanner = registerForActivityResult(ScanContract()) { result -> result.contents?.let { model.scanned(it) } }

    private val host = object : Host {
        @Composable override fun Back(enabled: Boolean, back: () -> Unit) = BackHandler(enabled, back)

        override fun scan() {
            scanner.launch(
                ScanOptions().setDesiredBarcodeFormats(ScanOptions.QR_CODE).setBeepEnabled(false).setOrientationLocked(false)
                    .setPrompt("Settings › Connections › Phone link, in Reiner's Music on your computer"),
            )
        }

        override fun open(url: String) {
            runCatching { CustomTabsIntent.Builder().build().launchUrl(this@MainActivity, Uri.parse(url)) }
                .onFailure { model.error = "Signing in needs a web browser on this phone." }
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        enableEdgeToEdge(SystemBarStyle.dark(Color.TRANSPARENT), SystemBarStyle.dark(Color.TRANSPARENT))
        super.onCreate(savedInstanceState)
        if (savedInstanceState == null) opened(intent)
        setContent { App(model, host) }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        opened(intent)
    }

    /** A computer's code, or Google's answer to a sign-in. Any app can send either: the model checks them. */
    private fun opened(intent: Intent) {
        if (intent.action != Intent.ACTION_VIEW) return
        val link = intent.dataString ?: return
        if (link.startsWith("reinersmusic:")) model.scanned(link) else model.signInAnswered(link)
    }

    override fun onStart() {
        super.onStart()
        model.visible = true
        service = MediaController.Builder(this, SessionToken(this, ComponentName(this, PlaybackService::class.java))).buildAsync()
    }

    override fun onStop() {
        model.visible = false
        service?.let(MediaController::releaseFuture)
        service = null
        super.onStop()
    }
}
