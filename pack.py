#!/usr/bin/env python3
# Pack the dtspass shard folder into a .vplugin (Vetro's JSON: {format, version, manifest, files}).
import json, os, sys
src = os.path.join(os.path.dirname(__file__), 'dtspass')
man = json.load(open(os.path.join(src, 'manifest.json')))
files = {}
for name in os.listdir(src):
    if name == 'manifest.json':
        continue
    p = os.path.join(src, name)
    if os.path.isfile(p):
        files[name] = open(p, 'r', encoding='utf-8').read()
out = {'format': 'vetro-plugin', 'version': 1, 'manifest': man, 'files': files}
dst = os.path.join(os.path.dirname(__file__), 'dtspass-%s.vplugin' % man['version'])
json.dump(out, open(dst, 'w'), ensure_ascii=False)
print('wrote', os.path.basename(dst), '(%d files: %s)' % (len(files), ', '.join(sorted(files))))
