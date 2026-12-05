#!/usr/bin/env python3
"""Resolve a safe, monotonic build number for an Experimental release.

The Experimental channel is published automatically after every successful
``Build App`` run on ``main``.  Its Android ``versionCode`` must never move
backwards, must stay idempotent when the same source commit is retried, and
must account for Flutter's per-ABI offsets.

Inputs
------
``--app-version``     Shared ``pubspec.yaml`` version without build metadata.
``--head-sha``        Full 40-character SHA of the commit that passed CI.
``--candidate-base``  ``github.event.workflow_run.run_number`` from the Build App
                      run.  It is monotonically increasing for new commits, but
                      a retried/queued run can be older than what is published.
``--manifest-file``   Existing Experimental ``update-android.json`` (or empty).
``--assets-file``     JSON array of the existing ``experimental`` release asset
                      names.  Version-qualified APKs left by the previous
                      pipeline still raise the floor during the transition.  The
                      new fixed-name APKs do not encode a version, so they are
                      ignored; the manifest is authoritative for them.

The resolver returns a base ``versionCode``.  Flutter adds +1000/+2000/+4000
for armeabi-v7a/arm64-v8a/x86_64, so comparing bases is equivalent to comparing
every per-ABI code.

Rules implemented
-----------------
* No published Experimental version: use ``candidate-base``.
* Same source commit as the manifest: reuse the published base exactly, so a
  retry is idempotent and cannot look like a newer release.
* Different source commit: use ``max(candidate-base, published-base + 1)`` so a
  late/older run can never publish lower codes.
* Legacy version-qualified APK assets still raise the floor, so an orphan from
  the old pipeline cannot be silently downgraded before cleanup.
* Fixed-name APKs deliberately carry no version signal.  A partial publication
  that uploaded them but not the manifest is safe because those APKs were never
  referenced by any manifest: retrying the same run reuses its candidate base,
  and a newer commit always has a higher Build App run number.  The stale-main
  gate prevents an older queued run from overwriting a newer partial build.
"""

from __future__ import annotations

import argparse
import json
import re
import sys

APPLICATION_ID = "com.SPIGAA.SPIGAA.dev"
OFFSETS = {
    "armeabi-v7a": 1000,
    "arm64-v8a": 2000,
    "x86_64": 4000,
}
ASSET_RE = re.compile(
    r"^spigaa-android-dev-(armeabi-v7a|arm64-v8a|x86_64)-([1-9][0-9]*)\.apk$"
)
FIXED_ASSET_NAMES = frozenset(
    f"spigaa-dev-{abi}.apk" for abi in ("armeabi-v7a", "arm64-v8a", "x86_64")
)
SHA_RE = re.compile(r"^[0-9a-f]{40}$")
APP_VERSION_RE = re.compile(r"^[0-9]+\.[0-9]+\.[0-9]+$")


def _read_text(path: str | None) -> str:
    if not path:
        return ""
    try:
        with open(path, "r", encoding="utf-8") as handle:
            return handle.read()
    except FileNotFoundError:
        return ""


def _load_manifest(text: str) -> dict | None:
    if not text.strip():
        return None
    try:
        data = json.loads(text)
    except json.JSONDecodeError as exc:
        raise ValueError(f"published manifest is not valid JSON: {exc}") from exc
    if not isinstance(data, dict):
        raise ValueError("published manifest must be a JSON object")
    if data.get("applicationId") != APPLICATION_ID:
        raise ValueError(
            "published manifest applicationId is "
            f"{data.get('applicationId')!r}, expected {APPLICATION_ID!r}"
        )
    base = data.get("versionCode")
    if not isinstance(base, int) or isinstance(base, bool) or base <= 0:
        raise ValueError("published manifest versionCode must be a positive integer")
    source = data.get("sourceCommit")
    if source is not None and (not isinstance(source, str) or not SHA_RE.match(source)):
        raise ValueError("published manifest sourceCommit must be a 40-character SHA")
    return data


def _load_assets(text: str) -> list[str]:
    if not text.strip():
        return []
    try:
        data = json.loads(text)
    except json.JSONDecodeError as exc:
        raise ValueError(f"assets file is not valid JSON: {exc}") from exc
    if not isinstance(data, list) or not all(isinstance(item, str) for item in data):
        raise ValueError("assets file must be a JSON array of strings")
    return data


