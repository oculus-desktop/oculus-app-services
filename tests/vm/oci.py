#!/usr/bin/python3
# Serves one OCI image layout (flatpak build-bundle --oci) as a Flatpak OCI remote: oci.py LAYOUT HOST CERT KEY
import http.server
import json
import ssl
import sys

layout, host, cert, key = sys.argv[1:5]


def blob(digest):
    with open(f'{layout}/blobs/{digest.replace(":", "/")}', 'rb') as f:
        return f.read()


with open(f'{layout}/index.json') as f:
    manifest = json.load(f)['manifests'][0]
config = json.loads(blob(json.loads(blob(manifest['digest']))['config']['digest']))
labels = {**manifest.get('annotations', {}), **config.get('config', {}).get('Labels', {})}
index = json.dumps({'Registry': f'https://{host}/', 'Results': [{'Name': 'parts', 'Images': [{
    'Tags': ['latest'], 'Digest': manifest['digest'], 'MediaType': manifest['mediaType'],
    'OS': config['os'], 'Architecture': config['architecture'], 'Labels': labels}]}]}).encode()


class Registry(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        path = self.path.split('?')[0]
        kind = manifest['mediaType'] if '/manifests/' in path else 'application/octet-stream'
        try:
            if path == '/index/static':
                body, kind = index, 'application/json'
            elif path == '/v2/':
                body = b'{}'
            else:
                body = blob(path.rsplit('/', 1)[1])
        except OSError:
            return self.send_error(404)
        self.send_response(200)
        self.send_header('Content-Type', kind)
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        if self.command != 'HEAD':
            self.wfile.write(body)

    do_HEAD = do_GET


server = http.server.ThreadingHTTPServer(('127.0.0.1', 443), Registry)
context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
context.load_cert_chain(cert, key)
server.socket = context.wrap_socket(server.socket, server_side=True)
server.serve_forever()
