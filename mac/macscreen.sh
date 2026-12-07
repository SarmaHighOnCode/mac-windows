#!/bin/bash
# MacScreen, Mac side. Usage: macscreen.sh <init|install|pair|connect [--dry-run]|doctor|app|monitor ...|dashboard>
# Runs on the stock /bin/bash 3.2.
MS_DIR="$(cd "$(dirname "$0")" && pwd)"
MS_REPO="$(cd "$MS_DIR/.." && pwd)"
. "$MS_DIR/lib.sh"

usage() {
  echo "Usage: macscreen.sh <init|install|pair|connect [--dry-run]|doctor|app|monitor [run|once|install|uninstall|status]|dashboard>" >&2
  exit 2
}

cmd_init() {
  # init [-] : read the six KEY=value lines pasted on stdin (output of `macscreen.ps1 handoff` on the ROG)
  local cfg block res
  cfg="$(ms_config_path)"
  [ -t 0 ] && echo "Paste the six lines from the ROG, then press Ctrl+D:" >&2
  block="$(grep -E '^(HOST|HOST_IP|APP|RES|FPS|BITRATE|YUV444)=' | tr -d '\r')"
  if [ -z "$block" ]; then echo "No HOST_IP/APP lines found." >&2; exit 2; fi
  # Keep a YUV444 choice made in an earlier config unless the new lines set one.
  if [ -f "$cfg" ] && ! printf '%s\n' "$block" | grep -q '^YUV444='; then
    block="$block
$(grep '^YUV444=' "$cfg")"
  fi
  res="$(ms_native_resolution "$(system_profiler SPDisplaysDataType 2>/dev/null)")"
  mkdir -p "$(dirname "$cfg")"
  if [ -n "$res" ]; then
    printf '%s\n' "$block" | sed "s/^RES=.*/RES=$res/" | grep -v '^$' > "$cfg"
  else
    printf '%s\n' "$block" | grep -v '^$' > "$cfg"
  fi
  echo "Wrote $cfg"
  cat "$cfg"
}

# IPv4 of this Mac on the interface that owns the default route, or nothing.
mac_ip() {
  local ifc
  ifc="$(route -n get default 2>/dev/null | awk '/interface:/{print $2}')"
  [ -n "$ifc" ] && ipconfig getifaddr "$ifc" 2>/dev/null
}

reachable() { nc -z -G 2 -w 2 "$HOST_IP" 47989 >/dev/null 2>&1; }

unreachable_hint() {
  local me
  me="$(mac_ip)"
  if ! ms_ip_in_hotspot "$me" || ! ms_ip_in_hotspot "$HOST_IP"; then
    echo "Both laptops must be on your iPhone hotspot (this Mac: ${me:-no network}, ROG: $HOST_IP)." >&2
    echo "Join the hotspot on both, run on the ROG: powershell -File windows\\macscreen.ps1 handoff \"Mac Screen\"" >&2
    echo "then paste its lines into: bash mac/macscreen.sh init -" >&2
  else
    echo "On the ROG run: powershell -File windows\\macscreen.ps1 start   (then try again)" >&2
  fi
}

