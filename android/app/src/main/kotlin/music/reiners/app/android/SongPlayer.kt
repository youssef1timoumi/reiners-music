package music.reiners.app.android

import android.content.Context
import android.media.audiofx.PresetReverb
import android.net.Uri
import androidx.annotation.OptIn
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.media3.common.AudioAttributes
import androidx.media3.common.AuxEffectInfo
import androidx.media3.common.C
import androidx.media3.common.ForwardingSimpleBasePlayer
import androidx.media3.common.MediaItem
import androidx.media3.common.MediaMetadata
import androidx.media3.common.PlaybackException
import androidx.media3.common.PlaybackParameters
import androidx.media3.common.SimpleBasePlayer
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.BaseDataSource
import androidx.media3.datasource.DataSource
import androidx.media3.datasource.DataSpec
import androidx.media3.datasource.FileDataSource
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.source.ProgressiveMediaSource
import androidx.media3.exoplayer.upstream.DefaultLoadErrorHandlingPolicy
import androidx.media3.exoplayer.upstream.LoadErrorHandlingPolicy
import com.google.common.util.concurrent.Futures
import com.google.common.util.concurrent.ListenableFuture
import kotlinx.coroutines.runBlocking
import music.reiners.app.model.Platform
import music.reiners.app.model.Player
import music.reiners.link.LinkError
import music.reiners.link.Song
import java.io.File
import java.io.IOException
import java.io.InterruptedIOException
import androidx.media3.common.Player as Media

/** Plays a song's file, fetched as it opens: until it's here, the player is buffering. */
@OptIn(UnstableApi::class)
class SongPlayer(context: Context, private val platform: Platform, private val fetch: suspend (Song) -> File, private val cover: (String) -> File?) : Player {
    private val exo = ExoPlayer.Builder(context)
        .setAudioAttributes(AudioAttributes.Builder().setUsage(C.USAGE_MEDIA).setContentType(C.AUDIO_CONTENT_TYPE_MUSIC).build(), true)
        // Headphones unplugged: it stops, rather than play out loud.
        .setHandleAudioBecomingNoisy(true)
        .setWakeMode(C.WAKE_MODE_NETWORK)
        .build()

    private var songNow: Song? = null
    override var playing by mutableStateOf(false)
        private set
    override var loading by mutableStateOf(false)
        private set
    override var isLoaded by mutableStateOf(false)
        private set
    override val duration: Double get() = exo.duration.takeIf { isLoaded && it != C.TIME_UNSET }?.div(1000.0) ?: 0.0
    override val position: Double get() = if (isLoaded) exo.currentPosition / 1000.0 else 0.0

    private var speedNow by mutableFloatStateOf(platform.setting("speed")?.toFloatOrNull() ?: 1f)
    override var speed: Float
        get() = speedNow
        set(to) {
            speedNow = to.coerceIn(0.5f, 1.5f)
            platform.saveSetting("speed", "$speedNow")
            exo.playbackParameters = PlaybackParameters(speedNow, speedNow)
        }

    private var reverbNow by mutableFloatStateOf(platform.setting("reverb")?.toFloatOrNull() ?: 0f)
    override var reverb: Float
        get() = reverbNow
        set(to) {
            reverbNow = to.coerceIn(0f, 100f)
            platform.saveSetting("reverb", "$reverbNow")
            wet()
        }
    private var hall: PresetReverb? = null

    override var onFinished: () -> Unit = {}
    override var onFailed: (String) -> Unit = {}

    /** What the lock screen's and the headphones' buttons do. */
    var onNext: () -> Unit = {}
    var onPrevious: () -> Unit = {}

    init {
        exo.playbackParameters = PlaybackParameters(speedNow, speedNow)
        if (reverbNow > 0) wet()
        exo.addListener(object : Media.Listener {
            override fun onEvents(player: Media, events: Media.Events) = told()

            override fun onPlaybackStateChanged(state: Int) {
                if (state == Media.STATE_ENDED) {
                    told()
                    onFinished()
                }
            }

            override fun onPlayerError(e: PlaybackException) {
                val why = generateSequence<Throwable>(e) { it.cause }.filterIsInstance<LinkError>().firstOrNull()?.message
                onFailed(why ?: "${songNow?.title ?: "This song"} won't play.")
            }
        })
    }

    private fun told() {
        playing = exo.isPlaying
        isLoaded = exo.mediaItemCount > 0 && exo.playbackState != Media.STATE_IDLE
        loading = exo.playWhenReady && exo.playbackState == Media.STATE_BUFFERING
    }

