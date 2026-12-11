# Automatic Android updates from GitHub Releases — implementation plan

Status: **plan; APK signing complete and verified (2026-12-02); two-application architecture
designed (2026-12-03); updater not yet implemented**

This plan supersedes the earlier single-application design. Stable and Experimental are now two
independent Android applications built from one Flutter codebase. Each application has a fixed
update source; there is no user-selectable release source.

## 1. Goal and scope

Let each installed Android build:

1. discover a newer release for its own application from GitHub;
2. show release notes and download the signed APK for its device ABI;
3. verify the download and hand it to the Android installer with one tap.

Android does **not** allow a sideloaded app to silently install an update. A normal app cannot
replace itself without user confirmation (only device-owner, system, or rooted installs can). So
"automatic updates" here means **automatic check + download + guided install**, never an unattended
install.

Two applications are in scope:

| Property | SPIGAA Stable | SPIGAA Experimental |
| --- | --- | --- |
| Application ID | `com.SPIGAA.SPIGAA` | `com.SPIGAA.SPIGAA.dev` |
| Display name | SPIGAA | SPIGAA Dev |
| Icon | Official SPIGAA icon | Distinct experimental icon |
| Release type | Stable releases | Experimental releases |
| Update source | Stable GitHub Releases | Experimental GitHub Releases |
| Installation | Independent | Independent |

Both applications must be installable at the same time. They share source code, the signing key,
and the updater implementation, but never share an application ID, update source, or
`versionCode` sequence.

Out of scope: iOS/desktop updates, Play Store in-app updates, delta patches, staged rollout,
runtime release-source switching, and migration between the two applications.

## 2. Architecture overview

```
                 same Flutter codebase
                         │
          ┌──────────────┴──────────────┐
          │                             │
   Android flavor: stable      Android flavor: experimental
   applicationId:              applicationId:
   com.SPIGAA.SPIGAA           com.SPIGAA.SPIGAA.dev
   label: SPIGAA               label: SPIGAA Dev
   icon: official               icon: experimental
          │                             │
   Stable manifest URL          Experimental manifest URL
          │                             │
   Stable GitHub Release        Experimental GitHub Release
```

Each flavor compiles in a fixed update source:

- Stable reads only
  `https://github.com/SPIGAA/SPIGAA/releases/latest/download/update-android.json`.
- Experimental reads only
  `https://github.com/SPIGAA/SPIGAA/releases/download/experimental/update-android.json`.

The Stable application must never offer Experimental updates, and the Experimental application
must never offer Stable updates. There is no setting, preference, deep link, or fallback that
changes this mapping at runtime.

## 3. Current state, completed work, and pending work

### 3.1 Current repository state (evidence)

