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
- **Several computers:** link as many as you like, and pick the one to use in "Play on" or in Settings. Playing on another moves the music there.
- **Move the music** between the computer and the iPhone, from either side ("Play on").
- **Play on the iPhone:** your library and search, with songs fetched through the computer; they go on with the screen locked.
- **Downloads:** songs, albums and playlists, which stay playlists, play with no Wi-Fi and the computer off, with their lyrics. **Resync** fixes broken ones and gets what's missing.
- **Playlists:** make, rename and delete them, add songs and take them out.
- **Synced lyrics**, **slowed + reverb**, a queue.
- **A server** can stand in for the computer when it's off: search, playlists, downloads and lyrics come from it.

## Install it without building it (Windows)

A release with an iPhone app has two more files: `reiners-music-<version>-iphone.ipa`, and
`reiners-music-<version>-iphone-installer-windows.zip`, a folder with everything needed to put it
on an iPhone. Unpack it and open `READ ME FIRST.txt`. It has three things to double-click: set up
(once), check for updates, and install (each week with a free Apple account).

It's made from [installer/](installer). In Debian, as root, then in PowerShell:

```sh
bash ios/installer/build/linux.sh linux.tar.gz
cd ios && xtool dev build -c release --ipa
```

```powershell
ios\installer\build\pack.ps1 <version> ios\xtool\YTMPhone.ipa linux.tar.gz <folder>
```

Attach both files to the release under the names they get: the installer looks for them there. It
only offers an app with a higher release number than the one it has.

## Install it with xtool

[xtool](https://github.com/xtool-org/xtool) builds iPhone apps, signs them with your Apple
account and installs them over a cable, without a Mac. Steps 1 to 6 are done once.

You need a computer with Windows or Linux, your iPhone and its cable, a free Apple account,
and plenty of free disk space: Xcode is a big download, and much bigger while it unpacks.

**On Linux**, skip steps 1 and 2, install `usbmuxd` (`sudo apt install usbmuxd`), and leave out
the `USBMUXD_SOCKET_ADDRESS` line in step 3.

### 1. Windows: the iPhone's drivers

Install **Apple Devices** from the Microsoft Store (or iTunes). It brings the Apple Mobile Device
Service, which xtool reaches the iPhone through.

### 2. Windows: Debian in WSL

Put this in the file `%UserProfile%\.wslconfig` (make it if it isn't there), so that Debian can
reach that service:

```ini
[wsl2]
networkingMode=mirrored
```

Then, in PowerShell:

```powershell
wsl --install -d Debian
wsl --shutdown
```

Open **Debian** from the Start menu. The commands from here on go in its window.

### 3. Tools

```sh
sudo apt update
sudo apt install git curl zip unzip
echo 'export USBMUXD_SOCKET_ADDRESS=127.0.0.1:27015' | sudo tee /etc/profile.d/usbmuxd.sh
```

The last line tells xtool to find the iPhone through Windows, so there's no need for `usbipd`.
Close Debian and open it again for it to count.

Then install **Swift** from [swift.org](https://www.swift.org/install/linux/), in the version
[xtool's guide](https://github.com/xtool-org/xtool/blob/main/Documentation/xtool.docc/Installation-Linux.md)
names. `swift --version` shows it when it's ready.

### 4. xtool

```sh
curl -fL "https://github.com/xtool-org/xtool/releases/latest/download/xtool-$(uname -m).AppImage" -o xtool
chmod +x xtool
./xtool --appimage-extract
sudo mv squashfs-root /opt/xtool
sudo ln -s /opt/xtool/AppRun /usr/local/bin/xtool
rm xtool
xtool --version
```

Unpacked like this, it works in WSL without FUSE.

### 5. Xcode's SDK and your Apple account

1. In your browser, sign in at <https://developer.apple.com/download/all/?q=Xcode> and download the
   Xcode `.xip` in the version xtool's guide names. Don't open it.
2. In Debian:

   ```sh
   xtool setup
   ```

3. Pick **Password** (the other choice needs a paid developer account) and sign in. xtool suggests
   an Apple account you don't use for anything else.
4. When it asks for the path to `Xcode.xip`, give it. Your Windows Downloads folder is
   `/mnt/c/Users/<your name>/Downloads/`. This step takes a while.

`swift sdk list` shows `darwin` when it's ready, and the `.xip` can go.

### 6. The app's code

```sh
git clone https://github.com/youssef1timoumi/reiners-music.git ~/reiners-music
```

### 7. Install it on the iPhone

1. Plug in the iPhone, unlock it, and tap **Trust**.
2. Check that it's seen. It's listed with `[usb]`:

   ```sh
   xtool devices
   ```

3. Build and install:

   ```sh
   cd ~/reiners-music/ios
   xtool dev run -c release --usb
   ```

4. On the iPhone, turn on **Settings › Privacy & Security › Developer Mode**. It may show up only
   after the first install. The iPhone restarts.
5. If it says the developer isn't trusted: **Settings › General › VPN & Device Management**, tap your
   account, then **Trust**.

### Every 7 days, and for updates

With a free Apple account the app stops opening after **7 days**. Plug the iPhone in and install it
again over the old one. Don't delete the app first: your downloads stay.

```sh
cd ~/reiners-music && git pull
cd ios && xtool dev run -c release --usb
```

### If it doesn't work

| What you see | What to do |
| --- | --- |
| `xtool devices` lists nothing, or it stops after `Build complete!` | The iPhone isn't reached: unlock it, plug it in again, tap **Trust**, and open Apple Devices once. On Windows, check steps 2 and 3, then run `wsl --shutdown` and open Debian again. |
| `DeveloperAPIXcodeAuthMiddleware`, `get_headers failed: HTTP 502` | An outside server xtool needs for signing in to Apple is down. Nothing is wrong on your side: try again later. |
| The app closes or won't open after a week | The 7 days are over: install it again, as above. |
| `AppImage` or FUSE errors | Unpack xtool as in step 4. |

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
