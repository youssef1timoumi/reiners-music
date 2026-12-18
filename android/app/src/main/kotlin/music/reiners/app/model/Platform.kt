package music.reiners.app.model

import music.reiners.link.Song
import java.io.File

/** What the app needs of the phone. Its model and screens know nothing else of Android. */
interface Platform {
    /** Kept until the app is removed. */
    val files: File

    /** The system may empty it. */
    val cache: File

    /** The phone's name, as the computer lists it. */
    val deviceName: String

    /** Kept encrypted: keys to a computer or a server. */
    fun secret(name: String): String?
    fun saveSecret(name: String, value: String?)

    fun setting(name: String): String?
    fun saveSetting(name: String, value: String?)

    /** Whether a file opens as audio. Slow: not for the main thread. */
    fun plays(file: File): Boolean
}

/**
 * Plays one song at a time on the phone. Its state is Compose state, its methods are for the
 * main thread. It fetches the song itself while it loads, so that the system sees music
 * playing and lets the app go on in the background.
 */
interface Player {
    val playing: Boolean

    /** A song that should play is on its way. */
    val loading: Boolean
    val isLoaded: Boolean

    /** Seconds; 0 until known. */
    val duration: Double
    val position: Double

    /** 1 is the song's own speed; the pitch goes with it. */
    var speed: Float

    /** 0 to 100. */
    var reverb: Float

    var onFinished: () -> Unit
    var onFailed: (String) -> Unit

    fun play(song: Song, at: Double = 0.0)
    fun pause()
    fun resume()
    fun seek(seconds: Double)
    fun stop()
}
