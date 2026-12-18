#!/usr/bin/env python3
"""Clean up and verify the fixed-name Experimental release inventory.

The Experimental release now publishes exactly three fixed APK names, the iOS
IPA, plus the manifest.  Older publications used version-qualified APK names
and a standalone ``SHA256SUMS-*.txt`` asset; those are removed only after a
successful manifest publication, so clients never lose an asset that the
manifest still references.

Both operations are deliberately strict:

* cleanup tolerates an already-deleted asset (HTTP 404) so re-running is
  idempotent, but fails on any other deletion error;
* verification requires exactly the five expected assets, then checks every
  manifest URL, file size, and SHA-256 against the bytes downloaded from the
  release.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import sys
import urllib.error
import urllib.request

APPLICATION_ID = "com.SPIGAA.SPIGAA.dev"
MANIFEST_ASSET = "update-android.json"
IOS_ASSET = "spigaa-dev-ios.ipa"
ABI_OFFSETS = {
    "armeabi-v7a": 1000,
    "arm64-v8a": 2000,
    "x86_64": 4000,
}
FIXED_APKS = {abi: f"spigaa-dev-{abi}.apk" for abi in ABI_OFFSETS}
REQUIRED_ASSETS = frozenset((*FIXED_APKS.values(), IOS_ASSET, MANIFEST_ASSET))
LEGACY_APK_RE = re.compile(
    r"^spigaa-android-dev-(armeabi-v7a|arm64-v8a|x86_64)-[0-9]+\.apk$"
)
LEGACY_SUMS_RE = re.compile(r"^SHA256SUMS-.+\.txt$")
ASSET_URL_PREFIX = (
    "https://github.com/SPIGAA/SPIGAA/releases/download/experimental/"
)


def is_obsolete(name: str) -> bool:
    """True for assets removed after a successful fixed-name publication."""
    return bool(LEGACY_APK_RE.match(name) or LEGACY_SUMS_RE.match(name))


def obsolete_assets(names: list[str]) -> list[str]:
    return [name for name in names if is_obsolete(name)]


def verify_inventory(names: list[str]) -> None:
    """Require exactly the fixed APKs and manifest, nothing else."""
    actual = set(names)
    missing = sorted(REQUIRED_ASSETS - actual)
    extra = sorted(actual - REQUIRED_ASSETS)
    if missing or extra:
        problems = []
        if missing:
            problems.append(f"missing assets: {', '.join(missing)}")
        if extra:
            problems.append(f"unexpected assets: {', '.join(extra)}")
        raise ValueError("Experimental release inventory is wrong: " + "; ".join(problems))


def verify_manifest(
    manifest: dict,
    download_dir: str,
    *,
    expected_version_name: str | None = None,
    expected_source_commit: str | None = None,
) -> None:
    """Check the manifest against the bytes downloaded from the release."""
    if manifest.get("schemaVersion") != 1:
        raise ValueError("manifest schemaVersion must be 1")
    if manifest.get("applicationId") != APPLICATION_ID:
        raise ValueError("manifest applicationId is wrong")
    version_code = manifest.get("versionCode")
    if not isinstance(version_code, int) or isinstance(version_code, bool):
        raise ValueError("manifest versionCode must be an integer")
    if version_code <= 0:
        raise ValueError("manifest versionCode must be positive")
    if expected_version_name is not None and manifest.get("versionName") != expected_version_name:
        raise ValueError(
            f"manifest versionName is {manifest.get('versionName')!r}, "
            f"expected {expected_version_name!r}"
        )
    if expected_source_commit is not None and manifest.get("sourceCommit") != expected_source_commit:
        raise ValueError("manifest sourceCommit does not match the validated commit")

    apks = manifest.get("apks")
    if not isinstance(apks, list) or len(apks) != len(FIXED_APKS):
        raise ValueError("manifest must contain exactly three APKs")

    seen: set[str] = set()
    for apk in apks:
        if not isinstance(apk, dict):
            raise ValueError("manifest APK entries must be objects")
        abi = apk.get("abi")
        if abi not in FIXED_APKS:
            raise ValueError(f"manifest has an unsupported ABI: {abi!r}")
        if abi in seen:
            raise ValueError(f"manifest repeats ABI {abi!r}")
        seen.add(abi)

        name = FIXED_APKS[abi]
        if apk.get("name") != name:
            raise ValueError(f"manifest name for {abi} is {apk.get('name')!r}, expected {name!r}")
        expected_url = ASSET_URL_PREFIX + name
        if apk.get("url") != expected_url:
            raise ValueError(f"manifest URL for {abi} is not {expected_url!r}")
        expected_code = version_code + ABI_OFFSETS[abi]
        if apk.get("versionCode") != expected_code:
            raise ValueError(
                f"manifest versionCode for {abi} is {apk.get('versionCode')!r}, "
                f"expected {expected_code}"
            )

        path = os.path.join(download_dir, name)
        if not os.path.isfile(path):
            raise ValueError(f"downloaded asset is missing: {name}")
        with open(path, "rb") as handle:
            raw = handle.read()
        if apk.get("size") != len(raw):
            raise ValueError(f"size mismatch for {name}")
        if apk.get("sha256") != hashlib.sha256(raw).hexdigest():
            raise ValueError(f"SHA-256 mismatch for {name}")

    if seen != set(FIXED_APKS):
        raise ValueError("manifest does not cover every ABI")


def _request(method: str, url: str, token: str | None) -> tuple[int, bytes]:
    request = urllib.request.Request(url, method=method)
    request.add_header("Accept", "application/vnd.github+json")
    request.add_header("X-GitHub-Api-Version", "2022-11-28")
    request.add_header("User-Agent", "SPIGAA-experimental-release-assets")
    if token:
        request.add_header("Authorization", f"Bearer {token}")
    try:
        with urllib.request.urlopen(request, timeout=30) as response:
            return response.status, response.read()
    except urllib.error.HTTPError as exc:
        try:
            return exc.code, exc.read()
        finally:
            exc.close()
    except urllib.error.URLError as exc:
        raise RuntimeError(f"network error calling {url}: {exc.reason}") from exc


def _api_json(status: int, body: bytes, url: str):
    if status != 200:
        raise RuntimeError(f"GitHub API returned HTTP {status} for {url}: {body[:500]!r}")
    try:
        return json.loads(body)
    except json.JSONDecodeError as exc:
        raise RuntimeError(f"GitHub API returned invalid JSON for {url}: {exc}") from exc


def fetch_release_id(repo: str, tag: str, request) -> int:
    url = f"https://api.github.com/repos/{repo}/releases/tags/{tag}"
    status, body = request("GET", url)
    release = _api_json(status, body, url)
    release_id = release.get("id") if isinstance(release, dict) else None
    if not isinstance(release_id, int):
        raise RuntimeError("release response has no numeric id")
    return release_id


def list_release_assets(repo: str, release_id: int, request) -> list[dict]:
    assets: list[dict] = []
    page = 1
    while True:
        url = (
            f"https://api.github.com/repos/{repo}/releases/{release_id}/assets"
            f"?per_page=100&page={page}"
        )
        status, body = request("GET", url)
        batch = _api_json(status, body, url)
        if not isinstance(batch, list):
            raise RuntimeError("release assets response must be a JSON array")
        assets.extend(item for item in batch if isinstance(item, dict))
        if len(batch) < 100:
            return assets
        page += 1


def delete_asset(repo: str, asset_id: int, request) -> None:
    url = f"https://api.github.com/repos/{repo}/releases/assets/{asset_id}"
    status, body = request("DELETE", url)
    # 404: an earlier attempt (or a concurrent run) already removed it.
    if status not in (200, 204, 404):
        raise RuntimeError(
            f"deleting asset {asset_id} returned HTTP {status}: {body[:500]!r}"
        )


def cleanup(repo: str, tag: str, token: str | None, request=None) -> dict:
    """Delete legacy assets, then prove none remain."""
    if request is None:
        request = lambda method, url: _request(method, url, token)

    release_id = fetch_release_id(repo, tag, request)
    assets = list_release_assets(repo, release_id, request)
    targets = [asset for asset in assets if is_obsolete(str(asset.get("name", "")))]
    deleted: list[str] = []
    for asset in targets:
        name = str(asset.get("name"))
        asset_id = asset.get("id")
        if not isinstance(asset_id, int):
            raise RuntimeError(f"asset {name!r} has no numeric id")
        delete_asset(repo, asset_id, request)
        deleted.append(name)

    remaining = list_release_assets(repo, release_id, request)
    leftovers = sorted(
        str(asset.get("name"))
        for asset in remaining
        if is_obsolete(str(asset.get("name", "")))
    )
    if leftovers:
        raise RuntimeError(
            "obsolete Experimental assets remain after cleanup: " + ", ".join(leftovers)
        )
    return {
        "deleted": deleted,
        "remaining": sorted(str(asset.get("name")) for asset in remaining),
    }


def _read_asset_names(path: str) -> list[str]:
    with open(path, "r", encoding="utf-8") as handle:
        text = handle.read()
    try:
        parsed = json.loads(text)
    except json.JSONDecodeError:
        return [line.strip() for line in text.splitlines() if line.strip()]
    if not isinstance(parsed, list) or not all(isinstance(item, str) for item in parsed):
        raise ValueError("assets file must contain a JSON array of names")
    return parsed


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="command", required=True)

    cleanup_parser = sub.add_parser("cleanup", help="delete legacy assets")
    cleanup_parser.add_argument("--repo", required=True)
    cleanup_parser.add_argument("--tag", required=True)

    verify_parser = sub.add_parser("verify", help="verify final release inventory")
    verify_parser.add_argument("--assets-file", required=True)
    verify_parser.add_argument("--manifest-file", required=True)
    verify_parser.add_argument("--download-dir", required=True)
    verify_parser.add_argument("--version-name")
    verify_parser.add_argument("--source-commit")

    args = parser.parse_args(argv)

    try:
        if args.command == "cleanup":
            result = cleanup(
                repo=args.repo,
                tag=args.tag,
                token=os.environ.get("GH_TOKEN"),
            )
            print(json.dumps(result, indent=2, sort_keys=True))
            return 0

        names = _read_asset_names(args.assets_file)
        verify_inventory(names)
        with open(args.manifest_file, "r", encoding="utf-8") as handle:
            manifest = json.load(handle)
        verify_manifest(
            manifest,
            args.download_dir,
            expected_version_name=args.version_name,
            expected_source_commit=args.source_commit,
        )
        print("Final Experimental inventory, URLs, sizes, and SHA-256 values verified.")
        return 0
    except (ValueError, RuntimeError, OSError, json.JSONDecodeError) as exc:
        print(f"::error::{exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
