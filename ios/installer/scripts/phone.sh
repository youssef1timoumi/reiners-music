#!/bin/bash
# Runs inside the installer's own small Linux, from the installer's folder on Windows.
# The iPhone is reached through relay.exe, so how Windows and Linux share the network
# doesn't matter.
port=27115
export USBMUXD_SOCKET_ADDRESS=127.0.0.1:$port

relay() {
    socat "TCP-LISTEN:$port,bind=127.0.0.1,fork,reuseaddr" EXEC:./relay.exe,pipes 2>/dev/null &
    relay=$!
    trap 'kill $relay 2>/dev/null' EXIT
    for _ in $(seq 40); do
        (exec 3<>"/dev/tcp/127.0.0.1/$port") 2>/dev/null && return
        sleep 0.1
    done
}

# What goes in the log can be sent to someone for help: no email and no device ids.
tidy() { tr '\r' '\n' | sed -E 's/[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+/<email>/g; s/[0-9A-Fa-f]{8}-[0-9A-Fa-f]{16}/<iphone>/g; s/[0-9a-f]{40}/<iphone>/g'; }

case "$1" in
    ready) test -x /opt/xtool/AppRun && xtool --version ;;
    signed-in) xtool auth status 2>/dev/null | grep -q '^Logged in' ;;
    sign-in) xtool auth login --mode password ;;
    iphone) relay; timeout 15 xtool devices --usb 2>/dev/null | grep -q '\[usb\]' ;;
    install)
        relay
        # Kept out of the way of the progress shown; the keyboard still goes to xtool.
        timeout --foreground 900 xtool install --usb app.ipa 2>&1 | tee /tmp/install.log
        code=${PIPESTATUS[0]}
        tidy < /tmp/install.log > install.log
        rm -f /tmp/install.log
        exit "$code" ;;
    # As root: a newer xtool, used only if it starts and still has what's needed here.
    update)
        cd /tmp && rm -rf squashfs-root new.AppImage && cp "$OLDPWD/xtool.AppImage" new.AppImage || exit 1
        chmod +x new.AppImage && ./new.AppImage --appimage-extract >/dev/null || exit 1
        chmod -R a+rX squashfs-root
        new=/tmp/squashfs-root/AppRun
        "$new" --version >/dev/null && "$new" help install | grep -q -- --usb && "$new" help auth login | grep -q -- --mode && "$new" help devices | grep -q -- --usb || { rm -rf squashfs-root new.AppImage; exit 2; }
        cp /opt/xtool/LICENSE.md squashfs-root/ 2>/dev/null
        rm -rf /opt/xtool.old && mv /opt/xtool /opt/xtool.old && mv squashfs-root /opt/xtool && rm -rf /opt/xtool.old new.AppImage ;;
    *) exit 64 ;;
esac
