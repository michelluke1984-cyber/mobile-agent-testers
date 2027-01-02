#!/usr/bin/env bash
# Runs inside android-emulator-runner once the emulator is up: checks that
# blocked hosts are unreachable, applies the persona's phone settings,
# installs the app and hands the emulator to Claude Code. The agent's output
# goes to results/ (encrypted later), never to the public log.
set -uo pipefail
adb wait-for-device
mkdir -p "results/$PERSONA"
# The app's own log, streamed from before the app opens: the harness clears logcat just after launch and the robot
# clears it after every screen (scripts/android/screen.py), so a dump at the end is always empty. An exception
# thrown while a screen is built shows only here (tag "flutter"), and it is why a screen can draw nothing.
( while :; do adb logcat -v time >> "results/$PERSONA/logcat.txt" 2>&1; sleep 1; done ) &
LOGCAT_PID=$!   # `adb root` restarts adbd and kills the stream, so it reconnects instead of dying
# 1. Blocked hosts must not resolve to a real IP from inside the emulator
for h in $BLOCK_HOSTS; do
  ip=$(adb shell ping -c 1 -W 2 "$h" 2>&1 | head -1 | grep -oE '\(([0-9]{1,3}\.){3}[0-9]{1,3}\)' | tr -d '()')
  case "$ip" in ""|0.0.0.0|127.*) ;; *) echo "$h reachable from the emulator ($ip): aborting"; exit 1 ;; esac
done
# 2. Phone language (the emulator boots in en-US; google_apis images allow adb root)
if [ "$(adb shell getprop persist.sys.locale | tr -d '\r')" != "$LOCALE" ]; then
  adb root >/dev/null 2>&1; sleep 3; adb wait-for-device
  adb shell "setprop persist.sys.locale $LOCALE; setprop ctl.restart zygote"; sleep 10; adb wait-for-device
  for i in $(seq 1 60); do [ "$(adb shell getprop sys.boot_completed | tr -d '\r')" = 1 ] && break; sleep 3; done
