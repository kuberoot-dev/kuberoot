#!/usr/bin/env python3
"""Packs a directory into a single-layer OCI image layout, without Docker.

  probe-image.py <rootfs dir> <layout dir> <entrypoint>

The layer is a reproducible tar.gz (sorted names, zero times, root owner).
"""
import gzip, hashlib, io, json, os, pathlib, sys, tarfile

root, layout, entry = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2]), sys.argv[3]
blobs = layout / 'blobs' / 'sha256'
blobs.mkdir(parents=True, exist_ok=True)

raw = io.BytesIO()
with tarfile.open(fileobj=raw, mode='w', format=tarfile.PAX_FORMAT) as tar:
    for path in sorted(root.rglob('*')):
        info = tar.gettarinfo(str(path), arcname=str(path.relative_to(root)))
        info.uid = info.gid = 0
        info.uname = info.gname = 'root'
        info.mtime = 0
        if info.isfile():
            with open(path, 'rb') as f:
                tar.addfile(info, f)
        else:
            tar.addfile(info)
diff_id = hashlib.sha256(raw.getvalue()).hexdigest()
gz = io.BytesIO()
with gzip.GzipFile(fileobj=gz, mode='wb', mtime=0) as g:
    g.write(raw.getvalue())


def put(data, media):
    digest = hashlib.sha256(data).hexdigest()
    (blobs / digest).write_bytes(data)
    return {'mediaType': media, 'digest': 'sha256:' + digest, 'size': len(data)}


layer = put(gz.getvalue(), 'application/vnd.oci.image.layer.v1.tar+gzip')
config = put(json.dumps({
    'architecture': 'amd64', 'os': 'linux',
    'config': {'Entrypoint': [entry], 'Env': ['PATH=/usr/bin:/bin']},
    'rootfs': {'type': 'layers', 'diff_ids': ['sha256:' + diff_id]},
}, separators=(',', ':')).encode(), 'application/vnd.oci.image.config.v1+json')
manifest = put(json.dumps({
    'schemaVersion': 2, 'mediaType': 'application/vnd.oci.image.manifest.v1+json',
    'config': config, 'layers': [layer],
}, separators=(',', ':')).encode(), 'application/vnd.oci.image.manifest.v1+json')
manifest['platform'] = {'architecture': 'amd64', 'os': 'linux'}
(layout / 'index.json').write_text(json.dumps({'schemaVersion': 2, 'manifests': [manifest]}))
(layout / 'oci-layout').write_text('{"imageLayoutVersion":"1.0.0"}')
print(manifest['digest'])
