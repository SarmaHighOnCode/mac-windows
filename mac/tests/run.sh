#!/bin/bash
# Plain-bash tests for mac/lib.sh and mac/macscreen.sh. Run: bash mac/tests/run.sh
HERE="$(cd "$(dirname "$0")" && pwd)"
. "$HERE/../lib.sh"

PASS=0; FAIL=0
TMP="$(mktemp -d "${TMPDIR:-/tmp}/macscreen-test.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

assert_eq() {
  if [ "$2" = "$3" ]; then PASS=$((PASS+1)); echo "ok   $1"
  else FAIL=$((FAIL+1)); echo "FAIL $1"; echo "     expected: [$2]"; echo "     actual:   [$3]"; fi
}
has_line() { printf '%s\n' "$1" | grep -qxF -- "$2" && echo yes || echo no; }

# --- display detection
assert_eq "native resolution from fixture" "2560x1600" \
  "$(ms_native_resolution "$(cat "$HERE/fixtures/sp-displays-m1air.txt")")"
ms_native_resolution "nonsense" >/dev/null; assert_eq "native resolution of nonsense returns 1" 1 $?

# --- config
MACSCREEN_CONFIG="$TMP/missing" ms_load_config 2>/dev/null; assert_eq "missing config returns 2" 2 $?

cat > "$TMP/config" <<'EOF'
HOST=rog
HOST_IP=172.20.10.2
APP="Virtual Display"
RES=2560x1600
FPS=60
BITRATE=40000
EOF
MACSCREEN_CONFIG="$TMP/config"; export MACSCREEN_CONFIG
ms_load_config; assert_eq "config loads" 0 $?
assert_eq "app keeps its space" "Virtual Display" "$APP"

echo 'HOST_IP=$(touch '"$TMP"'/pwned)' > "$TMP/evil"; echo 'APP=x' >> "$TMP/evil"
MACSCREEN_CONFIG="$TMP/evil" ms_load_config
[ -e "$TMP/pwned" ] && r=ran || r=not-run
assert_eq "config is parsed, not executed" "not-run" "$r"
MACSCREEN_CONFIG="$TMP/config" ms_load_config

CMD="$(ms_build_command)"
for want in stream 172.20.10.2 "Virtual Display" 2560x1600 60 40000; do
  assert_eq "command has line '$want'" yes "$(has_line "$CMD" "$want")"
done
assert_eq "command never uses the host name" no "$(has_line "$CMD" rog)"

for want in --video-codec HEVC --display-mode fullscreen --audio-on-host --capture-system-keys never \
            --no-hdr --no-yuv444 --absolute-mouse --vsync --frame-pacing; do
  assert_eq "command has flag '$want'" yes "$(has_line "$CMD" "$want")"
done
YUV444=yes; assert_eq "YUV444=yes gives --yuv444" yes "$(has_line "$(ms_build_command)" --yuv444)"; YUV444=""

# --- hotspot range and Wi-Fi
for ip in 172.20.10.1 172.20.10.9 172.20.10.15; do
  ms_ip_in_hotspot "$ip"; assert_eq "$ip is hotspot" 0 $?
done
for ip in 172.20.10.16 172.20.10.100 10.0.0.5 172.20.1.5 ""; do
  ms_ip_in_hotspot "$ip"; assert_eq "'$ip' is not hotspot" 1 $?
done
w="$(ms_wifi_check "$(cat "$HERE/fixtures/sp-airport-5ghz.txt")")";  assert_eq "5 GHz passes" Pass "${w%%|*}"
w="$(ms_wifi_check "$(cat "$HERE/fixtures/sp-airport-24ghz.txt")")"; assert_eq "2.4 GHz warns" Warn "${w%%|*}"
w="$(ms_wifi_check "")"; assert_eq "empty Wi-Fi warns" Warn "${w%%|*}"
pin="$(ms_random_pin)"; case "$pin" in [0-9][0-9][0-9][0-9]) r=ok ;; *) r="$pin" ;; esac
assert_eq "PIN is 4 digits" ok "$r"