def published_base(manifest: dict | None, assets: list[str]) -> int:
    """Return the highest base implied by the manifest and legacy assets.

    Fixed-name APKs carry no version, so they are ignored.  Unrelated assets on
    the release (description-only files, future helper assets) are ignored too;
    only version-qualified legacy APK names raise the floor.
    """
    base = 0
    if manifest is not None:
        base = int(manifest["versionCode"])

    for name in assets:
        if name in FIXED_ASSET_NAMES or not name.endswith(".apk"):
            continue
        match = ASSET_RE.match(name)
        if not match:
            continue
        abi, raw_code = match.groups()
        code = int(raw_code)
        offset = OFFSETS[abi]
        if code <= offset:
            raise ValueError(
                f"asset {name} has a versionCode that cannot include the {abi} offset"
            )
        base = max(base, code - offset)
    return base


def resolve(
    *,
    app_version: str,
    head_sha: str,
    candidate_base: int,
    manifest_text: str,
    assets_text: str,
) -> dict:
    if not APP_VERSION_RE.match(app_version):
        raise ValueError(
            f"app version {app_version!r} must look like <major>.<minor>.<patch>"
        )
    if not SHA_RE.match(head_sha):
        raise ValueError("head SHA must be a 40-character lowercase git SHA")
    if candidate_base <= 0:
        raise ValueError("candidate base must be a positive integer")

    manifest = _load_manifest(manifest_text)
    assets = _load_assets(assets_text)
    current_base = published_base(manifest, assets)
    published_source = manifest.get("sourceCommit") if manifest else None

    if current_base == 0:
        base = candidate_base
        mode = "new"
    elif published_source == head_sha:
        # Retry of the exact commit that is already published: reuse its code.
        base = current_base
        mode = "idempotent"
    else:
        # New commit (or manifestless partial publication): never downgrade.
        base = max(candidate_base, current_base + 1)
        mode = "new"

    if current_base and mode == "new" and base <= current_base:
        raise ValueError(
            f"resolved base {base} would not exceed published base {current_base}"
        )

    return {
        "base": base,
        "versionName": f"{app_version}-experimental.{base}",
        "mode": mode,
        "publishedBase": current_base,
        "publishedSourceCommit": published_source,
        "sourceCommit": head_sha,
    }


def _write_github_output(path: str, result: dict) -> None:
    with open(path, "a", encoding="utf-8") as handle:
        for key, output in (
            ("base", "base"),
            ("version_name", "versionName"),
            ("mode", "mode"),
            ("published_base", "publishedBase"),
            ("source_commit", "sourceCommit"),
        ):
            handle.write(f"{key}={result[output]}\n")


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app-version", required=True)
    parser.add_argument("--head-sha", required=True)
    parser.add_argument("--candidate-base", required=True, type=int)
    parser.add_argument("--manifest-file")
    parser.add_argument("--assets-file")
    parser.add_argument("--github-output")
    parser.add_argument(
        "--expect-base",
        type=int,
        help="Fail unless the resolved base equals this value (publication recheck).",
    )
    parser.add_argument(
        "--expect-version-name",
        help="Fail unless the resolved versionName equals this value.",
    )
    args = parser.parse_args(argv)

    try:
        result = resolve(
            app_version=args.app_version,
            head_sha=args.head_sha,
            candidate_base=args.candidate_base,
            manifest_text=_read_text(args.manifest_file),
            assets_text=_read_text(args.assets_file),
        )
    except ValueError as exc:
        print(f"::error::Experimental version resolution failed: {exc}", file=sys.stderr)
        return 1

    if args.expect_base is not None and result["base"] != args.expect_base:
        print(
            "::error::Experimental release state changed during the build: "
            f"expected base {args.expect_base}, resolved {result['base']}. "
            "Refusing to publish a stale or downgraded manifest.",
            file=sys.stderr,
        )
        return 1
    if (
        args.expect_version_name is not None
        and result["versionName"] != args.expect_version_name
    ):
        print(
            "::error::Experimental release version changed during the build: "
            f"expected {args.expect_version_name}, resolved {result['versionName']}.",
            file=sys.stderr,
        )
        return 1

    print(json.dumps(result, sort_keys=True))
    if args.github_output:
        _write_github_output(args.github_output, result)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
