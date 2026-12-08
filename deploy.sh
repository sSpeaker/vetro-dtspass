#!/bin/sh
# Pack and install the dtspass shard on the TV through Vetro's plugin API (disable -> install newest -> enable).
set -eu
TV="${VETRO_URL:?set VETRO_URL, e.g. VETRO_URL=http://<tv-ip>:8099}"
cd "$(dirname "$0")"
python3 pack.py
F=$(ls -1 dtspass-*.vplugin 2>/dev/null | sort -V | tail -n 1)
[ -n "$F" ] || { echo "no dtspass-*.vplugin" >&2; exit 1; }
H=$(sha256sum "$F" 2>/dev/null | cut -d' ' -f1 || shasum -a 256 "$F" | cut -d' ' -f1)
echo "installing $F ($H)"
curl -fsS -m 20 -X POST "$TV/plugins/dtspass/disable" >/dev/null 2>&1 || true
curl -sS -m 30 -X POST -H 'Content-Type: application/json' -H "X-Vetro-Sha256: $H" --data-binary "@$F" "$TV/plugins/install"; echo
curl -sS -m 20 -X POST "$TV/plugins/dtspass/enable"; echo
sleep 2
curl -fsS -m 10 "$TV/plugins" | python3 -c 'import json,sys
for p in json.load(sys.stdin)["plugins"]:
    if p["id"]=="dtspass": print(p["version"],"enabled" if p["enabled"] else "off",p.get("state"),p.get("lastError") or "")'
