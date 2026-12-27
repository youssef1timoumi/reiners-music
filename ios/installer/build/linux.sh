#!/bin/bash
# The installer's own small Linux: a clean Debian with xtool in it. Run as root in Debian:
# linux.sh <where to write linux.tar.gz>
set -eo pipefail
OUT=$(realpath "$1")
export DEBIAN_FRONTEND=noninteractive
command -v debootstrap >/dev/null || { apt-get update -qq; apt-get install -y -qq debootstrap >/dev/null; }
R=/var/tmp/reiners-linux; rm -rf $R
debootstrap --variant=minbase --include=ca-certificates,socat,zip,unzip,libstdc++6,zlib1g,curl trixie $R http://deb.debian.org/debian >/var/tmp/debootstrap.log 2>&1
cd /var/tmp; url=https://github.com/xtool-org/xtool/releases/download/1.26.0
curl -fsSL $url/xtool-x86_64.AppImage -o xt.AppImage
want=$(curl -fsSL https://api.github.com/repos/xtool-org/xtool/releases/tags/1.26.0 | tr -d ' \n' | grep -o '"name":"xtool-x86_64.AppImage".*' | grep -o 'sha256:[0-9a-f]*' | head -1)
echo "${want#sha256:}  xt.AppImage" | sha256sum -c -
chmod +x xt.AppImage; rm -rf squashfs-root; ./xt.AppImage --appimage-extract >/dev/null; mv squashfs-root $R/opt/xtool; rm xt.AppImage
curl -fsSL https://raw.githubusercontent.com/xtool-org/xtool/1.26.0/LICENSE.md -o $R/opt/xtool/LICENSE.md
chmod -R a+rX $R/opt/xtool; ln -s /opt/xtool/AppRun $R/usr/local/bin/xtool
chroot $R useradd -m -s /bin/bash phone
printf '[user]\ndefault=phone\n[interop]\nenabled=true\nappendWindowsPath=false\n[boot]\nsystemd=false\n[network]\nhostname=reiners-installer\ngenerateHosts=true\n' > $R/etc/wsl.conf
chroot $R apt-get clean
rm -rf $R/var/lib/apt/lists/* $R/usr/share/{man,locale,info}/* $R/var/log/* $R/tmp/* $R/etc/resolv.conf $R/etc/hostname $R/var/cache/*
# The licenses stay.
find $R/usr/share/doc -type f ! -name copyright -delete; find $R/usr/share/doc -type d -empty -delete
echo reiners-installer > $R/etc/hostname
# Nothing of the computer it was made on may be in it.
if grep -rIlE "/home/[a-oq-z]|@(gmail|icloud|outlook)" $R/etc $R/home $R/root $R/usr/local; then echo "private things are in it"; exit 1; fi
tar --numeric-owner --sort=name -C $R -cf - . | gzip -9 > "$OUT"
rm -rf $R
