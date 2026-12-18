# Reiner's Music on iPhone

A companion app for your own iPhone, linked to Reiner's Music on your computer, or to a
[server of your own](../deploy/README.md).

## How it works

Reiner's Music on your computer is signed in to YouTube Music; the iPhone app isn't. It asks your
computer for your library, search and songs over your Wi-Fi, and plays them itself. What you
download is kept on the iPhone and needs no computer.

It isn't on the App Store, and there's no file to download: Apple lets an iPhone open only apps
signed for it, so you build this one and sign it with your own free Apple account, below.

- **Control the computer:** play, pause, skip, seek, its queue, and which speaker it plays on.
- **Move the music** between the computer and the iPhone, from either side ("Play on").
- **Play on the iPhone:** your library and search, with songs fetched through the computer; they go on with the screen locked.
- **Downloads:** songs, albums and playlists, which stay playlists, play with no Wi-Fi and the computer off, with their lyrics. **Resync** fixes broken ones and gets what's missing.
- **Playlists:** make, rename and delete them, add songs and take them out.
- **Synced lyrics**, **slowed + reverb**, a queue.
- **A server** can stand in for the computer when it's off: search, playlists, downloads and lyrics come from it.

## Install it from Windows

You do these once. They need a free Apple account and your iPhone, with a cable.

1. **iPhone drivers:** install Apple Devices from the Microsoft Store (or iTunes, or 3uTools): it brings the Apple Mobile Device Service xtool talks to.

2. **Debian in WSL**, with mirrored networking so it reaches that service. In `%UserProfile%\.wslconfig`:

   ```ini
   [wsl2]
   networkingMode=mirrored
   ```

   then, in PowerShell:

   ```powershell
   wsl --install -d Debian
   wsl --shutdown
   ```

3. **Xcode's SDK:** sign in at <https://developer.apple.com/download/all/?q=Xcode> and download the
   Xcode `.xip` that [xtool's Linux guide](https://github.com/xtool-org/xtool/blob/main/Documentation/xtool.docc/Installation-Linux.md)
   names. It takes about 3.5 GB once unpacked, and much more while it unpacks.

4. **Swift and xtool** in Debian, as that guide says, plus `zip` and `unzip` (`sudo apt install zip unzip`).
   Then `xtool setup`, pointing it at the `.xip`. With a free Apple account, sign in with
   **Password**: xtool suggests an account you don't use for anything else.

5. On the iPhone: **Settings › Privacy & Security › Developer Mode** on. It may show only after the first install.

6. Plug in the iPhone, unlock it, trust the computer, then in Debian:

   ```sh
   cd /mnt/c/path/to/reiners-music/ios
   xtool dev run --usb
   ```

7. If iOS doesn't trust the app: **Settings › General › VPN & Device Management**, and trust your account.

With a free Apple account the app stops opening after **7 days**: run step 6 again to renew it.
Installed over the old one, it keeps your downloads.

## Link it

**To your computer:** in Reiner's Music, **Settings › Connections › Phone link** on. If Windows
asks, allow it on your Wi-Fi's kind of network. Scan the code with the iPhone's Camera, open it in
the app, and allow the local network.

**To a server:** scan the code its owner made for you (`add-key`), with Tailscale on.

A code is a password: anyone who has it and can reach the computer can use it. **New code**
shuts out every phone linked before. The link isn't encrypted on its own: use it at home, or
from anywhere through [Tailscale](https://tailscale.com), which encrypts it.

## Work on it

`LinkCore` (the link with the computer) has no Apple frameworks and tests on Linux. In its folder:

```sh
swift test
```

Set `YTM_PAIR` to the link in a QR code to test against a running Reiner's Music too. The
computer's side is [`src/phone.rs`](../src/phone.rs), which lists the requests, and the
server's is [`src/serve.rs`](../src/serve.rs).
