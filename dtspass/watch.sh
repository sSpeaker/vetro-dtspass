#!/bin/sh
# DTS-passthrough watcher. Runs as root on the TV in its own systemd unit, started by the Vetro shard.
# Flips the eARC HDMI-RX loopback by the input that is on screen:
#   a chosen input shown -> loopback ON  (raw DTS/DTS-HD/Dolby bitstream to the soundbar)
#   anything else        -> loopback OFF (the TV's own sound returns)
# All RAM-only; arms again after a TV reboot, the first time a chosen input is on screen.
# args: $1=RUN token  $2=CONF  $3=STATUS file  $4=LOG file  $5=version (token content)  $6=shard folder (payload)
#
# SAFETY RULES (each one comes from a TV reboot, see README "Standby crash"):
# 1. Never hold the sdp-hdmi power reference (.../sdp-power/devices/sdp-hdmi/get without put): the TV then
#    reboots ~50 s into standby. This script does not take it at all - with an HDMI input on screen the EDID
#    rewrite works without it.
# 2. The hardware is touched only while the screen is on (pm/state = 1) and has been on for SETTLE polls, and
#    only on the firmware the payload was built for. In standby nothing is written: the loopback keeps its
#    state and is corrected after wake. A stop request that arrives in standby is carried out after wake.
set -u
RUN="$1"; CONF="$2"; ST="$3"; LOG="${4:-/tmp/dtspass.log}"; VER="${5:-}"; SRC="${6:-}"
MD=/tmp/dtspass.mod              # payload unpacked here (tmpfs)
ARM=/tmp/dtspass.armed           # tmpfs: gone on reboot -> arm again
PWS=/sys/devices/platform/sdp-power/state   # 0 while the SoC blocks are up; cheap "is it asleep" check
INT=2
SETTLE=5                         # polls with the screen on before the hardware may be touched (5 x 2 s)
MAXLOG=262144
# The payload is built for exactly this firmware: md5 of the TV's own HDMI modules.
FW_NAME=T-PTMCDEUC-2220.4
FW_SDP_MD5=ab3083f3c14682aa5a51b0a7f57c5b33      # kernel/soc/sdp_hdmi.ko
FW_API_MD5=032aaeb32f7a48a0a78e690c41375cb5      # kernel/tztv_hdmi_switch_api.ko

