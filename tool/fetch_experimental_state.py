#!/usr/bin/env python3
"""Fetch the published Experimental release state, failing closed.

The Experimental version resolver needs two things:

* the current ``update-android.json`` (if any);
* the current ``update-android.json`` (if any);
* the names of the assets on the fixed ``experimental`` release, so legacy
  version-qualified APKs from the previous pipeline still raise the version
  floor until they are cleaned up.

A transient API/network failure must **not** look like "no release": that could
let a new run publish a lower versionCode.  This helper therefore distinguishes
a real 404 (channel not started yet) from every other failure, and aborts on
anything it cannot prove.
"""

from __future__ import annotations

import argparse
import json
import os
import sys
import urllib.error
import urllib.request

MANIFEST_ASSET = "update-android.json"


def _request(url: str, *, token: str | None = None) -> tuple[int, bytes]:
    request = urllib.request.Request(url, method="GET")
    request.add_header("Accept", "application/vnd.github+json")
    request.add_header("X-GitHub-Api-Version", "2022-11-28")
    request.add_header("User-Agent", "SPIGAA-experimental-release-state")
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
        raise RuntimeError(f"network error fetching {url}: {exc.reason}") from exc


def fetch_state(
    *,
    repo: str,
    tag: str,
    manifest_url: str,
    token: str | None,
    api_base: str = "https://api.github.com",
) -> tuple[str, list[str]]:
    """Return ``(manifest_text, asset_names)`` or raise on unsafe ambiguity."""
    release_url = f"{api_base.rstrip('/')}/repos/{repo}/releases/tags/{tag}"
    status, body = _request(release_url, token=token)
    if status == 404:
        return "", []
    if status != 200:
        raise RuntimeError(
            f"GitHub release API returned HTTP {status} for {repo}@{tag}: "
            f"{body[:500]!r}"
        )

    try:
        release = json.loads(body)
    except json.JSONDecodeError as exc:
        raise RuntimeError(f"release API returned invalid JSON: {exc}") from exc
    if not isinstance(release, dict):
        raise RuntimeError("release API response must be a JSON object")
    release_id = release.get("id")
    if not isinstance(release_id, int) or isinstance(release_id, bool):
        raise RuntimeError("release API response has no numeric id")

    names: list[str] = []
    page = 1
    while True:
        assets_url = (
            f"{api_base.rstrip('/')}/repos/{repo}/releases/{release_id}/assets"
            f"?per_page=100&page={page}"
        )
        status, body = _request(assets_url, token=token)
        if status != 200:
            raise RuntimeError(
                f"GitHub release assets API returned HTTP {status} for "
                f"{repo}@{tag}: {body[:500]!r}"
            )
        try:
            assets = json.loads(body)
        except json.JSONDecodeError as exc:
            raise RuntimeError(f"release assets API returned invalid JSON: {exc}") from exc
        if not isinstance(assets, list):
            raise RuntimeError("release assets response must be a JSON array")
        names.extend(
            asset["name"]
            for asset in assets
            if isinstance(asset, dict) and isinstance(asset.get("name"), str)
        )
        if len(assets) < 100:
            break
        page += 1

    if MANIFEST_ASSET not in names:
        # A previous publication may have failed after uploading APKs but
        # before uploading the manifest.  Legacy asset names still raise the
        # floor.
        return "", names

    status, body = _request(manifest_url)
    if status != 200:
        raise RuntimeError(
            f"published manifest was listed as an asset but download returned "
            f"HTTP {status}"
        )
    try:
        text = body.decode("utf-8")
    except UnicodeDecodeError as exc:
        raise RuntimeError("published manifest is not UTF-8") from exc
    return text, names


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repo", required=True)
    parser.add_argument("--tag", required=True)
    parser.add_argument("--manifest-url", required=True)
    parser.add_argument("--manifest-output", required=True)
    parser.add_argument("--assets-output", required=True)
    parser.add_argument("--api-base", default="https://api.github.com")
    args = parser.parse_args(argv)

    try:
        manifest, assets = fetch_state(
            repo=args.repo,
            tag=args.tag,
            manifest_url=args.manifest_url,
            token=os.environ.get("GH_TOKEN"),
            api_base=args.api_base,
        )
    except RuntimeError as exc:
        print(f"::error::{exc}", file=sys.stderr)
        return 1

    with open(args.manifest_output, "w", encoding="utf-8") as handle:
        handle.write(manifest)
    with open(args.assets_output, "w", encoding="utf-8") as handle:
        json.dump(assets, handle)
    print(f"Fetched Experimental state: {len(assets)} asset(s), manifest={'yes' if manifest else 'no'}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