# --- connect
MS="$HERE/../macscreen.sh"
before="$(pgrep -x caffeinate | wc -l | tr -d ' ')"
out="$(/bin/bash "$MS" connect --dry-run 2>&1)"; rc=$?
assert_eq "dry-run exits 0" 0 $rc
case "$out" in *"stream 172.20.10.2 Virtual\ Display"*) r=yes ;; *) r="$out" ;; esac
assert_eq "dry-run prints the command" yes "$r"
assert_eq "dry-run starts no caffeinate" "$before" "$(pgrep -x caffeinate | wc -l | tr -d ' ')"

out="$(MACSCREEN_MOONLIGHT=/nonexistent /bin/bash "$MS" connect 2>&1)"; rc=$?
assert_eq "missing Moonlight exits 2" 2 $rc
assert_eq "missing Moonlight message" "Moonlight is not installed. Run: macscreen.sh install" "$out"

sed 's/^HOST=.*/HOST=192.0.2.1/; s/^HOST_IP=.*/HOST_IP=192.0.2.1/' "$TMP/config" > "$TMP/unreach"
printf '#!/bin/bash\nexit 0\n' > "$TMP/fake-moonlight"; chmod +x "$TMP/fake-moonlight"
t0=$(date +%s)
out="$(MACSCREEN_CONFIG="$TMP/unreach" MACSCREEN_MOONLIGHT="$TMP/fake-moonlight" /bin/bash "$MS" connect 2>&1)"; rc=$?
t1=$(date +%s)
assert_eq "unreachable exits 2" 2 $rc
case "$out" in "Cannot reach the ROG"*) r=yes ;; *) r="$out" ;; esac
assert_eq "unreachable message" yes "$r"
[ $((t1 - t0)) -le 5 ] && r=yes || r="$((t1 - t0)) s"
assert_eq "unreachable within 5 s" yes "$r"
assert_eq "unreachable leaves no caffeinate" "$before" "$(pgrep -x caffeinate | wc -l | tr -d ' ')"

# --- init from pasted lines keeps the space in APP and detects RES
out="$(printf 'HOST=X\r\nHOST_IP=172.20.10.3\r\nAPP="Mac Screen"\r\nRES=1x1\r\nFPS=60\r\nBITRATE=40000\r\n' | MACSCREEN_CONFIG="$TMP/pasted" /bin/bash "$MS" init - 2>&1)"
MACSCREEN_CONFIG="$TMP/pasted" ms_load_config
assert_eq "init - sets HOST_IP" 172.20.10.3 "$HOST_IP"
assert_eq "init - keeps APP" "Mac Screen" "$APP"
assert_eq "init - replaces RES with native" 2560x1600 "$RES"

# --- monitor parsers
F="$HERE/fixtures"
ML="$(cat "$F/moonlight-session.txt")"
assert_eq "stream state: last marker Starting" streaming "$(ms_stream_state "$ML")"
assert_eq "stream state: last marker Stopping" idle "$(ms_stream_state "$(printf '%s\n' "$ML" | sed '$d')")"
assert_eq "stream state: empty log" idle "$(ms_stream_state "")"
st="$(ms_session_stats "$ML")"
case "$st" in *'"fps_in":60.25'*'"net_ms":8,"net_var_ms":1'*'"render_ms":1.19'*) r=yes ;; *) r="$st" ;; esac
assert_eq "session stats: last block wins" yes "$r"
assert_eq "session stats: none" "" "$(ms_session_stats "no stats here")"
assert_eq "therm normal" normal "$(ms_therm_state "$(cat "$F/pmset-therm-normal.txt")")"
assert_eq "therm limited" "limited 70" "$(ms_therm_state "$(cat "$F/pmset-therm-limited.txt")")"
assert_eq "power AC" "AC 100" "$(ms_power_state "$(cat "$F/pmset-batt-ac.txt")")"
assert_eq "power battery" "Battery 18" "$(ms_power_state "$(cat "$F/pmset-batt-low.txt")")"
assert_eq "wifi info 5 GHz" "5GHz 149 960 -42" "$(ms_wifi_info "$(cat "$F/sp-airport-5ghz.txt")")"
assert_eq "wifi info 2.4 GHz" "2GHz 6 144 -42" "$(ms_wifi_info "$(cat "$F/sp-airport-24ghz.txt")")"
assert_eq "wifi info empty" "- - - -" "$(ms_wifi_info "")"
assert_eq "no warnings" "" "$(ms_warnings 1 normal AC 100 5GHz)"
assert_eq "all warnings" "memory thermal battery wifi" "$(ms_warnings 4 "limited 70" Battery 18 2GHz)"
assert_eq "battery 20% on battery is fine" "" "$(ms_warnings 1 normal Battery 20 5GHz)"
assert_eq "json line" '{"ts":"T","event":"e","a":1}' "$(ms_json_line T e '"a":1')"
assert_eq "html escape" '&lt;b&gt; &amp; &quot;' "$(ms_html '<b> & "')"

