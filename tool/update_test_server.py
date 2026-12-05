#!/usr/bin/env python3
"""Minimal local server for testing the SPIGAA Android updater.

Usage:
  python3 tool/update_test_server.py --apk /tmp/spigaa-1.0.1.apk \
      --abi x86_64 --version-name 1.0.1 --version-code 2 --port 8000

Build the app with the same local URL, then forward the port from the device:
  adb reverse tcp:8000 tcp:8000

  flutter build apk --debug \
      --target-platform android-x64 \
      --dart-define=UPDATE_MANIFEST_URL=http://127.0.0.1:8000/update-android.json \
      --dart-define=ALLOW_HTTP_UPDATE_URLS=true \
      --build-name=1.0.0 --build-number=1
"""
from __future__ import annotations

import argparse
import hashlib
import json
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path


def sha256(path: Path) -> str:
    h = hashlib.sha256()
    with path.open('rb') as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b''):
            h.update(chunk)
    return h.hexdigest()


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument('--apk', required=True)
    parser.add_argument('--version-name', required=True)
    parser.add_argument('--version-code', required=True, type=int)
    parser.add_argument('--port', default=8000, type=int)
    parser.add_argument('--host', default='0.0.0.0')
    parser.add_argument('--public-host', default='',
                        help='External host/IP to use in manifest URLs (default: host or 127.0.0.1)')
    parser.add_argument('--notes', default='Local test update')
    parser.add_argument('--application-id', default='com.SPIGAA.SPIGAA')
    parser.add_argument('--abi', default='arm64-v8a',
                        choices=['armeabi-v7a', 'arm64-v8a', 'x86_64'])
    args = parser.parse_args()

    if not args.public_host:
        args.public_host = args.host if args.host != "0.0.0.0" else "127.0.0.1"

    apk = Path(args.apk).resolve()
    data = apk.read_bytes()
    digest = sha256(apk)
    base_url = f'http://{args.public_host}:{args.port}'
    manifest = {
        'schemaVersion': 1,
        'applicationId': args.application_id,
        'versionName': args.version_name,
        'versionCode': args.version_code,
        'minSdk': 24,
        'apks': [
            {
                'abi': args.abi,
                'name': apk.name,
                'url': f'{base_url}/{apk.name}',
                'size': len(data),
                'sha256': digest,
            },
        ],
        'releaseUrl': f'{base_url}/release',
        'notes': args.notes,
    }
    manifest_bytes = json.dumps(manifest, indent=2).encode()

    class Handler(BaseHTTPRequestHandler):
        def do_GET(self):  # noqa: N802
            if self.path in ('/update-android.json', '/update.json'):
                body = manifest_bytes
                ctype = 'application/json'
            elif self.path == f'/{apk.name}':
                body = data
                ctype = 'application/vnd.android.package-archive'
            else:
                self.send_error(404)
                return
            self.send_response(200)
            self.send_header('Content-Type', ctype)
            self.send_header('Content-Length', str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def log_message(self, fmt, *args):
            print(f'{self.address_string()} - {fmt % args}')

    server = ThreadingHTTPServer((args.host, args.port), Handler)
    print(f'Serving manifest at {base_url}/update-android.json')
    print(f'APK: {apk} sha256={digest} size={len(data)}')
    print('For Android emulator use UPDATE_MANIFEST_URL=http://10.0.2.2:%d/update-android.json' % args.port)
    server.serve_forever()


if __name__ == '__main__':
    main()
