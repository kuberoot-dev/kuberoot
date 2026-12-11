#!/usr/bin/env python3
"""Read-only plain-HTTP registry for the stand's own images.

  registry.py <catalog.json> [port]

catalog.json maps "repository:tag" to an OCI layout directory; it is
reread on every request. Guests reach
it at 10.0.2.2:<port> through QEMU user networking, so runs pull nothing
from the internet. Every request is logged to stderr.
"""
import http.server, json, pathlib, sys, urllib.parse

catalog_path = pathlib.Path(sys.argv[1])
port = int(sys.argv[2]) if len(sys.argv) > 2 else 5000


def layouts():
    # Reread on every request: images are added while the registry runs.
    for name, path in json.loads(catalog_path.read_text()).items():
        repo, tag = name.rsplit(':', 1)
        root = pathlib.Path(path)
        desc = json.loads((root / 'index.json').read_text())['manifests'][0]
        yield repo, tag, root, desc


def blob(root, digest):
    # A layout's blobs are blobs/sha256/<hex>, or files named in its
    # digests.json (bulk-image.py's slots, written over in place).
    names = root / 'digests.json'
    if names.exists():
        name = json.loads(names.read_text()).get(digest)
        if name:
            return root / name
    return root / 'blobs/sha256' / digest[7:]


class Handler(http.server.BaseHTTPRequestHandler):
    def do_HEAD(self):
        self.serve(False)

    def do_GET(self):
        self.serve(True)

    def reply(self, status, media, data, digest, body):
        self.send_response(status)
        self.send_header('Docker-Distribution-API-Version', 'registry/2.0')
        if media:
            self.send_header('Content-Type', media)
        if digest:
            self.send_header('Docker-Content-Digest', digest)
        self.send_header('Content-Length', str(len(data)))
        self.end_headers()
        if body:
            self.wfile.write(data)

    def serve(self, body):
        path = urllib.parse.urlsplit(self.path).path
        if path.rstrip('/') == '/v2':
            return self.reply(200, 'application/json', b'{}', None, body)
        try:
            repo, kind, ref = path.removeprefix('/v2/').rsplit('/', 2)
        except ValueError:
            return self.reply(404, None, b'', None, body)
        for r, tag, root, desc in layouts():
            if r != repo:
                continue
            if kind == 'manifests' and ref in (tag, desc['digest']):
                data = blob(root, desc['digest']).read_bytes()
                return self.reply(200, desc['mediaType'], data, desc['digest'], body)
            if kind == 'blobs' and ref.startswith('sha256:'):
                f = blob(root, ref)
                if f.is_file():
                    return self.reply(200, 'application/octet-stream', f.read_bytes(), ref, body)
        return self.reply(404, None, b'', None, body)


http.server.ThreadingHTTPServer(('127.0.0.1', port), Handler).serve_forever()
