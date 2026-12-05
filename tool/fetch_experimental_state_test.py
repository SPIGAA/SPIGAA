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

    def release_routes(self, assets, release_id=7):
        return {
            "/repos/owner/repo/releases/tags/experimental": (
                200,
                json.dumps({"id": release_id}).encode(),
            ),
            f"/repos/owner/repo/releases/{release_id}/assets?per_page=100&page=1": (
                200,
                json.dumps([{"name": name} for name in assets]).encode(),
            ),
        }

    def test_release_with_manifest(self):
        routes = self.release_routes(["update-android.json", "a.apk"])
        routes["/download/update-android.json"] = (200, b'{"versionCode": 42}')
        Handler.routes = routes
        manifest, assets = self.fetch()
        self.assertEqual(manifest, '{"versionCode": 42}')
        self.assertEqual(assets, ["update-android.json", "a.apk"])

    def test_partial_release_without_manifest(self):
        Handler.routes = self.release_routes(["a.apk"])
        manifest, assets = self.fetch()
        self.assertEqual(manifest, "")
        self.assertEqual(assets, ["a.apk"])

    def test_api_error_fails_closed(self):
        Handler.routes = {"/repos/owner/repo/releases/tags/experimental": (500, b"boom")}
        with self.assertRaises(RuntimeError):
            self.fetch()

    def test_asset_api_error_fails_closed(self):
        Handler.routes = {
            "/repos/owner/repo/releases/tags/experimental": (
                200,
                json.dumps({"id": 7}).encode(),
            ),
            "/repos/owner/repo/releases/7/assets?per_page=100&page=1": (500, b"boom"),
        }
        with self.assertRaises(RuntimeError):
            self.fetch()

    def test_invalid_json_fails_closed(self):
        Handler.routes = {"/repos/owner/repo/releases/tags/experimental": (200, b"not json")}
        with self.assertRaises(RuntimeError):
            self.fetch()

    def test_manifest_download_error_fails_closed(self):
        routes = self.release_routes(["update-android.json"])
        routes["/download/update-android.json"] = (500, b"boom")
        Handler.routes = routes
        with self.assertRaises(RuntimeError):
            self.fetch()

    def test_asset_listing_is_paginated(self):
        first = [{"name": f"a{i}.apk"} for i in range(100)]
        routes = self.release_routes([])
        routes["/repos/owner/repo/releases/7/assets?per_page=100&page=1"] = (
            200,
            json.dumps(first).encode(),
        )
        routes["/repos/owner/repo/releases/7/assets?per_page=100&page=2"] = (
            200,
            json.dumps([{"name": "update-android.json"}]).encode(),
        )
        routes["/download/update-android.json"] = (200, b'{"versionCode": 42}')
        Handler.routes = routes
        manifest, assets = self.fetch()
        self.assertEqual(manifest, '{"versionCode": 42}')
        self.assertEqual(len(assets), 101)
        self.assertEqual(assets[-1], "update-android.json")


if __name__ == "__main__":
    unittest.main()
