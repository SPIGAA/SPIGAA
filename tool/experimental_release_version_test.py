#!/usr/bin/env python3
"""Tests for the Experimental version resolver (stdlib unittest)."""

from __future__ import annotations

import json
import os
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(__file__))

import experimental_release_version as version  # noqa: E402

SHA_A = "a" * 40
SHA_B = "b" * 40


def manifest(base: int, source: str) -> str:
    return json.dumps(
        {
            "schemaVersion": 1,
            "applicationId": version.APPLICATION_ID,
            "versionName": f"1.0.0-experimental.{base}",
            "versionCode": base,
            "minSdk": 24,
            "apks": [],
            "releaseUrl": "https://github.com/SPIGAA/SPIGAA/releases/tag/experimental",
            "sourceCommit": source,
        }
    )


def resolve(candidate: int, manifest_text: str = "", assets: list[str] | None = None):
    return version.resolve(
        app_version="1.0.0",
        head_sha=SHA_A,
        candidate_base=candidate,
        manifest_text=manifest_text,
        assets_text=json.dumps(assets or []),
    )


class ResolveTests(unittest.TestCase):
    def test_first_release_uses_candidate(self):
        result = resolve(42)
        self.assertEqual(result["base"], 42)
        self.assertEqual(result["mode"], "new")
        self.assertEqual(result["versionName"], "1.0.0-experimental.42")

    def test_same_commit_is_idempotent(self):
        result = resolve(50, manifest(42, SHA_A))
        self.assertEqual(result["base"], 42)
        self.assertEqual(result["mode"], "idempotent")

    def test_same_commit_does_not_downgrade(self):
        result = resolve(41, manifest(42, SHA_A))
        self.assertEqual(result["base"], 42)
        self.assertEqual(result["mode"], "idempotent")

    def test_new_commit_uses_higher_candidate(self):
        result = resolve(50, manifest(42, SHA_B))
        self.assertEqual(result["base"], 50)
        self.assertEqual(result["mode"], "new")

    def test_new_commit_bumps_past_published(self):
        result = resolve(43, manifest(42, SHA_B))
        self.assertEqual(result["base"], 43)
        self.assertEqual(result["mode"], "new")

    def test_assets_raise_floor_without_manifest(self):
        result = resolve(
            10,
            "",
            [
                "spigaa-android-dev-armeabi-v7a-1042.apk",
                "spigaa-android-dev-arm64-v8a-2042.apk",
                "spigaa-android-dev-x86_64-4042.apk",
            ],
        )
        self.assertEqual(result["base"], 43)
        self.assertEqual(result["mode"], "new")

    def test_fixed_assets_do_not_raise_floor_or_fail(self):
        result = resolve(
            10,
            "",
            [
                "spigaa-dev-armeabi-v7a.apk",
                "spigaa-dev-arm64-v8a.apk",
                "spigaa-dev-x86_64.apk",
                "update-android.json",
            ],
        )
        self.assertEqual(result["base"], 10)
        self.assertEqual(result["mode"], "new")

    def test_fixed_assets_keep_same_commit_idempotent(self):
        result = resolve(
            50,
            manifest(42, SHA_A),
            [
                "spigaa-dev-armeabi-v7a.apk",
                "spigaa-dev-arm64-v8a.apk",
                "spigaa-dev-x86_64.apk",
            ],
        )
        self.assertEqual(result["base"], 42)
        self.assertEqual(result["mode"], "idempotent")

    def test_unrelated_assets_are_ignored(self):
        result = resolve(
            10,
            manifest(42, SHA_B),
            ["notes.txt", "SHA256SUMS-1.0.0-experimental.42.txt"],
        )
        self.assertEqual(result["base"], 43)

    def test_legacy_assets_and_manifest_take_maximum(self):
        result = resolve(
            10,
            manifest(42, SHA_B),
            ["spigaa-android-dev-arm64-v8a-2050.apk"],
        )
        self.assertEqual(result["base"], 51)

    def test_rejects_wrong_application_id(self):
        text = json.loads(manifest(42, SHA_B))
        text["applicationId"] = "com.SPIGAA.SPIGAA"
        with self.assertRaises(ValueError):
            resolve(43, json.dumps(text))

    def test_rejects_invalid_head_sha(self):
        with self.assertRaises(ValueError):
            version.resolve(
                app_version="1.0.0",
                head_sha="not-a-sha",
                candidate_base=1,
                manifest_text="",
                assets_text="[]",
            )

    def test_rejects_non_semver_app_version(self):
        with self.assertRaises(ValueError):
            version.resolve(
                app_version="1.0.0+1",
                head_sha=SHA_A,
                candidate_base=1,
                manifest_text="",
                assets_text="[]",
            )


class CommandLineTests(unittest.TestCase):
    def test_expect_base_mismatch_fails(self):
        with tempfile.TemporaryDirectory() as tmp:
            manifest_path = os.path.join(tmp, "manifest.json")
            with open(manifest_path, "w", encoding="utf-8") as handle:
                handle.write(manifest(42, SHA_B))
            code = version.main(
                [
                    "--app-version",
                    "1.0.0",
                    "--head-sha",
                    SHA_A,
                    "--candidate-base",
                    "50",
                    "--manifest-file",
                    manifest_path,
                    "--expect-base",
                    "42",
                ]
            )
        self.assertEqual(code, 1)

    def test_expect_base_match_succeeds_and_writes_output(self):
        with tempfile.TemporaryDirectory() as tmp:
            output = os.path.join(tmp, "out")
            code = version.main(
                [
                    "--app-version",
                    "1.0.0",
                    "--head-sha",
                    SHA_A,
                    "--candidate-base",
                    "42",
                    "--github-output",
                    output,
                    "--expect-base",
                    "42",
                ]
            )
            self.assertEqual(code, 0)
            with open(output, "r", encoding="utf-8") as handle:
                body = handle.read()
        self.assertIn("base=42\n", body)
        self.assertIn("version_name=1.0.0-experimental.42\n", body)
        self.assertIn("mode=new\n", body)


if __name__ == "__main__":
    unittest.main()
