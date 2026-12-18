# Reiner's Music on Android

A companion app for your own phone, linked to Reiner's Music on your computer, or to a
[server of your own](../deploy/README.md). It does what the [iPhone app](../ios/README.md) does.

- **Control the computer:** play, pause, skip, seek, its queue, and which speaker it plays on.
- **Move the music** between the computer and the phone, from either side ("Play on").
- **Play on the phone:** your library and search, with songs fetched through the computer. It goes on with the screen locked, with the system's own controls.
- **Downloads:** songs, albums and playlists play with no Wi-Fi and the computer off, with their lyrics.
- **Playlists:** make, rename and delete them, add songs and take them out.
- **Synced lyrics**, **slowed + reverb**, a queue.

## Install it

You need Android 8 or newer.

1. On the phone, download `reiners-music-<version>-android.apk` from the
   [latest release](https://github.com/youssef1timoumi/reiners-music/releases/latest) and open it.
2. Android asks whether to allow apps from your browser: allow it, and install.

It isn't on Google Play, so it doesn't update itself: install a newer APK over it. Your downloads stay.

## Link it

In Reiner's Music on your computer, turn on **Settings › Connections › Phone link**. If Windows
asks, allow it on your Wi-Fi's kind of network. In the app, tap **Scan your computer's code**.

Or sign in with Google in both, if you use a server that offers it: there's no code to scan then.

A code is a password: anyone who has it and can reach the computer can use it. **New code**
shuts out every phone linked before. The link isn't encrypted on its own: use it at home, or
from anywhere through [Tailscale](https://tailscale.com), which encrypts it.

## Work on it

- [`link/`](link) is the link with the computer, in plain Kotlin.
- [`app/…/model`](app/src/main/kotlin/music/reiners/app/model) has the queue, the downloads and where the music plays. It knows nothing of Android but the two interfaces in `Platform.kt`.
- [`app/…/ui`](app/src/main/kotlin/music/reiners/app/ui) has the screens, in Compose.
- [`app/…/android`](app/src/main/kotlin/music/reiners/app/android) has what's Android's: the player, the playback service, the keys' storage, the activity.

With the Android SDK installed:

```sh
./gradlew :link:test :app:testDebugUnitTest :app:assembleRelease
```

[`android.yml`](../.github/workflows/android.yml) does the same on GitHub, then starts the APK in an
emulator and plays music on it ([`smoke/`](smoke)). Its screenshots are attached to the run.

## Sign releases

Android only updates an app with one signed by the same key, so make one and keep it safe:
if it's lost, people have to uninstall the app, and lose their downloads, to get the next version.

```sh
keytool -genkeypair -keystore release.keystore -storetype PKCS12 -alias reiners-music -keyalg RSA -keysize 4096 -validity 20000
```

Add two repository secrets (Settings › Secrets and variables › Actions), which the release workflow signs with:

| Secret | What |
| --- | --- |
| `ANDROID_KEYSTORE_BASE64` | the file, as text: `base64 -w0 release.keystore` |
| `ANDROID_KEYSTORE_PASSWORD` | its password |

Signing in with Google uses the server's iOS client. If yours has another, put its id, turned
around, in `reiners.googleScheme` in [`gradle.properties`](gradle.properties).
