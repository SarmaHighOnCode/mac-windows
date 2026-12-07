# MacScreen Mac library. Sourced by macscreen.sh and tests/run.sh.
# Must run on the stock /bin/bash 3.2 (no associative arrays, no ${x,,}, no mapfile).

MS_KEYS="HOST HOST_IP APP RES FPS BITRATE YUV444"

ms_config_path() {
  echo "${MACSCREEN_CONFIG:-$HOME/.config/macscreen/config}"
}

# Strip one layer of matching single or double quotes.
ms_unquote() {
  local v="$1"
  case "$v" in
    \"*\") v="${v#\"}"; v="${v%\"}" ;;
    \'*\') v="${v#\'}"; v="${v%\'}" ;;
  esac
  echo "$v"
}

# Read KEY=value lines from stdin and set only the known keys.
# The file is parsed, never sourced, so it cannot run code.
ms_parse_kv() {
  local line key val
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in ''|\#*) continue ;; esac
    key="${line%%=*}"
    val="${line#*=}"
    [ "$key" = "$line" ] && continue
    case " $MS_KEYS " in
      *" $key "*) eval "$key=\$(ms_unquote \"\$val\")" ;;
    esac
  done
}

ms_load_config() {
  local f
  f="$(ms_config_path)"
  if [ ! -f "$f" ]; then
    echo "No config. Run: macscreen.sh init" >&2
    return 2
  fi
  HOST=""; HOST_IP=""; APP=""; RES=""; FPS=""; BITRATE=""; YUV444=""
  ms_parse_kv < "$f"
  if [ -z "$HOST_IP" ] || [ -z "$APP" ]; then
    echo "Config $f is missing HOST_IP or APP. Run: macscreen.sh init" >&2
    return 2
  fi
  [ -n "$RES" ] || RES=2560x1600
  [ -n "$FPS" ] || FPS=60
  [ -n "$BITRATE" ] || BITRATE=80000
  return 0
}

# Native pixel size of the built-in panel from `system_profiler SPDisplaysDataType`.
ms_native_resolution() {
  local out
  out="$(printf '%s\n' "$1" | awk '
    function flush() { if (builtin && res != "") { print res; found = 1; exit } }
    /^        [^ ].*:[ ]*$/ { flush(); builtin = 0; res = ""; next }
    /Display Type:.*Built-[Ii]n/ { builtin = 1 }
    /Connection Type: Internal/  { builtin = 1 }
    /^[ ]*Resolution: [0-9]+ x [0-9]+/ {
      for (i = 1; i <= NF; i++) if ($i == "x") { res = $(i-1) "x" $(i+1) }
    }
    END { if (!found) flush() }
  ')"
  [ -n "$out" ] || return 1
  echo "$out"
}

# Full Moonlight command line, one argument per line.
# Always targets HOST_IP: the ROG firewall rule is IPv4 only, a .local name may resolve to IPv6.
# Flags verified against `Moonlight stream --help` of Moonlight 6.2.0. There is no encryption
# flag: Moonlight encrypts the stream by itself when Apollo requires it (lan_encryption_mode = 2).
ms_build_command() {
  local chroma=--no-yuv444
  [ "$YUV444" = "yes" ] && chroma=--yuv444
  printf '%s\n' stream "$HOST_IP" "$APP" \
    --resolution "$RES" --fps "$FPS" --bitrate "$BITRATE" \
    --video-codec HEVC --video-decoder auto "$chroma" --no-hdr --vsync --frame-pacing \
    --display-mode fullscreen --audio-on-host --capture-system-keys never \
    --absolute-mouse --no-game-optimization --no-quit-after
}

ms_moonlight_bin() {
  local b
  for b in "${MACSCREEN_MOONLIGHT:-}" /Applications/Moonlight.app/Contents/MacOS/Moonlight \
           "$HOME/Applications/Moonlight.app/Contents/MacOS/Moonlight"; do
    [ -n "$b" ] || continue
    if [ -x "$b" ]; then echo "$b"; return 0; fi
    # An explicit override that does not exist means "not installed"; do not fall back.
    [ "$b" = "${MACSCREEN_MOONLIGHT:-}" ] && return 2
  done
  return 2
}

# True when an IPv4 address is in the iPhone hotspot range 172.20.10.0/28 (.0 to .15).
ms_ip_in_hotspot() {
  case "$1" in
    172.20.10.[0-9]|172.20.10.1[0-5]) return 0 ;;
  esac
  return 1
}

# Wi-Fi check from `system_profiler SPAirPortDataType`.
# Echoes "Pass|<detail>" or "Warn|<detail>". Never fails.
ms_wifi_check() {
  local cur chan rate
  cur="$(printf '%s\n' "$1" | awk '/Current Network Information:/{s=1; next} s && /Other Local Wi-Fi Networks:/{exit} s')"
  chan="$(printf '%s\n' "$cur" | sed -n 's/^[ ]*Channel: //p' | head -1)"
  rate="$(printf '%s\n' "$cur" | sed -n 's/^[ ]*Transmit Rate: \([0-9][0-9]*\).*/\1/p' | head -1)"
  if [ -z "$chan" ]; then echo "Warn|Could not read Wi-Fi details"; return 0; fi
  case "$chan" in
    *2GHz*) echo "Warn|2.4 GHz link (channel $chan, ${rate:-?} Mbps); use 5 GHz"; return 0 ;;
  esac
  echo "Pass|channel $chan, ${rate:-?} Mbps"
}

# A 4 digit pairing PIN from /dev/urandom.
ms_random_pin() {
  local n
  n="$(od -An -N2 -tu2 /dev/urandom | tr -d ' ')"
  printf '%04d\n' $((n % 10000))
}

# ---- monitor parsers (pure, tested with fixtures) ----

