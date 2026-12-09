#!/bin/sh
# DTS-passthrough watcher. Runs detached as root on the TV, started by the Vetro shard.
# Flips the eARC HDMI-RX loopback by the active on-screen source:
#   external HDMI input shown -> loopback ON  (raw DTS/DTS-HD/Dolby bitstream to the soundbar)
#   TV app / other            -> loopback OFF (the TV's own sound returns)
# All RAM-only; arms again after a TV reboot, the first time a mapped input is on screen.
# args: $1=RUN token  $2=CONF (source->module map)  $3=STATUS file  $4=LOG file  $5=version (token content)
#
# SAFETY RULES (each one comes from a TV reboot, see README "Standby crash"):
# 1. The sdp-hdmi power reference taken for the EDID write MUST be released again (get ... put). A leaked
#    reference keeps HDMI-RX awake in standby while the display path is clock-gated; ~30 s into standby its
#    no-signal handler reads a gated display register -> SoC bus error -> the TV reboots.
# 2. The hardware (EDID detour, HPD toggles, loopback mux) is touched only while the screen is on (pm = 1)
#    and has been on for SETTLE polls. In standby nothing is written: the loopback keeps its state and is
#    corrected after wake. A stop request that arrives in standby is carried out after wake, too.
set -u
RUN="$1"; CONF="$2"; ST="$3"; LOG="${4:-/tmp/dtspass.log}"; VER="${5:-}"
DP=/opt/dtspatch
EDT=/opt/edidtool/edidtool.dll
PWR=/sys/devices/platform/sdp-power/devices/sdp-hdmi
ARM=/tmp/dtspass.armed           # tmpfs: gone on reboot -> arm again
INT=2
SETTLE=5                         # polls with the screen on before the hardware may be touched (5 x 2 s)
MAXLOG=262144

log() {
  echo "$(date +%H:%M:%S) $*" >> "$LOG" 2>/dev/null
  s=$(wc -c < "$LOG" 2>/dev/null || echo 0)
  [ "$s" -gt "$MAXLOG" ] && { tail -n 800 "$LOG" > "$LOG.t" 2>/dev/null && mv "$LOG.t" "$LOG"; }
  return 0
}
# Our modules do their work in init and return <0 so they never stay loaded; insmod's message IS the result.
ins() {                                         # uses only underscore-prefixed vars so it can't clobber loop vars (m)
  _ir=$(insmod "$DP/$1.ko" 2>&1)
  case "$_ir" in
    *"not permitted"*) _im="done" ;;
    "") _im="loaded (unexpected - stays resident)" ;;
    *"Input/output error"*) _im="guard mismatch - unexpected code at target, nothing written (other firmware?)" ;;
    *"No such file"*|*"ot found"*) _im="module missing in $DP" ;;
    *) _im="$_ir" ;;
  esac
  log "  $1: $_im"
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
  echo 1 > "$PWR/get" 2>/dev/null            # hold HDMI-RX powered while the EDID is rewritten (rule 1: put below)
  ins det3                                   # 7-SAD EDID detour at the WriteEDID chokepoint
  r=$(HOME=/home/owner dotnet "$EDT" ctrl /dev/video28 00A009CF 1 2>&1 | tail -1)   # DATA_RELOAD through the detour
  log "  DATA_RELOAD: ${r:-no output}"
  sleep 2                                    # EdidTask writes the ports asynchronously
  ins hpdz                                   # HPD so the source re-reads the DTS EDID
  ins lpon                                   # set the loopback flag
  ins hpdtog_p2                              # one HPD toggle on the eARC/soundbar port -> bind the HMON mux
  ins lpset0                                 # default OFF (TV-app sound)
  CUR=lpset0
  sleep 3                                    # the HPD toggles finish asynchronously (1.5 s low)
  if echo 1 > "$PWR/put" 2>/dev/null; then log "  sdp-hdmi power reference released"
  else log "  WARNING: could not release the sdp-hdmi power reference - the TV may reboot in standby"; fi
  now > "$ARM"
  log "armed"
}

log "watcher started (pid $$, version ${VER:-?})"
CUR=unknown; LSRC=; LPM=; AW=0; DEFER=0; OFFM=lpset0
while :; do
  if [ -f "$RUN" ]; then
    tok=$(cat "$RUN" 2>/dev/null)
    if [ -n "$VER" ] && [ -n "$tok" ] && [ "$tok" != "$VER" ]; then
      log "superseded by version $tok - leaving without touching the TV"; exit 0
    fi
    stopping=0; DEFER=0
  else
    stopping=1
  fi

  pm=$(vint memory/pm/state)                 # 1 = screen on; 4 = asleep (anything but 1 counts as off)
  src=$(vint memory/system/source_type)
  if [ "$pm" = 1 ]; then AW=$((AW+1)); else AW=0; fi
  if [ "$pm" != "$LPM" ]; then
    if [ "$pm" = 1 ]; then [ -n "$LPM" ] && log "screen on"
    elif [ -z "$LPM" ] || [ "$LPM" = 1 ]; then log "screen off - loopback left as is until the screen is back on"; fi
    LPM=$pm
  fi
  [ "$src" != "$LSRC" ] && { log "on screen: $(hname "$src")"; LSRC=$src; }

  OFFM=$(off_mod); [ -n "$OFFM" ] || OFFM=lpset0
  if [ "$AW" -ge "$SETTLE" ]; then           # screen on and settled: the ONLY state in which the TV is touched
    [ "$stopping" = 1 ] && break
    want=$OFFM
    m=$(map_mod "$src")
    if [ -n "$m" ]; then                     # a mapped HDMI input is on screen
      [ -f "$ARM" ] || arm                   # arm once per boot, here and nowhere else
      want="$m"
    fi
    # the lpset modules need the mux the arm step bound; before that there is nothing to switch
    if [ -f "$ARM" ] && [ "$want" != "$CUR" ]; then
      if [ "$want" = "$OFFM" ]; then log "bitstream OFF (TV sound)"; else log "bitstream ON ($(hname "$src"))"; fi
      ins "$want"; CUR="$want"
    fi
  elif [ "$stopping" = 1 ]; then
    [ -f "$ARM" ] || break                   # never armed on this boot: nothing to undo
    [ "$CUR" = "$OFFM" ] && break            # loopback already off
    if [ "$DEFER" = 0 ] && [ "$pm" != 1 ]; then log "stop requested while the screen is off - TV sound comes back when it is on"; DEFER=1; fi
  fi

  printf 'ts=%s pm=%s src=%s armed=%s loopback=%s\n' \
    "$(date +%s)" "${pm:-?}" "${src:-?}" "$( [ -f "$ARM" ] && echo yes || echo no )" "$CUR" > "$ST" 2>/dev/null
  sleep "$INT"
done
# Reached only with the screen on and settled, or with nothing to undo.
if [ -f "$ARM" ] && [ "$CUR" != "$OFFM" ]; then
  log "stopped (token removed) - back to TV sound"
  ins "$OFFM"
else
  log "stopped (token removed)"
fi
printf 'ts=%s stopped loopback=off\n' "$(date +%s)" > "$ST" 2>/dev/null
