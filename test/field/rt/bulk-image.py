#!/usr/bin/env python3
"""bulk-image.py <tag>: a 100 MB image of random content, rt-bulk:<tag>.

Each call writes a new single-layer OCI layout under /work/field-rt/bulk
(the last three are kept), and adds it to the registry's catalog, which the
registry rereads on every request. The layer holds the probe image's /bin
(busybox) so the pod can start, and 100 MB of random bytes.
"""
import hashlib, io, json, os, pathlib, shutil, sys, tarfile, gzip, time

tag = sys.argv[1]
root = pathlib.Path('/work/field-rt/bulk')
root.mkdir(exist_ok=True)
layout = root / tag
blobs = layout / 'blobs' / 'sha256'
blobs.mkdir(parents=True, exist_ok=True)
raw = io.BytesIO()
with tarfile.open(fileobj=raw, mode='w') as tar:
    probe = pathlib.Path('/work/field-rt/probe/rootfs-v2')
    for p in ['bin/busybox', 'bin/true', 'bin/sh']:
        tar.add(str(probe / p), arcname=p)
    data = os.urandom(100 * 1024 * 1024)
    info = tarfile.TarInfo('bulk.bin'); info.size = len(data)
    tar.addfile(info, io.BytesIO(data))
layer_raw = raw.getvalue()
diff_id = hashlib.sha256(layer_raw).hexdigest()
gz = gzip.compress(layer_raw, compresslevel=1, mtime=0)
def put(b, media):
    d = hashlib.sha256(b).hexdigest(); (blobs / d).write_bytes(b)
    return {'mediaType': media, 'digest': 'sha256:' + d, 'size': len(b)}
layer = put(gz, 'application/vnd.oci.image.layer.v1.tar+gzip')
cfg = put(json.dumps({'architecture': 'amd64', 'os': 'linux', 'config': {'Entrypoint': ['/bin/true']},
                      'rootfs': {'type': 'layers', 'diff_ids': ['sha256:' + diff_id]}}).encode(),
          'application/vnd.oci.image.config.v1+json')
man = put(json.dumps({'schemaVersion': 2, 'mediaType': 'application/vnd.oci.image.manifest.v1+json',
                      'config': cfg, 'layers': [layer]}).encode(), 'application/vnd.oci.image.manifest.v1+json')
(layout / 'index.json').write_text(json.dumps({'schemaVersion': 2, 'manifests': [man]}))
cat_path = pathlib.Path('/work/field-rt/probe/catalog.json')
cat = json.loads(cat_path.read_text())
cat['rt-bulk:' + tag] = str(layout)
old = sorted(k for k in cat if k.startswith('rt-bulk:'))[:-3]
for k in old:
    shutil.rmtree(cat.pop(k), ignore_errors=True)
cat_path.write_text(json.dumps(cat, indent=1))
print(f'image rt-bulk:{tag} {len(gz)} bytes {time.strftime("%H:%M:%S")}')
