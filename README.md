<div align="center">
  <img src="assets/icon/icon.png" alt="Reiner's Music app icon" width="96">
  <h1>Reiner's Music</h1>
  <p><strong>A fast, native YouTube Music player for your desktop, with iPhone and Android apps that play your music anywhere.</strong></p>
  <p>Written in Rust. No Electron, no hidden browser: it draws everything itself and stays light.</p>

  <p>
    <a href="https://github.com/youssef1timoumi/reiners-music/releases/latest"><img src="https://img.shields.io/github/v/release/youssef1timoumi/reiners-music?style=flat-square&color=d4a443" alt="Latest release"></a>
    <img src="https://img.shields.io/badge/platform-Windows%20%7C%20macOS%20%7C%20Linux%20%7C%20Android%20%7C%20iPhone-333?style=flat-square" alt="Platforms">
    <a href="LICENSE"><img src="https://img.shields.io/badge/license-GPL--3.0-333?style=flat-square" alt="License: GPL-3.0"></a>
  </p>

  <p>
    <a href="https://github.com/youssef1timoumi/reiners-music/releases/latest">Download</a> ·
    <a href="#what-it-does">What it does</a> ·
    <a href="#install">Install</a> ·
    <a href="#your-phone">Your phone</a> ·
    <a href="#your-own-server">Your own server</a> ·
    <a href="#build-it-yourself">Build it yourself</a>
  </p>
</div>

<p align="center">
  <img src="docs/readme/hero.jpg" alt="Reiner's Music: Home with its tiles and mixes, and the player with word-by-word lyrics over the song's colors" width="100%">
</p>