load_args() {
  ARGS=()
  local a
  while IFS= read -r a; do ARGS[${#ARGS[@]}]="$a"; done <<EOF
$(ms_build_command)
EOF
}

cmd_connect() {
  local dry=no bin rc
  [ "${1:-}" = "--dry-run" ] && dry=yes
  ms_load_config || exit 2
  load_args
  if [ "$dry" = yes ]; then
    bin="$(ms_moonlight_bin)" || bin=Moonlight
    printf '%q ' "$bin" "${ARGS[@]}"; echo
    exit 0
  fi
  bin="$(ms_moonlight_bin)" || { echo "Moonlight is not installed. Run: macscreen.sh install" >&2; exit 2; }
  if ! reachable; then
    echo "Cannot reach the ROG at $HOST_IP (port 47989)." >&2
    unreachable_hint
    exit 2
  fi
  caffeinate -dis -w $$ &
  CAF=$!
  trap 'kill $CAF 2>/dev/null' EXIT INT TERM
  "$bin" "${ARGS[@]}"
  rc=$?
  exit $rc
}

cmd_pair() {
  local bin pin
  ms_load_config || exit 2
  bin="$(ms_moonlight_bin)" || { echo "Moonlight is not installed. Run: macscreen.sh install" >&2; exit 2; }
  if ! reachable; then
    echo "Cannot reach the ROG at $HOST_IP (port 47989)." >&2
    unreachable_hint
    exit 2
  fi
  pin="$(ms_random_pin)"
  echo "Pairing PIN: $pin"
  echo "On the ROG open https://localhost:47990 > PIN and type the number shown here."
  "$bin" pair "$HOST_IP" --pin "$pin"
}

cmd_install() {
  if bin="$(ms_moonlight_bin)"; then
    echo "Moonlight is already installed: $("$bin" --version 2>/dev/null | grep -i '^Moonlight')"
    exit 0
  fi
  if command -v brew >/dev/null 2>&1; then
    echo "This downloads and installs Moonlight with: brew install --cask moonlight"
    printf 'Continue? [y/N] '
    read -r ans
    case "$ans" in y|Y|yes) exec brew install --cask moonlight ;; esac
    echo "Not installed." >&2; exit 2
  fi
  echo "Download the .dmg from https://github.com/moonlight-stream/moonlight-qt/releases and drag Moonlight to Applications." >&2
  exit 2
}

DOC_FAIL=0
row() {  # row <Pass|Warn|Fail> <name> <detail> [fix]
  local tag
  case "$1" in Pass) tag="[ OK ]" ;; Warn) tag="[WARN]" ;; *) tag="[FAIL]"; DOC_FAIL=1 ;; esac
  printf '%s %-18s %s\n' "$tag" "$2" "$3"
  [ "$1" != Pass ] && [ -n "${4:-}" ] && printf '       fix: %s\n' "$4"
  return 0
}

cmd_doctor() {
  local bin ver me w
  if ms_load_config 2>/dev/null; then
    row Pass "Config" "$(ms_config_path) (ROG $HOST_IP, app \"$APP\")"
  else
    row Fail "Config" "missing or incomplete" "bash mac/macscreen.sh init"
  fi
  if bin="$(ms_moonlight_bin)"; then
    ver="$("$bin" --version 2>/dev/null | grep -i '^Moonlight')"
    row Pass "Moonlight" "${ver:-installed}"
  else
    row Fail "Moonlight" "not installed" "bash mac/macscreen.sh install"
  fi
  me="$(mac_ip)"
  if ms_ip_in_hotspot "$me"; then
    row Pass "On the hotspot" "this Mac is $me"
  else
    row Fail "On the hotspot" "this Mac is ${me:-offline}, not on 172.20.10.0/28" "join your iPhone hotspot (never public or shared Wi-Fi)"
  fi
  if [ -n "$HOST_IP" ]; then
    if ! ms_ip_in_hotspot "$HOST_IP"; then
      row Fail "ROG address" "HOST_IP $HOST_IP is not a hotspot address" "on the ROG: windows\\macscreen.ps1 handoff \"Mac Screen\", then: bash mac/macscreen.sh init -"
    elif reachable; then
      row Pass "ROG reachable" "$HOST_IP:47989 answers"
    else
      row Fail "ROG reachable" "$HOST_IP:47989 does not answer" "on the ROG: powershell -File windows\\macscreen.ps1 start"
    fi
  fi
  w="$(ms_wifi_check "$(system_profiler SPAirPortDataType 2>/dev/null)")"
  row "${w%%|*}" "Wi-Fi link" "${w#*|}" "stay close to the phone; use 5 GHz (iPhone: Maximize Compatibility off)"
  if pmset -g batt | grep -q "AC Power"; then
    row Pass "Power" "on AC"
  else
    row Warn "Power" "on battery ($(pmset -g batt | grep -o '[0-9]*%' | head -1))" "plug in the charger"
  fi
  [ "$DOC_FAIL" -eq 0 ] || exit 1
  exit 0
}

cmd_app() {
  local dest="$HOME/Applications/MacScreen.app" src
  src="$(mktemp "${TMPDIR:-/tmp}/macscreen-app.XXXXXX")"
  cat > "$src" <<EOF
set ms to "$MS_DIR/macscreen.sh"
try
  do shell script "/bin/bash " & quoted form of ms & " connect 2>&1"
on error errMsg number errNum
  if errNum is not -128 then display dialog errMsg with title "MacScreen" buttons {"OK"} default button 1 with icon caution
end try
EOF
  mkdir -p "$HOME/Applications"
  rm -rf "$dest"
  if osacompile -o "$dest" "$src"; then
    rm -f "$src"
    echo "Built $dest (drag it to the Dock)."
  else
    rm -f "$src"; echo "osacompile failed." >&2; exit 2
  fi
}

