# DTS passthrough (Vetro shard)

Auto-switches the eARC HDMI-RX loopback by what is on screen, so DTS / DTS-HD / Dolby bitstream from an
external HDMI input reaches the soundbar, while the TV's own apps keep their sound when they are shown.

Background and the kernel mechanism: https://github.com/sSpeaker/tizen-dts-passthrough
(RAM-only, firmware `T-PTMCDEUC-2220.4` only; every address is build-specific).

## How it works
- A root watcher (`watch.sh`) runs on the TV while the shard is enabled (token file `dtspass.run`), as its own
  transient systemd unit (`vetro-dtspass-watch-<version>`): a process started straight from Vetro's root agent
  sits in sdbd's cgroup and is killed around standby.
- It checks the firmware (md5 of the TV's `sdp_hdmi.ko` and `tztv_hdmi_switch_api.ko`) and unpacks the payload
  (`*.b64`, checked against `payload.md5`) to `/tmp/dtspass.mod`. Wrong firmware or a damaged payload: it logs
  why and never touches the TV.
- Once per boot, the first time a chosen input is on screen, it **arms**: `det3` (EDID detour so the source
  sends DTS) -> `DATA_RELOAD` -> `lpset0`.
- Then it polls `memory/pm/state` and `memory/system/source_type` and flips the loopback with the instant
  `lpset` modules (no eARC drop): a chosen input on screen -> `lpset1`, anything else -> `lpset0`.
- The TV is touched only while the screen is on (`pm/state` = 1 for 10 s). In standby the loopback keeps its
  state; it is corrected after wake. Disabling the shard in standby switches back to TV sound after wake.
- The token file holds the shard version, so a watcher left from another version leaves by itself.

## Config (POST `…/plugins/dtspass/api/config`)
- `enabled` (bool) - run the watcher.
- `map` (object) - `{"<source_type value>": "lpset1"}`: the inputs that get the loopback.
- `names` (object) - `{"<source_type value>": "<label>"}`: your names for them (page, card, log).
- `off` - module for the OFF state (`lpset0`).

The page adds an input by the value the TV reports for whatever is on screen, so no port numbering is assumed.

## Status / open
Verified on HDMI 4. The loopback audio always comes from the TV's loopback port (the HMON mux write in
`hrx_set_enable_arc_or_earc_hmon` is a fixed value), so another input probably needs a module that selects the
loopback source port; not identified yet.

## Caveat
Never leave the `sdp-hdmi` power reference held (`get` without `put`): the TV then reboots about 50 s into
standby (SoC bus error from the HDMI-RX thread; details in the repository README, "Standby crash").
Auto-toggling runs on a daily-driver TV.
