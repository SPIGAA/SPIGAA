#!/usr/bin/env python3
"""Tests for the fail-closed Experimental release state fetch."""

from __future__ import annotations

import json
import os
import sys
import threading
import unittest
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

sys.path.insert(0, os.path.dirname(__file__))

import fetch_experimental_state as state  # noqa: E402


class Handler(BaseHTTPRequestHandler):
    response_code = 200
    response_body = b"{}"
    routes: dict[str, tuple[int, bytes]] = {}

    def do_GET(self) -> None:  # noqa: N802 - http.server API
        code, body = self.routes.get(self.path, (self.response_code, self.response_body))
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args) -> None:  # silence test output
        return


class StateFetchTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        cls.thread = threading.Thread(target=cls.server.serve_forever, daemon=True)
        cls.thread.start()
        cls.base = f"http://127.0.0.1:{cls.server.server_address[1]}"

    @classmethod
    def tearDownClass(cls):
        cls.server.shutdown()
        cls.server.server_close()
        cls.thread.join(timeout=5)

    def setUp(self):
        Handler.routes = {}

    def fetch(self):
        return state.fetch_state(
            repo="owner/repo",
            tag="experimental",
            manifest_url=f"{self.base}/download/update-android.json",
            token=None,
            api_base=self.base,
        )

    def test_missing_release_is_empty(self):
        Handler.routes = {"/repos/owner/repo/releases/tags/experimental": (404, b"")}
        manifest, assets = self.fetch()
        self.assertEqual(manifest, "")
        self.assertEqual(assets, [])

    def test_release_with_manifest(self):
        release = {"assets": [{"name": "update-android.json"}, {"name": "a.apk"}]}
        Handler.routes = {
            "/repos/owner/repo/releases/tags/experimental": (
                200,
                json.dumps(release).encode(),
            ),
            "/download/update-android.json": (200, b'{"versionCode": 42}'),
        }
        manifest, assets = self.fetch()
        self.assertEqual(manifest, '{"versionCode": 42}')
        self.assertEqual(assets, ["update-android.json", "a.apk"])

    def test_partial_release_without_manifest(self):
        release = {"assets": [{"name": "a.apk"}]}
        Handler.routes = {
            "/repos/owner/repo/releases/tags/experimental": (
                200,
                json.dumps(release).encode(),
            )
        }
        manifest, assets = self.fetch()
        self.assertEqual(manifest, "")
        self.assertEqual(assets, ["a.apk"])

    def test_api_error_fails_closed(self):
        Handler.routes = {"/repos/owner/repo/releases/tags/experimental": (500, b"boom")}
        with self.assertRaises(RuntimeError):
            self.fetch()

    def test_invalid_json_fails_closed(self):
        Handler.routes = {"/repos/owner/repo/releases/tags/experimental": (200, b"not json")}
        with self.assertRaises(RuntimeError):
            self.fetch()

    def test_manifest_download_error_fails_closed(self):
        release = {"assets": [{"name": "update-android.json"}]}
        Handler.routes = {
            "/repos/owner/repo/releases/tags/experimental": (
                200,
                json.dumps(release).encode(),
            ),
            "/download/update-android.json": (500, b"boom"),
        }
        with self.assertRaises(RuntimeError):
            self.fetch()


if __name__ == "__main__":
    unittest.main()
