#!/usr/bin/env python3
# Rebuild the shard's payload (kernel modules + edidtool as base64 text, Vetro bundles are text only).
# usage: mkpayload.py <tizen-dts-passthrough checkout> <dir with edidtool.dll, .runtimeconfig.json, .deps.json>
import base64, hashlib, os, shutil, sys
repo, edt = sys.argv[1], sys.argv[2]
dst = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'dtspass')
binaries = {
    'det3.ko': os.path.join(repo, 'edid/prebuilt/det3.ko'),          # WriteEDID detour, 7 SADs
    'lpset0.ko': os.path.join(repo, 'earc-loopback/lpset0.ko'),      # loopback off
    'lpset1.ko': os.path.join(repo, 'earc-loopback/lpset1.ko'),      # loopback on
    'edidtool.dll': os.path.join(edt, 'edidtool.dll'),               # V4L2 DATA_RELOAD (source: physmem/)
}
plain = ['edidtool.runtimeconfig.json', 'edidtool.deps.json']
sums = []
for name, src in sorted(binaries.items()):
    data = open(src, 'rb').read()
    open(os.path.join(dst, name + '.b64'), 'w').write(base64.encodebytes(data).decode())
    sums.append('%s  %s' % (hashlib.md5(data).hexdigest(), name))
for name in plain:
    shutil.copyfile(os.path.join(edt, name), os.path.join(dst, name))
    sums.append('%s  %s' % (hashlib.md5(open(os.path.join(dst, name), 'rb').read()).hexdigest(), name))
open(os.path.join(dst, 'payload.md5'), 'w').write('\n'.join(sums) + '\n')
print('\n'.join(sums))
