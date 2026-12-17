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

## Updating

Build the new binary and image as in step 1, then `docker compose up -d --force-recreate`.
The keys and everything else live in the `data` volume and stay.

## Logs

`docker compose logs -f`. Who used which key is logged at debug level only
(`RUST_LOG=reiners_music=debug` in `.env`).
