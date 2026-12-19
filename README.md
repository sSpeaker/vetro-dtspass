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
| `dtspass/index.js` | Shard (ES5): page, card, config, starts and stops the watcher. |
| `dtspass/watch.sh` | Root watcher on the TV (its own systemd unit): arms once per boot, then flips the loopback by the input on screen. Touches the TV only while the screen is on and only on the supported firmware. |
| `dtspass/*.ko.b64`, `edidtool.*`, `payload.md5` | The payload: three kernel modules and `edidtool` as base64 text (Vetro bundles are text only), with their checksums. |
| `mkpayload.py` | Rebuilds the payload from a [tizen-dts-passthrough](https://github.com/sSpeaker/tizen-dts-passthrough) checkout. |
| `pack.py` | Packs `dtspass/` into `dtspass-<version>.vplugin` (Vetro's JSON package). |
| `deploy.sh` | Packs and installs through Vetro's plugin API: `VETRO_URL=http://<tv-ip>:8099 sh deploy.sh`. |

## Requirements on the TV
Vetro with root `exec`, and firmware `T-PTMCDEUC-2220.4`. Nothing else has to be installed: the shard carries its
modules (`det3`, `lpset0`, `lpset1`) and `edidtool` and unpacks them to `/tmp/dtspass.mod` when it starts.

The modules patch code at fixed places, so the watcher first compares the md5 of the TV's own
`sdp_hdmi.ko` and `tztv_hdmi_switch_api.ko` with the firmware the payload was built for. On any other firmware
it logs both checksums, shows "not supported" on the page and does not touch the TV. Porting = building the
modules for that firmware in tizen-dts-passthrough and adding its checksums.

## Choose the inputs
Open the shard's page, switch the TV to the input you want, press **Add the input on screen now**, give it a
name, **Save**. Inputs are stored by the `memory/system/source_type` value the TV reports while they are on
screen, so nothing depends on how a TV numbers its ports.

The same over HTTP:
```sh
curl -X POST -H 'Content-Type: application/json' http://<tv-ip>:8099/plugins/dtspass/api/config \
  -d '{"enabled":true,"map":{"16":"lpset1"},"names":{"16":"HDMI 4"}}'
```
Turn it off with `{"enabled":false}` or the card's Auto-switch toggle (the loopback goes back off).

## What arming does (once per boot)
`det3` (EDID detour) -> `DATA_RELOAD` through `edidtool` (the TV rewrites every port's EDID through the detour and
pulls HPD itself) -> `lpset0`. After that only `lpset1` / `lpset0` run, when the input on screen changes.
Earlier versions also ran `hpdz`, `lpon`, `hpdtog_p2` and took the `sdp-hdmi` power reference; none of that is
needed (0.5.0).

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

**Fix:** 0.4.0 released the reference (`get` ... `put`); since 0.5.0 it is not taken at all (with an HDMI input
on screen the EDID rewrite works without it). As a precaution the watcher also leaves the hardware
alone unless the screen is on (no arming, no loopback switch, no stop action in standby); the loopback keeps its
state through standby and is corrected after wake.

## Watcher lost after standby (fixed in 0.4.1)
Up to 0.4.0 the watcher was started with `setsid` from Vetro's root agent. The agent lives in sdbd's cgroup, which
the TV tears down around standby, so the watcher was killed at the first wake and the loopback stayed in its last
state until the shard was started again. Since 0.4.1 the watcher is a transient systemd unit
(`systemd-run --unit=vetro-dtspass-watch-<version>`), like Vetro's own dock and tuner.

## Start at boot (fixed in 0.5.1)
Vetro starts a Shard a few seconds before its root agent is connected, and the agent drops around standby. Up to
0.5.0 the Shard's root command was then rejected and nobody caught it: Vetro marked the Shard failed (rejected at
once) or the whole Vetro service ended (rejected from the agent's socket); two such ends in a row put Vetro in safe
mode. Reproduced with Vetro's own `plugin-host.js` off the TV. Since 0.5.1 every root command is caught and the
watcher start is retried until the agent answers.

## Cost of the watcher
Measured on the TV (4 cores): up to 0.4.1 one poll took 333 ms of CPU (two `vconftool` calls at ~130 ms each,
`awk`, `date`), about 16 % of a core at one poll every 2 s. Since 0.5.0 it reads the keys with `buxton2ctl`
(~20 ms), parses with shell builtins and writes the status only on change: about 4 % of a core with the screen
on, and no process is started at all while the SoC is suspended (`/sys/devices/platform/sdp-power/state`).

## Open
- Other HDMI inputs: check whether the loopback follows the active port or stays on HDMI4; if not, a module that
  selects the loopback source port is needed.
