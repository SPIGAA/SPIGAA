#!/usr/bin/env python3
"""Tests for Experimental release cleanup and inventory verification."""

from __future__ import annotations

import hashlib
import json
import os
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(__file__))

import experimental_release_assets as assets  # noqa: E402


def manifest_for(files: dict[str, bytes], *, version_code: int = 42) -> dict:
    entries = []
    for abi, offset in assets.ABI_OFFSETS.items():
        name = assets.FIXED_APKS[abi]
        raw = files[name]
        entries.append(
            {
                "abi": abi,
                "name": name,
                "url": assets.ASSET_URL_PREFIX + name,
                "size": len(raw),
                "sha256": hashlib.sha256(raw).hexdigest(),
                "versionCode": version_code + offset,
            }
        )
    return {
        "schemaVersion": 1,
        "applicationId": assets.APPLICATION_ID,
        "versionName": "1.0.0-experimental.42",
        "versionCode": version_code,
        "minSdk": 24,
        "apks": entries,
        "releaseUrl": "https://github.com/SPIGAA/SPIGAA/releases/tag/experimental",
        "sourceCommit": "a" * 40,
    }


class ClassificationTests(unittest.TestCase):
    def test_fixed_apks_and_manifest_are_kept(self):
        self.assertEqual(assets.obsolete_assets(list(assets.REQUIRED_ASSETS)), [])

    def test_legacy_versioned_apks_are_obsolete(self):
        names = [
            "spigaa-android-dev-armeabi-v7a-1042.apk",
            "spigaa-android-dev-arm64-v8a-2042.apk",
            "spigaa-android-dev-x86_64-4042.apk",
        ]
        self.assertEqual(assets.obsolete_assets(names), names)

    def test_checksum_assets_are_obsolete(self):
        self.assertEqual(
            assets.obsolete_assets(["SHA256SUMS-1.0.0-experimental.42.txt"]),
            ["SHA256SUMS-1.0.0-experimental.42.txt"],
        )

    def test_unrelated_assets_are_not_obsolete(self):
        names = ["update-android.json", "notes.txt", "spigaa-dev-arm64-v8a.apk"]
        self.assertEqual(assets.obsolete_assets(names), [])


class InventoryTests(unittest.TestCase):
    def test_exact_inventory_passes(self):
        assets.verify_inventory(sorted(assets.REQUIRED_ASSETS))

    def test_missing_fixed_apk_fails(self):
        names = sorted(assets.REQUIRED_ASSETS - {"spigaa-dev-arm64-v8a.apk"})
        with self.assertRaises(ValueError):
            assets.verify_inventory(names)

    def test_extra_asset_fails(self):
        names = sorted(assets.REQUIRED_ASSETS | {"spigaa-android-dev-arm64-v8a-2042.apk"})
        with self.assertRaises(ValueError):
            assets.verify_inventory(names)


class ManifestVerificationTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.files = {name: f"bytes-{name}".encode() for name in assets.FIXED_APKS.values()}
        for name, raw in self.files.items():
            with open(os.path.join(self.temp.name, name), "wb") as handle:
                handle.write(raw)
        self.manifest = manifest_for(self.files)

    def verify(self, manifest=None):
        assets.verify_manifest(
            manifest or self.manifest,
            self.temp.name,
            expected_version_name="1.0.0-experimental.42",
            expected_source_commit="a" * 40,
        )

    def test_valid_manifest_passes(self):
        self.verify()

    def test_checksum_mismatch_fails(self):
        payload = json.loads(json.dumps(self.manifest))
        payload["apks"][0]["sha256"] = "b" * 64
        with self.assertRaises(ValueError):
            self.verify(payload)

    def test_size_mismatch_fails(self):
        payload = json.loads(json.dumps(self.manifest))
        payload["apks"][0]["size"] += 1
        with self.assertRaises(ValueError):
            self.verify(payload)

    def test_versioned_name_fails(self):
        payload = json.loads(json.dumps(self.manifest))
        payload["apks"][0]["name"] = "spigaa-android-dev-armeabi-v7a-1042.apk"
        with self.assertRaises(ValueError):
            self.verify(payload)

    def test_wrong_url_fails(self):
        payload = json.loads(json.dumps(self.manifest))
        payload["apks"][0]["url"] = payload["apks"][0]["url"] + "?download=1"
        with self.assertRaises(ValueError):
            self.verify(payload)

    def test_wrong_abi_version_code_fails(self):
        payload = json.loads(json.dumps(self.manifest))
        payload["apks"][0]["versionCode"] += 1
        with self.assertRaises(ValueError):
            self.verify(payload)


class CleanupTests(unittest.TestCase):
    def test_cleanup_deletes_legacy_assets_and_is_idempotent(self):
        state = {
            "assets": [
                {"id": 1, "name": "spigaa-android-dev-armeabi-v7a-1042.apk"},
                {"id": 2, "name": "SHA256SUMS-1.0.0-experimental.42.txt"},
                {"id": 3, "name": "spigaa-dev-armeabi-v7a.apk"},
                {"id": 4, "name": "update-android.json"},
            ]
        }

        def request(method, url):
            if method == "GET" and url.endswith("/releases/tags/experimental"):
                return 200, json.dumps({"id": 99}).encode()
            if method == "GET" and "/releases/99/assets" in url:
                return 200, json.dumps(state["assets"]).encode()
            if method == "DELETE":
                asset_id = int(url.rsplit("/", 1)[1])
                before = len(state["assets"])
                state["assets"] = [
                    item for item in state["assets"] if item["id"] != asset_id
                ]
                if len(state["assets"]) == before:
                    return 404, b""
                return 204, b""
            raise AssertionError(f"unexpected request {method} {url}")

        result = assets.cleanup("owner/repo", "experimental", None, request=request)
        self.assertEqual(
            result["deleted"],
            [
                "spigaa-android-dev-armeabi-v7a-1042.apk",
                "SHA256SUMS-1.0.0-experimental.42.txt",
            ],
        )
        self.assertEqual(
            sorted(result["remaining"]),
            ["spigaa-dev-armeabi-v7a.apk", "update-android.json"],
        )

        # A second run finds nothing to delete and still succeeds.
        second = assets.cleanup("owner/repo", "experimental", None, request=request)
        self.assertEqual(second["deleted"], [])

    def test_cleanup_fails_visibly_on_delete_error(self):
        def request(method, url):
            if method == "GET" and url.endswith("/releases/tags/experimental"):
                return 200, json.dumps({"id": 99}).encode()
            if method == "GET":
                return 200, json.dumps(
                    [{"id": 1, "name": "spigaa-android-dev-arm64-v8a-2042.apk"}]
                ).encode()
            return 500, b"boom"

        with self.assertRaises(RuntimeError):
            assets.cleanup("owner/repo", "experimental", None, request=request)


if __name__ == "__main__":
    unittest.main()
