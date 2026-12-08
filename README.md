# vetro-dtspass

A [Vetro](https://github.com/andrearicci93/vetro) shard for a rooted Samsung Tizen TV that switches the
**eARC HDMI-RX loopback** by what is on screen: when an external HDMI input is shown, its raw
DTS / DTS-HD / Dolby bitstream goes straight to the soundbar; when a TV app is shown, the loopback is off and
the TV's own sound returns.

The kernel mechanism (EDID detour, loopback modules, how they were found) is in
[tizen-dts-passthrough](https://github.com/sSpeaker/tizen-dts-passthrough). This shard only drives it.

> **Status (2026-12-08):** working on HDMI4 (owner-verified: bitstream to the soundbar on HDMI4, TV-app sound
> back on other sources). Other HDMI inputs are not tested yet and are not mapped by default.
> RAM-only; firmware `T-PTMCDEUC-2220.4` only (the modules check their target bytes and do nothing on a mismatch).

## Layout
| Path | What |
|---|---|
| `dtspass/manifest.json` | Vetro shard manifest (id `dtspass`, permission `exec`, Control center card). |
| `dtspass/index.js` | Shard (ES5): card with an Auto-switch toggle and status, `start`/`stop`/`status`, routes `api/config` and `api/status`. |
| `dtspass/watch.sh` | Detached root watcher on the TV: arms the loopback once per boot, then flips it by the active source. |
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

## Open
- Other HDMI inputs: check whether the loopback follows the active port or stays on HDMI4; if not, a module that
  selects the loopback source port is needed.
- The cause of one silent TV reboot during the research (2026-12-06) is unknown.