> Reiner's Music is based on [ytm-rs](https://github.com/grapedjuice/ytm-rs) by GrapeJuice, and like it
> is free software under the [GPL-3.0](LICENSE). It is not affiliated with, or endorsed by, ytm-rs,
> YouTube or Google. See [Credits](#credits).

## What it does

**Play**
- Your YouTube Music home, mixes, library, search, charts and new releases, from YouTube Music's own web API.
- Queue, radio, shuffle and smart shuffle, repeat, gapless playback and crossfade, a sleep timer.
- Volume normalization, a 10-band equalizer, speed and pitch, slowed + reverb.
- **Surprise me** on Home shuffles one of your playlists, picked at random.
- Downloads as tagged `.m4a` or `.opus` files with cover art and lyrics, which play offline. Playlists can stay downloaded, picking up songs added later.
- Play on this computer, AirPlay and Chromecast speakers, your phone, or a [Discord voice channel](#play-on-discord).

**Look and sing along**
- Synced, word-by-word lyrics from several sources, with translations and romanization.
- An animated album-art background, 30 themes, light and dark, your own colors and fonts.

<p align="center">
  <img src="docs/readme/themes.jpg" alt="Four of the themes in the player: Spinning Record, Apple Music, Spicy and Material 3" width="100%">
</p>

**Together**
- **Your phone:** the iPhone and Android apps control the computer, play on the phone, keep playlists for offline, and move the music between the two. See [Your phone](#your-phone).
- **Jam:** listen together with friends, in sync (needs a jam server, see [Build it yourself](#build-it-yourself)).
- Bring playlists over from Spotify; Last.fm and ListenBrainz scrobbling; Discord status.

**Desktop**
- System media keys and controls, a tray icon, a mini player, notifications, 21 languages, touch screens, proxies, and updates in the background.

<p align="center">
  <img src="docs/readme/features.jpg" alt="Downloads with the queue open, and Home in light mode" width="100%">
</p>

<p align="center"><sub>The app itself, with a made-up library: the artists, covers and lyrics in these pictures are invented.</sub></p>

## Install

Downloads are on the [latest release](https://github.com/youssef1timoumi/reiners-music/releases/latest).

- **Windows:** run `reiners-music-setup-<version>.exe` (the `-arm64` one only for Windows on ARM). It installs for you alone, without administrator rights. It isn't signed: if SmartScreen stops it, click **More info**, then **Run anyway**.
- **macOS:** the `.dmg` for Apple silicon (`aarch64`) or Intel (`x86_64`). It isn't notarized: the first time, right-click the app and pick **Open**.
- **Linux:** `.deb`, `.rpm`, AppImage, an Arch package, or the `install.sh` tarball.
- **Android:** open `reiners-music-<version>-android.apk` on your phone, and allow your browser to install it. See [Your phone](#your-phone).
- **iPhone:** there's no file to download: you build it and install it with [xtool](https://github.com/xtool-org/xtool), your own free Apple account and a cable. [Step by step](ios/README.md#install-it-with-xtool).

Reiner's Music updates itself from this repository's releases (Settings › About › Updates, where you can also pick nightly builds).

**Coming from ytm-rs?** The first time it starts, Reiner's Music copies your settings, sign-in, downloads list and phone link from ytm-rs, so you don't set anything up again. ytm-rs keeps its own copy: both can stay installed side by side.

Reiner's Music collects nothing about you. [Privacy](PRIVACY.md) lists every service it talks to, and why.

## Your phone

<p align="center">
  <img src="docs/readme/phone.jpg" alt="The phone app: library, a playlist, the player, synced lyrics and downloads" width="100%">
</p>

The phone apps link to Reiner's Music on your computer, which has your YouTube Music account:

1. On the computer: turn on **Settings › Connections › Phone link**. A QR code appears.
2. On Android: tap **Scan your computer's code** in the app. On an iPhone: scan it with the Camera, and open the link in Reiner's Music.

Then, from the phone:
- browse and search your library, and play on the computer or on the phone;
- move what's playing between them, from either side ("Play on");
- download songs, albums and playlists to play with no Wi-Fi and the computer off;
- make, rename and delete playlists, add songs and take them out;
- pick which of the computer's speakers it plays on;
- see synced lyrics, slowed + reverb, and a queue.

Away from home, install [Tailscale](https://tailscale.com) on both and sign in to the same account: the link works the same way, encrypted.

**On Android**, install the APK from the [latest release](https://github.com/youssef1timoumi/reiners-music/releases/latest), and a newer one over it to update. More in [`android/README.md`](android/README.md).

**On an iPhone**, you build the app and install it yourself, as it isn't on the App Store. It takes a computer with Windows or Linux, a cable, a free Apple account and [xtool](https://github.com/xtool-org/xtool); no Mac. With a free account, Apple makes the app stop opening after 7 days: you install it again over the old one, and your downloads stay. [The iPhone guide](ios/README.md#install-it-with-xtool) goes through it step by step.

## Play on Discord

Reiner's AI, a Discord bot, joins your voice channel and plays your music there. Your server needs the bot: add it from [reinersbot.space](https://reinersbot.space).

1. Join a voice channel and type `/music`. Only you see the key it gives you.
2. In Reiner's Music, click **Play on**, then **Voice channel…**, and paste the key.
3. Pick your channel. What you play on the computer now plays there.

- **A whole playlist:** right-click it and pick **Play on Discord**. Your own music stays on your computer, and once the songs are sent you can close the app: the bot plays on.
- **From the chat:** `reiskip`, `reipause` and `reistop` control a playlist.
- **The key** works for 12 hours, in that voice channel, while you're in it. The app forgets it when you close it.
- **For server managers:** `/music access` keeps keys to people with a role named DEV, or gives them to everyone in a voice channel.

It's new, so expect a few bugs: [tell us](https://github.com/youssef1timoumi/reiners-music/issues) about them.

## Your own server

Reiner's Music can also run without a window on a server you own (`reiners-music --serve`), so your phone can search and download with your computer off, and a few people you trust can use it too, each with a key of their own. See [`deploy/README.md`](deploy/README.md).

## Build it yourself

You need Rust (stable) and, on Linux, the packages listed in [`linux/`](linux/).

```sh
cargo build --release
```

Some parts use services you run yourself; give their addresses when you build (all optional):

| Variable | What it turns on |
| --- | --- |
| `REINERS_DISCORD_CLIENT_ID` | Discord status, through your own [Discord application](https://discord.com/developers/applications) (its application ID, never a token) |
| `REINERS_DEFAULT_SERVER` | The server offered for **Sign in with Google**, as `https://example.com/music` |
| `REINERS_DISCORD_OUT` | `1` for [Play on Discord](#play-on-discord), through the bot behind the server above |
| `REINERS_JAM_SERVER` | Jam: the worker in [`server/`](server/README.md), deployed to your Cloudflare account |
| `REINERS_LYRICS_SERVER` | Better Lyrics' sources: the worker in [`lyrics-server/`](lyrics-server/README.md) |
| `YTM_LASTFM_API_KEY`, `YTM_LASTFM_API_SECRET` | Last.fm scrobbling, with your [Last.fm API account](https://www.last.fm/api/account/create) |

For releases, set them as repository variables (secrets for Last.fm) and push a `v<version>` tag: [`release.yml`](.github/workflows/release.yml) builds every platform, with the Android app once its [signing key](android/README.md#sign-releases) is in the secrets. Nightly builds are off until you set the variable `NIGHTLIES` to `1`.

Before a pull request: `cargo clippy --locked --all-targets -- -D warnings` and `cargo test --locked`.

## Staying up to date

YouTube changes often. Reiner's Music follows ytm-rs's fixes: once a day, [`upstream-sync.yml`](.github/workflows/upstream-sync.yml) checks ytm-rs and, when it has something new, opens a pull request here (or an issue when it needs a hand merge). Once it's merged, the next release brings it to everyone.

## Credits

Reiner's Music is a fork of **[ytm-rs](https://github.com/grapedjuice/ytm-rs)**, © GrapeJuice and its contributors, licensed under the GPL-3.0. Most of the desktop app is their work; the iPhone and Android apps, the phone link, the server mode and the branding are Reiner's Music's. Thanks to them, and to:

- [egui](https://github.com/emilk/egui) for the interface; [rodio](https://github.com/RustAudio/rodio) and Symphonia for audio.
- yt-dlp's [EJS](https://github.com/yt-dlp/ejs) solver, run in QuickJS.
- [workers-rs](https://github.com/cloudflare/workers-rs) and Cloudflare Durable Objects for the jam relay.
- [Better Lyrics](https://github.com/better-lyrics): the lyrics sources, the Kawarp background, and the community themes, with credit to each theme's creators.
- [SongRec](https://github.com/marin-m/SongRec) (GPL-3.0), for song recognition.
- Fonts: Inter, DM Sans, Google Sans Flex, Figtree and Instrument Sans (SIL OFL 1.1). Icons: Lucide.

## License

[GPL-3.0](LICENSE). You may use, change and share Reiner's Music, as long as what you share stays under the same license, with its source.
