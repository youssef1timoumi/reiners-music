#!/usr/bin/env bash
# smoke.sh <apk>: on the emulator that's running, links the app to a pretend computer, takes its
# song, and checks that it plays, goes on in the background, and obeys the system's Next.
set -euo pipefail
cd "$(dirname "$0")"
apk=$(realpath "../$1")
app=music.reiners.app
mkdir -p out

which ffmpeg >/dev/null || { sudo apt-get update -qq && sudo apt-get install -y -qq ffmpeg; }
python3 computer.py 2> out/computer.log &
computer=$!

done_with() {
  code=$?
  adb logcat -d > out/logcat.txt || true
  kill "$computer" || true
  [ $code = 0 ] || { grep -A30 -E "FATAL EXCEPTION|$app" out/logcat.txt | tail -80; tail -20 out/computer.log; }
}
trap done_with EXIT

shot() { adb exec-out screencap -p > "out/$1.png"; }
fail() { shot failed; echo "FAILED: $1"; exit 1; }
# until_ok <seconds> <what> <command…>
until_ok() {
  local end=$((SECONDS + $1)) what=$2
  shift 2
  until "$@"; do
    [ $SECONDS -lt $end ] || fail "$what"
    sleep 1
  done
  echo "ok: $what"
}
session() { adb shell dumpsys media_session | grep -A40 "package=$app"; }
plays() {
  local now
  now=$(session) && grep -qE "state=(PLAYING|3)" <<< "$now" && grep -q "description=$1" <<< "$now"
}
seen() { adb shell uiautomator dump /sdcard/ui.xml >/dev/null 2>&1 && adb shell cat /sdcard/ui.xml > out/ui.xml && grep -q "text=\"$1\"" out/ui.xml; }
tap() {
  seen "$1"
  read -r x y < <(grep -oP "text=\"$1\"[^>]*bounds=\"\K[^\"]+" out/ui.xml | head -1 | tr '][,' '   ' | awk '{print int(($1+$3)/2), int(($2+$4)/2)}')
  adb shell input tap "$x" "$y"
}

until_ok 30 "the pretend computer answers" curl -sf -o /dev/null http://127.0.0.1:26541/handoff
adb install -r "$apk"
adb logcat -c
adb shell am start -W -n "$app/.android.MainActivity"
until_ok 40 "it opens" seen "Your music, everywhere"
shot 1-first

# 10.0.2.2 is this machine, as the emulator sees it.
key=$(printf 'ab%.0s' $(seq 32))
adb shell "am start -W -a android.intent.action.VIEW -d 'reinersmusic://pair?host=10.0.2.2&port=26541&token=$key' $app"
until_ok 20 "it asks before linking" seen "Link with this computer?"
tap "Link"
until_ok 30 "the library shows" seen "Smoke list"
shot 2-library

curl -sf -o /dev/null http://127.0.0.1:26541/handoff
until_ok 30 "the computer's song plays here" plays "Tone 1"
shot 3-playing
adb shell input keyevent KEYCODE_HOME
sleep 8
until_ok 5 "it goes on in the background" plays "Tone 1"
adb shell cmd media_session dispatch next
until_ok 20 "the system's Next works" plays "Tone 2"
adb shell am start -W -n "$app/.android.MainActivity"
sleep 2
shot 4-back

adb shell pidof "$app" >/dev/null || fail "it's still running"
adb logcat -d > out/logcat.txt
! grep -q "FATAL EXCEPTION" out/logcat.txt || fail "nothing crashed"
echo "All good."
