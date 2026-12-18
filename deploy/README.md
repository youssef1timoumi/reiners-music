# Run your own Reiner's Music server

`reiners-music --serve` is Reiner's Music with no window: it answers the iPhone app's
search, albums, playlists, song downloads and lyrics, so phones linked to it can do all
that with your computer off. It plays nothing itself, and it has no YouTube account:
everyone's library stays on their own computer.

It's meant for you and a few people you trust, each with a key of their own.

## Safety first

- It speaks plain HTTP and answers **private and Tailscale addresses only**. Put it on a
  [Tailscale](https://tailscale.com) network: never forward or open its port to the internet.
- Keys are 256-bit and kept **hashed** on the server: one is shown once, when you make it.
  Revoking a key takes effect at once, with the server running.
- The container runs as an unprivileged user, read-only, with no capabilities, and limits on memory and processes.

## Set it up (Linux server with Docker)

1. Build the Linux binary and the image (on any Linux machine, or in Docker):

   ```sh
   cargo build --release --locked
   cp target/release/reiners-music deploy/
   docker build -t reiners-music-server deploy/
   ```

   To build on one machine and run on another: `docker save reiners-music-server | gzip | ssh your-server 'gunzip | docker load'`.

2. On the server, in a folder with `compose.yml`, `.env.example` and `tailscale-on.sh`:

   ```sh
   cp .env.example .env && chmod 600 .env
   docker compose up -d            # listens on 127.0.0.1 only for now
   ```

3. Install Tailscale on the server and sign in (`curl -fsSL https://tailscale.com/install.sh | sh`,
   then `tailscale up`), then:

   ```sh
   sh tailscale-on.sh              # listens on the Tailscale address
   ```

4. Give someone a key: it prints their pairing link and a QR code.

   ```sh
   docker compose run --rm reiners-music add-key alice
   docker compose run --rm reiners-music list-keys
   docker compose run --rm reiners-music revoke-key alice
   ```

5. On their iPhone: Tailscale installed and signed in to your network (share the machine
   with them from the Tailscale admin page), then scan the QR code with the Camera.

## Behind HTTPS (no Tailscale)

Keep `REINERS_LISTEN=127.0.0.1:26541` and let nginx give it an HTTPS address, with a rate limit:

```nginx
# /etc/nginx/conf.d/reiners-music-limits.conf
limit_req_zone $binary_remote_addr zone=reinersmusic:10m rate=10r/s;

# in the site's server { } block
location /music/ {
    limit_req zone=reinersmusic burst=40 nodelay;
    limit_req_status 429;
    client_max_body_size 1m;
    proxy_pass http://127.0.0.1:26541/;
    proxy_http_version 1.1;
    proxy_set_header Host $host;
    proxy_set_header X-Real-IP $remote_addr;
    proxy_buffering off;
    proxy_read_timeout 300s;
}
```

Set `REINERS_PUBLIC_URL=https://example.com/music`: the codes `add-key` prints then point there.

## Google accounts

With these set, people sign in with Google in the computer and iPhone apps instead of
scanning a code, and every device of one Google account shows the others in Play on.
The server keeps the accounts and their devices (`accounts.json`), never songs.

1. In [Google Cloud Console](https://console.cloud.google.com/), make a project, then
   **APIs & Services › OAuth consent screen**: External, app name "Reiner's Music", scopes
   `openid`, `email`, `profile`. While it's in Testing, add each person's Gmail as a test user.
2. **Credentials › Create credentials › OAuth client ID**, twice:
   - **Desktop app**: put its client ID and secret in `REINERS_GOOGLE_DESKTOP_CLIENT_ID` and
     `REINERS_GOOGLE_DESKTOP_SECRET`. The secret stays on the server: the apps never get it.
   - **iOS**, bundle ID `com.youssef1timoumi.reinersmusic`: its client ID in
     `REINERS_GOOGLE_IOS_CLIENT_ID`.
3. `REINERS_ALLOWED_EMAILS`: the Gmail addresses let in, comma-separated. Anyone else is turned
   away, even with a genuine Google sign-in.
4. `docker compose up -d --force-recreate`. `reiners-music --serve list-accounts` shows who's in.

## When YouTube asks the server if it's a bot

Signed out, YouTube often stops songs at a server's address with "Sign in to confirm
you're not a bot" (search, playlists and lyrics still work). A **spare** Google account's
sign-in gets past it. Don't use your own account: YouTube may flag the one a server uses.

1. On your computer, run Reiner's Music in a profile of its own, so your usual sign-in
   stays as it is (close the app first). In PowerShell:

   ```powershell
   $env:YTM_DATA_DIR = "$env:USERPROFILE\reiners-music-spare"; & "path\to\reiners-music.exe"
   ```

   Sign in there with the spare account, check a song plays, and close the app.

2. Move the sign-in to the server. It's moved, not copied: the computer's profile forgets it,
   because one sign-in used in two places is what Google signs out as stolen.

   ```powershell
   $env:YTM_DATA_DIR = "$env:USERPROFILE\reiners-music-spare"
   & "path\to\reiners-music.exe" --serve export-session | ssh your-server "cd /opt/reiners-music && docker compose run --rm -T reiners-music import-session && docker compose restart"
   ```

Don't open that profile again afterwards. To undo, run `docker compose down`, remove the
`data` volume's `google_session*.secret` file, and start it again.

## Updating

Build the new binary and image as in step 1, then `docker compose up -d --force-recreate`.
The keys and everything else live in the `data` volume and stay.

## Logs

`docker compose logs -f`. Who used which key is logged at debug level only
(`RUST_LOG=reiners_music=debug` in `.env`).