| Area | Today | Consequence |
| --- | --- | --- |
| Distribution | `build-app.yml` validates PRs/manual runs with desktop and ARM64 smoke builds; main pushes run analysis/tests only. `release-experimental.yml` publishes automatically after a successful main `Build App` run. `release-stable.yml` publishes from `v*` tags. | Stable and Experimental publish through independent, serialized workflows; only release workflows receive the production key |
| Release signing | **Done and verified 2026-12-02.** `android/app/build.gradle.kts` reads `android/key.properties`. Only `release-stable.yml` and `release-experimental.yml` configure the release keystore and verify the certificate. `build-app.yml` always forces debug signing and cannot read signing secrets. | Preserve this separation; never reintroduce release signing into validation jobs |
| Signing evidence | `main` push run [`46983029521`](https://github.com/SPIGAA/SPIGAA/actions/runs/46983029521): all three split APKs report `CN=SPIGAA, O=SPIGAA, C=BR`, SHA-256 `08caf4624b32afa461faaeb8e29279d67cbb9a78f6598c5abb24b624836271b8` | Same key must sign Stable and Experimental |
| App identity | One application, `com.SPIGAA.SPIGAA`, label `SPIGAA` | Add an `experimental` flavor with `com.SPIGAA.SPIGAA.dev`; do not change the Stable ID |
| Version | `pubspec.yaml` = `1.0.0+1`; Gradle uses `flutter.versionCode` / `flutter.versionName` | Base version is shared by the build; each application keeps its own published sequence |
| APK splits | PR/manual CI builds one ARM64 smoke APK per flavor. Release workflows build all three ABIs per flavor with `--split-per-abi`. | Ordinary PR validation is cheap; the three-ABI artifacts are built only when publishing |
| ABI versionCode mechanism | Flutter 3.50.1's Gradle plugin applies the ABI offsets when `--split-per-abi` sets the `split-per-abi` Gradle property. The project has no custom `onVariants`/`versionCodeOverride`, and `android/app/build.gradle.kts` sets the base code from `flutter.versionCode`. Every workflow asserts the resulting per-ABI codes. | No custom Gradle offset is required; release CI rejects incorrect offsets and `force-version-code-ignoring-abi` builds |
| Install permission | No `REQUEST_INSTALL_PACKAGES`, no `FileProvider`, no install intent in the original state | Required for APK installation on Android 8+ |
| Update core | Manifest fetching/validation, version comparison, SHA-256 verification, APK download, native installer, signature verification, permission flow, and unit tests were implemented in the working branch | Keep and adapt only where the two-application model requires it |
| Per-ABI selection | Manifest model and download path were refactored to select by `Build.SUPPORTED_ABIS` | Extend to per-ABI `versionCode`; do not reintroduce a shared top-level code |
| Update dialog | The update dialog is **not visibly appearing**; the normal application interface renders | Track as a separate UI/navigation bug; do not redesign the updater to solve it |
| Localization | `app_pt.arb` is the template; `app_en.arb` must stay in sync; generated l10n is committed | Add only the labels still needed; remove obsolete release-switch labels |
| Architecture | `AppState` (`ChangeNotifier`) owns app-wide state; services are constructor-injected; tests use fixtures | Keep the updater as a separate controller/service with injectable dependencies |

### 3.2 Completed or reported working

The following work is already implemented or has been verified and must not be discarded:

- release signing configuration and the CI certificate check;
- manifest fetching with ETag support and validation;
- installed-version retrieval through the native bridge;
- version comparison;
- SHA-256 verification;
- streaming APK download with progress and cancellation;
- native Android installer integration through a `MethodChannel`;
- native package-name and signing-certificate verification;
- install-unknown-apps permission detection and settings flow;
- the update controller state machine and the update card/dialog skeleton;
- the per-ABI manifest model and ABI selection logic;
- update unit tests and the localized strings already added;
- separate Stable and Experimental release workflows with manifests, checksums, provenance, and
  manifest-last publishing;
- automatic Experimental publishing after a successful main `Build App` run;
- CI assertions for package IDs, ABI `versionCode` offsets, signing certificates, and compiled
  channel URLs;
- the manifest generator and the Experimental monotonic version resolver.

### 3.3 Pending or requiring targeted adjustment

- end-to-end validation that both applications install and update independently on a device;
- verification of real `workflow_run` behavior and release publication after this PR is merged
  (the trigger cannot run from an unmerged branch);
- the separate update-dialog visibility bug.

## 4. Key design decisions

### 4.1 Two independent applications

Stable and Experimental are separate Android packages. They must not be modeled as selectable
variants inside one package.

Consequences:

- each application has its own fixed manifest URL and update source;
- each application has its own `SharedPreferences` and private cache because Android stores app
  data per package;
- installing, updating, or uninstalling one application does not affect the other;
- an Experimental install cannot be "promoted" into Stable in place. Promoting code means
  publishing a Stable release for the Stable package; users install it as a separate application
  if they want both;
- there is no preference, Profile setting, cache invalidation path, migration, or downgrade
  handling that changes an installed application's update source.

### 4.2 Distribution and artifact strategy

Use **GitHub Releases** as the only distribution source for auto-updating builds.

Each application publishes **split per-ABI APKs** for:

- `armeabi-v7a`
- `arm64-v8a`
- `x86_64`

Why split APKs:

- each device downloads only its own ABI, keeping the update small;
- when the build is invoked with `--split-per-abi`, Flutter's Gradle plugin assigns a per-ABI
  `versionCode`; a matching split install therefore updates normally;
- all three assets are built and signed in the same release job, so checksums and verification
  stay simple.

Do not publish or install a universal APK alongside the splits. Split and universal APKs have
different `versionCode` streams, and mixing them is unsupported. `force-version-code-ignoring-abi`
is not an acceptable workaround; it would make the updater's per-ABI comparison wrong.

Artifact naming convention:

| Application | APK names |
| --- | --- |
| Stable | `spigaa-android-armeabi-v7a.apk`, `spigaa-android-arm64-v8a.apk`, `spigaa-android-x86_64.apk` |
| Experimental | `spigaa-dev-armeabi-v7a.apk`, `spigaa-dev-arm64-v8a.apk`, `spigaa-dev-x86_64.apk` |

Experimental uses fixed names because its release is continuously replaced. The manifest, not the
filename, records the current `versionCode` and SHA-256. Re-uploading the same three names with
`overwrite_files` is the intended update path; old version-qualified names and
`SHA256SUMS-*.txt` assets from earlier publications are deleted after a successful new publication.
Stable releases use immutable versioned tags, so plain names are sufficient there too.

### 4.3 Versioning and ABI offsets

#### Verified mechanism in this project

The observed values are produced by the Flutter 3.50.1 Gradle plugin, not by custom project
Gradle code:

- `flutter build apk --release --split-per-abi` sets the Gradle property `split-per-abi=true`;
- the Flutter plugin's `configureSplitPerAbiVersionCodes` reads the base `versionCode` from the
  Android DSL / variant (`flutter.versionCode`, from `pubspec.yaml`'s `+N`);
- for each ABI-filtered output it sets
  `output.versionCode = ABI_VERSION[abi] * 1000 + baseVersionCode`;
- Flutter's `ABI_VERSION` map is `armeabi-v7a = 1`, `arm64-v8a = 2`, and `x86_64 = 4`;
- the project's `android/app/build.gradle.kts` sets `defaultConfig.versionCode =
  flutter.versionCode` and has no `onVariants` or `versionCodeOverride` that changes the result;
- passing `-P force-version-code-ignoring-abi=true` disables the offset and is not used.

Source inspected: `FlutterPlugin.kt` (`configureSplitPerAbiVersionCodes` /
`splitApkVersionCode`) and `FlutterPluginConstants.kt` (`ABI_VERSION`) in the installed Flutter
3.50.1 SDK. The Flutter plugin tests also confirm that a product flavor's own `versionCode` is the
base when a flavor sets one.

Resulting values for a base `+N`:

| ABI | `ABI_VERSION` | Offset | Base `versionCode` 2 |
| --- | --- | --- | --- |
| `armeabi-v7a` | 1 | +1000 | 1002 |
| `arm64-v8a` | 2 | +2000 | 2002 |
| `x86_64` | 4 | +4000 | 4002 |

The current Gradle comment that says Flutter adds `1000 * ABI_VERSION` is accurate for
`--split-per-abi` builds, but the guarantee comes from the Flutter plugin and the CLI property, not
from a local override.

#### Required CI verification (pending)

The current CI verifies signing only. Add a release-time check that:

- rejects any build using `force-version-code-ignoring-abi=true`;
- reads each APK's actual `versionCode` and `versionName`;
- asserts `armeabi-v7a = base + 1000`, `arm64-v8a = base + 2000`, and `x86_64 = base + 4000`;
- writes those actual per-APK values into the manifest;
- fails if the APK metadata and manifest disagree.

If the project later adds flavor-level `versionCode` overrides or an `onVariants` block, revisit
this section and assert the resulting values explicitly.

#### Rules

- The manifest contains a `versionCode` on **each ABI entry**. There is no shared top-level
  `versionCode` that the updater trusts.
- The updater first selects the APK for the device ABI, then compares the installed app's actual
  `versionCode` with that entry's `versionCode`.
- If the manifest has no entry for the device ABI, treat the result as unsupported/no update.
  Do not silently download another ABI.
- Stable and Experimental have **independent versionCode sequences**. Both may publish the same
  code (for example, both build from base `1.0.0+1` and publish 1001/2001/4001) because Android
  identifies them by different package names.
- Do not require or assume monotonicity between the two applications.
- Within each application, `versionCode` must always increase for a later release. An update must
  never be offered when the selected APK's code is less than or equal to the installed code.
- The release workflow must read the actual `versionCode` from every built APK and write that
  value into the manifest. Never copy a single guessed code across ABIs.
- Keep the shared `pubspec.yaml` base as the source of the build version. If Experimental releases
  more often, its published sequence can run ahead of Stable's; that is valid because they are
  different packages. Stable must still compare only against its own previous Stable releases, and
  Experimental only against its own previous Experimental releases.

### 4.4 Manifest sources

Each application has one fixed manifest asset URL:

| Application | Manifest URL |
| --- | --- |
| Stable | `https://github.com/SPIGAA/SPIGAA/releases/latest/download/update-android.json` |
| Experimental | `https://github.com/SPIGAA/SPIGAA/releases/download/experimental/update-android.json` |

The Stable URL uses GitHub's "latest non-prerelease" alias. The Experimental release must be a
prerelease and must never become GitHub's "latest". The fixed `experimental` tag is a stable
download location; see section 9.5 for how assets are replaced and how provenance is recorded.
Both update sources must remain independent and compiled into the respective flavors.

The manifest is not the `api.github.com` REST API and requires no token.

### 4.5 Check and install policy

- Check once at startup on Android, after the first frame, without blocking login or any request.
- Throttle background checks to at most once every 24 hours.
- Offer manual "Check for updates" in Profile.
- Persist `update.lastCheckAt` and `update.skippedVersionCode`. Each application has its own
  preferences, so no application/channel suffix is needed.
- Persist the manifest cache and ETag under `update.cachedManifest` and `update.etag`.
- Support `If-None-Match` and reuse the cached manifest on `304`.
- Treat 404/403/429/5xx/timeouts as a silent "no update" during background checks; show an error
  only for a manual check.
- Never auto-download on a metered connection without an explicit user action.

Install flow:

```
startup/manual check
      │
      ▼
GET the flavor's manifest URL
      │
      ▼
validate original URL + approved redirect hosts
      │
      ▼
validate schema, applicationId == installed package
      │
      ▼
select APK for Build.SUPPORTED_ABIS
      │
      ▼
compare installed versionCode with that APK entry's versionCode
      │ no newer ──> up to date
      ▼ newer
dialog: version, size, notes, [Install Now] [Later]
      │
      ▼
download to cache/updates/*.apk.part
  • stream with progress + cancel
  • verify Content-Length, size, and SHA-256
      │
      ▼
atomic rename to cache/updates/spigaa-<applicationId>-<versionCode>.apk
      │
      ▼
native install bridge
  • verify APK package name == current package
  • verify APK signing certificate == installed app signing certificate
  • if "install unknown apps" is off, open the per-app settings screen
  • launch the system installer (PackageInstaller session or ACTION_VIEW + FileProvider)
      │
      ▼
user confirms in the system UI; app data is preserved
```

After the system installer returns, the app may be killed and restarted by the OS. The updater
must not hold session state across installation.

### 4.7 Cache cleanup

After a successful update, the downloaded APK remains in the app's cache directory
(`getTemporaryDirectory()/updates/`). This is intentional: the system installer may still need the
file after the install call returns, and the app may be killed/restarted by the OS during the
handoff. However, leaving old APKs there wastes space and accumulates across versions.

**Cleanup policy** (runs once at app startup, after the update controller initializes):

- Determine the currently installed `versionCode` (from `PackageManager` via the native bridge).
- List all `spigaa-<versionCode>.apk` files in `cache/updates/`.
- Delete any file whose `versionCode` is **less than or equal to** the installed version.
- Keep the most recent successfully installed version's APK (it may be useful for debugging or
  rollback), but nothing older.

Implementation notes:

- This is a one-time async task on startup; it does not block the UI.
- If deletion fails (e.g., file locked, permission error), log and continue — cache eviction by the
  OS handles the rest.
- The cleanup runs for the current application only; Stable and Experimental have separate cache
  directories because they have different package names.
- No preference flag is needed; the installed version is the ground truth.

### 4.6 Manifest and download URL validation

GitHub Release assets normally redirect from `github.com` to a GitHub CDN. Rejecting every
redirect would reject legitimate downloads, while trusting arbitrary `Location` headers would
weaken transport security. The updater must validate each hop instead.

#### Original URLs

The manifest URL is a compiled-in constant. Validate it before the first request:

- scheme must be `https`;
- host must be exactly `github.com`;
- path must be the expected repository path:
  - Stable: `/SPIGAA/SPIGAA/releases/latest/download/update-android.json`;
  - Experimental: `/SPIGAA/SPIGAA/releases/download/experimental/update-android.json`;
- no username/password, query-string override, fragment, or non-default port.

Each APK `url` from the manifest must also start as an expected GitHub Release download URL:

- scheme `https`, host exactly `github.com`;
- path prefix `/SPIGAA/SPIGAA/releases/download/`;
- the asset filename should match the manifest's `name`;
- reject URLs for any other repository, including look-alike owners/repositories.

#### Redirects

Do not rely on the HTTP client's default redirect following. Use manual redirect handling:

1. Set `followRedirects = false`; follow at most 5 redirects.
2. For each `3xx` response, require a `Location` header.
3. Resolve relative locations against the current URL.
4. Require `https` again; reject `http`, `file`, `ftp`, `data`, or any other scheme.
5. Reject credentials in the URL and any port other than 443.
6. Allow only these explicitly approved destination hosts:
   - `github.com` (for any GitHub-served hop);
   - `release-assets.githubusercontent.com`;
   - `objects.githubusercontent.com`;
   - `github-releases.githubusercontent.com` (legacy alias, if still observed).
7. Reject every other host, including arbitrary `*.githubusercontent.com` names that are not on
   the explicit list.
8. Detect redirect loops and stop after the limit.
9. Validate the final response as a 200 and, for APKs, stream only from the final approved URL.

Do not disable TLS verification, do not disable redirect checking globally, and do not accept a
redirect solely because its hostname contains `github`. If GitHub introduces a new asset host,
add it deliberately to the allowlist after verification and test coverage.

#### Independent checks remain mandatory

URL validation complements, but does not replace:

- SHA-256 verification of the downloaded APK;
- native Android package-name verification;
- native Android signing-certificate verification.

An approved GitHub CDN host is not trusted to provide the right binary; the checksum and native
checks remain the security boundary.

## 5. Update manifests

Each application publishes its own `update-android.json`. Both manifests have the same schema but
different `applicationId` values, URLs, asset names, and version sequences.

### 5.1 Stable manifest example

```json
{
  "schemaVersion": 1,
  "applicationId": "com.SPIGAA.SPIGAA",
  "versionName": "1.0.1",
  "minSdk": 24,
  "apks": [
    {
      "abi": "armeabi-v7a",
      "versionCode": 1002,
      "name": "spigaa-android-armeabi-v7a.apk",
      "url": "https://github.com/SPIGAA/SPIGAA/releases/download/v1.0.1/spigaa-android-armeabi-v7a.apk",
      "size": 15123456,
      "sha256": "0123...cdef"
    },
    {
      "abi": "arm64-v8a",
      "versionCode": 2002,
      "name": "spigaa-android-arm64-v8a.apk",
      "url": "https://github.com/SPIGAA/SPIGAA/releases/download/v1.0.1/spigaa-android-arm64-v8a.apk",
      "size": 18123456,
      "sha256": "4567...abcd"
    },
    {
      "abi": "x86_64",
      "versionCode": 4002,
      "name": "spigaa-android-x86_64.apk",
      "url": "https://github.com/SPIGAA/SPIGAA/releases/download/v1.0.1/spigaa-android-x86_64.apk",
      "size": 19123456,
      "sha256": "89ab...ef01"
    }
  ],
  "releaseUrl": "https://github.com/SPIGAA/SPIGAA/releases/tag/v1.0.1",
  "notes": "Short release notes shown in the update dialog."
}
```

### 5.2 Experimental manifest example

```json
{
  "schemaVersion": 1,
  "applicationId": "com.SPIGAA.SPIGAA.dev",
  "versionName": "1.0.1-experimental.42",
  "versionCode": 42,
  "minSdk": 24,
  "apks": [
    {
      "abi": "armeabi-v7a",
      "versionCode": 1042,
      "name": "spigaa-dev-armeabi-v7a.apk",
      "url": "https://github.com/SPIGAA/SPIGAA/releases/download/experimental/spigaa-dev-armeabi-v7a.apk",
      "size": 15123456,
      "sha256": "0123...cdef"
    },
    {
      "abi": "arm64-v8a",
      "versionCode": 2042,
      "name": "spigaa-dev-arm64-v8a.apk",
      "url": "https://github.com/SPIGAA/SPIGAA/releases/download/experimental/spigaa-dev-arm64-v8a.apk",
      "size": 18123456,
      "sha256": "4567...abcd"
    },
    {
      "abi": "x86_64",
      "versionCode": 4042,
      "name": "spigaa-dev-x86_64.apk",
      "url": "https://github.com/SPIGAA/SPIGAA/releases/download/experimental/spigaa-dev-x86_64.apk",
      "size": 19123456,
      "sha256": "89ab...ef01"
    }
  ],
  "releaseUrl": "https://github.com/SPIGAA/SPIGAA/releases/tag/experimental",
  "notes": "Experimental build. May be unstable.",
  "sourceCommit": "0123456789abcdef0123456789abcdef01234567"
}
```

`sourceCommit` is mandatory in Experimental manifests: it is the authoritative record of the exact
commit used to build the APKs. Stable manifests should include it as well. It is informational
provenance, not a security check, and is never trusted in place of signature verification.

The Stable and Experimental examples deliberately use the same 1002/2002/4002 codes to show that
each application has its own sequence. Android treats them as unrelated packages, so this is
valid.

### 5.3 Manifest rules

- `schemaVersion` must match the supported schema. No public release exists yet, so the required
  per-ABI `versionCode` is added to `schemaVersion: 1`; if a public release already existed, bump
  the schema version instead.
- `applicationId` must equal the installed package name and the flavor's expected ID. Reject the
  manifest otherwise.
- `versionName` is for display only; comparison uses the selected ABI's `versionCode`.
- Every ABI entry must contain `abi`, `versionCode`, `name`, `url`, `size`, and `sha256`.
- `versionCode` must be a positive integer and match the actual APK metadata.
- Every APK URL must be an `https://github.com/SPIGAA/SPIGAA/releases/download/...` URL whose
  filename matches `name`; redirects are validated separately under section 4.6.
- `releaseUrl` must point to the expected `SPIGAA/SPIGAA` GitHub release page.
- Experimental manifests must include `sourceCommit`, containing the full 40-character commit SHA
  used to build the APKs. Stable manifests should include it as well. It is provenance metadata,
  not a security check, and must not be trusted in place of signing verification.
- `notes` is optional plain text or Markdown.
- `minSdk` must be compatible with the running app.
- Do not trust the manifest for the install path; construct the destination path locally.
- Do not trust only the manifest's `applicationId`; native package and signature verification
  remain mandatory.

## 6. Flutter and Android configuration

### 6.1 Android product flavors

Add two product flavors to `android/app/build.gradle.kts`, keeping the Kotlin namespace unchanged:

```kotlin
android {
    namespace = "com.SPIGAA.SPIGAA"

    flavorDimensions += "release"
    productFlavors {
        create("stable") {
            dimension = "release"
            applicationId = "com.SPIGAA.SPIGAA"
        }
        create("experimental") {
            dimension = "release"
            applicationId = "com.SPIGAA.SPIGAA.dev"
        }
    }
}
```

The exact Gradle syntax may follow the project's current Kotlin DSL, but the resulting IDs must be
exactly:

- Stable: `com.SPIGAA.SPIGAA`
- Experimental: `com.SPIGAA.SPIGAA.dev`

The Stable ID is frozen. Do not change it. The Experimental ID is new and may be selected once,
but must then remain stable because it is also an update identity.

### 6.2 Display names and launcher icons

Use flavor source sets and resources rather than duplicated Dart code:

```
android/app/src/main/AndroidManifest.xml       # android:label="@string/app_name"
android/app/src/stable/res/values/strings.xml  # app_name = SPIGAA
android/app/src/experimental/res/values/strings.xml
                                                # app_name = SPIGAA Dev
android/app/src/stable/res/mipmap-*/            # official icon
android/app/src/experimental/res/mipmap-*/      # distinct experimental icon
```

Both flavors must provide `ic_launcher` and, if used, adaptive-icon resources
(`mipmap-anydpi-v26`). The Experimental icon must be visually distinct from the Stable icon so two
simultaneously installed apps are easy to identify. Do not use the same icon for both.

The Experimental icons are generated from the committed Stable branding assets by
`tool/generate_experimental_icons.py`, which adds the orange "D" badge to:

- the legacy `mipmap-*/ic_launcher.png` and `ic_launcher_round.png` icons;
- `drawable-*/ic_launcher_foreground.png` and `ic_launcher_monochrome.png`, which the
  Experimental source set overrides so the adaptive icon (Android 8+) and themed icon (Android 13+)
  carry the badge too;
- `assets/branding/dev/`, the committed 1024px masters for review.

Run `python3 tool/generate_experimental_icons.py` after changing the Stable branding, then rebuild
the Experimental flavor. `flutter_launcher_icons.yaml` regenerates only the Stable and iOS icons;
it never writes the Experimental resources.

The `FileProvider` authority uses `${applicationId}.fileprovider`, so the two applications
automatically get different providers.

### 6.3 Flavor-specific update configuration

Keep one shared `lib/core/update_config.dart`. Read the fixed flavor from Flutter's `appFlavor`
(or the build-time flavor value), not from user preference:

```dart
import 'package:flutter/services.dart' show appFlavor;

class UpdateConfig {
  static const owner = 'SPIGAA';
  static const repo = 'SPIGAA';
  static const manifestAsset = 'update-android.json';

  static String get flavor =>
      appFlavor == 'experimental' ? 'experimental' : 'stable';

  static const stableManifestUrl =
      'https://github.com/$owner/$repo/releases/latest/download/$manifestAsset';
  static const experimentalManifestUrl =
      'https://github.com/$owner/$repo/releases/download/experimental/$manifestAsset';

  static String get manifestUrl =>
      flavor == 'experimental' ? experimentalManifestUrl : stableManifestUrl;

  static String get expectedApplicationId => flavor == 'experimental'
      ? 'com.SPIGAA.SPIGAA.dev'
      : 'com.SPIGAA.SPIGAA';

  static const checkInterval = Duration(hours: 24);
  static const maxDownloadBytes = 150 * 1024 * 1024;
  static const enabled = bool.fromEnvironment(
    'ENABLE_UPDATER',
    defaultValue: true,
  );
}
```

Rules:

- The flavor is fixed by the build; there is no runtime setter.
- `expectedApplicationId` is only a compile-time sanity check. The service must still compare the
  manifest against the installed package name reported by Android.
- Only `stable` and `experimental` are valid. Unknown or missing flavors default to Stable and are
  treated as a build error in CI.
- A `--dart-define=UPDATE_MANIFEST_URL=...` and local HTTP allowance may remain for local testing,
  but must be removed or compile-time disabled before a public release. The release build must use
  the compiled-in URL.
- `--dart-define=ENABLE_UPDATER=false` remains available for store/F-Droid/desktop builds.
- Only enable the updater on Android (`defaultTargetPlatform == TargetPlatform.android &&
  !kIsWeb`).

### 6.4 Build commands

Build both flavors independently:

```bash
flutter build apk --release --flavor stable --split-per-abi
flutter build apk --release --flavor experimental --split-per-abi
```

Expected outputs are under `build/app/outputs/flutter-apk/`, with names such as:

```
app-stable-armeabi-v7a-release.apk
app-stable-arm64-v8a-release.apk
app-stable-x86_64-release.apk
app-experimental-armeabi-v7a-release.apk
app-experimental-arm64-v8a-release.apk
app-experimental-x86_64-release.apk
```

CI must verify the actual paths/names for the current Flutter version rather than hard-coding
guesses; rename to the release artifact names after locating them.

### 6.5 No duplicated application code

The Dart and Kotlin code stays shared. Flavor differences are limited to:

- Gradle application ID and flavor;
- resource-based display name and icon;
- fixed update config derived from the flavor;
- build-time manifest/release URL selection.

Do not fork the updater, manifest model, downloader, controller, or installer per flavor.

## 7. App code changes

### 7.1 Files

```
lib/core/update_config.dart           # fixed flavor → update source mapping
lib/data/updates/
  github_release_client.dart          # GET manifest + ETag
  update_manifest.dart                # model + per-ABI versionCode validation
  update_service.dart                 # check, select ABI, download, verify, cleanup
  apk_installer.dart                  # MethodChannel wrapper
  installed_app_info.dart             # package/version/ABI adapter
lib/state/update_controller.dart      # state machine; no channel switching
lib/features/profile/update_card.dart # current version, fixed variant, manual check
lib/features/profile/update_dialog.dart
```

### 7.2 Manifest model

`UpdateManifest` must expose `schemaVersion`, `applicationId`, `versionName`, `minSdk`,
`List<UpdateApk> apks`, `releaseUrl`, `notes`, and optional `sourceCommit`, plus
`apkForAbi(List<String> supportedAbis)` that returns the matching entry or `null`.

`UpdateApk` must expose:

- `abi`, `versionCode`, `name`, `Uri url`, `size`, `sha256`.

There is no `channel` field and no shared top-level `versionCode`.

Validation:

- reject unsupported schema versions;
- reject missing/empty `applicationId`, `versionName`, `releaseUrl`, or `apks`;
- reject an APK entry with an invalid ABI, versionCode, size, or SHA-256;
- require APK URLs to be HTTPS and to use the expected `github.com/SPIGAA/SPIGAA/releases/...`
  path; redirect destinations are validated during fetching under section 4.6;
- for Experimental manifests, require a full 40-character lowercase/uppercase hex
  `sourceCommit`; accept it as optional for Stable;
- reject duplicate ABI entries;
- reject a manifest with no entry for the relevant ABI only at check time (not as a parse error
  that hides the rest of the manifest).

### 7.3 Update service

`UpdateService` responsibilities:

1. validate the compiled-in manifest URL and fetch the flavor's manifest; follow redirects only
   through the approved GitHub/CDN allowlist described in section 4.6;
2. load installed package name, version code, and supported ABIs from the native bridge;
3. reject a manifest whose `applicationId` differs from the installed package;
4. select the entry matching the device ABI;
5. compare the installed `versionCode` against that entry's `versionCode`;
6. validate the selected APK URL against the expected SPIGAA repository and approved redirect
   hosts before downloading;
7. download the selected APK with progress and cancellation;
8. verify size and SHA-256;
9. require the native installer to read the downloaded APK's actual `versionCode` and assert it
   matches the selected manifest entry before launching the system installer;
10. hand the file to the native installer;
11. persist cache/ETag/last-check/skipped-version values.

No channel selection, channel cache keys, or cross-application state exists.

### 7.4 Update controller

`UpdateController` states:

```
unsupported
idle -> checking -> upToDate
                 -> available(manifest)
                 -> error(message, retryable)

available -> downloading(progress) -> downloaded(path)
                                  -> downloadFailed(error)
downloaded -> installing -> (left to system installer)
```

It is owned by `AppState` and receives injectable services. Call the startup check after the first
frame, independent of login state. Do not add update fields to the auth `AppStatus` enum.

The controller exposes the fixed application variant (`Stable` or `Experimental`) for display. It
must not expose a setter for the update source.

### 7.5 UI

- Profile: add `UpdateCard` between `ClassicCard` and the licenses button.
  - show the application name/variant and current version (`SPIGAA` or `SPIGAA Dev`, version
    `1.0.0 (1)`);
  - "Check for updates" / spinner;
  - "Up to date" or "Update available: 1.0.1".
- Remove any channel selector, "switch to Dev" action, or channel migration message.
- Available update dialog: version, download size, notes, and actions **Install Now** and
  **Later**. Do not add a "Skip this version" action unless the product decision changes; the
  current working design uses Later/Install Now.
- If install-unknown-apps is off, close the dialog, open the per-app settings screen, and let the
  user retry.
- Downloading: `LinearProgressIndicator` + percentage + cancel.
- Errors: localized message + `Try again`; keep technical detail out of the main message.
- Localization: update both `lib/l10n/app_pt.arb` (template) and `lib/l10n/app_en.arb`, then run
  `flutter gen-l10n` and commit `lib/l10n/generated/`. Remove obsolete channel-switch keys.
- The Stable and Experimental apps share the same UI; only the flavor-derived display name, icon,
  and update source differ.

### 7.6 SharedPreferences keys

Use the same simple keys in both applications (Android isolates preferences per package):

- `update.lastCheckAt`
- `update.skippedVersionCode`
- `update.etag`
- `update.cachedManifest`

Do **not** add `update.channel` or any application/channel suffix.

## 8. Android native changes

### 8.1 Manifest and FileProvider

`android/app/src/main/AndroidManifest.xml`:

```xml
<uses-permission android:name="android.permission.REQUEST_INSTALL_PACKAGES"/>

<application ... android:label="@string/app_name">
  <provider
      android:name="androidx.core.content.FileProvider"
      android:authorities="${applicationId}.fileprovider"
      android:exported="false"
      android:grantUriPermissions="true">
    <meta-data
        android:name="android.support.FILE_PROVIDER_PATHS"
        android:resource="@xml/file_paths"/>
  </provider>
</application>

<queries>
  <intent>
    <action android:name="android.intent.action.VIEW"/>
    <data android:mimeType="application/vnd.android.package-archive"/>
  </intent>
</queries>
```

`android/app/src/main/res/xml/file_paths.xml`:

```xml
<paths>
  <cache-path name="updates" path="updates/"/>
</paths>
```

Use `getTemporaryDirectory()/updates` from `path_provider` so `<cache-path>` matches.

### 8.2 Kotlin bridge

Keep `ApkInstaller.kt` registered from `MainActivity` on `MethodChannel`
(`spigaa/apk_installer`).

Required methods:

- `install(path: String, expectedVersionCode: Long)` — extend the existing install call to validate
  the file, verify package/signature and that the APK's actual `versionCode` matches the manifest
  selection, then install;
- `canInstallPackages()` — `packageManager.canRequestPackageInstalls()` (API 26+; true below);
- `openInstallSettings()` — `Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES` for the current package;
- `getInstalledInfo()` — package name, version name, actual `versionCode`, and
  `Build.SUPPORTED_ABIS`;
- `supportedAbis()` — optional if `getInstalledInfo()` already returns the list.

`getInstalledInfo()` must use:

- `PackageInfo.longVersionCode` on API 28+;
- `PackageInfo.versionCode` on API 24–27.

The installed `versionCode` is the actual split APK's code (for example 2002), not the base code.

### 8.3 Signature verification and API 24–27 fallback

`GET_SIGNING_CERTIFICATES` was introduced in **API 28**. The project's `minSdk` is **24**, so the
native verifier must branch by API level and use the same path for both the downloaded archive and
the installed package.

API 28+:

```kotlin
// GET_SIGNATURES is requested as well (deprecated but still supported):
// on Android 10 (API 29) an archive parsed with GET_SIGNING_CERTIFICATES alone
// comes back with an empty signingInfo, so no certificate could be read and
// every update failed verification before the installer was started.
val flags = PackageManager.GET_SIGNING_CERTIFICATES or PackageManager.GET_SIGNATURES
val archive = pm.getPackageArchiveInfo(path, flags)
val installed = pm.getPackageInfo(packageName, flags)
// compare archive.packageName == packageName
// compare SHA-256 of archive signingInfo.apkContentsSigners (fallback:
//          info.signatures when the signers list is empty)
//          with the same value from the installed package
```

Do **not** compare `signingInfo.signingCertificateHistory`: for package archives it is empty on
some platform versions (reproduced on API 29) even when the APK is correctly v2-signed, which
rejects valid updates. Compare the current signers instead; a rotated key still matches because the
downloaded APK is always signed with the certificate currently installed.

API 24–27:

```kotlin
@Suppress("DEPRECATION")
val flags = PackageManager.GET_SIGNATURES
val archive = pm.getPackageArchiveInfo(path, flags)
val installed = pm.getPackageInfo(packageName, flags)
// compare archive.packageName == packageName
// compare SHA-256 of archive.signatures with installed.signatures
```

Additional rules:

- Compare all signer certificate digests as a set, not just the first one.
- Treat a missing `signingInfo`/`signatures` as `BAD_APK` or `SIGNATURE_MISMATCH`.
- The same signing key signs Stable and Experimental, but the package-name check still requires
  `com.SPIGAA.SPIGAA` for Stable and `com.SPIGAA.SPIGAA.dev` for Experimental.
- The current APKs are v2-signed; v2 signatures are supported from API 24. The fallback is for
  reading certificate metadata, not for installing on unsupported signature schemes.
- Android itself enforces signature equality at install time. The pre-check provides a clear
  localized error instead of a generic "app not installed".
- Return structured error codes such as `PERMISSION`, `SIGNATURE_MISMATCH`, `BAD_APK`, `IO`, and
  `PACKAGE_MISMATCH`.
- Log the failure reason (package mismatch, or the archive/installed digest sets) so a device-only
  failure can be diagnosed from logcat.

## 9. CI/CD and release workflows

### 9.1 Signing and secret isolation

Release signing must not be redesigned. The current separation is deliberate:

- `android/app/build.gradle.kts` selects the release signing config only when the keystore path,
  alias, and passwords are present;
- **only** `release-stable.yml` and `release-experimental.yml` decode
  `secrets.ANDROID_KEYSTORE_BASE64`, write `android/key.properties`, and run
  `apksigner verify --print-certs`;
- release workflows reject `CN=Android Debug` and require the SHA-256 to match
  `vars.ANDROID_CERT_SHA256`;
- `.github/workflows/build-app.yml` has `permissions: contents: read`, never references a signing
  secret, deletes any stale `android/key.properties`, and always produces debug-signed smoke APKs
  even though the build variant is Release;
- manual `workflow_dispatch` validation runs follow the same debug-signed path as pull requests;
- the verified release certificate is `CN=SPIGAA, O=SPIGAA, C=BR`, SHA-256
  `08caf4624b32afa461faaeb8e29279d67cbb9a78f6598c5abb24b624836271b8`;
- `main` push run [`46983029521`](https://github.com/SPIGAA/SPIGAA/actions/runs/46983029521)
  confirmed the setup on all three split APKs.

Keep the keystore backed up; losing it prevents in-place updates for both applications.

### 9.2 Workflow responsibilities and triggers

Three workflows, three distinct responsibilities:

| Workflow | Trigger | Responsibility |
| --- | --- | --- |
| `build-app.yml` | `push` to `main`; `pull_request` targeting `main`; `workflow_dispatch` | Validation only. Main pushes run analysis/tests; PR/manual runs add desktop and ARM64 smoke builds. |
| `release-experimental.yml` | `workflow_run` completion of **Build App**, filtered to `main`, with explicit job guards | Automatically build and publish Experimental after a successful main validation. |
| `release-stable.yml` | `push` tags matching `v*` | Manually tagged Stable production release. |

```yaml
# Build App
on:
  push:
    branches: [main]
  pull_request:
    branches: [main]
  workflow_dispatch:

# Experimental (automatic, after successful main CI)
on:
  workflow_run:
    workflows: ['Build App']
    types: [completed]
    branches: [main]

# Stable (manual tag only)
on:
  push:
    tags: ['v*']
```

The Experimental publishing job explicitly requires all of:

- triggering workflow name is exactly `Build App`;
- triggering event is `push` (not `pull_request` or `workflow_dispatch`);
- triggering branch is exactly `main`;
- triggering conclusion is `success`;
- the head repository is this repository;
- `head_sha` is a valid 40-character commit SHA.

The `experimental-v*` tag trigger was removed. There is exactly one automatic Experimental
publishing path, and creating an `experimental-v*` tag does nothing.

Stable tags are normal version tags (`vX.Y.Z`) and use GitHub's latest-release behavior.
Experimental publishes to the fixed `experimental` prerelease; it never creates a release per
commit and never becomes GitHub's latest release.

### 9.3 Build App validation steps

**Pull request or manual run** (`build-app.yml`):

1. `flutter pub get`, `flutter gen-l10n`, `flutter analyze`, and full `flutter test`.
2. In parallel after analysis/tests pass: Linux Release build, Windows Release build, and one
   ARM64 smoke build per Android flavor.
3. Android smoke builds use `--release --target-platform android-arm64 --split-per-abi`,
   `--flavor stable|experimental`, debug signing, and never receive signing secrets.
4. Each smoke APK is verified for:
   - application ID (`com.SPIGAA.SPIGAA` or `com.SPIGAA.SPIGAA.dev`);
   - arm64 `versionCode = github.run_number + 2000`;
   - the correct production manifest URL embedded in `libapp.so`, with the other channel's URL
     absent.
5. The two ARM64 APKs are uploaded as temporary artifacts (14-day retention).

The PR pipeline deliberately builds only **one ABI per flavor**. The three-ABI Release builds are
release-workflow work.

**Push or merge to `main`** (`build-app.yml`):

1. `flutter pub get`, `flutter gen-l10n`, `flutter analyze`, and full `flutter test`.
2. No Linux build, no Windows build, and no Android APK build.
3. A successful conclusion triggers `release-experimental.yml`.

**Release workflows** build all three ABIs, configure release signing, verify certificates, generate
checksums and the manifest, and publish. See sections 9.4 and 9.5.

### 9.4 Stable release publishing

- Publish a normal, non-prerelease GitHub Release for tag `vX.Y.Z`.
- Refuse to publish unless the tag commit is an ancestor of `main` **and** a successful
  `Build App` `push` run exists for that exact SHA. This blocks tagging an unvalidated local
  commit or a branch commit that never passed main CI.
- Attach three Stable APKs, `SHA256SUMS`, and `update-android.json`.
- Mark it as GitHub "latest" (`gh release create ... --latest --verify-tag`).
- The stable manifest URL must resolve to this release.
- Stable releases use immutable versioned tags; no asset replacement is expected.
- Stable never publishes automatically from a push to `main`.

### 9.5 Experimental automatic publishing and provenance

Experimental is a continuously updated channel. Every successful `Build App` push run on `main`
publishes a new Experimental build automatically. No `experimental-v*` tag is needed.

**Exact commit provenance.** A `workflow_run` event does **not** guarantee that `github.sha` is the
commit that passed CI: it can point at the current default-branch tip. The workflow therefore:

- reads the validated commit from `github.event.workflow_run.head_sha`;
- checks out that exact SHA with `actions/checkout` and verifies `git rev-parse HEAD` matches;
- writes that SHA into the manifest's `sourceCommit`, the release notes, and
  `target_commitish`;
- refuses to run at all when the triggering workflow is not `Build App`, the event is not `push`,
  the branch is not `main`, the conclusion is not `success`, the repository differs, or the SHA is
  invalid.

It never downloads or executes artifacts from PR runs. It independently compiles the trusted
validated source.

**Monotonic versionCode strategy.** The Build App `run_number` is the candidate base because it
increases for new main pushes. The resolver (`tool/experimental_release_version.py`) reads the
currently published Experimental manifest and any legacy version-qualified asset names:

- no published Experimental version: use the candidate base;
- same `sourceCommit` as the published manifest: reuse the published base exactly, so a retry is
  idempotent and is not treated as a newer release;
- different source commit: use `max(candidate base, published base + 1)`, so a late or older run
  can never publish lower codes;
- legacy version-qualified APK assets raise the floor during the transition, so an orphan from the
  old pipeline cannot be silently downgraded before it is cleaned up;
- fixed-name APKs carry no version and are ignored: a partial publication that uploaded them but
  not the manifest is safe because no manifest ever referenced them, retries of the same run reuse
  the same candidate base, and a newer commit always has a higher Build App run number;
- Flutter adds `+1000`/`+2000`/`+4000`, so the base comparison protects every per-ABI code.

The Experimental `versionName` is `<pubspec version>-experimental.<base>`, for example
`1.0.0-experimental.42`. The updater compares actual `versionCode`s, not the display name.

**Stale publication protection.** The workflow checks `origin/main` twice:

1. before expensive builds, refusing to build a commit that is no longer the main tip;
2. immediately before publishing, after the manifest is generated, refusing to publish if main
   advanced.

The second gate also re-runs the resolver with `--expect-base`/`--expect-version-name`; if another
publication advanced the channel during the build, the run aborts instead of overwriting it.

**Serialization.** Experimental publishing uses one fixed concurrency group with
`cancel-in-progress: false`. An in-flight publication is never interrupted after assets have been
uploaded. Stable uses a separate group.

**Publishing order.** The fixed `experimental` prerelease is updated, never replaced:

1. Build all ABIs, verify package ID, versionName, per-ABI versionCode, and signing certificate.
2. Copy the APKs to the three fixed names and compute their SHA-256 values from the real bytes.
3. Generate and validate `update-android.json` from those same APK files.
4. Re-check `main` and the published Experimental version, refusing a stale run.
5. Upload or replace the three fixed APKs.
6. Replace the release description with the current build's version name, source commit, Build App
   run URL, and the APK/SHA-256 table.
7. Upload `update-android.json` **last**, after all referenced assets exist.
8. Delete obsolete version-qualified APKs and `SHA256SUMS-*.txt` assets.
9. Verify the final inventory: exactly the three fixed APKs plus `update-android.json`, with
   matching URLs, sizes, SHA-256 values, and ABI versionCodes, and unchanged Stable assets.

The release remains `prerelease: true` and `make_latest: false`. The manifest is generated from the
real APK files (size, SHA-256, names, URLs, per-ABI codes) with the validated `sourceCommit`.
Checksums are published in the release description, not as standalone assets.

**Recovery.** If a publication fails before the manifest upload, clients keep using the previous
manifest. Because APKs use fixed names, a retry can briefly see new bytes for an APK that the old
cached manifest still references. The updater handles that bounded transition: on a SHA-256/size
mismatch or a 404 it re-fetches the manifest without an ETag and retries once only when the
manifest points at different bytes. A persistent mismatch fails the download and is never
installed. Re-run the `Build App` run (or push the same commit through main again); the resolver
reuses the same base or raises it above the published manifest. Never re-upload an older manifest
or lower a versionCode by hand.

### 9.6 Version validation and release naming

- Stable tag `vX.Y.Z` must match `versionName` from the build.
- Experimental `versionName` is `<pubspec version>-experimental.<base>`; the displayed value is not
  used for update comparison.
- Experimental `versionCode` base comes from the Build App `run_number`, adjusted by the resolver
  so it never decreases and stays idempotent for the same commit.
- Each application compares only against its own previous manifest.
- Never publish a lower `versionCode` within an application. A Stable release may legitimately
  have a lower code than a newer Experimental release.
- Never reuse a tag or re-upload a different APK under an existing Stable asset name.
- If a release job fails after some assets were uploaded, do not publish the manifest. Re-run the
  same source build; the Experimental resolver reuses the published base. Fixed-name APKs are
  replaced on the next successful run and were never referenced by a manifest.

## 10. Security

- HTTPS only; both manifest URLs are compiled-in constants.
- Validate each original manifest/APK URL against the expected `github.com/SPIGAA/SPIGAA` release
  path, then validate every redirect hop against the explicit GitHub/CDN allowlist in section 4.6.
  Reject insecure schemes, unexpected hosts, credentials, non-443 ports, and redirect loops.
- The manifest's `applicationId` must match the installed package before an update is offered.
- Native Android verification remains mandatory: the downloaded APK's package name and signing
  certificate must match the installed application.
- Verify SHA-256 from the manifest before installing; delete `*.part` on mismatch.
- Do not embed a GitHub token and do not require authentication for public releases.
- Cap download size (for example 150 MB) and check free space before downloading.
- Never trust the manifest for the install path; construct the destination path locally.
- Write to a private cache directory and expose only that directory through `FileProvider`.
- Stable and Experimental use the same signing key but different application IDs. A manifest or
  APK for one application must never be accepted by the other; enforce this in both Dart and native
  code.
- The fallback signature path for API 24–27 must use the same certificate comparison rules as the
  API 28+ path.
- The manifest is fetched over TLS from GitHub; a compromised GitHub repository/release can still
  ship a malicious APK, but it must be signed by the same key to install. Protect the signing key.
- Store/F-Droid builds keep `ENABLE_UPDATER=false`. Local test overrides such as
  `UPDATE_MANIFEST_URL` and cleartext HTTP allowances must be compile-time disabled or removed
  before a public release.
- Play Store policy: self-updating APKs are not allowed on Play. Disable the updater for any future
  Play build (`--dart-define=ENABLE_UPDATER=false`) and use Play In-App Updates instead.

## 11. Testing strategy

### 11.1 Unit and widget tests (offline, deterministic)

- `update_manifest_test.dart`: parsing; missing fields; wrong `applicationId`; malformed JSON;
  duplicate ABIs; per-ABI `versionCode` parsing; missing ABI entry; invalid SHA-256; required
  Experimental `sourceCommit`; wrong-repository original URLs; look-alike `github.com` paths.
- `github_release_client_test.dart`: 200, 304, 404, 403/429, 5xx, timeout; manual redirect
  handling; acceptance of `github.com` → `release-assets.githubusercontent.com` /
  `objects.githubusercontent.com`; rejection of `http`, `file`, credentials, non-443 ports,
  unapproved hosts, look-alike `*.githubusercontent.com` names, redirect loops, and missing
  `Location`; inject `http.Client`/`MockClient`.
- `update_apk_download_test.dart`: original APK URL from the expected repository is accepted;
  redirects to approved CDN hosts are accepted; redirects to arbitrary hosts or insecure schemes
  are rejected before bytes are written; SHA-256 still fails independently of URL acceptance.
- `update_service_test.dart`: installed package mismatch; ABI selection; per-ABI version comparison;
  missing ABI; equal/lower/higher versionCode; checksum mismatch cleanup; no cross-ABI fallback;
  bounded manifest refresh/retry after a fixed-name APK changes or briefly 404s.
- `update_controller_test.dart`: throttle, skip persistence, state transitions, manual vs silent
  error behavior.
- `update_config_test.dart`: stable flavor gets the Stable URL and app ID; experimental flavor gets
  the Experimental URL and app ID; no runtime override is honored.
- `update_card_test.dart` / `update_dialog_test.dart`: both locales, Later/Install Now, permission
  guidance, and no channel-selector widget.
- Keep `l10n_test.dart` parity expectations up to date.

### 11.2 Native/manual matrix

Test on Android 8, 10, 12, 14, and 16, including at least one API 24–27 device/emulator:

- install Stable and Experimental side by side;
- verify distinct names and icons;
- each app shows its own version and update source;
- Stable checking the Experimental manifest (or vice versa) is rejected;
- an Experimental APK cannot install over Stable, and vice versa;
- unknown-sources off → per-app settings flow → retry → install;
- correct update from an older signed build;
- wrong signature → clear error, no install;
- corrupted download → checksum error, file deleted;
- airplane mode / 404 / no release → silent on startup, error on manual check;
- storage full → error, partial file cleaned;
- app killed during download → next start has no broken temp file;
- update preserves login/app data for that application;
- uninstalling one application does not affect the other;
- versionCode comparison uses the selected ABI entry, not a shared value;
- signature verification works on API 24–27 via the legacy path and on API 28+ via
  `signingInfo`.

### 11.3 End-to-end simultaneous-installation acceptance test

This is a required release acceptance test, not an optional smoke test.

1. Install SPIGAA Stable on a clean device/emulator.
2. Launch Stable, complete onboarding, and create or authenticate a user session. Create some
   user data so the app writes preferences/session state and any local database/cache.
3. Install SPIGAA Experimental on the same device without uninstalling Stable.
4. Verify that both applications appear independently in Android: two launcher entries with the
   correct names (`SPIGAA`, `SPIGAA Dev`), distinct icons, and separate entries in Settings → Apps.
5. Verify isolation:
   - each app has its own package data directory;
   - `SharedPreferences` values written by one are absent from the other;
   - session/auth state is not shared;
   - local databases are separate;
   - update caches and downloaded APK files are separate.
6. Publish or install a newer Experimental build, update Experimental through the in-app flow, and
   verify that Stable's version, session, data, and update state are unchanged.
7. Publish or install a newer Stable build, update Stable through the in-app flow, and verify that
   Experimental's version, session, data, and update state are unchanged.
8. Verify that neither application offers updates belonging to the other:
   - Stable displays only Stable versions and Stable release notes;
   - Experimental displays only Experimental versions and Experimental release notes;
   - forcing or simulating a cross-application manifest/APK is rejected by both Dart and native
     validation.
9. Verify that both applications retain their respective data after their updates, and that
   uninstalling one does not remove or damage the other's data.

Record the results for both pt and en locales and for a device on API 24–27 as well as a modern
API level.

### 11.4 CI checks

- `flutter analyze` and `flutter test` remain green.
- Pull requests build exactly one ARM64 smoke APK per flavor, debug-signed, with the correct
  package ID and channel URL isolation.
- Main pushes build no APKs and no desktop artifacts; only analysis, localization, and tests.
- A successful main `Build App` run is the only automatic trigger for Experimental publishing.
- Both flavors build successfully with `--split-per-abi` and without
  `force-version-code-ignoring-abi` in the release workflows.
- Each release workflow produces three APKs and a manifest; Experimental checksums live in the
  release description instead of a standalone asset.
- Each APK's actual `versionCode` equals the expected base + ABI offset, and the manifest matches
  it.
- Every manifest entry matches the actual APK's package, ABI, versionName, versionCode, size, and
  SHA-256.
- Experimental manifests contain `sourceCommit` equal to
  `github.event.workflow_run.head_sha`, the exact commit that passed main CI.
- The Experimental build refuses to publish when `main` has advanced past that commit.
- Redirect tests cover approved GitHub CDN hosts and reject all unapproved destinations.
- All six APKs are signed with the existing certificate.
- Stable and Experimental manifests have different `applicationId` values and independent version
  histories.
- After publishing, verify:

```bash
curl -sL https://github.com/SPIGAA/SPIGAA/releases/latest/download/update-android.json
curl -sL https://github.com/SPIGAA/SPIGAA/releases/download/experimental/update-android.json
```

- Confirm the Experimental release is a prerelease, is never "latest", and cannot overwrite a
  Stable asset.
- Confirm a failed Experimental workflow does not alter the Stable release or its manifest.

## 12. Known unresolved issue: update dialog not visibly appearing

This is a **separate UI/navigation bug**, not a reason to redesign the updater.

Observed behavior:

- the normal application interface renders;
- the updater reaches the available/download/install states;
- the update dialog does not visibly appear.

Keep it tracked separately and do not assume the entire Flutter UI is failing. Investigate only
the dialog presentation path, for example:

- `_UpdateDialogListener` in `lib/app/app.dart`;
- whether the startup check runs before the navigator/overlay is ready;
- `showDialog` context and whether the dialog is immediately popped or awaited off-screen;
- post-frame callback timing and duplicate listener registration;
- whether the dialog is being shown while another route/permission flow owns the foreground.

Acceptance for this bug:

- the update dialog appears at startup when an update is available, including when logged out;
- it shows version, size, notes, and only **Install Now** and **Later**;
- install-unknown-apps guidance is reachable from the dialog;
- the normal app UI continues to work.

Do not rewrite the manifest, download, or native-installer architecture to fix this issue.

## 13. Documentation updates

- New `docs/updates.md` covering:
  - the two applications and their permanent IDs;
  - fixed update sources;
  - installation side by side;
  - release steps for Stable and Experimental;
  - version policy and per-ABI offsets;
  - signing key custody;
  - user flow and the Play restriction.
- `docs/publication-checklist.md`: Stable and Experimental application IDs, shared keystore and
  fingerprint, both display names/icons, tag/version policy, GitHub-only distribution.
- `docs/current-limitations.md`: automatic checks are best-effort; the user must confirm each
  install; Android only; Experimental is prerelease software.
- `docs/architecture.md`: add the two-flavor update data flow.
- `PRIVACY.md`: each application contacts GitHub for its own update source (IP/user-agent, no
  account data) and stores the last-check time and skipped version locally.
- `README.md`: how to install Stable and Experimental, how releases/updates work, and how the
  flavors are built; replace remaining `Sligaa/sigaa_flutter` links left by the rebranding commit.

## 14. Rollout phases

| Phase | Work | Exit criteria |
| --- | --- | --- |
| 0. Prerequisites | Stable ID frozen; release secrets and `ANDROID_CERT_SHA256` configured; APK signing **done and verified 2026-12-02** (run `46983029521`); keystore backed up | ✅ Existing CI artifacts are release-key-signed and verified; CI refuses debug-signed releases; PRs cannot access the key |
| 1. Two-application identity | Add Stable/Experimental product flavors, IDs, labels, icons, and flavor build commands | Both flavors install side by side with distinct names/icons; Stable ID unchanged |
| 2. Version and manifest model | Per-ABI `versionCode`, manifest validation, fixed flavor update config, remove channel state, CI assertions for base + ABI offsets | Unit tests prove per-ABI comparison, app-ID rejection, and fixed sources; CI rejects wrong offsets |
| 3. Updater adaptation | Native API 24–27 signature fallback, installed info/ABI bridge, download/install path, original-URL and redirect validation | A device can check its own source and install a correctly signed update; redirect tests pass |
| 4. Release pipeline | Separate Stable/Experimental workflows, manifests, checksums, provenance, publishing order, serialization | Both release sources return valid manifests; failure isolation and manifest-last publishing verified |
| 5. UI and l10n | Update card/dialog, permission flow, remove channel UI, both locales, track dialog bug | Dialog bug isolated; update UI works in pt/en once the bug is fixed |
| 6. Hardening/docs | Error paths, simultaneous-installation acceptance test, security review, docs | Full test matrix and the section 11.3 end-to-end test pass; docs published |

Estimated effort: 4–6 focused days for phases 0–6, assuming the release key, final Experimental
identity, and a device for API 24–27 verification are available. The dialog bug may add time and
is tracked separately.

## 15. Open decisions requiring human input

Resolved by this plan: the fixed `experimental` tag remains a stable download location, it is not
moved during asset updates, and `sourceCommit` in the manifest is the authoritative build
provenance. The recommended release strategy is fixed tag + fixed Experimental APK names +
description checksums + manifest last.

Remaining decisions:

1. **Experimental version-name convention.** Resolved: `<pubspec version>-experimental.<base>`
   (for example `1.0.1-experimental.42`). Update comparison always uses the actual per-ABI
   `versionCode`.
2. **Experimental cadence and trigger.** Resolved: Experimental publishes automatically after
   every successful `Build App` push run on `main`. `experimental-v*` tags do not publish.
3. **Experimental icon asset.** Resolved: the Experimental flavor reuses the Stable artwork with an
   orange "D" badge, generated by `tool/generate_experimental_icons.py` for legacy, adaptive, and
   monochrome icons. Adaptive-icon variants are generated for API 26+ and themed icons for
   Android 13+.
4. **Release-notes language.** Use one Markdown `notes` string per release, or add localized
   `notesPt`/`notesEn` fields. This plan keeps a single string for simplicity.
5. **API 24–27 verification hardware.** Confirm at least one physical device or emulator is
   available to validate the legacy signature path before release.
6. **Zero-gap manifest switch.** The recommended manifest-last upload can leave a brief manifest
   gap during replacement. If that is unacceptable, choose a versioned manifest URL plus a stable
   pointer (Git ref or redirect service) and accept the extra infrastructure.

## 16. Definition of done

- Stable and Experimental build from the same codebase as separate Android applications.
- Their final application IDs are `com.SPIGAA.SPIGAA` and `com.SPIGAA.SPIGAA.dev`; names are
  `SPIGAA` and `SPIGAA Dev`; icons are distinct.
- Both applications can be installed and updated independently on the same device.
- Each application reads only its own compiled-in manifest URL and rejects the other application's
  manifest/APK.
- Each manifest contains three ABI entries with per-ABI `versionCode` values that match the actual
  APKs; CI asserts each APK's actual code is base + the ABI offset and rejects
  `force-version-code-ignoring-abi` builds.
- The updater compares the installed version with the selected ABI's actual APK versionCode and
  never offers a downgrade.
- Stable and Experimental have independent version histories; no cross-application monotonicity is
  required.
- Original manifest/APK URLs are validated against the expected SPIGAA repository; redirects are
  followed only to the explicit GitHub/CDN allowlist over HTTPS, and unexpected hosts are rejected.
- Experimental manifests include a `sourceCommit` equal to the exact built commit; the fixed
  `experimental` tag is not treated as build provenance.
- Release workflows build, verify, and publish both flavors independently, with failure isolation,
  serialized per-application publishing, and safe Experimental asset replacement (fixed APK names
  first, description next, manifest last, obsolete assets removed, final inventory verified).
- All six APKs are signed with the existing key and verified by CI.
- Native signature verification works on API 24–27 and API 28+.
- The full simultaneous-installation acceptance test in section 11.3 passes: both apps install,
  remain isolated, update independently, never offer each other's releases, and retain their data.
- No runtime channel selection, `update.channel` preference, channel-switch UI, cache invalidation,
  or migration logic remains.
- Wrong application ID, wrong signature, corrupted download, missing permission, offline, and
  rate-limit cases fail safely with localized messages.
- `flutter analyze` and `flutter test` pass; docs and both ARB files are updated.
- The update-dialog visibility bug remains tracked as a separate issue, with its own acceptance
  criteria, rather than being conflated with the updater architecture.