# "streaming" if the last video-stream marker in a Moonlight log is a start, else "idle".
# Moonlight 6.2.0 writes "Starting video stream..." / "Stopping video stream..." per session.
ms_stream_state() {
  local last
  last="$(printf '%s\n' "$1" | grep -E 'Starting video stream|Stopping video stream' | tail -1)"
  case "$last" in *Starting*) echo streaming ;; *) echo idle ;; esac
}

# JSON fields of the last "Global video stats" block in a Moonlight log (printed when a
# session ends; Moonlight 6.2.0 logs no live stats). Empty output if there is none.
ms_session_stats() {
  printf '%s\n' "$1" | awk '
    /^Global video stats/ { n++; delete v; s = 1; next }
    s && /^Incoming frame rate from network:/ { v["fps_in"] = $6 }
    s && /^Decoding frame rate:/              { v["fps_decoded"] = $4 }
    s && /^Rendering frame rate:/             { v["fps_rendered"] = $4 }
    s && /^Host processing latency/           { split($NF == "ms" ? $(NF-1) : $NF, h, "/"); v["host_ms"] = h[3] }
    s && /^Frames dropped by your network/    { x = $NF; sub("%", "", x); v["drop_net_pct"] = x }
    s && /^Frames dropped due to network jit/ { x = $NF; sub("%", "", x); v["drop_jitter_pct"] = x }
    s && /^Average network latency:/          { v["net_ms"] = $4; v["net_var_ms"] = $7 }
    s && /^Average decoding time:/            { v["decode_ms"] = $4 }
    s && /^Average frame queue delay:/        { v["queue_ms"] = $5 }
    s && /^Average rendering time/            { v["render_ms"] = $(NF-1); s = 0 }
    END {
      if (!n) exit
      split("fps_in fps_decoded fps_rendered host_ms drop_net_pct drop_jitter_pct net_ms net_var_ms decode_ms queue_ms render_ms", k, " ")
      out = ""
      for (i = 1; i in k; i++) if (k[i] in v && v[k[i]] ~ /^[0-9.]+$/) out = out (out == "" ? "" : ",") "\"" k[i] "\":" v[k[i]]
      print out
    }'
}

# Thermal state from `pmset -g therm`: "normal" or "limited <cpu speed %>".
ms_therm_state() {
  local lim
  lim="$(printf '%s\n' "$1" | sed -n 's/^CPU_Speed_Limit[[:space:]]*=[[:space:]]*\([0-9][0-9]*\).*/\1/p' | head -1)"
  if [ -n "$lim" ] && [ "$lim" -lt 100 ]; then echo "limited $lim"; else echo normal; fi
}

# Power from `pmset -g batt`: "<AC|Battery> <percent>".
ms_power_state() {
  local src=AC pct
  printf '%s\n' "$1" | grep -q "'Battery Power'" && src=Battery
  pct="$(printf '%s\n' "$1" | grep -o '[0-9]*%' | head -1 | tr -d '%')"
  echo "$src ${pct:-0}"
}

# Wi-Fi from `system_profiler SPAirPortDataType`: "<band> <channel> <rate Mbps> <rssi dBm>".
# Unknown fields are "-".
ms_wifi_info() {
  local cur chan band rate rssi
  cur="$(printf '%s\n' "$1" | awk '/Current Network Information:/{s=1; next} s && /Other Local Wi-Fi Networks:/{exit} s')"
  chan="$(printf '%s\n' "$cur" | sed -n 's/^[ ]*Channel: \([0-9][0-9]*\).*/\1/p' | head -1)"
  band="$(printf '%s\n' "$cur" | sed -n 's/^[ ]*Channel: [0-9]* (\([0-9]*GHz\).*/\1/p' | head -1)"
  rate="$(printf '%s\n' "$cur" | sed -n 's/^[ ]*Transmit Rate: \([0-9][0-9]*\).*/\1/p' | head -1)"
  rssi="$(printf '%s\n' "$cur" | sed -n 's/^[ ]*Signal \/ Noise: \(-[0-9][0-9]*\) dBm.*/\1/p' | head -1)"
  echo "${band:--} ${chan:--} ${rate:--} ${rssi:--}"
}

# Warning codes (space separated) for one sample.
# Args: <pressure level 1|2|4> <therm "normal"|"limited N"> <power src> <battery %> <wifi band>
ms_warnings() {
  local w=""
  [ "${1:-1}" -ge 2 ] 2>/dev/null && w="$w memory"
  case "$2" in limited*) w="$w thermal" ;; esac
  [ "$3" = Battery ] && [ "${4:-100}" -lt 20 ] 2>/dev/null && w="$w battery"
  case "$5" in 2GHz|2.4GHz) w="$w wifi" ;; esac
  echo "${w# }"
}

ms_warning_text() {
  case "$1" in
    memory)  echo "Mac memory pressure is high. Close apps you do not need." ;;
    thermal) echo "The Mac is slowing itself down because it is hot. Give it air or plug it in." ;;
    battery) echo "Mac battery is below 20%. Plug in the charger." ;;
    wifi)    echo "Mac Wi-Fi is on 2.4 GHz. Turn off Maximize Compatibility on the iPhone hotspot." ;;
  esac
}

# Escape a string for JSON and for HTML text (both safe for local system values).
ms_json_str() { printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' | tr -d '\000-\037'; }
ms_html() { printf '%s' "$1" | sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g' -e 's/"/\&quot;/g'; }

# One JSON log line. Args: <ts> <event> <extra json fields, may be empty>
ms_json_line() {
  if [ -n "$3" ]; then printf '{"ts":"%s","event":"%s",%s}\n' "$1" "$2" "$3"
  else printf '{"ts":"%s","event":"%s"}\n' "$1" "$2"; fi
}