# --- monitor once (fake Moonlight process = a renamed sleep, fixture log)
mkdir -p "$TMP/ml" "$TMP/mlog" "$TMP/mstate"
ln -s /bin/sleep "$TMP/FakeMoonlight"; "$TMP/FakeMoonlight" 120 & FAKE_PID=$!
cp "$F/moonlight-session.txt" "$TMP/ml/Moonlight-1.log"
menv() { MACSCREEN_MOONLIGHT_LOGDIR="$TMP/ml" MACSCREEN_LOG_DIR="$TMP/mlog" MACSCREEN_STATE_DIR="$TMP/mstate" \
  MACSCREEN_MOONLIGHT_PROC=FakeMoonlight MACSCREEN_NO_NOTIFY=1 MACSCREEN_NO_CAFFEINATE=1 "$@"; }
out="$(menv /bin/bash "$MS" monitor once 2>&1)"
assert_eq "monitor once: streaming" streaming "$out"
J="$TMP/mlog/$(date +%Y-%m-%d).jsonl"
grep -q '"event":"session_start"' "$J" && r=yes || r=no; assert_eq "monitor logs session_start" yes "$r"
grep -q '"event":"sample".*"mem_pressure":[124]' "$J" && r=yes || r=no; assert_eq "monitor logs a sample" yes "$r"
grep -q 'Streaming' "$TMP/mstate/dashboard.html" && r=yes || r=no; assert_eq "dashboard says Streaming" yes "$r"
printf '00:00:01 - SDL Info (0): Stopping video stream...\n' >> "$TMP/ml/Moonlight-1.log"
out="$(menv env MACSCREEN_PREV_STATE=streaming /bin/bash "$MS" monitor once 2>&1)"
assert_eq "monitor once: idle after stop" idle "$out"
grep -q '"event":"session_end","fps_in":60.25' "$J" && r=yes || r=no; assert_eq "session_end has stats" yes "$r"
grep -q '60.25' "$TMP/mstate/dashboard.html" && r=yes || r=no; assert_eq "dashboard shows last fps" yes "$r"
n=$(wc -l < "$J" | tr -d ' ')
out="$(menv /bin/bash "$MS" monitor once 2>&1)"
assert_eq "idle writes no log line" "$n" "$(wc -l < "$J" | tr -d ' ')"
{ kill "$FAKE_PID"; wait "$FAKE_PID"; } 2>/dev/null
out="$(menv /bin/bash "$MS" monitor once 2>&1)"
assert_eq "no Moonlight process: idle" idle "$out"

# --- LaunchAgent plist, not loaded when the user says no
out="$(echo n | MACSCREEN_PLIST="$TMP/agent.plist" MACSCREEN_LOG_DIR="$TMP/mlog" /bin/bash "$MS" monitor install 2>&1)"
plutil -lint "$TMP/agent.plist" >/dev/null 2>&1 && r=yes || r=no; assert_eq "plist is valid" yes "$r"
grep -q '<string>Background</string>' "$TMP/agent.plist" && r=yes || r=no; assert_eq "plist runs at background priority" yes "$r"
case "$out" in *"Not started"*) r=yes ;; *) r="$out" ;; esac; assert_eq "install asks before starting" yes "$r"

echo
echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