fi
# 3. App + persona settings. The package inside the APK wins over app_id
# (which may be the iOS bundle id)
AAPT2=$(ls "${ANDROID_HOME:-/usr/local/lib/android/sdk}"/build-tools/*/aapt2 2>/dev/null | sort -V | tail -1)
PKG=$([ -n "$AAPT2" ] && "$AAPT2" dump packagename app.apk 2>/dev/null | tr -d '\r')
if [ -n "$PKG" ] && [ "$PKG" != "$APP_ID" ]; then echo "Package read from the APK (differs from app_id)"; APP_ID=$PKG; fi
export APP_ID
# The package string comes from the APK (an attacker-controlled artifact) and is passed to
# `adb shell`, which joins its arguments into one command the device shell parses: a package
# named `x; id` would run `id` on the emulator, as root when `adb root` ran above.
# scripts/device_state.py already refuses such a value; the same rule applies here.
case "$APP_ID" in ""|*[!A-Za-z0-9._-]*) echo "::error::invalid app id from the APK or app_id: refusing to pass it to adb"; exit 1 ;; esac
adb uninstall "$APP_ID" >/dev/null 2>&1 || true   # a diagnostic build can share versionName with the normal one
adb install -r -g app.apk || adb install -r app.apk
echo "installed: $(adb shell dumpsys package "$APP_ID" 2>/dev/null | grep -m1 versionCode | tr -d '\r')"
# ci/robot-60min experiment: a .animations-on file in the repo root restores the phone's animation scales before
# the app starts. The workflow turns them off for deterministic taps; a run with them on shows what a person who
# never touched "Remove animations" in accessibility settings sees.
if [ -f .animations-on ]; then
  for k in window_animation_scale transition_animation_scale animator_duration_scale; do
    adb shell settings put global "$k" 1.0
  done
  echo "animations restored: $(adb shell settings get global animator_duration_scale | tr -d '\r')"
fi
# ci/robot-60min: the app never follows the phone's language (lib/src/languages.dart: English until the
# player picks one), so an Arabic phone still opens in English. Picking it in the app's own picker is the
# path a person takes, so the harness takes it too, and stops the job if the app is still English after.
case "${LOCALE:-}" in
  ar*) python3 scripts/android/pick_language.py "$APP_ID" || { echo "::error::the language picker did not switch the app to Arabic"; exit 1; } ;;
esac
adb shell settings put system font_scale "${FONT_SCALE:-1.0}"
[ "${THEME:-light}" = dark ] && adb shell cmd uimode night yes
# High contrast text and color blindness filter. Animations are already off on every emulator (disable-animations in the workflow).
# Color blindness simulation is applied directly to screenshots in scripts/android/screen.py, since SurfaceFlinger's
# display daltonizer does not affect `adb exec-out screencap`.
A11Y=""
if [ "${INCREASE_CONTRAST:-false}" = true ]; then
  adb shell settings put secure high_text_contrast_enabled 1 && A11Y="$A11Y, high contrast text on"
fi
if [ -n "${COLOR_FILTER:-}" ]; then
  export COLOR_FILTER
  A11Y="$A11Y, color filter $COLOR_FILTER (your screenshots show the colors as a person with $COLOR_FILTER sees them: report what can only be told apart by color, not the changed colors themselves)"
fi
if [ -n "${NETWORK:-}" ]; then
  case "$NETWORK" in
    slow)  NET_SPEED="edge"; NET_DELAY="edge" ;;
    flaky) NET_SPEED="edge"; NET_DELAY="500:3000" ;;   # same speed as slow, replies come 0.5 to 3 s late: gsm speed (14.4 kbit/s) left the app as good as offline
    *)     NET_SPEED="";     NET_DELAY="" ;;
  esac
  if [ -n "$NET_SPEED" ]; then
    if adb emu network speed "$NET_SPEED" >/dev/null 2>&1 && adb emu network delay "$NET_DELAY" >/dev/null 2>&1; then
      A11Y="$A11Y, $NETWORK network (the phone is on a $NETWORK connection: report spinners that never stop, double submits or errors with no message, not normal loading time)"
      echo "Network $NETWORK, as the emulator reports it:"
      adb emu network status 2>/dev/null | grep -E 'speed|latency' || true
    else
      adb emu network speed full >/dev/null 2>&1 || true
      adb emu network delay none >/dev/null 2>&1 || true
      echo "Could not set $NETWORK network: persona runs without it"
    fi
  fi
fi
adb emu geo fix "${GEO#*,}" "${GEO%,*}" >/dev/null 2>&1   # longitude first
# The state the app needs before it opens, from fixtures/ (docs/fixtures.md). A file that is not valid stops here
python3 scripts/fixtures.py state --app-id "$APP_ID" --platform android || exit 1
# A focused probe instead of the robot: .probe-engine in the repo root asks whether the engine answers on this phone.
if [ -f .probe-engine ]; then
  python3 scripts/android/probe_engine.py "$APP_ID" "$PERSONA"
  CODE=$?
  kill "$LOGCAT_PID" 2>/dev/null || true
  pkill -f "adb logcat -v time" 2>/dev/null || true
  exit $CODE
fi
# A focused probe instead of the robot: .probe-skills in the repo root runs one question and stops.
if [ -f .probe-skills ]; then
  python3 scripts/android/probe_skills.py "$APP_ID" "$PERSONA"
  CODE=$?
  # the logcat stream keeps the step's pipe open: close it before leaving or the job hangs for an hour
  kill "$LOGCAT_PID" 2>/dev/null || true
  pkill -f "adb logcat -v time" 2>/dev/null || true
  exit $CODE
fi
# .device-test: run the app's own integration tests on this phone instead of the robot (docs/device-tests.md).
if [ -f .device-test ]; then
  set +e
  mkdir -p "results/$PERSONA"
  FAILED=0
  device_test() {
    APK="$1"; NAME="$2"
    if [ ! -f "$APK" ]; then echo "== $NAME apk: MISSING ($APK)"; FAILED=1; return 1; fi
    echo "== $NAME apk: $(ls -l "$APK" | tr -s " ")"
    timeout 300 adb install -r "$APK" >/tmp/install-$NAME.log 2>&1 || timeout 300 adb install "$APK" >>/tmp/install-$NAME.log 2>&1
    echo "$NAME install: $(tail -1 /tmp/install-$NAME.log)"
    # A suite's result line can survive one clear (the previous test process is still writing as it exits), and the
    # probe read the screens suite's "All tests passed" as its own: run 53183932904 printed 15 tests and not one PROBE
    # line. Clear twice with a gap, and ignore a result line in the first 20 s.
    device_alive() { timeout 30 adb get-state >/dev/null 2>&1; }
    adb logcat -c; sleep 2; adb logcat -c
    # Counting seconds is not enough: the previous suite's process keeps writing for a moment after the clear, so its
    # "All tests passed" survives into this run's buffer and a loop that only waits 20 s reads it as this suite's
    # result (run 53183932904 did exactly that). Take the phone's own clock at launch and drop every line stamped
    # before it, so the result line that ends the loop belongs to the suite that was just installed.
    # No space in the format: adb shell joins its arguments with spaces, so '+%m-%d %H:%M:%S.000' reached the phone as
    # two arguments and the clock came back as the date alone (run 53306943877 printed "rows launched at 01-02"), which
    # made every timestamp comparison below meaningless. A 'T' keeps it one word, and the awk compares the same shape.
    START_TS="$(adb shell date '+%m-%dT%H:%M:%S.000' | tr -d '\r')"
    echo "$NAME launched at $START_TS"
    adb shell monkey -p "$APP_ID" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1
    DONE=""
    for i in $(seq 1 60); do
      sleep 5
      if [ $((i % 3)) -eq 0 ]; then adb exec-out screencap -p > "results/$PERSONA/20-$NAME-t$i.png" 2>/dev/null; fi
      timeout 120 adb logcat -d > "/tmp/lc-$NAME.txt" 2>/dev/null
      if ! device_alive; then
        # run 53238049420 lost the emulator at 03:04:07Z and the step sat until its 120-minute cap
        echo "$NAME: the device is gone at $(date -u +%H:%M:%S) - failing the step now instead of waiting"
        FAILED=1
        return 1
      fi
      if [ "$i" -gt 2 ] && awk -v s="$START_TS" 'length($2)==12 && ($1"T"$2) >= s' "/tmp/lc-$NAME.txt" \
           | grep -qE "All tests passed|Some tests failed"; then DONE="yes"; break; fi
    done
    timeout 120 adb logcat -d > "results/$PERSONA/integration-test-$NAME.log" 2>&1
    adb exec-out screencap -p > "results/$PERSONA/20-$NAME.png" 2>/dev/null
    # Second chance on the saved log: the loop above can miss a result line that is in the buffer (a slow adb dump, a
    # sample that fell between two writes), and a suite that passed must not be counted as a failure. Same clock gate,
    # so a stale line from the previous suite still cannot pass.
    if [ -z "$DONE" ] && awk -v s="$START_TS" 'length($2)==12 && ($1"T"$2) >= s' "results/$PERSONA/integration-test-$NAME.log" \
         | grep -qE "All tests passed|Some tests failed"; then DONE="yes (from the saved log)"; fi
    echo "$NAME finished: ${DONE:-no result line in 300 s}"
    if [ -z "$DONE" ]; then
      # an empty success was produced once: no result line means the run did not finish, and that is a failure
      echo "$NAME: no result line in 300 s, so the run did not finish. Counted as a failure."
      FAILED=1
    fi
    grep -E "All tests passed|Some tests failed|\+[0-9]+ ?~?[0-9]* ?-[0-9]+" "results/$PERSONA/integration-test-$NAME.log" | tail -4
    grep -oE "\+[0-9]+( ~[0-9]+)?( -[0-9]+)?" "results/$PERSONA/integration-test-$NAME.log" | tail -1
    if grep -q "Some tests failed" "results/$PERSONA/integration-test-$NAME.log"; then FAILED=1; fi
    # Each of these APKs is now ~127 MB (16.1 for two ABIs), and four of them installed at once filled the emulator:
    # run 53238049420 lost the device at 03:04:07Z (adb printed "- waiting for device -") and sat until its cap. One
    # at a time is enough.
    adb uninstall "$APP_ID" >/dev/null 2>&1 || true
  }
  # The academy probe, from inside the widget tree: the uiautomator dump never sees a Flutter key, and the tab it
  # looked for by text was not on the shell either, so it reported "no academy tab" and produced nothing. This runs the
  # probe case the build job adds to the app sources and prints every key and text the tree carries at each step.
  probe_test() {
    APK="${1:-integration-test-probe.apk}"; NAME="${2:-probe}"; REDUCED="${3:-}"; SCALE="${4:-1.5}"
    if [ ! -f "$APK" ]; then echo "== $NAME apk: MISSING ($APK)"; return 1; fi
    # The reduce-motion case needs the phone's own switch, and the switch cannot be flipped while a test is running:
    # so the same probe runs a second time with the animations off, and the case prints disableAnimations either way.
    # The emulator ships with the animations off, so a "normal" pass was measuring reduced motion without saying so
    # (run 53291006919: disableAnimations=true in the pass that was meant to show the fireworks). Both passes now set
    # the switch they mean and print it.
    if [ -n "$REDUCED" ]; then
      adb shell settings put global animator_duration_scale 0 >/dev/null 2>&1 || true
      adb shell settings put global transition_animation_scale 0 >/dev/null 2>&1 || true
      adb shell settings put global window_animation_scale 0 >/dev/null 2>&1 || true
      # the accessibility switch newer builds honour as well; harmless where it does not exist
      adb shell settings put global disable_animations 1 >/dev/null 2>&1 || true
    else
      adb shell settings put global animator_duration_scale 1 >/dev/null 2>&1 || true
      adb shell settings put global transition_animation_scale 1 >/dev/null 2>&1 || true
      adb shell settings put global window_animation_scale 1 >/dev/null 2>&1 || true
      adb shell settings put global disable_animations 0 >/dev/null 2>&1 || true
    fi
    # Read every switch back off the phone, not off the intent: a pass is only a reduced-motion pass if the phone says
    # it is one. Run 53306943877 set animator_duration_scale=0 and the app still reported disableAnimations=false, so
    # the read-back and the app's own view of it are both printed.
    echo "== $NAME: animator=$(adb shell settings get global animator_duration_scale 2>/dev/null | tr -d '\r') transition=$(adb shell settings get global transition_animation_scale 2>/dev/null | tr -d '\r') window=$(adb shell settings get global window_animation_scale 2>/dev/null | tr -d '\r') disable_animations=$(adb shell settings get global disable_animations 2>/dev/null | tr -d '\r') reduced=${REDUCED:-no}"
    # The owner's two reports are about a 360 dp phone at 150% text: 1080 px at 480 dpi is 360 dp wide, and the system
    # font scale is the setting a player actually changes. The step runs on that phone and puts the device back after.
    ORIG_SCALE="$(adb shell settings get system font_scale 2>/dev/null | tr -d '\r')"
    adb shell wm density 480 >/dev/null 2>&1 || true
    adb shell settings put system font_scale "$SCALE" >/dev/null 2>&1 || true
    echo "== $NAME screen: $(adb shell wm size 2>/dev/null | tr -d '\r') | $(adb shell wm density 2>/dev/null | tr '\n' ' ' | tr -d '\r') | font_scale=$(adb shell settings get system font_scale 2>/dev/null | tr -d '\r')"
    timeout 300 adb install -r "$APK" >/tmp/install-$NAME.log 2>&1 || timeout 300 adb install "$APK" >>/tmp/install-$NAME.log 2>&1
    echo "$NAME install: $(tail -1 /tmp/install-$NAME.log)"
    adb logcat -c; sleep 2; adb logcat -c
    START_TS="$(adb shell date '+%m-%dT%H:%M:%S.000' | tr -d '\r')"
    echo "$NAME launched at $START_TS"
    adb shell monkey -p "$APP_ID" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1
    ( for i in $(seq 1 120); do sleep 4; adb exec-out screencap -p > "results/$PERSONA/$NAME-t$i.png" 2>/dev/null; done ) &
    SHOTSP=$!
    DONE=""
    # The probe walks several languages, holds each on screen to be photographed and plays a mate to the end: 200 s was
    # the old ceiling. The result line must be stamped at or after this launch, or it is the previous suite's (run
    # 53187941751 stopped the probe after two of its six cases and captured no ENGINE, MATE, TABSIZE or SCALE line).
    for i in $(seq 1 150); do
      sleep 5
      timeout 120 adb logcat -d > "/tmp/lc-$NAME.txt" 2>/dev/null
      if ! device_alive; then
        echo "$NAME: the device is gone at $(date -u +%H:%M:%S) - failing the step now instead of waiting"
        FAILED=1
        kill $SHOTSP 2>/dev/null || true
        return 1
      fi
      if [ "$i" -gt 2 ] && awk -v s="$START_TS" 'length($2)==12 && ($1"T"$2) >= s' "/tmp/lc-$NAME.txt" \
           | grep -qE "All tests passed|Some tests failed"; then DONE="yes"; break; fi
    done
    kill $SHOTSP 2>/dev/null || true
    adb logcat -d > "results/$PERSONA/integration-test-$NAME.log" 2>&1
    adb exec-out screencap -p > "results/$PERSONA/$NAME.png" 2>/dev/null
    adb shell wm density reset >/dev/null 2>&1 || true
    adb shell settings put system font_scale "${ORIG_SCALE:-1.0}" >/dev/null 2>&1 || true
    if [ -n "$REDUCED" ]; then
      adb shell settings put global animator_duration_scale 1 >/dev/null 2>&1 || true
      adb shell settings put global transition_animation_scale 1 >/dev/null 2>&1 || true
      adb shell settings put global window_animation_scale 1 >/dev/null 2>&1 || true
    fi
    echo "$NAME finished: ${DONE:-no result line in 750 s}"
    if [ -z "$DONE" ]; then echo "$NAME: no result line in 750 s, so the run did not finish."; FAILED=1; fi
    # ENGINE FALLBACK is the app's own line when the loader falls back to Stockfish 11: it must be printed with the
    # rest, because a run that falls back is a failed run and not a footnote.
    grep -aE "PROBE|ENGINE START|ENGINE RUNNING|ENGINE FALLBACK|ENGINE REJECTED|All tests passed|Some tests failed" "results/$PERSONA/integration-test-$NAME.log" \
      | sed -e 's/^.*I flutter : //' | cut -c1-1100 | tail -120
    adb uninstall "$APP_ID" >/dev/null 2>&1 || true
  }
  # two_client_chat_test takes values that are made at run time (an account's token, a match id) and a Flutter
  # integration test takes them as --dart-define at build time: so this one case is built here, on the machine that
  # has the phone, instead of installed from the artifact. The backend and the American peer run in this job beside it.
  chat_test() {
    SRC=/tmp/appsrc
    rm -rf "$SRC"; mkdir -p "$SRC"
    # upload-artifact flattens the folder it is given, so out/app-src.tgz arrives as app-src.tgz in the job root
    SRC_TGZ=""
    for c in app-src.tgz out/app-src.tgz; do [ -f "$c" ] && SRC_TGZ="$c" && break; done
    [ -n "$SRC_TGZ" ] || { echo "== chat: no app sources in the artifact (looked for app-src.tgz and out/app-src.tgz)"; ls -l | head -20; return 1; }
    tar xzf "$SRC_TGZ" -C "$SRC" || { echo "== chat: $SRC_TGZ did not unpack"; return 1; }
    if [ ! -x /tmp/flutter/bin/flutter ]; then
      git clone --depth 1 -b 3.27.4 https://github.com/flutter/flutter.git /tmp/flutter >/tmp/flutter-clone.log 2>&1 \
        || { echo "== chat: the Flutter SDK could not be cloned"; tail -5 /tmp/flutter-clone.log; return 1; }
    fi
    export PATH="/tmp/flutter/bin:$PATH"
    # pgserver 0.1.4 ships wheels for Python 3.9 to 3.12 only, and the runner's default python3 is newer, so
    # dev_up.sh fails at "No matching distribution found for pgserver==0.1.4": give it a 3.12 to build the venv with
    # The runner's python3 is 3.14 and apt has no 3.12 (run 53124567412: "apt could not install python3.12"). uv
    # fetches a standalone CPython itself, so the venv exists before ci_backend.sh looks for it: that script only
    # creates one in its pgserver fallback branch, and on this runner the PostgreSQL branch is the one that runs,
    # which is why the backend died at "nohup: failed to run command '.venv/bin/python'".
    echo "== chat: python3 is $(python3 -V 2>&1) at $(command -v python3)"
    if [ ! -x "$SRC/.venv/bin/python" ]; then
      if ! command -v uv >/dev/null 2>&1; then
        # the pipe matters: run 53127097992 downloaded the installer into a log file and never ran it, so the job said
        # "uv is missing" and fell through to ci_backend.sh's own venv on python 3.14, which has no psycopg-binary 3.2.3
        curl -LsSf https://astral.sh/uv/install.sh 2>/dev/null | sh >/tmp/uv-install.log 2>&1 \
          || echo "== chat: the uv installer failed"
        export PATH="$HOME/.local/bin:$PATH"
        if ! command -v uv >/dev/null 2>&1; then
          python3 -m pip install --user --break-system-packages uv >/tmp/uv-pip-install.log 2>&1 \
            || echo "== chat: pip could not install uv either"
          export PATH="$HOME/.local/bin:$PATH"
        fi
        echo "== chat: uv installer said: $(tail -3 /tmp/uv-install.log 2>/dev/null | tr '\n' ' ')"
        echo "== chat: ~/.local/bin: $(ls "$HOME/.local/bin" 2>/dev/null | tr '\n' ' ')"
      fi
      echo "== chat: uv is $(command -v uv || echo missing)"
      if command -v uv >/dev/null 2>&1; then
        ( cd "$SRC" && uv venv --python 3.12 --seed .venv ) >/tmp/uv-venv.log 2>&1 \
          || { echo "== chat: uv venv failed"; tail -8 /tmp/uv-venv.log; }
        ( cd "$SRC" && uv pip install --python .venv/bin/python -r requirements.txt \
            -e packages/chess_core -e packages/analysis ) >/tmp/uv-pip.log 2>&1 \
          || { echo "== chat: the backend dependencies did not install"; tail -15 /tmp/uv-pip.log; }
      fi
    fi
    echo "== chat: venv python $( [ -x "$SRC/.venv/bin/python" ] && "$SRC/.venv/bin/python" -V 2>&1 || echo missing)"
    bash "$SRC/scripts/ci_backend.sh" --start >/tmp/ci-backend.log 2>&1 \
      || { echo "== chat: the backend did not start"; tail -25 /tmp/ci-backend.log; return 1; }
    # Two runs in a row died here without saying why: the peer got 401 "Invalid or expired token" on its first read
    # while the case never even built (packageDebug failed after three 90-112 MB test APKs had been installed). Say
    # what the tokens look like and what the server answers with each of them, and free the APKs the phone already
    # has so Gradle has room for the debug build the chat case needs.
    rm -f integration-test*.apk
    echo "== chat: free space: $(df -h . | tail -1)"
    echo "== chat: env keys: $(cut -d= -f1 /tmp/ci-backend.env | tr '\n' ' ')"
    echo "== chat: token lengths: $(awk -F= '/_TOKEN=/{printf "%s=%d ", $1, length($2)}' /tmp/ci-backend.env)"
    SERVER=$(grep '^CHESS_SERVER=' /tmp/ci-backend.env | cut -d= -f2-)
    TOKEN=$(grep '^EGYPTIAN_TOKEN=' /tmp/ci-backend.env | cut -d= -f2-)
    MATCH=$(grep '^MATCH_ID=' /tmp/ci-backend.env | cut -d= -f2-)
    EMU_SERVER=${SERVER/127.0.0.1/10.0.2.2}
    echo "== chat: backend on $SERVER, the phone reaches it at $EMU_SERVER, match ${MATCH:0:8}..."
    # Translation is a subscription feature now: a free account that asks for it has to be refused by the server
    # itself, not only by the client. PUT, because that is the route (backend/app/chat/router.py).
    echo "== chat: free account asking for app_language: http $(curl -sS -o /tmp/chat-403.json -w '%{http_code}' \
      -X PUT -H "Authorization: Bearer $TOKEN" -H 'content-type: application/json' \
      -d '{"translation_mode":"app_language"}' "$SERVER/api/v1/chat/settings") $(head -c 200 /tmp/chat-403.json)"
    AMERICAN=$(grep '^AMERICAN_TOKEN=' /tmp/ci-backend.env | cut -d= -f2-)
    for who in EGYPTIAN AMERICAN; do
      t=$TOKEN; [ "$who" = AMERICAN ] && t=$AMERICAN
      echo "== chat: $who reads the match chat: http $(curl -sS -o /dev/null -w '%{http_code}' \
        -H "Authorization: Bearer $t" "$SERVER/api/v1/matches/$MATCH/chat")"
    done
    CONF="$SRC/mobile/android/app/src/main/res/xml/network_security_config.xml"
    if [ -f "$CONF" ] && ! grep -q '10.0.2.2' "$CONF"; then
      python3 - "$CONF" <<'PYEOF'
import sys, pathlib
p = pathlib.Path(sys.argv[1]); s = p.read_text()
m = '        <domain includeSubdomains="false">localhost</domain>'
if m in s and '10.0.2.2' not in s:
    p.write_text(s.replace(m, m + '\n        <domain includeSubdomains="false">10.0.2.2</domain>', 1))
PYEOF
    fi
    # The peer's own deadline is 180 s, and it starts before the app is built: run 53130787605 spent 246 s in Gradle
    # before the test even installed, so the peer gave up ("the app never sent the Arabic message") while the app's
    # own server check passed a minute later. The peer waits for the whole job instead of for three minutes.
    python3 "$SRC/scripts/ci_chat_peer.py" --timeout 1200 > "results/$PERSONA/chat-peer.log" 2>&1 &
    PEER=$!
    # Only frames where this app owns the screen: a screenshot of the launcher proves nothing about the app, and the
    # last round's chat folder was 42 launcher shots because the loop spent its frames on the Gradle build.
    ( kept=0; for i in $(seq 1 150); do sleep 5
        if adb shell dumpsys window 2>/dev/null | grep -qE "mCurrentFocus.*$APP_ID"; then
          kept=$((kept+1))
          adb exec-out screencap -p > "results/$PERSONA/20-chat-t$kept.png" 2>/dev/null
        fi
      done ) &
    SHOTS=$!
    # The phone job's Gradle picks the runner's newest JDK (25, class file major 69) and assembleDebug dies with
    # "BUG! exception in phase 'semantic analysis' ... Unsupported class file major version 69". The build job never
    # sees it because it builds with the JDK its own step sets up. Pick a 17 here, and say what was on the machine.
    echo "== chat: /usr/lib/jvm has: $(ls /usr/lib/jvm 2>/dev/null | tr '\n' ' ')"
    for j in /usr/lib/jvm/temurin-17* /usr/lib/jvm/java-17* /usr/lib/jvm/*-17-* \
             /usr/lib/jvm/temurin-21* /usr/lib/jvm/java-21* /usr/lib/jvm/*-21-*; do
      if [ -x "$j/bin/java" ]; then export JAVA_HOME="$j"; break; fi
    done
    echo "== chat: JAVA_HOME=${JAVA_HOME:-unset} $( [ -n "${JAVA_HOME:-}" ] && "$JAVA_HOME/bin/java" -version 2>&1 | head -1 )"
    ( cd "$SRC/mobile" && flutter pub get >/tmp/pubget.log 2>&1 )
    # The case mounts ChatPanel without `incoming:`, and the panel only takes a message that arrives while it is
    # open from that stream (chat_panel.dart: "without this the panel only ever showed what was there when it was
    # opened"). Run 53136599231 proved the round trip on the server - the peer log holds the Arabic and the English
    # row - while the case failed on "the reply has to reach this app". The app's own play screen wires the socket
    # this way, so the case does the same here instead of measuring the harness.
    python3 - "$SRC/mobile/integration_test/two_client_chat_test.dart" <<'PYEOF'
import pathlib, sys
p = pathlib.Path(sys.argv[1]); s = p.read_text()
if 'incoming: live.events' in s:
    print('chat case: the socket is already wired'); raise SystemExit(0)

imp = "import 'package:chess_app/src/screens/chat_panel.dart';"
assert imp in s, 'the chat case no longer imports screens/chat_panel.dart'
s = s.replace(imp, imp + "\nimport 'package:chess_app/src/chat.dart';\nimport 'package:chess_app/src/live_client.dart';", 1)

pump = "    await tester.pumpWidget(MaterialApp("
assert pump in s, 'the chat case no longer pumps the panel the same way'
s = s.replace(pump, """    final live = LiveMatchClient(
      baseUri: Uri.parse(_server),
      token: _token,
      tokenProvider: () => _token,
      matchId: _match,
    );
    await live.connect();
""" + pump, 1)

lang = "          appLanguage: 'ar',"
assert lang in s, "the chat case no longer passes appLanguage: 'ar'"
# The panel keeps the reader the case was written for ('ar'): the message-language assertions depend on the sender
# being the Egyptian. Nothing else is supplied by the harness, so the words it draws are the app's own.
s = s.replace(lang, lang + """
          incoming: live.events
              .where((event) => event is LiveChatMessage)
              .map((event) => ChatMessage.fromLive((event as LiveChatMessage).data, null)),""", 1)

helper = '''
Future<String> _translationMode() async {
  final client = HttpClient();
  try {
    final request = await client.getUrl(Uri.parse('$_server/api/v1/chat/settings'));
    request.headers.set('authorization', 'Bearer $_token');
    final response = await request.close();
    final body = await response.transform(utf8.decoder).join();
    return (jsonDecode(body) as Map<String, dynamic>)['translation_mode'] as String? ?? 'original';
  } finally {
    client.close(force: true);
  }
}

void main() {'''
if '_translationMode()' not in s:
    assert '\nvoid main() {' in s, 'the chat case no longer has a main()'
    s = s.replace('\nvoid main() {', '\n' + helper, 1)

old_expect = """    expect(translated || saidNo, isTrue,
        reason: 'the app must either show the Arabic translation with the English original beside it, or say it did '"""
assert old_expect in s, 'the translation assertion changed shape'
new_expect = """    // Every word the panel draws, and any of them that is plain English: in a Japanese panel an English label is the
    // failure the owner reported.
    final panelTexts = tester
        .widgetList<Text>(find.byType(Text))
        .map((t) => (t.data ?? '').trim())
        .where((t) => t.isNotEmpty)
        .toList();
    print('PROBE CHATTEXTS $panelTexts');
    final englishOnly =
        panelTexts.where((t) => RegExp(r"^[A-Za-z][A-Za-z0-9 ,.!?'-]{2,}$").hasMatch(t)).toList();
    print('PROBE CHATENGLISH $englishOnly');

    // What a free account actually sees: the option greyed out with the reason under it, not a switch that fails on
    // the tap. The messages above are the other half of this case: the chat works without the subscription.
    final gear = find.byKey(const Key('chat-translation-settings'));
    if (gear.evaluate().isEmpty) {
      print('PROBE CHATPREM no chat-translation-settings button');
    } else {
      await tester.tap(gear.first);
      await tester.pump(const Duration(seconds: 1));
      await _pumpUntil(tester,
          () => find.byKey(const Key('chat-translation-app-language')).evaluate().isNotEmpty, seconds: 10);
      final option = find.byKey(const Key('chat-translation-app-language'));
      var state = 'missing';
      var title = '';
      var reason = '';
      if (option.evaluate().isNotEmpty) {
        final w = tester.widget(option.first);
        if (w is RadioListTile<String>) {
          state = w.onChanged == null ? 'locked' : 'enabled';
          final t = w.title;
          if (t is Text) title = t.data ?? '';
          final sub = w.subtitle;
          if (sub is Text) reason = sub.data ?? '';
        }
      }
      print('PROBE CHATPREM state=$state title="$title" reason="$reason"');
      if (option.evaluate().isNotEmpty) {
        Navigator.of(tester.element(option.first)).pop();
        await tester.pump(const Duration(seconds: 1));
      }
    }

    // The account decides whether the panel translates at all: backend/app/chat/service.py seeds translation_mode
    // "original" for a free account, and the panel reads it. A case that demands a translation in that mode fails on
    // correct behaviour, which is what run 53147879776 did.
    final mode = await _translationMode();
    if (mode != 'app_language') {
      expect(englishBubble, isNotEmpty,
          reason: 'with translation_mode="$mode" the reply is shown as it was written');
      expect(translated, isFalse,
          reason: 'with translation_mode="$mode" the panel must not present the English as a translation');
    } else {
      expect(translated || saidNo, isTrue,
          reason: 'the app must either show the Arabic translation with the English original beside it, or say it did '"""
s = s.replace(old_expect, new_expect, 1)

close = """            'the correct outcome, and this case passes for that reason alone.');"""
assert close in s, 'the reason text changed'
s = s.replace(close, close + "\n    }", 1)

ja_marker = "    final stored = await _stored();"
assert ja_marker in s, 'the chat case no longer reads the stored rows'
s = s.replace(ja_marker, """    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: ChatPanel(
          repository: HttpChessRepository(baseUrl: _server, token: _token),
          matchId: _match,
          appLanguage: 'ja',
          incoming: live.events
              .where((event) => event is LiveChatMessage)
              .map((event) => ChatMessage.fromLive((event as LiveChatMessage).data, null)),
        ),
      ),
    ));
    await tester.pump(const Duration(seconds: 1));
    await _pumpUntil(tester, () => find.byKey(const Key('chat-input')).evaluate().isNotEmpty, seconds: 20);
    final jaTexts = tester
        .widgetList<Text>(find.byType(Text))
        .map((t) => (t.data ?? '').trim())
        .where((t) => t.isNotEmpty)
        .toList();
    print('PROBE CHATTEXTS_JA $jaTexts');
    print('PROBE CHATENGLISH_JA '
        '${jaTexts.where((t) => RegExp(r"^[A-Za-z][A-Za-z0-9 ,.!?'-]{2,}$").hasMatch(t)).toList()}');

""" + ja_marker, 1)

p.write_text(s)
print('chat case: socket wired, translation held to the account mode, free account asked what it sees')
PYEOF
    DEV=$(adb devices | awk 'NR==2{print $1}')
    chat_run() {
      ( cd "$SRC/mobile" && flutter test integration_test/two_client_chat_test.dart -d "$DEV" \
          --dart-define=CHESS_SERVER="$EMU_SERVER" --dart-define=CHESS_TOKEN="$TOKEN" \
          --dart-define=MATCH_ID="$MATCH" ) > "results/$PERSONA/integration-test-chat.log" 2>&1
    }
    chat_run
    CHAT=$?
    # ':app:packageDebug' has failed on two runners in a row with "IncrementalSplitterRunnable" and nothing else to
    # go on, while the same build passed on other runners: a clean retry is cheaper than losing the whole round, and
    # the log of the first attempt is kept beside the second.
    if grep -q "packageDebug" "results/$PERSONA/integration-test-chat.log"; then
      echo "== chat: packageDebug failed, retrying once after a clean"
      cp "results/$PERSONA/integration-test-chat.log" "results/$PERSONA/integration-test-chat-attempt1.log"
      ( cd "$SRC/mobile" && flutter clean >/dev/null 2>&1; flutter pub get >/tmp/pubget2.log 2>&1 )
      chat_run
      CHAT=$?
    fi
    kill $SHOTS 2>/dev/null || true
    echo "== chat screenshots: $(ls results/$PERSONA/20-chat-t*.png 2>/dev/null | wc -l) frames with the app on screen"
    wait $PEER 2>/dev/null || true
    bash "$SRC/scripts/ci_backend.sh" --stop >/dev/null 2>&1 || true
    adb exec-out screencap -p > "results/$PERSONA/20-chat.png" 2>/dev/null
    echo "== chat finished: exit $CHAT"
    tail -30 "results/$PERSONA/integration-test-chat.log"
    echo "== peer log:"; tail -8 "results/$PERSONA/chat-peer.log"
    echo "== chat: backend log tail:"; tail -12 /tmp/ci-backend.log 2>/dev/null
    if [ $CHAT -ne 0 ]; then echo "== chat: the case did not pass, the log above says why"; fi

    # The owner's own device benchmark (scripts/engine_benchmark_device.sh): nodes per second is a fact about a phone,
    # and this job has the phone. Run it as written, print what it printed, and change nothing in it.
    if [ -f "$SRC/scripts/engine_benchmark_device.sh" ]; then
      echo "== benchmark: $SRC/scripts/engine_benchmark_device.sh"
      ( cd "$SRC" && PATH="/tmp/flutter/bin:$PATH" DEVICE="$DEV" \
          timeout 600 bash scripts/engine_benchmark_device.sh ) > "results/$PERSONA/engine-benchmark.log" 2>&1
      BENCH=$?
      echo "== benchmark finished: exit $BENCH"
      cat "results/$PERSONA/engine-benchmark.log" | tail -30
      grep -o 'BENCHMARK_RECORD .*' "results/$PERSONA/engine-benchmark.log" | head -1
      # The script runs `flutter run --release`, and this app's release APK carries arm64-v8a only
      # (mobile/android/app/build.gradle: abiFilters 'arm64-v8a'), so on an x86_64 emulator the installed app dies at
      # launch - "Could not find 'libflutter.so'. Looked for: [x86_64, ...], but only found: []" (run 53192097772) -
      # and no number is produced. The same entry point in a debug build does carry x86_64, so this measures the same
      # native engine on the same phone; the Dart side is JIT in a debug build, so the number can read a little low.
      # Labelled as such, and kept apart from the script's own output.
      if ! grep -q 'BENCHMARK_RECORD' "results/$PERSONA/engine-benchmark.log" 2>/dev/null; then
        # the release build the app's gradle makes is arm64 only; ask flutter for x86_64 explicitly and keep its
        # own words, so "release cannot run here" is a printed fact and not this job's opinion
        echo "== benchmark: no record from the script; asking for a release build on x86_64"
        ( cd "$SRC/mobile" && PATH="/tmp/flutter/bin:$PATH" timeout 900 \
            flutter run -d "$DEV" --release --target-platform android-x64 -t lib/benchmark_main.dart ) \
          > "results/$PERSONA/engine-benchmark-release-x64.log" 2>&1
        echo "== benchmark (release, android-x64) finished: exit $?"
        grep -aoE 'BENCHMARK_RECORD .*|MissingLibraryException.*|Could not find .libflutter.so..*' \
          "results/$PERSONA/engine-benchmark-release-x64.log" | head -3
        tail -3 "results/$PERSONA/engine-benchmark-release-x64.log"
      fi
      if ! grep -q 'BENCHMARK_RECORD' "results/$PERSONA/engine-benchmark.log" 2>/dev/null \
         && ! grep -q 'BENCHMARK_RECORD' "results/$PERSONA/engine-benchmark-release-x64.log" 2>/dev/null; then
        echo "== benchmark: the script produced no record; retrying the same entry point in a debug build"
        ( cd "$SRC/mobile" && PATH="/tmp/flutter/bin:$PATH" timeout 900 flutter run -d "$DEV" -t lib/benchmark_main.dart ) \
          > "results/$PERSONA/engine-benchmark-debug.log" 2>&1
        echo "== benchmark (debug build, same entry point) finished: exit $?"
        grep -aoE 'BENCHMARK_RECORD .*|BENCHMARK_ERROR .*|BENCHMARK_FAILED .*' \
          "results/$PERSONA/engine-benchmark-debug.log" | head -3
        tail -5 "results/$PERSONA/engine-benchmark-debug.log"
      fi
    else
      echo "== benchmark: no scripts/engine_benchmark_device.sh in this commit"
    fi

    if [ $CHAT -ne 0 ]; then echo "== chat: the case did not pass, the log above says why"; return 1; fi
    return 0
  }
  # A real match against an independent client on the deployed server: the app creates the account and the challenge,
  # this job reads the code out of the log and starts the other side, and the case plays the app's own side. Both sides
  # print their position after every ply, so the two records can be compared move by move.
  live_test() {
    APK="integration-test-live.apk"; NAME=live
    LIVE_URL="https://chess-platform-production-5a1bcb75.up.railway.app"
    stamp() { echo "[live $(date -u +%H:%M:%S)] $*"; }
    if [ ! -f "$APK" ]; then echo "== live apk: MISSING ($APK)"; return 1; fi
    if [ ! -x "$SRC/.venv/bin/python" ]; then echo "== live: no venv in the app sources, the other side cannot run"; return 1; fi
    ( cd "$SRC" && .venv/bin/python -c 'import websockets' >/dev/null 2>&1 ) \
      || ( cd "$SRC" && .venv/bin/pip install -q websockets ) >/tmp/live-pip.log 2>&1 \
      || { echo "== live: websockets is not in the venv"; tail -5 /tmp/live-pip.log; }
    stamp "installing $APK"
    adb install -r "$APK" >/tmp/install-live.log 2>&1 || adb install "$APK" >>/tmp/install-live.log 2>&1
    echo "live install: $(tail -1 /tmp/install-live.log)"
    stamp "installed"
    adb logcat -c; sleep 2; adb logcat -c
    START_TS="$(adb shell date '+%m-%dT%H:%M:%S.000' | tr -d '\r')"
    echo "live launched at $START_TS"
    adb shell monkey -p "$APP_ID" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1
    ( for i in $(seq 1 200); do sleep 4; adb exec-out screencap -p > "results/$PERSONA/live-t$i.png" 2>/dev/null; done ) &
    SHOTSL=$!
    CODE=""
    for i in $(seq 1 80); do
      sleep 3
      adb logcat -d > /tmp/lc-live.txt 2>/dev/null
      CODE="$(grep -ao 'PROBE LIVE code=[A-Za-z0-9-]*' /tmp/lc-live.txt | tail -1 | cut -d= -f2)"
      [ -n "$CODE" ] && break
      grep -aq 'PROBE LIVE' /tmp/lc-live.txt || true
    done
    echo "== live: the code the app made: '${CODE:-none}'"
    SCRIPT_PID=""
    LIVE_OUT="$PWD/results/$PERSONA/live-match.txt"
    if [ -n "$CODE" ]; then
      # its own session and no stdin: a child that inherits the step's pipe keeps the job open after the shell is done,
      # which is the shape of a step that sits until its 120-minute cap
      ( cd "$SRC" && setsid nohup .venv/bin/python scripts/live_two_device_match.py --base-url "$LIVE_URL" \
          --code "$CODE" --out "$LIVE_OUT" ) > "results/$PERSONA/live-script.log" 2>&1 < /dev/null &
      SCRIPT_PID=$!
      echo "== live: the other side started (pid $SCRIPT_PID) for code $CODE"
      stamp "other side started"
    fi
    DONE=""
    for i in $(seq 1 150); do
      sleep 5
      adb logcat -d > /tmp/lc-live.txt 2>/dev/null
      if [ "$i" -gt 2 ] && awk -v s="$START_TS" 'length($2)==12 && ($1"T"$2) >= s' /tmp/lc-live.txt \
           | grep -qE "All tests passed|Some tests failed"; then DONE="yes"; break; fi
    done
    kill $SHOTSL 2>/dev/null || true
    adb logcat -d > "results/$PERSONA/integration-test-live.log" 2>&1
    adb exec-out screencap -p > "results/$PERSONA/live.png" 2>/dev/null
    stamp "probe finished: ${DONE:-no result line in 750 s}"
    echo "live finished: ${DONE:-no result line in 750 s}"
    grep -aE "PROBE LIVE|All tests passed|Some tests failed" "results/$PERSONA/integration-test-live.log" \
      | sed -e 's/^.*I flutter : //' | cut -c1-400 | tail -150
    if [ -n "$SCRIPT_PID" ]; then
      echo "== live: waiting for the other side to finish"
      for i in $(seq 1 60); do kill -0 "$SCRIPT_PID" 2>/dev/null || break; sleep 5; done
      stamp "closing the other side"
      kill "$SCRIPT_PID" 2>/dev/null || true
      pkill -f live_two_device_match.py 2>/dev/null || true
      kill -- -"$SCRIPT_PID" 2>/dev/null || true
      stamp "other side closed"
      echo "== live: the other side said:"
      tail -40 "results/$PERSONA/live-script.log" 2>/dev/null
    fi
  }
  # The published server sleeps after a few minutes idle on the free plan, and a cold server measures its own cold
  # start instead of the app. Wake it, time the wake, and print both: the seconds are a number the plan needs.
  # A probe-only round: the build produced one harness (integration-test-probe.apk) and none of the suites, so the
  # round runs the probe passes and nothing else. A missing suite APK is otherwise a broken build and must fail, which
  # is why this is decided by the artifact set and not by a marker someone has to remember to add.
  if [ -f integration-test-probe.apk ] && [ ! -f integration-test-rows.apk ] && [ ! -f integration-test-screens.apk ]; then
    echo "== probe-only round: one harness built, so only the probe passes run (no server, no suites)"
    probe_test integration-test-probe.apk probe || echo "== probe: did not run"
    probe_test integration-test-probe.apk probe_reduced reduced || echo "== reduced-motion probe did not run"
    probe_test integration-test-probe.apk probe100 "" 1.0 || echo "== the 100% probe did not run"
    kill "$LOGCAT_PID" 2>/dev/null || true
    pkill -f "adb logcat -v time" 2>/dev/null || true
    exit $FAILED
  fi
  SERVER_URL="${SERVER_URL:-https://chess-platform-production-5a1bcb75.up.railway.app}"
  WAKE_START=$(date +%s); CODE=000
  for i in $(seq 1 24); do
    CODE=$(curl -s -o /dev/null -m 20 -w '%{http_code}' "$SERVER_URL/healthz" 2>/dev/null || echo 000)
    [ "$CODE" = "200" ] && break
    sleep 5
  done
  echo "== server: $SERVER_URL/healthz -> $CODE after $(( $(date +%s) - WAKE_START ))s (attempt ${i})"
  device_test integration-test.apk app
  device_test integration-test-rows.apk rows
  # The ten server cases by name, as they ran: a count of "+5 ~10" says nothing about which row is still untested.
  echo "== rows: the cases the suite reported"
  grep -aoE "(C[0-9]+): [^\"]{0,80}" "results/$PERSONA/integration-test-rows.log" 2>/dev/null | sort -u | head -30
  device_test integration-test-screens.apk screens
  # Opt-in only: `.live-match` in the repo root runs the live case. Every run since this step was added has sat in the
  # job until its 120-minute cap (53215769096 was cancelled at exactly 01:33:44Z, 120 minutes after its job started),
  # so the case does not run by default until that is understood.
  if [ -f .live-match ]; then
    live_test || echo "== live: the match case did not run"
  else
    echo "== live: skipped (no .live-match in the repo root)"
  fi
  if [ -f .probe-academy ]; then
    echo "== academy probe (widget tree, from the probe case the build job adds)"
    probe_test integration-test-probe.apk probe || echo "== academy probe: no probe apk in the artifact"
    # The same case against a build that also carries libstockfish.so: the loader prefers it, so the ENGINE line says
    # which engine the app actually starts when 16.1 is present. The build job adds that file for x86_64 only, which is
    # the emulator's ABI; the first probe above proves the fallback, this one proves the preference.
    if [ -f integration-test-probe16.apk ]; then
      echo "== engine probe (the same case, with libstockfish.so in the build)"
      probe_test integration-test-probe16.apk probe16 || echo "== engine probe: probe16 did not run"
    else
      echo "== engine probe: no integration-test-probe16.apk in the artifact (16.1 was not built for x86_64)"
    fi
    # the same case with the phone's animations off: the victory burst must draw nothing there
    echo "== fireworks probe under the phone's reduce-motion switch"
    probe_test integration-test-probe.apk probe_reduced reduced || echo "== reduced-motion probe did not run"
    # The owner asked for the same screen at 100% and at 150% on a 360 dp phone, to settle a layout question with a
    # measurement instead of an impression: the same probe, a third time, at the phone's normal text size.
    echo "== the same probe at 100% text on 360 dp, for the comparison picture"
    probe_test integration-test-probe.apk probe100 "" 1.0 || echo "== the 100% probe did not run"
  fi
  chat_test || FAILED=1
  kill "$LOGCAT_PID" 2>/dev/null || true
  pkill -f "adb logcat -v time" 2>/dev/null || true
  exit $FAILED
fi
adb logcat -c
adb shell monkey -p "$APP_ID" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1
# A screenshot taken before the first real frame looks like a blank app. Wait for the tree to grow past the bare
# shell (eight tabs, 18 nodes) or 30 s, keep that first frame, and say which of the two it was.
python3 scripts/android/first_frame.py "$APP_ID" "$PERSONA" || true
[ -n "${REPLAY_TRACES:-}" ] || python3 scripts/fixtures.py start --app-id "$APP_ID" --platform android
# map=changes: what changed since the kept map of this app, with no model. The robot maps the app
# (scripts/android/crawl.py), scripts/map_diff.py compares it with traces/<app>/map.json, then the
# kept traces of replay_traces, if any, replay once each below: a trace that still passes went
# through screens that did not change. No agent is called (docs/dashboard.md, "Only what changed")
if [ "${MAP:-none}" = changes ]; then
  CHANGES_DIR="results/$PERSONA/changes-map"
  ECR_REAL_ADB="$(command -v adb)"; export ECR_REAL_ADB   # the shim's real adb: without it the robot sees nothing
  PATH="$PWD/scripts/android/shim:$PATH" python3 scripts/android/crawl.py "$CHANGES_DIR" --app-id "$APP_ID" --persona "$PERSONA" || true
  KEPT=$(python3 scripts/map_diff.py find --app-id "$APP_ID" --traces "${REPLAY_TRACES:-traces}" 2>/dev/null)
  if [ -n "$KEPT" ]; then
    python3 scripts/map_diff.py compare "$KEPT" "$CHANGES_DIR" || true
  else
    python3 scripts/map_diff.py save "$CHANGES_DIR" --app-id "$APP_ID" --out "results/$PERSONA/map.json" || true
    echo "changes: no kept map for this app yet. This run's map is results/$PERSONA/map.json in the encrypted results: commit it as traces/<app>/map.json"
  fi
  REPLAY_TIMES=1   # a check of what changed, not a measure of flakiness
  [ -n "${REPLAY_TRACES:-}" ] || { echo "Changes checked, $(find "results/$PERSONA" -type f | wc -l) files"; exit 0; }
fi
# Replays only (replay_traces): the traces kept in that folder for this persona are replayed on this
# phone, several times, with no agent and no model key (scripts/replay_set.py, docs/replay.md)
if [ -n "${REPLAY_TRACES:-}" ]; then
  # repair: "3" or "3, public" (scripts/repair.py): proposals of the agent, checked by ecr repair
  REPAIR_N=$(printf '%s' "${REPAIR:-}" | tr -cd '0-9' | cut -c1); case "${REPAIR:-}" in *public*) export PUBLIC_PROPOSALS=true ;; esac
  [ -n "$REPAIR_N" ] && [ "$REPAIR_N" != 0 ] && { source scripts/llm_env.sh || exit 1; }
  python3 scripts/replay_set.py "$REPLAY_TRACES" --persona "$PERSONA" --ecr .ecr --out "results/$PERSONA" \
    --times "${REPLAY_TIMES:-20}" --closed-group "${REPLAY_CLOSED_GROUP:-}" --apk app.apk --repair "${REPAIR_N:-0}" || true   # never fails the run
  echo "Replays finished, $(find "results/$PERSONA" -type f | wc -l) files"
  # What the run proves, and the exit code when FAIL_ON asks for one (docs/ci.md)
  python3 scripts/run_facts.py "results/$PERSONA" --persona "$PERSONA" --platform android --app-id "$APP_ID"
  exit $?
fi
# Optional pre-run positioning (docs/fixtures.md): skipped when map=robot runs with no model
if [ "${MAP:-none}" != robot ] && [ -f scripts/setup_stage.sh ]; then
  ECR_REAL_ADB="$(command -v adb)" bash scripts/setup_stage.sh android || exit 1
fi
# 4. Optional screen recording, kept in results/ (encrypted like the rest)
REC=""
if [ "${RECORD_VIDEO:-false}" = true ]; then
  adb shell settings put system show_touches 1
  SZ=$(adb shell wm size | grep -oE '[0-9]+x[0-9]+' | tail -1); W=${SZ%x*}; H=${SZ#*x}
  RW=$((W * 2 / 3 / 16 * 16)); RH=$((H * RW / W / 16 * 16))   # 2/3 size, multiples of 16 for the encoder
  rm -f /tmp/stop-rec
  # screenrecord stops at 180 s: chain files until the agent is done
  ( i=0; opt="--size ${RW}x${RH}"
    while [ ! -f /tmp/stop-rec ] && [ $i -lt 40 ]; do
      i=$((i + 1)); t0=$(date +%s)
      adb shell screenrecord $opt --bit-rate 4000000 --time-limit 180 "/data/local/tmp/rec_$(printf %02d $i).mp4"   # out of the shared storage: the app's gallery would show it
      [ $(($(date +%s) - t0)) -lt 3 ] && opt=""   # size refused: native size
    done ) &
  REC=$!
fi
# 5. The agent: only the listed tools, nothing else (another model API if llm_base_url is set).
# Its adb goes through scripts/android/shim/adb, which notes each tap and runs the real adb:
# scripts/ecr_trace.py turns these notes into a path that replays with no model.
# With map=robot or robot+agent, a robot with no model maps the screens first (scripts/android/crawl.py);
# with robot+agent, an agent is called only when the robot met a form it could not pass.
ECR_REAL_ADB="$(command -v adb)"
export ECR_REAL_ADB
# The app under test writes the text this agent reads, so a tool grant is a trust boundary.
# Read is the files the briefs name (not the workspace: .git/config holds a token), writes stay
# in results/. No `cat`: Read covers the same files.
ALLOWED="Bash(adb:*),Bash(python3 scripts/android/screen.py:*),Bash(python3 scripts/android/type.py:*),Bash(sleep:*),Bash(ls:*),Bash(mkdir:*),Read(AGENT_BRIEF.md),Read(briefs/**),Read(personas.json),Read(bug_report.md),Read(test_account.md),Read(results/**),Write(./results/**),Edit(./results/**)"
SETTINGS="Device: ${DEVICE}, font scale x${FONT_SCALE:-1.0}, theme ${THEME:-light}${A11Y}, language $LOCALE."
# shellcheck source=scripts/tester_env.sh
source scripts/tester_env.sh
SETTINGS="$SETTINGS$ACCOUNT_NOTE"
CODE=0
# One agent: agent_run <model> <max turns> <prompt>. Claude Code, Codex CLI with model codex:<model>,
# Gemini CLI with model gemini:<model> or OpenCode with model opencode:<provider>/<model> (scripts/llm_env.sh
# sets AGENT_CLI): scripts/codex_agent.py, gemini_agent.py and opencode_agent.py give them the same commands and files.
# shellcheck disable=SC2086  # BUDGET_ARGS is two words or none
agent_run() {
  if [ "${AGENT_CLI:-claude}" = codex ]; then
    PATH="$PWD/scripts/android/shim:$PATH" python3 scripts/codex_agent.py --model "${CODEX_MODEL:-}" --max-turns "$2" \
      --allowed "$ALLOWED" --events results/agent-events.jsonl --prompt "$3" \
      > results/agent-output.json 2> results/agent-errors.txt
  elif [ "${AGENT_CLI:-claude}" = gemini ]; then
    PATH="$PWD/scripts/android/shim:$PATH" python3 scripts/gemini_agent.py --model "${GEMINI_MODEL:-}" --max-turns "$2" \
      --allowed "$ALLOWED" --events results/agent-events.jsonl --prompt "$3" \
      > results/agent-output.json 2> results/agent-errors.txt
  elif [ "${AGENT_CLI:-claude}" = opencode ]; then
    PATH="$PWD/scripts/android/shim:$PATH" python3 scripts/opencode_agent.py --model "$OPENCODE_MODEL" --max-turns "$2" \
      --allowed "$ALLOWED" --events results/agent-events.jsonl --prompt "$3" \
      > results/agent-output.json 2> results/agent-errors.txt
  else
    PATH="$PWD/scripts/android/shim:$PATH" claude -p "$3" \
      --model "$1" --max-turns "$2" $BUDGET_ARGS --output-format json --tools "$AGENT_TOOLS" --allowedTools "$ALLOWED" --system-prompt "$AGENT_SYSTEM_PROMPT" \
      > results/agent-output.json 2> results/agent-errors.txt
  fi
}
# The map maker's agent, for the forms the robot could not pass: map_agent <model> <folder>
map_agent() {
  local model=$1 dir=$2
  mkdir -p "$dir"
  PROGRESS_LOG="${ROBOT_LOG%.jsonl}-agent.jsonl"; : > "$PROGRESS_LOG"
  ECR_ACTION_LOG="$PWD/$dir/actions.tsv"; export ECR_ACTION_LOG; : > "$ECR_ACTION_LOG"
  adb shell am force-stop "$APP_ID"; adb shell pm clear "$APP_ID" >/dev/null   # a clean start, as the trace's launchApp
  adb shell monkey -p "$APP_ID" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1; sleep 6
  agent_run "$model" 200 "Read briefs/map.md and personas.json. A robot with no model already mapped this app: results/$PERSONA/report.md lists the screens it found and, under 'Forms the robot could not pass', the forms where it stopped. Do not map again what it found: go to each of those forms, find what they need to go further (test data only) and map the screens behind them. Your folder is $dir: take screenshots with python3 scripts/android/screen.py $dir NN, and write report.md and findings.json there. PERSONA=$PERSONA PLATFORM=android APP_ID=$APP_ID. $SETTINGS"
  CODE=$?
  python3 scripts/agent_status.py results/agent-output.json results/agent-errors.txt "$PERSONA" || true
  python3 scripts/ecr_trace.py "$dir" --persona "$PERSONA" --app-id "$APP_ID" --agent-output results/agent-output.json || true
}
case "${MAP:-none}" in
  robot|robot+agent|robot+haiku)
    # The robot goes back over its screens on purpose: its notes serve for crashes only, and an agent starts new ones
    ROBOT_LOG="$PROGRESS_LOG"
    LOOP_LIMIT=0 PATH="$PWD/scripts/android/shim:$PATH" python3 scripts/android/crawl.py "results/$PERSONA" --app-id "$APP_ID" --persona "$PERSONA" || true
    BLOCKED=$(python3 -c 'import json,sys; print(len(json.load(open(sys.argv[1])).get("blocked", [])))' "results/$PERSONA/findings.json" 2>/dev/null || echo 0)
    if [ "$MAP" != robot ] && [ "$BLOCKED" -gt 0 ]; then
      source scripts/llm_env.sh || exit 1
      AGENT_DIR="results/$PERSONA/agent"
      # robot+haiku: Haiku tries the forms first; the model input (Sonnet by default) is
      # called only when Haiku opened no screen the robot had not found
      # (with Codex or OpenCode, no Haiku step: the model input does it all)
      if [ "$MAP" = robot+haiku ] && [ -z "${LLM_BASE_URL:-}" ] && [ "${MODEL:-sonnet}" != haiku ] && [ "${AGENT_CLI:-claude}" = claude ]; then
        map_agent haiku "$AGENT_DIR"
        NEW=$(python3 scripts/map_stats.py "results/$PERSONA" --agent-output results/agent-output.json --new-by-agent 2>/dev/null || echo 0)
        if [ "${NEW:-0}" -gt 0 ]; then
          echo "map: Haiku opened $NEW more screens, no larger model called"
        else
          echo "map: Haiku opened no new screen, the forms go to ${MODEL:-sonnet}"
          mv "$AGENT_DIR" "results/$PERSONA/agent-haiku"; mv results/agent-output.json results/agent-output-haiku.json
          map_agent "${MODEL:-sonnet}" "$AGENT_DIR"
        fi
      else
        map_agent "${MODEL:-sonnet}" "$AGENT_DIR"
      fi
    elif [ "$MAP" != robot ]; then
      echo "map: the robot passed every form, no agent called"
    fi
    python3 scripts/map_stats.py "results/$PERSONA" --agent-output results/agent-output.json --haiku-output results/agent-output-haiku.json || true ;;
  *)
    source scripts/llm_env.sh || exit 1
    ECR_ACTION_LOG="$PWD/results/$PERSONA/actions.tsv"
    export ECR_ACTION_LOG
    : > "$ECR_ACTION_LOG"
    # a free Gemini key allows 5 to 15 requests a minute: the local proxy paces them (scripts/gemini_pacer.py)
  case "${MODEL:-}" in gemini*) export GEMINI_PACER="${GEMINI_PACER:-1}" GEMINI_PACER_RATE="${GEMINI_PACER_RATE:-12}" ;; esac
  agent_run "${MODEL:-sonnet}" 400 "Read $BRIEF and personas.json, then do the mission until the final report. PERSONA=$PERSONA PLATFORM=android APP_ID=$APP_ID. $SETTINGS Report anything that does not fit this screen (cut text, off-screen buttons, broken layout)."
    CODE=$?
    python3 scripts/agent_status.py results/agent-output.json results/agent-errors.txt "$PERSONA" || true
    python3 scripts/ecr_trace.py "results/$PERSONA" --persona "$PERSONA" --app-id "$APP_ID" --agent-output results/agent-output.json || true   # never fails the run
    # When traces are kept for this persona and app (traces/<app>/<persona>/): did the agent reach their last screen?
    python3 scripts/goal_check.py "results/$PERSONA" --persona "$PERSONA" --app-id "$APP_ID" || true
    ;;
esac
if [ -n "$REC" ]; then
  touch /tmp/stop-rec; adb shell pkill -INT screenrecord; sleep 4; kill "$REC" 2>/dev/null
  mkdir -p "results/$PERSONA/video"
  for f in $(adb shell ls /data/local/tmp/ | tr -d '\r' | grep '^rec_'); do adb pull "/data/local/tmp/$f" "results/$PERSONA/video/" >/dev/null 2>&1; done
fi
# 6. Optional: the path just written is replayed on the same phone, with no model (docs/replay.md)
if [ "${REPLAY_PATH:-false}" = true ]; then
  for d in "results/$PERSONA" "results/$PERSONA"/map-* "results/$PERSONA/agent"; do
    [ -f "$d/trace.json" ] && { python3 scripts/ecr_replay.py "$d" --ecr .ecr --persona "$PERSONA" || true; }   # never fails the run
  done
fi
echo "Agent finished (exit $CODE), $(find "results/$PERSONA" -type f | wc -l) files"
# 7. What the run proves, and the exit code when FAIL_ON asks for one (docs/ci.md).
# The robot (map=robot) runs no agent: only the app is judged
AGENT_SAID=""; [ -f results/agent-output.json ] && AGENT_SAID="--agent-output results/agent-output.json --agent-errors results/agent-errors.txt"
if [ -n "$AGENT_SAID" ] && [ "$APP_ID" = com.example.tinytodo ]; then   # its bugs are known: how many were reported, as numbers
  python3 scripts/score_demo.py "results/$PERSONA" --one || true
fi
# shellcheck disable=SC2086  # four words or none
python3 scripts/run_facts.py "results/$PERSONA" --persona "$PERSONA" --platform android --app-id "$APP_ID" --robot-notes "${ROBOT_LOG:-}" $AGENT_SAID

# 8. Close the log stream opened at the top, then keep the lines that name a failure.
kill "$LOGCAT_PID" 2>/dev/null || true
pkill -f "adb logcat -v time" 2>/dev/null || true
sleep 1
grep -iE 'flutter|AndroidRuntime|FATAL|Exception' "results/$PERSONA/logcat.txt" 2>/dev/null | tail -300 > "results/$PERSONA/logcat-key.txt" || true
echo "logcat kept: $(wc -l < "results/$PERSONA/logcat.txt" 2>/dev/null || echo 0) lines"
