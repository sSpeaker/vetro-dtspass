#!/bin/sh
# DTS-passthrough watcher. Runs detached as root on the TV, started by the Vetro shard.
# Flips the eARC HDMI-RX loopback by the active on-screen source:
#   external HDMI input shown -> loopback ON  (raw DTS/DTS-HD/Dolby bitstream to the soundbar)
#   TV app / asleep / other   -> loopback OFF (the TV's own sound returns)
# All RAM-only; re-arms after a TV reboot. Runs while the RUN token exists (the shard removes it to stop).
# args: $1=RUN token  $2=CONF (source->module map)  $3=STATUS file  $4=LOG file
set -u
RUN="$1"; CONF="$2"; ST="$3"; LOG="${4:-/tmp/dtspass.log}"
DP=/opt/dtspatch
EDT=/opt/edidtool/edidtool.dll
ARM=/tmp/dtspass.armed           # tmpfs: gone on reboot -> triggers re-arm
INT=2
MAXLOG=262144

log() {
  echo "$(date +%H:%M:%S) $*" >> "$LOG" 2>/dev/null
  s=$(wc -c < "$LOG" 2>/dev/null || echo 0)
  [ "$s" -gt "$MAXLOG" ] && { tail -n 800 "$LOG" > "$LOG.t" 2>/dev/null && mv "$LOG.t" "$LOG"; }
}
# Our modules do their work in init and return <0 so they never stay loaded; insmod's message IS the result.
ins() {
  r=$(insmod "$DP/$1.ko" 2>&1)
  case "$r" in
    *"not permitted"*) m="done" ;;
    "") m="loaded (unexpected - stays resident)" ;;
    *"Input/output error"*) m="guard mismatch - unexpected code at target, nothing written (other firmware?)" ;;
    *"No such file"*|*"ot found"*) m="module missing in $DP" ;;
    *) m="$r" ;;
  esac
  log "  $1: $m"
}
vint() { vconftool get "$1" 2>/dev/null | sed -n 's/.*value = \(-\{0,1\}[0-9][0-9]*\).*/\1/p' | tail -1; }
now() { cut -d. -f1 /proc/uptime 2>/dev/null; }
hname() {
  case "$1" in 13) echo "HDMI 1";; 14) echo "HDMI 2";; 15) echo "HDMI 3";; 16) echo "HDMI 4";;
    0) echo "TV tuner";; ""|"?") echo "unknown";; *) echo "TV app / other ($1)";; esac
}
off_mod() { awk '$1=="off"{print $2; exit}' "$CONF" 2>/dev/null; }
map_mod() { awk -v s="$1" '$1=="map" && $2==s {print $3; exit}' "$CONF" 2>/dev/null; }

arm() {
  # Make external HDMI advertise DTS (EDID detour) and bring the loopback mux up; start OFF.
  log "arming (uptime $(now) s): EDID with DTS on HDMI 4 + loopback mux"
  echo 1 > /sys/devices/platform/sdp-power/devices/sdp-hdmi/get 2>/dev/null
  ins det3                                   # 7-SAD EDID detour at the WriteEDID chokepoint
  r=$(HOME=/home/owner dotnet "$EDT" ctrl /dev/video28 00A009CF 1 2>&1 | tail -1)   # DATA_RELOAD through the detour
  log "  DATA_RELOAD: ${r:-no output}"
  ins hpdz                                   # HPD so the source re-reads the DTS EDID
  ins lpon                                   # set the loopback flag
  ins hpdtog_p2                              # one HPD toggle on the eARC/soundbar port -> bind the HMON mux
  ins lpset0                                 # default OFF (TV-app sound)
  CUR=lpset0
  now > "$ARM"
  log "armed"
}

log "watcher started (pid $$)"
CUR=unknown; LSRC=; LPM=
while [ -f "$RUN" ]; do
  up=$(now); armup=$(cat "$ARM" 2>/dev/null || echo 999999999)
  if [ ! -f "$ARM" ] || [ "${up:-0}" -lt "${armup:-0}" ]; then arm; fi   # boot or reboot -> (re)arm

  pm=$(vint memory/pm/state)                 # 4 = asleep (screen off)
  src=$(vint memory/system/source_type)
  if [ "$pm" != "$LPM" ]; then
    [ "$pm" = "4" ] && log "screen off"; { [ "$pm" != "4" ] && [ -n "$LPM" ]; } && log "screen on"
    LPM=$pm
  fi
  [ "$src" != "$LSRC" ] && { log "on screen: $(hname "$src")"; LSRC=$src; }

  OFFM=$(off_mod); [ -n "$OFFM" ] || OFFM=lpset0
  want=$OFFM
  if [ "${pm:-4}" != "4" ] && [ -n "$src" ]; then
    m=$(map_mod "$src"); [ -n "$m" ] && want="$m"
  fi
  if [ "$want" != "$CUR" ]; then
    [ "$want" = "$OFFM" ] && log "bitstream OFF (TV sound)" || log "bitstream ON ($(hname "$src"))"
    ins "$want"; CUR="$want"
  fi

  printf 'ts=%s pm=%s src=%s loopback=%s armed_up=%s\n' \
    "$(date +%s)" "${pm:-?}" "${src:-?}" "$CUR" "$(cat "$ARM" 2>/dev/null)" > "$ST"
  sleep "$INT"
done
log "stopped (token removed) - leaving TV sound on"
ins lpset0                                   # on stop, leave TV-app sound on
printf 'ts=%s stopped loopback=off\n' "$(date +%s)" > "$ST"