# ---------------- monitor, log and guard ----------------
MON_LOG_DIR="${MACSCREEN_LOG_DIR:-$HOME/Library/Logs/MacScreen}"
MON_STATE_DIR="${MACSCREEN_STATE_DIR:-$HOME/Library/Application Support/MacScreen}"
MON_ML_LOGS="${MACSCREEN_MOONLIGHT_LOGDIR:-/tmp}"
MON_PROC="${MACSCREEN_MOONLIGHT_PROC:-Moonlight}"
MON_LABEL=com.macscreen.monitor
MON_PLIST="${MACSCREEN_PLIST:-$HOME/Library/LaunchAgents/$MON_LABEL.plist}"
MON_PREV=idle; MON_STATE=idle; MON_DASH_STATE=""; MON_WIFI=""; MON_WIFI_AT=0; MON_CAF=""
MON_PRUNED_AT=0; MON_EVENTS=""; MON_LAST=""; MON_LAST_SESSION=""; MON_SEEDED=""

mon_now() { date +%Y-%m-%dT%H:%M:%S%z; }
mon_log() {  # mon_log <event> <json fields>
  mkdir -p "$MON_LOG_DIR"
  ms_json_line "$(mon_now)" "$1" "$2" >> "$MON_LOG_DIR/$(date +%Y-%m-%d).jsonl"
}
mon_event() {  # keep the last 12 events for the dashboard
  MON_EVENTS="$(date +%H:%M:%S)|$1|$2
$(printf '%s\n' "$MON_EVENTS" | head -11)"
}
mon_notify() {
  [ -n "${MACSCREEN_NO_NOTIFY:-}" ] && return 0
  osascript -e "display notification \"$(ms_json_str "$1")\" with title \"MacScreen\"" >/dev/null 2>&1
  return 0
}
# Warn at most once per 10 minutes per warning code.
mon_warn() {
  local code="$1" f="$MON_STATE_DIR/warned-$1" now last=0
  now=$(date +%s)
  [ -f "$f" ] && last="$(cat "$f" 2>/dev/null)"
  [ $((now - ${last:-0})) -lt 600 ] && return 0
  mkdir -p "$MON_STATE_DIR"; echo "$now" > "$f"
  mon_notify "$(ms_warning_text "$code")"
  mon_log warning "\"code\":\"$code\""
  mon_event warning "$(ms_warning_text "$code")"
}
mon_moonlight_log() { ls -t "$MON_ML_LOGS"/Moonlight-*.log 2>/dev/null | head -1; }
mon_wifi() {  # system_profiler takes seconds: cache 30 s. Sets MON_WIFI.
  local now; now=$(date +%s)
  if [ -z "$MON_WIFI" ] || [ $((now - MON_WIFI_AT)) -ge 30 ]; then
    MON_WIFI="$(ms_wifi_info "$(system_profiler SPAirPortDataType 2>/dev/null)")"; MON_WIFI_AT=$now
  fi
}

