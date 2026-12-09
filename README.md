# vetro-dtspass

A [Vetro](https://github.com/andrearicci93/vetro) shard for a rooted Samsung Tizen TV that switches the
**eARC HDMI-RX loopback** by what is on screen: when an external HDMI input is shown, its raw
DTS / DTS-HD / Dolby bitstream goes straight to the soundbar; when a TV app is shown, the loopback is off and
the TV's own sound returns.

The kernel mechanism (EDID detour, loopback modules, how they were found) is in
[tizen-dts-passthrough](https://github.com/sSpeaker/tizen-dts-passthrough). This shard only drives it.

> **Status (2026-12-09):** working on HDMI4 (owner-verified: bitstream to the soundbar on HDMI4, TV-app sound
> back on other sources). Other HDMI inputs are not tested yet and are not mapped by default.
> RAM-only; firmware `T-PTMCDEUC-2220.4` only (the modules check their target bytes and do nothing on a mismatch).
> Versions before 0.4.0 reboot the TV in standby - see [Standby crash](#standby-crash-fixed-in-040).

## Layout
| Path | What |
|---|---|
| `dtspass/manifest.json` | Vetro shard manifest (id `dtspass`, permission `exec`, Control center card). |
| `dtspass/index.js` | Shard (ES5): card with an Auto-switch toggle and status, `start`/`stop`/`status`, routes `api/config` and `api/status`. |
| `dtspass/watch.sh` | Detached root watcher on the TV: arms the loopback once per boot, then flips it by the active source. Touches the TV only while the screen is on. |
| `pack.py` | Packs `dtspass/` into `dtspass-<version>.vplugin` (Vetro's JSON package). |
| `deploy.sh` | Packs and installs through Vetro's plugin API: `VETRO_URL=http://<tv-ip>:8099 sh deploy.sh`. |

## Requirements on the TV
Modules from tizen-dts-passthrough in `/opt/dtspatch/` (`det3`, `hpdz`, `lpon`, `hpdtog_p2`, `lpset0`, `lpset1`)
and `edidtool` in `/opt/edidtool/`. Vetro with root `exec`.

## Configure
```sh
curl -X POST -H 'Content-Type: application/json' http://<tv-ip>:8099/plugins/dtspass/api/config \
  -d '{"enabled":true,"off":"lpset0","map":{"16":"lpset1"}}'
```
`map` is `{"<source_type>": "<module>"}`; `memory/system/source_type` is `12 + n` for HDMI n (HDMI4 = 16).
Turn it off with `{"enabled":false}` or the card's Auto-switch toggle (the loopback goes back off).

## Standby crash (fixed in 0.4.0)
Up to 0.3.1 the TV rebooted about 50 s after it went to standby whenever the watcher had armed on that boot.

**Cause:** arming wrote `1` to `/sys/devices/platform/sdp-power/devices/sdp-hdmi/get` (keeps HDMI-RX powered for the
EDID write) and never wrote `put`. With that reference leaked, `sdp-hdmi` is skipped when the SoC suspends its
blocks for standby, so `thread_hdmi_rx` keeps running while the display path (`sdp_dp_main`) is clock-gated.
About 13 s later the HDMI-RX no-signal report (`SOCITE_HSM_Error type3 : Nosig_ENV`) reads a display register
(`0x00700fe4`): bus timeout -> `Unhandled fault: imprecise external abort` -> SIGBUS kills `avocd` -> reboot
(the MICOM `WDC` counter goes up by one each time).

**Evidence (2026-12-09, kernel log streamed off the TV, same arm chain, loopback ON, nothing touched in standby):**

| Run | `put` after arming | In standby | Result |
|---|---|---|---|
| E1 | no | `sdp-hdmi` not suspended, `sdp_dp_main: calls in suspend from thread_hdmi_rx` every second | bus error at +30 s, reboot at +52 s |
| E2 | yes | `sdp-hdmi suspended.` | no bus error, no reboot |

**Fix:** `arm()` releases the reference (`get` ... `put`). As a precaution the watcher also leaves the hardware
alone unless the screen is on (no arming, no loopback switch, no stop action in standby); the loopback keeps its
state through standby and is corrected after wake.

## Watcher lost after standby (fixed in 0.4.1)
Up to 0.4.0 the watcher was started with `setsid` from Vetro's root agent. The agent lives in sdbd's cgroup, which
the TV tears down around standby, so the watcher was killed at the first wake and the loopback stayed in its last
state until the shard was started again. Since 0.4.1 the watcher is a transient systemd unit
(`systemd-run --unit=vetro-dtspass-watch-<version>`), like Vetro's own dock and tuner.

## Open
- Other HDMI inputs: check whether the loopback follows the active port or stays on HDMI4; if not, a module that
  selects the loopback source port is needed.
