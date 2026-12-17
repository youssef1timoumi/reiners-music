# Reiner's Music as a server for phones (`reiners-music --serve`), from a Linux build of it:
#   cargo build --release --locked && cp target/release/reiners-music deploy/
#   docker build -t reiners-music-server deploy/
# The same Debian as the build, so the libraries it was linked with are there.
FROM debian:bookworm-slim

# What the binary links (it's the desktop app too: its window libraries load, unused),
# certificates for HTTPS, and nothing else.
RUN apt-get update \
 && apt-get install -y --no-install-recommends ca-certificates libasound2 libgtk-3-0 libwebkit2gtk-4.1-0 \
      libxdo3 libayatana-appindicator3-1 libdbus-1-3 libssl3 \
 && rm -rf /var/lib/apt/lists/* \
 && useradd --system --uid 10001 --home-dir /data --shell /usr/sbin/nologin music \
 && mkdir /data && chown music /data

COPY --chmod=755 reiners-music /usr/local/bin/reiners-music

USER music
ENV YTM_DATA_DIR=/data
VOLUME /data
ENTRYPOINT ["reiners-music", "--serve"]