# One check, in this shell so state carries over. Sets MON_STATE (streaming|idle).
mon_tick() {
  local pid log state=idle stats p cpu rss pl therm pw src pct band chan rate rssi w fps
  pid="$(pgrep -x "$MON_PROC" | head -1)"
  log=""
  if [ -n "$pid" ]; then
    log="$(mon_moonlight_log)"
    # First check after start: show the previous session's numbers on the dashboard.
    if [ -z "$MON_SEEDED" ] && [ -n "$log" ]; then MON_LAST_SESSION="$(ms_session_stats "$(cat "$log")")"; fi
    MON_SEEDED=1
    [ -n "$log" ] && state="$(ms_stream_state "$(grep -E 'video stream' "$log")")"
  fi
  if [ "$state" = streaming ] && [ "$MON_PREV" != streaming ]; then
    mon_log session_start "\"moonlight_pid\":$pid"
    mon_event start "Stream started"
    # Keep the Mac awake while Moonlight runs (connect does this too; this covers the Moonlight app).
    if [ -z "${MACSCREEN_NO_CAFFEINATE:-}" ]; then caffeinate -dis -w "$pid" >/dev/null 2>&1 & MON_CAF=$!; fi
  fi
  if [ "$state" != streaming ] && [ "$MON_PREV" = streaming ]; then
    stats=""; [ -n "$log" ] && stats="$(ms_session_stats "$(cat "$log")")"
    mon_log session_end "$stats"
    fps="$(printf '%s' "$stats" | sed -n 's/.*"fps_in":\([0-9.]*\).*/\1/p')"
    mon_event end "Stream ended${fps:+, $fps fps received on average}"
    [ -n "$MON_CAF" ] && kill "$MON_CAF" 2>/dev/null; MON_CAF=""
    MON_LAST_SESSION="$stats"
  fi
  MON_PREV=$state; MON_STATE=$state
  [ "$state" = streaming ] || return 0
  p="$(ps -o %cpu=,rss= -p "$pid" 2>/dev/null)"
  cpu="$(echo $p | awk '{print $1}')"; rss="$(echo $p | awk '{printf "%d", $2/1024}')"
  pl="$(sysctl -n kern.memorystatus_vm_pressure_level 2>/dev/null)"
  therm="$(ms_therm_state "$(pmset -g therm 2>/dev/null)")"
  pw="$(ms_power_state "$(pmset -g batt 2>/dev/null)")"; src="${pw% *}"; pct="${pw#* }"
  mon_wifi; set -- $MON_WIFI; band=$1; chan=$2; rate=$3; rssi=$4
  mon_log sample "\"moonlight_cpu\":${cpu:-0},\"moonlight_mb\":${rss:-0},\"mem_pressure\":${pl:-1},\"thermal\":\"$therm\",\"power\":\"$src\",\"battery\":${pct:-0},\"wifi_band\":\"$band\",\"wifi_channel\":\"$chan\",\"wifi_rate\":\"$rate\",\"wifi_rssi\":\"$rssi\""
  MON_LAST="$cpu|$rss|$pl|$therm|$src|$pct|$band|$chan|$rate|$rssi"
  for w in $(ms_warnings "${pl:-1}" "$therm" "$src" "$pct" "$band"); do mon_warn "$w"; done
  return 0
}

mon_prune() {  # keep 14 days of logs; check hourly
  local now; now=$(date +%s)
  [ $((now - MON_PRUNED_AT)) -lt 3600 ] && return 0
  MON_PRUNED_AT=$now
  [ -d "$MON_LOG_DIR" ] && find "$MON_LOG_DIR" -name '*.jsonl' -type f -mtime +14 -delete 2>/dev/null
  return 0
}

mon_getf() {
  local v; v="$(printf '%s' "$MON_LAST_SESSION" | sed -n "s/.*\"$1\":\([0-9.]*\).*/\1/p")"
  echo "${v:-–}"
}

# A self-contained page (no server, no network port) that reloads itself every 5 s.
mon_dashboard() {
  local f="$MON_STATE_DIR/dashboard.html" state="$MON_STATE" cpu rss pl therm src pct band chan rate rssi
  local pill="" ptxt="Not streaming" plt evhtml="" t a m
  mkdir -p "$MON_STATE_DIR"
  IFS='|' read -r cpu rss pl therm src pct band chan rate rssi <<XEOF
$MON_LAST
XEOF
  if [ "$state" = streaming ]; then
    pill=ok; ptxt="Streaming"
    if [ -n "$(ms_warnings "${pl:-1}" "${therm:-normal}" "${src:-AC}" "${pct:-100}" "${band:--}")" ]; then
      pill=warn; ptxt="Streaming, with warnings"
    fi
  fi
  case "${pl:-}" in 1) plt=normal ;; 2) plt=warning ;; 4) plt=critical ;; *) plt="–" ;; esac
  while IFS='|' read -r t a m; do
    [ -n "$t" ] || continue
    evhtml="$evhtml<div class=\"ev\"><span class=\"t\">$(ms_html "$t")</span><span class=\"a\">$(ms_html "$a")</span><span>$(ms_html "$m")</span></div>"
  done <<XEOF
$MON_EVENTS
XEOF
  [ -n "$evhtml" ] || evhtml='<div class="empty">Nothing yet.</div>'
  cat > "$f.tmp" <<HTML
