# reiners-music on iPhone

A companion app for your own iPhone, linked to reiners-music on your computer over Wi-Fi. It isn't on the App Store: you build it and install it yourself.

- **Control the computer:** play, pause, skip, seek, and its queue.
- **Move the music** between the computer and the iPhone, from where it is.
- **Play on the iPhone:** your library and search, with songs fetched through the computer. They go on with the screen locked.
- **Downloads** play without the computer.
- **Slowed + reverb**, on the iPhone itself.

The computer does all of the talking to YouTube Music, so anything not on the phone yet needs the computer on, with reiners-music open, on the same Wi-Fi.

## Install it from Windows

You do these once. They need your own Apple account and your iPhone, with a cable.

1. Install Ubuntu in WSL, then restart if it asks:

   ```powershell
   wsl --install -d Ubuntu-24.04
   ```

2. In a browser, sign in at <https://developer.apple.com/download/all/?q=Xcode> and download the Xcode version that [xtool's guide](https://github.com/xtool-org/xtool/blob/main/Documentation/xtool.docc/Installation-Linux.md) names. It's a big file, and unpacking it takes a lot more room.

3. Follow that guide in Ubuntu: Swift, `usbmuxd`, USB passthrough for the iPhone, xtool, then `xtool setup`. With a free Apple account, pick **Password**. That uses Apple's private sign-in, so xtool suggests an Apple account you don't use for anything else.

4. On the iPhone, turn on **Settings › Privacy & Security › Developer Mode**. It may only show after the first install.

5. Plug in the iPhone and, in Ubuntu, build and install:

   ```sh
   cd /mnt/c/path/to/reiners-music/ios
   xtool dev
   ```

6. If iOS doesn't trust the app, allow it in **Settings › General › VPN & Device Management**.

With a free Apple account the app stops opening after 7 days. Run `xtool dev` again to renew it; installed over the old one, it keeps your downloads.

## Link it

1. In reiners-music on the computer, open **Settings › Connections** and turn on **iPhone link**. If Windows asks, allow reiners-music on the kind of network your Wi-Fi is set to (Private or Public).
2. Scan the code with the iPhone's Camera, open it in the app, and allow access to the local network.

The code is a password: anyone on your Wi-Fi who has it can control playback. **New code** shuts out every phone linked before. The link isn't encrypted, so use it only on a network you trust.

## Work on it

`LinkCore` (the link with the computer) has no Apple frameworks, and tests on Linux. In its folder:

```sh
swift test
```

Set `YTM_PAIR` to the link in the QR code to also test against a running reiners-music. The computer's side is [`src/phone.rs`](../src/phone.rs), which lists the requests.
