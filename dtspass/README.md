# DTS passthrough (Vetro shard)

Auto-switches the eARC HDMI-RX loopback by what is on screen, so DTS / DTS-HD / Dolby bitstream from an
external HDMI input reaches the soundbar, while the TV's own apps keep their sound when they are shown.

Background and the kernel mechanism: https://github.com/sSpeaker/tizen-dts-passthrough
(RAM-only, firmware `T-PTMCDEUC-2220.4` only; every address is build-specific).

## How it works
- A detached root watcher (`watch.sh`) runs on the TV while the shard is enabled (token file `dtspass.run`).
- Once per boot it **arms**: EDID detour so the source sends DTS (`det3` + `DATA_RELOAD` + `hpdz`), brings the
  loopback mux up (`lpon` + one `hpdtog_p2`), then sets it OFF (`lpset0`). It re-arms after a TV reboot.
- Then it polls `vconf memory/system/source_type` + `memory/pm/state` and flips the loopback:
  - the active source is an external HDMI input -> `lpset1`-style module (loopback ON, raw bitstream to eARC);
  - a TV app, another input, or the TV asleep -> `lpset0` (loopback OFF, TV sound returns).
- The flip uses the instant `lpset` modules (no eARC drop).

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
The cause of the 2026-12-06 silent TV reboot is still unknown; auto-toggling runs on a daily-driver TV.