log() {
  echo "$(date +%H:%M:%S) $*" >> "$LOG" 2>/dev/null
  s=$(wc -c < "$LOG" 2>/dev/null || echo 0)
  [ "$s" -gt "$MAXLOG" ] && { tail -n 800 "$LOG" > "$LOG.t" 2>/dev/null && mv "$LOG.t" "$LOG"; }
  return 0
}
# Our modules do their work in init and return <0 so they never stay loaded; insmod's message IS the result.
ins() {
  _ir=$(insmod "$MD/$1.ko" 2>&1)
  case "$_ir" in
    *"not permitted"*) _im="done" ;;
    "") _im="loaded (unexpected - stays resident)" ;;
    *"Input/output error"*) _im="guard mismatch - unexpected code at target, nothing written" ;;
    *"No such file"*|*"ot found"*) _im="module missing" ;;
    *) _im="$_ir" ;;
  esac
  log "  $1: $_im"
}
# Integer vconf key into $G. buxton2ctl costs ~20 ms a call, vconftool ~130 ms; vconftool stays as the fallback.
getint() {
  G=$(buxton2ctl get memory "$1" 2>/dev/null); G=${G##*: }
  case "$G" in ''|*[!0-9-]*)
    G=$(vconftool get "$1" 2>/dev/null | sed -n 's/.*value = \(-\{0,1\}[0-9][0-9]*\).*/\1/p' | tail -1) ;;
  esac
}
# Config, parsed with builtins only (no fork): "off <module>", "map <source> <module>", "name <source> <label>".
load_conf() {
  OFFM=lpset0; MAPS=
  [ -r "$CONF" ] || return 0
  while read -r _k _a _b; do
    case "$_k" in
      off) case "$_a" in lpset0|lpset1) OFFM=$_a ;; esac ;;
      map) case "$_b" in lpset0|lpset1) MAPS="$MAPS $_a=$_b" ;; esac ;;
    esac
  done < "$CONF"
}
map_mod() { M=; for _e in $MAPS; do [ "${_e%%=*}" = "$1" ] && M=${_e#*=}; done; }
iname() {                                       # label the user gave this input, for the log
  N="input $1"
  [ -r "$CONF" ] || return 0
  while read -r _k _a _b; do [ "$_k" = name ] && [ "$_a" = "$1" ] && [ -n "$_b" ] && N="$_b"; done < "$CONF"
}
upsec() { read -r _u _ < /proc/uptime; U=${_u%%.*}; }

fw_check() {                                    # the payload patches code at fixed places: exact firmware only
  _kd=/usr/lib/modules/$(uname -r)/kernel
  set -- $(md5sum "$_kd/soc/sdp_hdmi.ko" "$_kd/tztv_hdmi_switch_api.ko" 2>/dev/null | cut -d' ' -f1)
  if [ "${1:-}" = "$FW_SDP_MD5" ] && [ "${2:-}" = "$FW_API_MD5" ]; then FW=ok; return 0; fi
  FW=unsupported
  log "unsupported firmware: sdp_hdmi.ko ${1:-missing}, tztv_hdmi_switch_api.ko ${2:-missing}"
  log "this build is for $FW_NAME only - the TV is not touched"
  return 1
}
unpack() {                                      # bundles are text only: modules and edidtool travel as base64
  [ -n "$SRC" ] && [ -r "$SRC/payload.md5" ] || return 1
  rm -rf "$MD"; mkdir -m 700 "$MD" || return 1
  for _f in det3.ko lpset0.ko lpset1.ko edidtool.dll; do
    base64 -d "$SRC/$_f.b64" > "$MD/$_f" 2>/dev/null || return 1
  done
  cp "$SRC/edidtool.runtimeconfig.json" "$SRC/edidtool.deps.json" "$MD/" || return 1
  ( cd "$MD" && md5sum -c "$SRC/payload.md5" >/dev/null 2>&1 ) || return 1
}

arm() {
  # Make the HDMI inputs advertise DTS (EDID detour) and start with the loopback OFF.
  upsec; log "arming (uptime $U s): EDID with DTS"
  ins det3                                   # 7-SAD EDID detour at the WriteEDID chokepoint
  r=$(HOME=/home/owner dotnet "$MD/edidtool.dll" ctrl /dev/video28 00A009CF 1 2>&1 | tail -1)   # DATA_RELOAD
  log "  DATA_RELOAD: ${r:-no output}"       # rewrites every port through the detour and pulls HPD itself
  sleep 3                                    # EdidTask works asynchronously
  ins lpset0                                 # loopback OFF (TV-app sound) until a chosen input is seen
  CUR=lpset0
  upsec; echo "$U" > "$ARM"
  log "armed"
}

log "watcher started (pid $$, version ${VER:-?})"
CUR=unknown; LSRC=; LPM=; AW=0; DEFER=0; OFFM=lpset0; MAPS=; src=; LAST=; NP=0; FW=ok
if ! fw_check; then :
elif ! unpack; then FW=nopayload; log "payload missing or damaged in ${SRC:-?} - the TV is not touched"; fi

while :; do
  if [ -f "$RUN" ]; then
    tok=; read -r tok < "$RUN" 2>/dev/null
    if [ -n "$VER" ] && [ -n "$tok" ] && [ "$tok" != "$VER" ]; then
      log "superseded by version $tok - leaving without touching the TV"; exit 0
    fi
    stopping=0; DEFER=0
  else
    stopping=1
  fi

  pw=0; [ -r "$PWS" ] && read -r pw < "$PWS" 2>/dev/null
  if [ "$pw" != 0 ]; then pm=4                 # SoC blocks suspended: asleep, nothing to ask
  else getint memory/pm/state; pm=$G; fi       # 1 = screen on; anything else counts as off
  if [ "$pm" = 1 ]; then AW=$((AW+1)); getint memory/system/source_type; src=$G; else AW=0; fi
  if [ "$pm" != "$LPM" ]; then
    if [ "$pm" = 1 ]; then [ -n "$LPM" ] && log "screen on"
    elif [ -z "$LPM" ] || [ "$LPM" = 1 ]; then log "screen off - loopback left as is until the screen is back on"; fi
    LPM=$pm
  fi
  if [ "$pm" = 1 ] && [ "$src" != "$LSRC" ]; then iname "$src"; log "on screen: $N (source $src)"; LSRC=$src; fi

  load_conf
  if [ "$FW" != ok ]; then
    [ "$stopping" = 1 ] && break               # nothing was touched, nothing to undo
  elif [ "$AW" -ge "$SETTLE" ]; then           # screen on and settled: the ONLY state in which the TV is touched
    [ "$stopping" = 1 ] && break
    want=$OFFM
    map_mod "$src"
    if [ -n "$M" ]; then                       # a chosen input is on screen
      [ -f "$ARM" ] || arm                     # arm once per boot, here and nowhere else
      want=$M
    fi
    # before arming there is no detour and nothing to switch
    if [ -f "$ARM" ] && [ "$want" != "$CUR" ]; then
      if [ "$want" = "$OFFM" ]; then log "bitstream OFF (TV sound)"; else iname "$src"; log "bitstream ON ($N)"; fi
      ins "$want"; CUR=$want
    fi
  elif [ "$stopping" = 1 ]; then
    [ -f "$ARM" ] || break                     # never armed on this boot: nothing to undo
    [ "$CUR" = "$OFFM" ] && break              # loopback already off
    if [ "$DEFER" = 0 ] && [ "$pm" != 1 ]; then
      log "stop requested while the screen is off - TV sound comes back when it is on"; DEFER=1
    fi
  fi

  # status: on every change, and as a heartbeat every 5th poll
  if [ -f "$ARM" ]; then _a=yes; else _a=no; fi
  _c="pm=${pm:-?} src=${src:-?} armed=$_a loopback=$CUR fw=$FW"
  NP=$((NP+1))
  if [ "$_c" != "$LAST" ] || [ $((NP % 5)) = 0 ]; then echo "ts=$(date +%s) $_c" > "$ST" 2>/dev/null; LAST=$_c; fi
  sleep "$INT"
done
# Reached only with the screen on and settled, or with nothing to undo.
if [ "$FW" = ok ] && [ -f "$ARM" ] && [ "$CUR" != "$OFFM" ]; then
  log "stopped (token removed) - back to TV sound"
  ins "$OFFM"
else
  log "stopped (token removed)"
fi
echo "ts=$(date +%s) stopped loopback=off fw=$FW" > "$ST" 2>/dev/null