    /** The reverb is the system's, which the song is sent to as well as to the speaker. */
    private fun wet() {
        runCatching {
            val room = hall ?: PresetReverb(0, 0).also {
                it.preset = PresetReverb.PRESET_LARGEHALL
                it.setEnabled(true)
                hall = it
            }
            exo.setAuxEffectInfo(AuxEffectInfo(if (reverbNow > 0) room.id else AuxEffectInfo.NO_AUX_EFFECT_ID, reverbNow / 100))
        }
    }

    override fun play(song: Song, at: Double) {
        songNow = song
        val about = MediaMetadata.Builder().setTitle(song.title).setArtist(song.artist).setAlbumTitle(song.album)
        val kept = cover(song.id)
        if (kept != null) about.setArtworkData(kept.readBytes(), MediaMetadata.PICTURE_TYPE_FRONT_COVER) else song.cover?.let { about.setArtworkUri(Uri.parse(it)) }
        val item = MediaItem.Builder().setMediaId(song.id).setUri(Uri.fromParts("song", song.id, null)).setMediaMetadata(about.build()).build()
        val source = ProgressiveMediaSource.Factory(DataSource.Factory { SongSource(song, fetch) }).setLoadErrorHandlingPolicy(once).createMediaSource(item)
        exo.setMediaSource(source, (at * 1000).toLong().coerceAtLeast(0))
        exo.prepare()
        exo.play()
        told()
    }

    override fun pause() = exo.pause()

    override fun resume() {
        if (exo.playbackState == Media.STATE_IDLE) exo.prepare()
        exo.play()
    }

    override fun seek(seconds: Double) = exo.seekTo((seconds.coerceAtLeast(0.0) * 1000).toLong())

    override fun stop() {
        exo.stop()
        exo.clearMediaItems()
        told()
    }

    /** The player as the system sees it: one song, with the queue's buttons. */
    val shown: Media = object : ForwardingSimpleBasePlayer(exo) {
        override fun getState(): SimpleBasePlayer.State {
            val state = super.getState()
            val can = state.availableCommands.buildUpon()
                .addAll(Media.COMMAND_SEEK_TO_NEXT, Media.COMMAND_SEEK_TO_PREVIOUS, Media.COMMAND_SEEK_TO_NEXT_MEDIA_ITEM, Media.COMMAND_SEEK_TO_PREVIOUS_MEDIA_ITEM)
                // Nothing else puts songs in it.
                .removeAll(Media.COMMAND_SET_MEDIA_ITEM, Media.COMMAND_CHANGE_MEDIA_ITEMS, Media.COMMAND_SET_REPEAT_MODE, Media.COMMAND_SET_SHUFFLE_MODE)
                .build()
            return state.buildUpon().setAvailableCommands(can).build()
        }

        override fun handleSeek(mediaItemIndex: Int, positionMs: Long, seekCommand: Int): ListenableFuture<*> {
            when (seekCommand) {
                Media.COMMAND_SEEK_TO_NEXT, Media.COMMAND_SEEK_TO_NEXT_MEDIA_ITEM -> onNext()
                Media.COMMAND_SEEK_TO_PREVIOUS, Media.COMMAND_SEEK_TO_PREVIOUS_MEDIA_ITEM -> onPrevious()
                else -> return super.handleSeek(mediaItemIndex, positionMs, seekCommand)
            }
            return Futures.immediateVoidFuture()
        }
    }

    private companion object {
        /** A song that didn't come is said at once: Play tries it again. */
        val once = object : DefaultLoadErrorHandlingPolicy() {
            override fun getRetryDelayMsFor(info: LoadErrorHandlingPolicy.LoadErrorInfo): Long = C.TIME_UNSET
        }
    }
}

@OptIn(UnstableApi::class)
private class SongSource(private val song: Song, private val fetch: suspend (Song) -> File) : BaseDataSource(false) {
    private val file = FileDataSource()
    private var opened: Uri? = null

    /** On the player's loading thread, which waits for the song to come. */
    override fun open(spec: DataSpec): Long {
        transferInitializing(spec)
        val from = try {
            runBlocking { fetch(song) }
        } catch (_: InterruptedException) {
            throw InterruptedIOException()
        } catch (e: IOException) {
            throw e
        } catch (e: Exception) {
            throw IOException(e)
        }
        val length = file.open(spec.buildUpon().setUri(Uri.fromFile(from)).build())
        opened = spec.uri
        transferStarted(spec)
        return length
    }

    override fun read(buffer: ByteArray, offset: Int, length: Int): Int = file.read(buffer, offset, length).also { if (it > 0) bytesTransferred(it) }

    override fun getUri(): Uri? = opened

    override fun close() {
        file.close()
        if (opened != null) {
            opened = null
            transferEnded()
        }
    }
}