<!doctype html><html lang="en"><head><meta charset="utf-8"><meta http-equiv="refresh" content="5">
<meta name="viewport" content="width=device-width, initial-scale=1"><title>MacScreen Monitor (Mac)</title>
<style>
:root{--bg:#0d0f12;--panel:#15181d;--panel2:#1b1f25;--line:#262b33;--text:#e8eaed;--muted:#8b939e;--faint:#5b636e;--ok:#3ccf8e;--warn:#f2b84b;--bad:#ff6b6b}
@media (prefers-color-scheme: light){:root{--bg:#f5f6f8;--panel:#fff;--panel2:#f0f2f5;--line:#e1e4e8;--text:#15181d;--muted:#5b636e;--faint:#9aa1ab;--ok:#1a9d63;--warn:#b77a06;--bad:#d23f3f}}
*{box-sizing:border-box}html,body{margin:0;background:var(--bg);color:var(--text);font:14px/1.45 system-ui,-apple-system,sans-serif}
.wrap{max-width:1180px;margin:0 auto;padding:20px 16px 40px}header{display:flex;align-items:center;gap:14px;flex-wrap:wrap;margin-bottom:18px}
h1{font-size:20px;font-weight:600;margin:0}.pill{display:inline-flex;align-items:center;gap:8px;padding:5px 12px;border-radius:999px;background:var(--panel2);border:1px solid var(--line);font-weight:600;font-size:13px}
.dot{width:9px;height:9px;border-radius:50%;background:var(--faint)}.pill.ok .dot{background:var(--ok)}.pill.warn .dot{background:var(--warn)}.spacer{flex:1}.meta{color:var(--muted);font-size:12px}
.grid{display:grid;gap:14px;grid-template-columns:repeat(12,1fr)}.card{background:var(--panel);border:1px solid var(--line);border-radius:14px;padding:16px 18px;min-width:0}
.span4{grid-column:span 4}.span12{grid-column:span 12}@media (max-width:900px){.span4{grid-column:span 12}}
.label{color:var(--muted);font-size:12px;text-transform:uppercase;letter-spacing:.6px;font-weight:600}
.big{font-size:44px;font-weight:650;line-height:1.05;margin-top:6px;font-variant-numeric:tabular-nums}.big small{font-size:16px;color:var(--muted);font-weight:500;margin-left:4px}
.row{display:flex;justify-content:space-between;gap:10px;padding:7px 0;border-top:1px solid var(--line);font-variant-numeric:tabular-nums}.row span:first-child{color:var(--muted)}
.ev{display:grid;grid-template-columns:76px 90px 1fr;gap:10px;padding:8px 0;border-top:1px solid var(--line);font-size:13px}.ev .t{color:var(--faint)}.ev .a{font-weight:600}
.note{color:var(--faint);font-size:12px;margin-top:8px}.empty{color:var(--faint);padding:8px 0}
</style></head><body><div class="wrap">
<header><h1>MacScreen Monitor — Mac</h1><span class="pill $pill"><span class="dot"></span>$(ms_html "$ptxt")</span><span class="spacer"></span><span class="meta">Updated $(date +%H:%M:%S) · this Mac only, no network port</span></header>
<div class="grid">
<section class="card span4"><div class="label">Last session (Moonlight)</div><div class="big">$(ms_html "$(mon_getf fps_in)")<small>fps in</small></div>
<div class="row"><span>Decoded / shown</span><span>$(ms_html "$(mon_getf fps_decoded) / $(mon_getf fps_rendered)")</span></div>
<div class="row"><span>Network latency</span><span>$(ms_html "$(mon_getf net_ms)") ms</span></div>
<div class="row"><span>Decode time</span><span>$(ms_html "$(mon_getf decode_ms)") ms</span></div>
<div class="row"><span>Queue delay</span><span>$(ms_html "$(mon_getf queue_ms)") ms</span></div>
<div class="row"><span>Network drops</span><span>$(ms_html "$(mon_getf drop_net_pct)") %</span></div>
<div class="note">Moonlight 6.2.0 reports frame rates only when a session ends. During a stream use its overlay (Ctrl+Option+Shift+S) or the ROG dashboard. A still screen sends few frames; that is normal.</div></section>
<section class="card span4"><div class="label">Mac health</div>
<div class="row"><span>Memory pressure</span><span>$(ms_html "$plt")</span></div>
<div class="row"><span>Thermal</span><span>$(ms_html "${therm:-–}")</span></div>
<div class="row"><span>Power</span><span>$(ms_html "${src:-–} ${pct:-–}%")</span></div>
<div class="row"><span>Moonlight CPU</span><span>$(ms_html "${cpu:-–}") %</span></div>
<div class="row"><span>Moonlight memory</span><span>$(ms_html "${rss:-–}") MB</span></div></section>
<section class="card span4"><div class="label">Wi-Fi (Mac)</div><div class="big">$(ms_html "${rate:-–}")<small>Mbps</small></div>
<div class="row"><span>Band / channel</span><span>$(ms_html "${band:-–} / ${chan:-–}")</span></div>
<div class="row"><span>Signal</span><span>$(ms_html "${rssi:-–}") dBm</span></div>
<div class="note">Health and Wi-Fi are sampled only while streaming (Wi-Fi every 30 s).</div></section>
<section class="card span12"><div class="label">Events and warnings (since the monitor started)</div>$evhtml</section>
</div></div></body></html>
HTML
  mv -f "$f.tmp" "$f"
}

# One check + dashboard + pruning.
mon_step() {
  mon_tick
  if [ "$MON_STATE" = streaming ] || [ "$MON_DASH_STATE" != "$MON_STATE" ]; then mon_dashboard; fi
  MON_DASH_STATE="$MON_STATE"
  mon_prune
}

mon_plist() {
  cat <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>$MON_LABEL</string>
  <key>ProgramArguments</key><array><string>/bin/bash</string><string>$MS_DIR/macscreen.sh</string><string>monitor</string><string>run</string></array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>ThrottleInterval</key><integer>30</integer>
  <key>ProcessType</key><string>Background</string>
  <key>Nice</key><integer>10</integer>
  <key>LowPriorityIO</key><true/>
  <key>StandardErrorPath</key><string>$MON_LOG_DIR/monitor.err</string>
</dict></plist>
PLIST
}

mon_install() {
  mkdir -p "$(dirname "$MON_PLIST")" "$MON_LOG_DIR"
  mon_plist > "$MON_PLIST"
  plutil -lint "$MON_PLIST" >/dev/null || { echo "Bad plist: $MON_PLIST" >&2; exit 2; }
  echo "Wrote $MON_PLIST (runs: /bin/bash $MS_DIR/macscreen.sh monitor run, as you, low priority)."
  printf 'Start it now and at every login? [y/N] '
  read -r ans
  case "$ans" in
    y|Y|yes)
      launchctl bootout "gui/$(id -u)/$MON_LABEL" >/dev/null 2>&1
      launchctl bootstrap "gui/$(id -u)" "$MON_PLIST" && echo "Monitor running. Dashboard: bash mac/macscreen.sh dashboard" ;;
    *) echo "Not started. Run this again and answer y to start it." ;;
  esac
}

