# DTS passthrough (Vetro shard)

Auto-switches the eARC HDMI-RX loopback by what is on screen, so DTS / DTS-HD / Dolby bitstream from an
external HDMI input reaches the soundbar, while the TV's own apps keep their sound when they are shown.

Background and the kernel mechanism: https://github.com/sSpeaker/tizen-dts-passthrough
(RAM-only, firmware `T-PTMCDEUC-2220.4` only; every address is build-specific).

## How it works
- A detached root watcher (`watch.sh`) runs on the TV while the shard is enabled (token file `dtspass.run`).
  It runs as its own transient systemd unit (`vetro-dtspass-watch-<version>`, started with `systemd-run`): a
  process started straight from Vetro's root agent sits in sdbd's cgroup and is killed around standby.
- Once per boot, the first time a mapped input is on screen, it **arms**: EDID detour so the source sends DTS
  (`det3` + `DATA_RELOAD` + `hpdz`), brings the loopback mux up (`lpon` + one `hpdtog_p2`), then sets it OFF
  (`lpset0`). The `sdp-hdmi` power reference taken for the EDID write is released again (`get` ... `put`).
- Then it polls `vconf memory/system/source_type` + `memory/pm/state` and flips the loopback:
  - the active source is a mapped HDMI input -> `lpset1`-style module (loopback ON, raw bitstream to eARC);
  - a TV app or another input -> `lpset0` (loopback OFF, TV sound returns).
- The flip uses the instant `lpset` modules (no eARC drop).
- The TV is touched only while the screen is on (`pm/state` = 1 for 10 s). In standby the loopback keeps its
  state; it is corrected after wake. Disabling the shard in standby switches back to TV sound after wake.
- The token file holds the shard version, so a watcher left from another version leaves by itself.

## Config (shard config / POST `…/plugins/dtspass/config`)
- `enabled` (bool) - run the watcher.
- `off` (string) - module for the OFF state (default `lpset0`).
- `map` (object) - `{"<source_type value>": "<module>"}`, e.g. `{"16": "lpset1"}`. The module for each HDMI port.

All modules live in `/opt/dtspatch/` on the TV (from the tizen-dts-passthrough repo).

## Status / open
HDMI4 verified by the owner (2026-12-08). `source_type` = 12 + n for HDMI n.
1. Other HDMI inputs: first test whether the loopback follows the active HDMI port (the HMON mux write in
   `hrx_set_enable_arc_or_earc_hmon` is a fixed value, so it may stay on HDMI4). If it does not follow, a module
   that selects the loopback source port is needed (field not identified yet; `+0x22c1c` holds `0x100` at init).
2. Fill `map` with each source_type value -> its module; deploy; verify by playing DTS on each input and
   checking the soundbar, and that TV-app sound returns on `lpset0`.

## Caveat
Never leave the `sdp-hdmi` power reference held (`get` without `put`): the TV then reboots about 50 s into
standby (SoC bus error from the HDMI-RX thread; details in the repository README, "Standby crash").
Auto-toggling runs on a daily-driver TV.
