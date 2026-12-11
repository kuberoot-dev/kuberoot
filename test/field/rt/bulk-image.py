#!/usr/bin/env python3
"""bulk-image.py <tag>: a 100 MB image of random content, rt-bulk:<tag>.

Images go to three slots under /work/field-rt/bulk, used in turn and
written over in place (nothing on the stand is deleted), so at most three
images take room. Each slot is an OCI layout whose blobs keep fixed file
names; digests.json maps each blob's digest to its file for the registry.
The catalog, which the registry rereads on every request, keeps the last
three tags. The layer holds the probe image's /bin (busybox) so the pod
can start, and 100 MB of random bytes.
"""
import hashlib, io, json, os, pathlib, sys, tarfile, gzip, time

tag = sys.argv[1]
root = pathlib.Path('/work/field-rt/bulk')
root.mkdir(exist_ok=True)
cat_path = pathlib.Path('/work/field-rt/probe/catalog.json')
cat = json.loads(cat_path.read_text())
count_file = root / 'next-slot'
n = int(count_file.read_text()) if count_file.exists() else 0
count_file.write_text(str((n + 1) % 3))
layout = root / f'slot{n % 3}'
layout.mkdir(exist_ok=True)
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
files = {}
def put(b, media, name):
    d = hashlib.sha256(b).hexdigest(); (layout / name).write_bytes(b)
    files['sha256:' + d] = name
    return {'mediaType': media, 'digest': 'sha256:' + d, 'size': len(b)}
layer = put(gz, 'application/vnd.oci.image.layer.v1.tar+gzip', 'layer.blob')
cfg = put(json.dumps({'architecture': 'amd64', 'os': 'linux', 'config': {'Entrypoint': ['/bin/true']},
                      'rootfs': {'type': 'layers', 'diff_ids': ['sha256:' + diff_id]}}).encode(),
          'application/vnd.oci.image.config.v1+json', 'config.blob')
man = put(json.dumps({'schemaVersion': 2, 'mediaType': 'application/vnd.oci.image.manifest.v1+json',
                      'config': cfg, 'layers': [layer]}).encode(), 'application/vnd.oci.image.manifest.v1+json', 'manifest.blob')
(layout / 'digests.json').write_text(json.dumps(files))
(layout / 'index.json').write_text(json.dumps({'schemaVersion': 2, 'manifests': [man]}))
# The slot's earlier tag leaves the catalog with its content (and so do
# tags of layouts from before the slots).
slots = {str(root / f'slot{i}') for i in range(3)}
for k in [k for k, v in cat.items() if k.startswith('rt-bulk:') and (v == str(layout) or v not in slots)]:
    cat.pop(k)
cat['rt-bulk:' + tag] = str(layout)
cat_path.write_text(json.dumps(cat, indent=1))
print(f'image rt-bulk:{tag} {len(gz)} bytes {time.strftime("%H:%M:%S")}')