mon_uninstall() {
  launchctl bootout "gui/$(id -u)/$MON_LABEL" >/dev/null 2>&1
  rm -f "$MON_PLIST"
  echo "Monitor stopped and removed. Logs are kept in $MON_LOG_DIR (delete the folder to remove them)."
}

mon_status() {
  if launchctl print "gui/$(id -u)/$MON_LABEL" >/dev/null 2>&1; then
    echo "Monitor: running ($(launchctl print "gui/$(id -u)/$MON_LABEL" | awk '/^[[:space:]]*pid =/{print "pid " $3; exit}'))"
  elif [ -f "$MON_PLIST" ]; then echo "Monitor: installed, not running"
  else echo "Monitor: not installed (bash mac/macscreen.sh monitor install)"; fi
  echo "Logs: $MON_LOG_DIR"
  ls -t "$MON_LOG_DIR"/*.jsonl 2>/dev/null | head -1 | while read -r f; do echo "Last log line: $(tail -1 "$f")"; done
}

cmd_monitor() {
  case "${1:-run}" in
    run)
      while :; do
        mon_step
        if [ "$MON_STATE" = streaming ]; then sleep 5; else sleep 30; fi
      done ;;
    once) MON_PREV="${MACSCREEN_PREV_STATE:-idle}"; mon_step; echo "$MON_STATE" ;;
    install) mon_install ;;
    uninstall) mon_uninstall ;;
    status) mon_status ;;
    *) usage ;;
  esac
}

cmd_dashboard() {
  local f="$MON_STATE_DIR/dashboard.html"
  if [ ! -f "$f" ]; then mon_step; fi
  open "$f"
}

case "${1:-}" in
  app) cmd_app ;;
  init) shift; cmd_init "$@" ;;
  install) cmd_install ;;
  pair) cmd_pair ;;
  connect) shift; cmd_connect "$@" ;;
  doctor) cmd_doctor ;;
  monitor) shift; cmd_monitor "$@" ;;
  dashboard) cmd_dashboard ;;
  *) usage ;;
esac
