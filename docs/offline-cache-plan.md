# Persistent cache and offline-first architecture — implementation plan (Phase 1)

Status: **plan only — nothing implemented (2026-12-12)**
Revision: **2** — targeted corrections applied after architecture approval (see §0.1)

Scope: persistent local storage, cache-first loading, stale-while-revalidate, per-resource
expiration, offline access to previously loaded academic data, opportunistic foreground
synchronization, navigation-aware prefetching, request deduplication, semantic change detection,
synchronization status, change notices, structured logging, and account isolation.

Explicitly **out of this phase**: WorkManager, foreground services, OS scheduling, execution after
the process is suspended or killed, native background workers, and offline write queues. Any
"background" work here means asynchronous work inside the running app process.

Tier 2 (course-detail resources) stays **deferred**. No Android background execution, no new
platform-specific browser runtime, and **no change to the existing scraping transport** in this
phase.

The committed code is authoritative. Statements marked **verified** were checked against the tree.
Estimates are marked as estimates.

---

## 0. Corrections to the brief's baseline

| Brief assumption | Verified reality |
|---|---|
| `AGENTS.md` exists | **Absent.** `docs/` is the only architecture source. |
| Section 7 ("Investigate opportunities based on…") | Arrived **truncated**. Completed here as navigation-aware prefetch, dedup, change detection, notices, logging. |
| No caching exists today | Three layers exist, all in memory: `ClassicDataController._cache` (60 s TTL, JSF-gated), `ClassicContentController._Slot<T>`, `AppState.grades` / `_gradeSubjects`. **Zero domain data survives restart.** |
| Models are serializable | **No `toJson` exists** in `lib/core` or `lib/domain`. Only two inline `jsonEncode` snapshot builders. Every codec is net-new code. |
| Transport serialization guarantees atomicity | **It does not.** `_serializeRequests` releases its gate after each call. See §6.2. |
| A failed sync preserves previous data | **Not in `ClassicContentController`.** `_begin()` sets `slot.value = null` on error (classic_content_controller.dart:348-356). Must change. |

Other verified facts that shape the design:

- `HomeShell` uses `IndexedStack` (home_shell.dart:118) → all five destinations build on the first
  frame → `ensureCourses` / `ensureNews` / `ensureActivities` / `ensureAcademicSummary` fire
  concurrently at startup. Attendance is the only `active:`-gated destination.
- `AppState._persist()` stores **only** `session_json`. No account identity is persisted.
- `ClassicApi` is constructed per operation (app_state.dart:968, 1192), not shared.
- `ScheduleDay` / `ClassSession` carry **`courseName` only** — no `courseSectionId`.
- `parseCourseSections` and `parseActivities` return an empty list when the page lacks their
  structural scaffold (portal_parser.dart:19-40, 297-299). Empty is therefore ambiguous today.
- `ClassicDataController.clearSession()` clears cookies **without** waiting for `_requestsBusy`
  (classic_data_controller.dart:393-406), and `detach()` drops `_controller` while a request may
  still be polling.
- `test/cache/` and `test/failures/` exist and are empty. 47 test files, 31 HTML fixtures.

### 0.1 Revision 2 corrections (approved changes)

1. One canonical account identity (§4).
2. `ClassicOperationQueue` lifecycle and transport fencing on logout/relink (§6.5).
3. Completeness validation separating authoritative-empty from incomplete (§6.3).
4. `SyncState` split into freshness / activity / last outcome (§6.4).
5. Retention no longer tied to freshness (§1.3).
6. Startup burst coordinated centrally, `IndexedStack` accounted for (§7.1).
7. Cross-platform backup and file-replacement behavior specified (§3.2, §3.3).
8. Lossless numeric encoding, identifier redaction, no content previews, narrowed marker checks
   (§5.2, §5.3, §10.1).

---

## 1. Resource inventory

### 1.1 Tier 1 — Core offline resources

| Resource | Source | Current owner | Model | Identity | Offline render | Independent sync | Notify |
|---|---|---|---|---|---|---|---|
| Profile | meu IFSC `/v1/perfil` | `AppState.userProfile` | `UserProfile` | account binding | yes | yes | no |
| Enrollments | `/v1/matriculas` | `AppState.enrollments` | `Enrollment` | `studentId` | yes | yes | semester change only |
| Schedule | `/v1/horarios/{id}` | `AppState.schedule` | `ScheduleDay`, `ClassSession` | weekday + order | yes | yes | room/time change |
| Courses | portal `discente.jsf` | `ClassicContentController._courses` | `CourseSection` | **`courseSectionId`** | yes | yes | new/dropped class |
| Portal news | portal | `_news` | `PortalNews` | `id` | yes | yes | coordination only |
| Activities | portal | `_activities` | `Activity` | `(courseName, type, title, date)` | yes | yes | new item |
| Academic summary | portal | `_academicSummary` | `AcademicSummary` (− `indicesDetailForm`) | singleton | yes | yes | no |
| Attendance | per-course POST | `_attendance` | `SubjectAttendance` | `courseSection.courseSectionId` | yes | per section | new absence |
| Grades | per-subject POST | `AppState.grades`, `_gradeSubjects` | `GradeComponent` | `courseSectionId` | yes | per section | yes (primary) |

`CourseSection` identity remains `courseSectionId` (SIGAA `idTurma`) everywhere. Display names are
never used as identity — the existing reconciliation contract is preserved unchanged.

### 1.2 Tier 2 — Course-detail resources (deferred, read-only when implemented)

| Resource | Model | Identity | Cacheable | Notes |
|---|---|---|---|---|
| Lessons | `LessonPlanEntry` | `(courseSectionId, index)` | yes, strip `Attachment.command` | refetch needs a live `Document` |
| Participants | `ParticipantsPage` | `courseSectionId` | yes | no forms |
| Course news | `CourseNews`, `CourseNewsDetail` | `(courseSectionId, id)` | yes, strip `openForm` | detail body stored separately |
| Tasks | `Task` | `(courseSectionId, title + end)` | yes, strip both forms | status is the meaningful delta |
| Quizzes | `Quiz`, `QuizIntro`, `QuizResult` | `(courseSectionId, title + window)` | yes, strip both forms | **`QuizAttempt` is never cached** |

Every Tier 2 call takes a `Document course`, which is a live JSF page. Cached Tier 2 data is
display-only; any action requires re-opening the course through the queue. This is why Tier 2 is
deferred.

### 1.3 Three independent time policies, and retention

The plan distinguishes three clocks. Conflating them is what would cause useful offline data to be
deleted or silently presented as current.

| Policy | Effect | Never mutates data |
|---|---|---|
| **Soft TTL** | marks a resource `stale` and schedules a background revalidation | yes |
| **Max trusted age** | freshness becomes `unverified`; UI labels the data as unverified | yes |
| **Retention** | the only thing that deletes a file | — |

| Resource | Soft TTL | Max trusted age | Retention |
|---|---|---|---|
| Profile | 7 d | 30 d | account lifetime |
| Enrollments | 24 h | 30 d | account lifetime |
| Schedule | 12 h | 30 d | account lifetime |
| Courses | 6 h | 30 d | account lifetime |
| Grades | 30 min | 14 d | account lifetime (historical grades stay useful) |
| Attendance | 30 min | 14 d | account lifetime |
| Academic summary | 24 h | 30 d | account lifetime |
| Portal news | 30 min | 14 d | account lifetime, LRU eviction under quota |
| Activities | 15 min | 14 d | account lifetime, LRU eviction under quota |
| Lessons / participants / news | 12 h / 7 d / 30 min | 30 d | account lifetime, LRU eviction under quota |
| Tasks / quizzes | 15 min | 14 d | account lifetime, LRU eviction under quota |

**Deletion happens only on:** logout / account switch (`purgeAccount`), explicit user eviction,
schema or corruption recovery, or quota pressure (evict least-recently-validated Tier 2 scopes
first). **Age alone never deletes academic data.** Crossing max trusted age changes presentation
and triggers revalidation, nothing else.

A 5 MB per-account budget applies only to Tier 2 scopes; Tier 1 files are never quota-evicted.

---

## 2. Architecture

Seven components, with three merged or added relative to the brief's list.

| Component | Responsibility | Note |
|---|---|---|
| `CacheStore` | blob IO: read/write/delete/list, two-phase replace, directory creation, per-account root | swappable for tests |
| `CacheCodec<T>` | `encode(T) → Map`, `decode(Map) → T`, `digest(T) → String`; one per resource family | the only place that can strip fields |
| `CacheRepository` | account-scoped typed access: `read<T>`, `write<T>(key, value, epoch)`, `evict`, `purgeAccount`, epoch/account guards, form-safety gate | replaces `CacheRepository` + `CachedResource<T>` |
| `CacheRecord<T>` | value object: `value`, `storedAt`, `validatedAt`, `schema`, `digest` | **stateless** |
| `SyncCoordinator` | single-flight per key, priority, epoch, demand registration, startup plan, `SyncState` publication | essential |
| `SyncEngine` | one resource sync: fetch → guard → completeness → compare → persist → publish | keeps the coordinator fetch-free |
| `ChangeDetector` | pure functions: canonical projection, digest, "meaningful?" predicate | unit-testable |
| `NotificationService` | converts a detected change into an in-app `SyncNotice` | thin, no polling |

**Required additions to the brief's list:**

1. **`ClassicOperationQueue`** — the logical-operation mutex plus transport fence (§6.5).
2. **`ResourceSpec` registry** — declarative `(resource, ttl, maxTrustedAge, codec, fetch,
   completeness, digestKey, notifyPolicy, prefetchPriority)`.
3. **`SyncNotice` feed** — the user-facing change surface, distinct from transport status.

**Rejected:** a stateful generic `CachedResource<T>`, a service locator, code generation.

```
AppState ──owns──> SyncCoordinator ──uses──> SyncEngine ──uses──> CacheRepository ──uses──> CacheStore
   │                    │                       │                      │
   │                    └── ClassicOperationQueue ──wraps──> ClassicApi calls
   └── ClassicContentController ──uses──> same queue + repository
```

Locations: `lib/data/cache/` (`cache_store.dart`, `cache_codec.dart`, `cache_repository.dart`,
`cache_key.dart`, `cache_location.dart`), `lib/data/sync/` (`resource_spec.dart`, `sync_engine.dart`,
`sync_coordinator.dart`, `classic_operation_queue.dart`, `change_detector.dart`),
`lib/state/sync_notice.dart`, `lib/widgets/cache_status_banner.dart`,
`lib/features/dev/cache_inspector_screen.dart`.

---

## 3. Persistence

**Decision: one JSON file per `(resource, scope)` under `getApplicationSupportDirectory()/cache/`**
(with the Windows override described in §3.2).

Rejected alternatives: `shared_preferences` (XML-backed, size ceiling, no atomic multi-key write);
single JSON document (one bad byte loses everything, no per-resource invalidation);
`sqflite`/`drift`/`hive`/`isar` (new dependencies for a document cache, and typed adapters for
`Uri`/`DateTime`/sealed `QuizContentBlock` would cost more than hand-written codecs).

```
<root>/cache/<accountKey>/
  grades.json  attendance.json  courses.json  schedule.json  profile.json
  enrollments.json  academic_summary.json  portal_news.json  activities.json
  course/<courseSectionId>/lessons.json  participants.json  news.json  tasks.json  quizzes.json
```

Per-file envelope (self-describing; there is no central manifest to corrupt):

```json
{ "schema": 1, "account": "<key>", "resource": "grades", "scope": null,
  "storedAt": 1765000000000, "validatedAt": 1765000000000,
  "digest": "sha256:…", "complete": true, "data": {} }
```

### 3.1 Write protocol

```
1. write <name>.json.tmp          (exclusive create)
2. flush() the file handle        (durability of contents)
3. if <name>.json exists: rename <name>.json -> <name>.json.bak
4. rename <name>.json.tmp -> <name>.json
5. delete <name>.json.bak
```

Recovery runs on read: if the target is missing or fails to decode and a `.bak` exists, the `.bak`
is promoted. A stray `.tmp` is deleted at startup. This is crash-safe on every platform and costs
one extra rename.

Dart's documented `File.rename` contract: if the target exists it is removed first; if it is a
directory the call fails. On POSIX the replacement is a single atomic `rename(2)`. On Windows the
engine performs a replace, but the documented contract is remove-then-rename, which is not atomic —
hence the `.bak` step, which is used on all platforms for uniformity.

Durability limit, stated honestly: Dart exposes file `flush` but not a directory fsync. A power loss
between steps 3 and 4 can therefore lose the newest value; it cannot produce a torn file, and the
`.bak` recovers the previous value.

### 3.2 Platform matrix (verified against the installed `path_provider` implementations)

| Platform | `getApplicationSupportDirectory()` maps to | Backup exposure | Decision |
|---|---|---|---|
| Android | `context.filesDir` (internal, app-private) | included in Auto Backup: manifest declares **no `allowBackup`**, so the default `true` applies | set `android:allowBackup="false"` and add `dataExtractionRules` excluding the cache dir |
| iOS | `NSApplicationSupportDirectory` in the app container | included in iCloud / device backup by default | exclude the cache directory with `NSURLIsExcludedFromBackupKey` via a tiny `MethodChannel` (no new dependency) |
| macOS | `NSApplicationSupportDirectory` (sandbox container when sandboxed) | Time Machine / iCloud Drive coverage varies | same `NSURLIsExcludedFromBackupKey` exclusion |
| Windows | `%APPDATA%\<org>\<app>` — **Roaming** (`path_provider_windows` uses `RoamingAppData`) | roaming profiles, enterprise sync, cloud folder redirection | **override the root to `%LOCALAPPDATA%\SPIGAA\cache`** using `dart:io` `Platform.environment`; never write cache into Roaming |
| Linux | `$XDG_DATA_HOME/<app-id>` | no automatic backup; plaintext under `$HOME` | keep, and `chmod 700` the cache root so other local users cannot read it |

Fallback: if the preferred root is unavailable on any platform, fall back to
`getApplicationSupportDirectory()` and record `degradedLocation: true` in diagnostics rather than
failing the feature.

Cache is not encrypted in this phase. It lives in an app-private (or user-private) directory,
consistent with the existing treatment of OAuth tokens in `SharedPreferences`. This must be stated
in `PRIVACY.md`, and encryption remains a documented follow-up (Keystore/Keychain-backed key).

### 3.3 Schema and corruption

Schema version is an integer per envelope. A version mismatch, a `FormatException`, or a missing
required field means: delete that file and treat it as a miss. Structural changes are never
auto-migrated. Corruption is per file, so one damaged resource never blocks the others.

---

## 4. Account identity (single canonical strategy)

**Canonical rule: the account key is derived from the meu IFSC login name only.**

Verified: `classic_credentials.dart` documents that the SIGAA and auth-server credentials are the
same, and `AppState.login(username, …)` persists them together. The login name *is* the matrícula.
`Enrollment.studentId` is **not** an identity source — it is a **verification witness** used to
confirm that the binding still describes the account the API is returning.

```
normalized = username.trim().toLowerCase()
accountKey = base32(sha256("$normalized|$installSalt"))[0..20]
installSalt = random 128-bit value generated once per install
```

The key is stable across password changes, sessions, and reinstalls of the *binding* (a reinstall
generates a new salt, so old directories are simply orphaned and swept).

### 4.1 Single atomic record

Session and binding live in **one** `SharedPreferences` value so they cannot diverge:

```json
{ "v": 1,
  "accountKey": "…", "usernameHash": "sha256:…",
  "studentId": 12345,            // verification witness, optional until known
  "access": "…", "refresh": "…", "expiresAt": 1765000000000 }
```

Key: `account_state_v1`. Written with a single `setString`, which replaces the value atomically.
`studentId` is filled in after the first successful `_loadAll()` — the same single write. Until then
it is absent, which is valid.

**The install salt lives in its own value**, `cache_install_salt`, not inside the record: it is
install-scoped, not account-scoped, so it must survive a logout (a later login maps to the same
directory) and it must never be re-generated per account. The record therefore carries only the
derived `accountKey`.

**Salt stability (corrected in step 5).** The salt must stay stable for the lifetime of the
installation, and a missing or malformed salt must never silently produce a *new* account identity
while cached data is still on disk (that would orphan the cache under a key nobody can reach):

- A persisted salt is validated (16 random bytes, base64url without padding). A malformed salt is
  treated as corruption, not as "no salt".
- A missing or malformed salt is replaced **only while the cache is empty**. Otherwise
  `AccountStore` throws `AccountStateException`: the app stays signed in, but the cache stays
  disabled (fail closed) instead of silently switching identity. `CacheStore.hasAnyData()` is the
  probe; an unreadable cache counts as "data may exist".
- The salt is generated once per preferences instance and the creation is shared process-wide, so
  two concurrent initializations can never produce two different salts.
- `clear()` (logout) removes the record but keeps the salt.

`session_json` remains readable for migration and is deleted after the first successful upgrade.
If the record is unparseable, the app treats the user as signed out (no cache read, no partial
binding).

### 4.2 Per-flow behavior

| Flow | Behavior |
|---|---|
| **Login** | After `AuthService.login` succeeds, compute the key from `username`, write `account_state_v1` once. Only then may any cache be read. If a cache directory exists for a *different* key, purge it. |
| **Restore** | Read `account_state_v1` before any network call. Hydrate that key's cache immediately. Never derive the key from cached profile data. |
| **Migration** | No binding present: the legacy `session_json` is parsed as before, and after the first successful `_loadAll()` the provider profile's `username` (the same login name / matrícula) seeds the binding, which then replaces `session_json`. The secure-storage `classic_username` is **not** read on the startup path: it carries the same name, and a plugin read there can block app start. Until the binding exists, caching stays disabled. The key is always derived from the username, never from `studentId`. |
| **Cache access** | The cache is reachable only through `AppState.accountKey`, which is non-null exactly when the canonical binding exists. During a restoration the key is null until the binding succeeds, so no cached document can be read under a guessed identity; a failed binding leaves the cache disabled. |
| **Verification** | After each successful `_loadAll()`, compare `Enrollment.studentId` with the stored witness. A mismatch means the binding is wrong: purge the directory, rewrite the witness, and log `account_binding_mismatch`. |
| **Switch** | A login whose key differs from the bound key purges the previous directory *before* the new key is bound. |
| **Logout** | Purge by key, then remove `account_state_v1`. Order matters: never leave data without an owner record. |

Cross-account write guard: `CacheRepository` holds `accountEpoch`, bumped on login, logout, and
relink. Each write carries the `(accountKey, epoch)` captured when its operation started; a mismatch
is dropped and logged. This extends the existing `_gradesEpoch` pattern to disk.

The raw matrícula is never a directory name and is never logged (§10.1).

---

## 5. Serialization and JSF protection

### 5.1 Field classification (verified)

- **Persist whole:** `CourseSection`, `AbsenceDay`, `AbsenceList`, `AcademicIndex`,
  `CourseIntegralization`, `PortalNews`, `PortalNewsDetail`, `Participant`, `ParticipantsPage`,
  `CourseNewsDetail`, `TaskSubmissionDetails`, `TaskSubmissionFile`, `Activity`, `QuizResult`,
  `QuizResultField`, `QuizContentBlock` subclasses, `QuizOption`, `UserProfile`, `Enrollment`,
  `ClassSession`, `ScheduleDay`, `GradeComponent`, `GradeUnit`, `Assessment`.
- **Persist with fields stripped:** `AcademicSummary` (−`indicesDetailForm`), `Attachment`
  (−`command`), `LessonPlanEntry` (deep-strip), `CourseNews` (−`openForm`), `Task`
  (−`viewSubmissionForm`, −`openSubmissionForm`), `Quiz` (−`viewAnswersForm`, −`openAnswersForm`),
  `QuizIntro` (−`accessForm`, −`resultForm`), `SubjectAttendance` (−`error`), `GradeSubjectState`
  (−`error`, `retrying`, `retryAttempt`).
- **Never persist:** `JsfForm`, `QuizAttempt` (`submitAction` + `baseFields`),
  `AttendanceLoadProgress`, `GradesLoadProgress`, every exception object.

### 5.2 Enforcement, narrowed to avoid false positives

1. **Type level** — no codec declares a `JsfForm`-typed field or a `Map<String,String>` used as a
   form. A compile-time invariant, not a heuristic.
2. **Structural level** — the encoded payload is walked for a map that contains the *key*
   `javax.faces.ViewState` / `javax.faces.ClientWindow`, or a map with the exact shape
   `{action, fields}`. Matching is on keys and shape, **not** on substrings anywhere in the payload.
3. **Content is not profiled** — course news bodies, lesson text, task descriptions, and forum-style
   content are academic content. A notice that happens to contain the words `user.login` or
   `jsfcljs` is legitimate and must be stored. Session-expiry detection stays where it belongs: at
   fetch time, on the *response* (`ClassicApi._guard`), unchanged.

### 5.3 Round-trip fidelity

| Hazard | Rule |
|---|---|
| `num` grades, weights, averages | Encode every `num` as its **string** form (`value.toString()`, shortest round-trip representation in Dart). **Fixed-point ×100 is rejected: verified lossy** — `_parseNumber` keeps raw values (grades_parser.dart:183-186) such as `0.333`, `6.75`, `10`. `roundGrade` produces integers only for composed display values and is not used on the cache path. |
| `"HH:MM"` times | kept as strings; never parsed into `DateTime` for cache purposes |
| `Uri` | explicit `toString()` / `Uri.parse` |
| Enums | by `name`, unknown value → documented fallback |
| `DateTime` | epoch milliseconds, UTC |
| `bool` / `int` | native JSON |

A round-trip property test runs over every cached model with boundary values (`0`, `-0.0`, `0.1`,
`0.333`, `6.75`, `10.0`, very large ints) and asserts exact equality after decode.

---

## 6. Synchronization

### 6.1 Cache-first read path

```
ensure(resource)
  ├─ coordinator joins an existing in-flight future            (deduplication)
  ├─ repository.read(key) → CacheRecord?
  │     ├─ hit  → publish value + SyncState(stale if age > softTTL)   ← UI renders now
  │     └─ miss → SyncState(loading)
  └─ if (miss || stale || forced) register demand / enqueue sync(priority)
        └─ SyncEngine: fetch → guard → completeness → codec.encode → ChangeDetector
             → repository.write(epoch) → publish value + state → SyncNotice?
```

Existing `ensure*` / `refresh*` semantics are preserved; the cache sits behind them.

### 6.2 Why the transport gate is not enough

`_serializeRequests` (classic_data_controller.dart:536) chains individual transport calls and
releases the gate after each. `gradeComponents()` spans 2 + N calls; `attendanceSummary()` spans
1 + N. Two logical operations can interleave at call boundaries and hand SIGAA a ViewState from a
different flow — precisely what `ClassicWrongCourseException` exists to catch, and what the
same-`courseCode` limitation cannot catch.

`ClassicOperationQueue`:

- one permit, FIFO with priority (`user > foreground > prefetch`);
- acquired **only at logical entry points** — `AppState._runGradesLoad`, `retryGradeSubject`,
  `ClassicContentController.refresh*`, `_loadAttendance`, and Tier 2 detail loads; internals never
  re-acquire (deadlock rule);
- cooperative cancellation by the existing `isStale` callback;
- `rejecting` mode and `drain` semantics for session changes (§6.5);
- owned by `AppState` (session scope), injected into `ClassicContentController`.

meu IFSC HTTP runs in a separate lane with a concurrency cap of two; it never touches the JSF
session and never queues behind a slow SIGAA batch.

### 6.3 Completeness: authoritative-empty vs incomplete

Empty is not evidence of absence. `ResourceSpec.completeness` is a pure predicate evaluated on the
**raw page** before the codec runs. It is additive: it does not alter any existing parser contract.

| Resource | Structural scaffold required | Result when zero items |
|---|---|---|
| Courses | portal scaffold: the enrolled-classes table/`form_acessarTurmaVirtual` region is present | **authoritative empty** |
| Courses | scaffold missing | `incomplete` — never written |
| Grades (per subject) | `#relatorio` header plus a grade table (parser already throws without it) | authoritative empty for that subject |
| Attendance | `.listing` table (parser already throws without it) | authoritative empty |
| Academic summary | `#academic-summary` region | authoritative empty |
| Portal news | complete portal scaffold | authoritative empty |
| Activities | `#avaliacao-portal` region | authoritative empty |
| Tasks / quizzes / lessons / course news | `ClassicSubmenuAbsentException` from the live page | authoritative empty |

Rules:

- **Authoritatively empty → write it, and clear the previous value.** Old data is not preserved
  because "the response was empty".
- **Incomplete → never write.** Keep the previous file, set `lastOutcome = incomplete`, and mark
  freshness `stale`. After **3 consecutive** incomplete results for a resource, escalate to a
  visible error (not silent staleness).
- **Session-expiry and captcha pages** are already rejected by `_guard` before parsing, so they can
  never masquerade as an empty result.
- A parse that *throws* is `formatError`, keeps the last good value, and never writes.

### 6.4 `SyncState` — three independent axes

Freshness, activity, and outcome are orthogonal; a resource must be representable as `stale` while a
refresh is running.

```dart
enum Freshness { unknown, fresh, stale, unverified }   // age-driven
enum SyncActivity { idle, queued, syncing }            // right now
enum SyncOutcome {                                     // last completed attempt
  none, success, authoritativeEmpty, unchanged, incomplete,
  offline, sessionExpired, formatError, persistenceError, cancelled
}

class SyncState {
  final Freshness freshness;
  final SyncActivity activity;
  final SyncOutcome lastOutcome;
  final DateTime? lastSuccessAt;   // never cleared by a failed attempt
  final int consecutiveIncomplete;
}
```

Invariants: `activity != idle` never changes `lastSuccessAt`; a failure never changes `freshness`
to `fresh`; `stale` + `syncing` is a normal, expected combination; `unverified` is reachable only by
crossing max trusted age, never by a failed request.

### 6.5 Queue lifecycle: logout, relink, and transport fencing

Incrementing an epoch stops *writes*. It does not stop an old operation from continuing to use the
shared WebView, and `clearSession()` currently clears cookies while requests may still be in flight.
Therefore the queue owns a transport fence.

Queue states: `idle → running(op) → draining → fenced → idle`.

**Logout**

1. Bump `sessionEpoch`; the queue enters `rejecting` (new enqueues return `rejected`, they are not
   parked).
2. Signal the running operation's `isStale`; it stops at the next call boundary and its result can
   no longer reach state or cache.
3. `await queue.whenIdle(timeout: 10 s)`.
4. `await classicData.transportIdle(timeout: 10 s)` — a **new read-only accessor** over the existing
   `_requestsBusy` chain, proving every issued WebView call has settled. No scraping behavior
   changes.
5. If either timeout expires, treat the transport as poisoned: detach the WebView, clear cookies,
   and mark the transport `unhealthy` so nothing can run until a fresh attach.
6. Only now purge the cache and the account record, then publish `loggedOut`.

The logout UI stays on a short progress state until step 6 (bounded by the timeout). Logout never
hangs: the poisoned-transport path is the guaranteed exit.

**Relink**

1. The queue must be `idle`; a relink request during a running operation waits for `whenIdle`.
2. The relink flow holds the queue in an **exclusive transport mode** so no logical operation can
   interleave with login navigation.
3. After `confirmSessionReady`, bump the session epoch, reset `rejecting`, and let the coordinator
   reschedule.

**Guarantee:** no new logical operation can begin until the previous one has either completed or had
its issued transport call settle, and no account's operation can outlive the session reset.

**Implementation notes (step 5)**

- The queue lives in `lib/data/sync/classic_operation_queue.dart`; `AppState` owns it and injects it
  into `ClassicContentController`, so a content load and a grade load share one permit.
- The permit is taken at **logical** entry points only (`AppState._runGradesLoad`,
  `AppState.retryGradeSubject`, `ClassicContentController.refresh*/ensure*`). The individual HTTP
  calls keep using the existing per-request serialization; they are not wrapped again.
- The grades and attendance batches hold the permit for their whole span, because the API calls
  inside them share one JSF ViewState.
- A nested acquisition (an operation started from inside another operation) runs **inline** instead
  of deadlocking. Work that must wait instead of running inline (a session recovery triggered from
  inside an operation) is started with `queue.runDetached(...)`, which leaves the operation's zone.
- `runExclusive` (the relink) never runs inline: it waits for the active operation to settle and
  keeps new operations out meanwhile.
- The transport fence lives in `lib/data/sync/classic_transport_fence.dart`;
  `ClassicDataController.transportIdle(timeout)` is the read-only accessor over the existing
  `_requestsBusy` chain.
- An invalidated content slot releases its awaiters early (that is the existing behaviour of
  `_Slot.reset`). The drain therefore proves that no *logical* operation is running, and
  `transportIdle` proves that no *issued call* is still running — both are needed.

**Supersession is now serialized (behavior change).** Before step 5 a `refresh*` started its read
while an older `ensure*` was still in flight, so two logical operations interleaved on the shared
WebView — the defect §6.2 describes. Now a newer operation is *queued* behind the running one:

- The newer operation still wins: the older one is marked stale at once (its slot generation is
  bumped), so its result can never be published.
- The newer operation only *starts* once the older one settled. For a single-request operation
  this matches what the transport already did (the WebView serializes individual calls), so the
  observable SIGAA request order is unchanged; what disappears is the possibility that the older
  operation issues its *next* request after the newer one started.
- A logout therefore waits for the running operation before it purges the session: the drain is
  bounded (10 s), and a timeout poisons the transport instead of hanging.

**The install-salt probe touches the filesystem.** `AccountStore` asks the cache store whether any
data still exists before it replaces a missing or malformed salt. The probe resolves the cache
root, so it performs real I/O — during the login, on a fresh install only (a valid salt is never
probed). Widget tests must inject an in-memory `CacheStore`: real I/O never completes inside the
fake-async test zone, and the probe would hang the test instead of failing it.

#### Step 5.1: exhaustive shared-WebView audit

**Audit boundary.** The audit covered every production consumer of the hidden SIGAA session and the
shared JSF transport. Production `ClassicApi` instances over `AppState.classicSource` exist only in:

- `lib/features/classic/classic_content_controller.dart`,
- `lib/features/courses/class_detail_screen.dart`,
- `lib/features/activities/activities_screen.dart`,
- `lib/features/news/news_screen.dart`,
- `lib/features/news/portal_news_card.dart`,
- two local instances in `lib/state/app_state.dart` (the grades batch and the per-subject retry).

Screens in the class-detail workflow that are not listed above receive their API from the
class-detail surface. No production code calls `ClassicHtmlSource.get`, `post`, `postFields`,
`postBytes`, `postMultipart` or `getBytes` directly outside `ClassicApi`, and no production code
calls `AppState.classicSource` directly. The API is therefore the only production boundary at which
a shared-session operation can start.

**Consumer classification.** Every consumer found by the audit falls into one of three classes:

- **Logical JSF operation needing exclusive access (now integrated).** A read, form post, multipart
  upload or byte download that belongs to one user-visible workflow and carries JSF state:
  - `ClassicContentController` loads courses, portal news, activities, the academic summary and the
    attendance summary/row retry; the grades batch and per-subject grade retry live in `AppState`.
    These were already covered by step 5.
  - `class_detail_screen.dart` opens the class and its six tabs read from that class page.
  - The quiz flow reads the intro, starts and submits an attempt, reads a result and reads an
    authenticated image.
  - The task flow reads an existing submission, downloads its file, submits a delivery and downloads
    a lesson attachment.
  - The news and activities lists read their pages, and the portal-news detail sheet reads a story.
- **Simple independent shared-transport operation.** A single authenticated read or a lifecycle
  navigation, rather than a multi-step logical workflow:
  - the session-validation probe and the profile-photo read in `AppState`; both are now queued as
    single `user` operations;
  - the re-warm navigation and the initial hidden-WebView attach/warm, which are lifecycle events
    rather than logical JSF operations.
- **Non-JSF for the shared-queue audit.** A different transport, server or session, or an operation
  with no shared JSF state:
  - the visible login WebView in `classic_link_screen.dart` (a separate transport, discussed below);
  - the meu IFSC OAuth/JSON HTTP calls and the launcher background HTTP call;
  - the GitHub release updater;
  - the cookie-less `NetworkImage` photo read in `user_avatar.dart`;
  - links opened in the external browser.

#### Step 5.1: integrated logical operations

All of the following now run under the one `ClassicOperationQueue` owned by `AppState`:

**Class-detail surface**

- `class_detail_screen.dart` — `openCourseSection` uses `class-detail-open` and passes the runner to
  the Principal, Participants, Attendance and Quizzes tabs.
- `principal_tab.dart` — the lesson-plan read uses `class-principal`; the runner is passed through
  `_LessonCard` to `AttachmentChip`.
- `participants_tab.dart` — the participant read uses `class-participants`.
- `attendance_tab.dart` — the absence read uses `class-attendance`. The tab checks `outcome.skipped`
  before reading `outcome.value`, so a refused operation remains distinct from a successful result
  whose value is `null` because the class has no attendance submenu.
- `class_news_tab.dart` — the class-news list uses `class-news` and passes the runner to
  `ClassNewsDetailScreen`.
- `class_news_detail_screen.dart` — the story read uses `class-news-detail`; a skipped load resolves
  with `null` and the screen renders nothing instead of an error card.
- `tasks_tab.dart` — the task list uses `class-tasks` and passes the runner to
  `TaskDeliveryScreen`.
- `quizzes_tab.dart` — the quiz list uses `class-quizzes`; the result read uses `quiz-result`.

**Quiz flow**

- `quiz_intro_screen.dart` — the intro read uses `quiz-intro`; the result read uses `quiz-result`.
- `quiz_attempt_screen.dart` — starting an attempt uses `quiz-attempt-start`; sending it uses
  `quiz-submit`.
- `quiz_result_screen.dart` — its `load` callback now has type
  `Future<QuizResult?> Function()?`; a skipped load resolves with `null` and renders nothing.
- `quiz_content.dart` — the authenticated image read uses `quiz-image` at `foreground` priority
  through `valueOrNull`; the image cache is typed `Future<Uint8List?>`. A skipped read is evicted
  from the cache, so a disposed screen cannot leave the next screen with a permanently empty image.

**Task flow**

- `task_submission_screen.dart` — the submission read uses `task-submission`; the file read uses
  `task-file-download`.
- `task_delivery_screen.dart` — the delivery-page POST and the multipart upload are one logical
  operation under `task-submit`.
- `attachment_chip.dart` — the attachment command read uses `attachment-download`.
  `AttachmentDownloader` owns no queue and its callers establish the permit. Only the WebView read
  is inside the permit; the filesystem save happens after the permit is released. The existing
  submission path follows the same rule: it reads the bytes under the permit and saves them after
  it is released.

**Lists and details**

- `news_screen.dart` — the list read uses `news-list`; the initial load is `foreground` and
  pull-to-refresh is `user`.
- `activities_screen.dart` — the list read uses `activities-list`; the initial load is `foreground`
  and pull-to-refresh is `user`.
- `news_tile.dart` — the detail sheet read uses `news-detail`; a skipped load resolves with `null`
  and the sheet renders nothing.
- `portal_news_card.dart` — the card keeps the app-owned content controller for its list and passes
  `state.classicRunner` to `NewsTile` for the detail read.

Class-detail opens and reads, all detail reads, quiz and task actions, attachment downloads and
news-detail reads are `user` operations. The news and activities initial loads and the quiz image
are `foreground` operations.

**AppState touchpoints**

- `AppState._validateClassicSession()` runs the recovery probe as the queued `user` operation
  `classic-validate-session`. A refusal means that the session is not authenticated and returns
  `false`; it does not throw.
- `AppState._readClassicPhotoUrl()` runs as the queued `user` operation `classic-photo`. A refusal
  yields no photo (`null`) instead of throwing.
- `AppState._rewarmTransport()` starts the re-warm navigation as the queued `user` operation
  `classic-rewarm`. `markClassicLinked` starts it with `unawaited(...)`, so the link flow does not
  block on an operation that is still in flight.

#### Queue ownership and widget injection

`lib/data/sync/classic_operation_queue.dart` is unchanged by step 5.1.
`lib/data/sync/classic_operation_runner.dart` adds `ClassicOperationRunner`, a thin wrapper for
widget-facing code:

- `run<T>({label, priority = user, isStale, body})` returns a `ClassicOperationOutcome<T>` with
  `value` and `skipped`.
- A refused operation does not throw. `ClassicOperationRejected` (the queue is `rejecting` or
  `draining`) and `ClassicOperationUnhealthy` (the transport is fenced) both produce a skipped
  outcome with a `null` value.
- The runner checks `token.isStale` before the body. A screen disposed while its operation was
  still queued therefore issues no request at all. It checks staleness again after the body, so a
  stale result is never published.
- `valueOrNull<T>(...)` is the convenience form for surfaces that can live without the result, such
  as the quiz image.
- The runner owns no serialization. It always delegates to the queue it was built with.

`AppState` owns exactly one `ClassicOperationQueue` instance, `_classicQueue`, and exposes it as
`state.classicQueue`. It injects that same instance into `ClassicContentController` and exposes
`state.classicRunner`, a runner over the same queue. There is no second production queue, mutex or
serialization mechanism.

Widgets that perform a logical JSF operation take the runner explicitly as a required constructor
parameter (`runner`), so a surface cannot silently issue an unqueued request. Tabs that already have
the `AppState` derive it through a `runner` getter (`state.classicRunner`).

#### Intentionally outside the queue

The step 5.1 gap is closed for logical JSF operations. The exclusions are deliberate and are not
logical operations on the hidden shared session:

- **meu IFSC HTTP** — `lib/data/auth_service.dart` (OAuth), `lib/data/api_client.dart` (JSON
  endpoints) and `lib/features/launcher/today_widget_background.dart` use a different transport,
  session and server. They must not be serialized behind the JSF queue and remain independent.
- **The updater** — `lib/data/updates/github_release_client.dart` and `update_service.dart` talk to
  GitHub, not to SIGAA.
- **Profile images** — `lib/widgets/user_avatar.dart` uses a cookie-less `NetworkImage`; it does not
  use the authenticated shared session.
- **External links** — the browser actions in `attachment_chip.dart`, `quiz_content.dart` and
  `news_tile.dart` do not use the shared WebView.
- **The visible login WebView** — `lib/features/classic/classic_link_screen.dart` owns a separate
  `WebViewController`, not `AppState.classicSource`. The user must see the login page, so this is a
  separate transport by design and it holds no hidden-transport queue permit. It may still share the
  platform WebView cookie store and therefore affect cookies observed by the hidden transport; it
  is not a shared-queue logical operation.
- **The initial hidden-WebView attach/warm** — `ClassicDataController.ensureAttached()`, the
  `ClassicDataHost` lifecycle and the portal `loadRequest` are lifecycle navigation, not a logical
  JSF operation. They happen before an operation can run: the transport's own `_ensureReady()` gate
  holds requests until the portal has loaded.

#### Step 5.1 tests

`test/sync/classic_surface_queue_test.dart` adds deterministic coverage for the shared surfaces:

- a class-detail load and a grades batch never overlap;
- a quiz/task surface operation and another JSF operation never overlap (the news-detail surface
  uses the same runner contract);
- an operation opened by navigation waits for the running work on the shared queue;
- a nested acquisition runs inline instead of deadlocking;
- a disposed screen publishes no stale result and does not even issue its queued request;
- cancellation or staleness while queued prevents the request;
- no screen operation starts while the session is draining/refusing or the transport is fenced;
- the independent meu IFSC HTTP call still runs while the JSF queue is busy and poisoned;
- priority and FIFO tie order remain unchanged.

The tests use fakes with explicit gates and plain `Completer`s; there are no timing sleeps. The
existing `test/attendance_tab_test.dart`, `test/quiz_widget_test.dart` and
`test/attachment_chip_test.dart` now inject the required runner, and `test/classic_fixtures.dart`
provides a `testRunner([queue])` helper.

#### Step 5.1 residual paths and risks

The logical-operation guarantee is now complete, but it is not an absolute exclusivity claim for
every interaction with the shared JSF session. Three paths still reach that session outside a queue
permit:

1. `ClassicDataController.rewarm()` fires `controller.loadRequest(...)` with `unawaited(...)`. The
   re-warm is *started* from inside the queued `classic-rewarm` operation, so its start is ordered
   against the other logical operations, but the permit does not cover navigation completion. The
   transport's own readiness gate (`_ensureReady()` waiting on `_warmed`) makes operations that
   start afterwards wait for the new page. This is the residual risk of the re-warm path.
2. The visible login WebView in `classic_link_screen.dart` is a separate transport, but it may share
   the platform cookie store with the hidden transport and can therefore change the cookies observed
   by queued operations.
3. The initial attach/warm navigation is outside a permit. It precedes logical operations, and
   `_ensureReady()` holds later requests until the portal is ready.

Other residual risks are:

- The class-detail base `Document` carries the JSF ViewState used by all six tabs, but the tabs load
  lazily, so the base can age between the class open and a later tab read.
  `ClassicWrongCourseException`, raised by `_post(validateCourseSection: true, expectedCourseCode:
  ...)`, remains the defensive cross-operation check. It is not a substitute for serialization.
- A `ClassicContentController` built directly in a test must receive the **same** queue instance as
  `AppState`. Otherwise its content operations and the grade operations are not mutually exclusive.
  The same applies to a controller supplied through `classicContentOverride`.
- The fence waits are bounded: the logical drain and transport-idle timeouts are 10 s each
  (`_fenceDrainTimeout`, `_fenceIdleTimeout`), and the relink exclusive wait is 30 s
  (`_relinkExclusiveTimeout`).

---

## 7. Prefetching and startup

### 7.1 Startup burst, centrally coordinated

Hydration alone does not remove the burst: `IndexedStack` still builds all five destinations on the
first frame, so every card calls `ensure*` immediately. Two changes, both required:

1. **Hydration before the first data frame.** `AppState.bootstrap()` awaits preference read + cache
   hydration (tens of milliseconds) before `status` becomes `ready`. The existing
   `SessionRestoreScreen` covers that window; no screen change is needed.
2. **A `startupWindow` in the coordinator.** While it is open, `ensure*` performs a cache read only
   and *registers demand*; it never starts network work. The window closes after hydration plus the
   first frame, at which point the coordinator builds one ordered plan from demand
   (`profile → enrollments → schedule → courses → grades → attendance`), collapses duplicates, and
   runs it sequentially through `ClassicOperationQueue`. Attendance is last because it costs 1 + N
   requests.

Demand registration also means a resource the user never visits is not fetched at startup.

### 7.2 Ongoing prefetch

- **Navigation-aware:** a `HomeShell` tab change calls `PrefetchPolicy.tabSelected(index)` and
  prefetches that destination's Tier 1 resource when stale. Opening a course detail prefetches only
  `lessons` for that `courseSectionId`.
- **Idle:** after `ready`, 2 s of idle, and `AppLifecycleState.resumed`, one low-priority warmup.
- **Budget:** at most six classic logical operations per ten minutes outside user actions. No
  prefetch while `status != ready`, while recovering, or while a user operation is queued; prefetch
  always yields.
- **Foreground only.** Nothing is scheduled beyond the lifetime of the process.

---

## 8. Change detection and notices

`ChangeDetector` compares a **canonical projection** (identity-sorted, stripped, persisted fields
only) through SHA-256 against the stored digest.

Meaningful: a new grade for a `courseSectionId`; a changed `officialAverage` or `finalResult`; a new
absence; a new task or quiz; a graded task; a room/time change on the same weekday and order; a
class added or removed. Not meaningful: order changes, `dateText` reformatting, whitespace, renamed
descriptions.

Suppression: no notice on first hydration, none when the digest is unchanged, none during a
post-recovery reload, and coalescing per resource within 60 s.

`NotificationService` is in-app only: a `SyncNotice` list rendered as a small "updated" affordance
on Overview, using the existing SnackBar pattern. New localization keys go into both ARB files; the
"no new strings" rule in `recovery-contract.md` applies only to that workstream.

---

## 9. Status, diagnostics, and developer tooling

- One compact banner driven by `SyncState`: it shows `offline`, `unverified`, or repeated
  `incomplete` only — never a permanent "synced" badge. A refresh in progress is shown by the
  existing per-screen indicators, not by re-labeling the data.
- Logging: `cacheLog(event, {resource, scopeTag, bytes, ms, outcome})`.
- `CacheDiagnostics`: a 200-entry ring buffer of metadata for the debug screen.
- `CacheInspectorScreen` behind `kDebugMode`, reachable from the Profile card, showing **metadata
  only**: resource, scope tag, state triple, age, size, digest prefix. It has `evict` and
  `force revalidate`. **No JSON preview and no model-content preview of any kind.** Diagnostics can
  be exported as metadata only.

---

## 10. Privacy and identifier handling

### 10.1 Logging rules

- Never log credentials, cookies, ViewState, tokens, grades, names, e-mails, or matriculas.
- Never log a raw `courseSectionId`, `studentId`, or course name. Identifiers appear only as
  `scopeTag = sha256(value)[0..8]`, stable within one install and meaningless elsewhere.
- Paths go through the existing `redactLogPath`. New cache paths must be built from hashed account
  keys so a log line can never reveal a matrícula.
- Every log line is assertion-gated exactly like `logging.dart`.

### 10.2 At-rest expectations

Cache is app-private/user-private, unencrypted, excluded from platform backup where a first-class
switch exists (§3.2), and purged on logout. `PRIVACY.md` must be updated in the same change that
introduces the cache.

---

## 11. Testing

Harnesses: `FakeCacheStore` (in-memory, `failNextWrite`, `corrupt(key)`), `FakeClock`, the existing
`FakeClassicSource`, `pumpLocalized`, and `AppState(classicSourceOverride:)`. New tests go in the
existing empty `test/cache/` and `test/failures/`.

1. `CacheStore` contract: temp write, `.bak` promotion, stray `.tmp` cleanup, damaged file.
2. Envelope round-trip per model family; numeric fidelity property test (§5.3) including `0.333`,
   `6.75`, `-0.0`.
3. **Form-safety test:** after a full fixture-backed sync, walk every written payload and assert no
   map has a `javax.faces.ViewState` key and no `{action, fields}` shape exists.
4. **No false positives:** a `CourseNews` body containing the literal strings `jsfcljs` and
   `user.login` is stored and read back unchanged.
5. TTL → `stale`; max trusted age → `unverified`; **neither deletes the file**; retention deletion
   only on purge/evict/schema/quota.
6. `SyncState` axes: a resource reports `stale` + `syncing` simultaneously; `lastSuccessAt` survives
   a failed refresh.
7. Account binding: login A → write → logout → login B → nothing of A visible; a late write from A's
   epoch is rejected; a `studentId` mismatch triggers purge + rebind.
8. Atomic record: corrupt `account_state_v1` → treated as signed out, no cache read.
9. Partial failure: 3 of 8 subjects fail → 5 files written, 3 previous files untouched.
10. Completeness: scaffold-present-empty writes (and clears); scaffold-missing-empty preserves and
    after 3 occurrences surfaces an error.
11. Deduplication: three concurrent `ensure(grades)` → exactly one fetch.
12. `ClassicOperationQueue`: no two logical operations overlap; **logout while an operation is
    mid-flight leaves no request running** (`transportIdle` awaited); relink cannot start during an
    operation.
13. Startup: with a warm cache, the first frame renders data and the coordinator issues exactly the
    planned request set — no `IndexedStack`-driven burst.
14. Widget: cold start with a seeded cache renders courses and grades before any network completes.
15. Platform path resolution: Windows root is `%LOCALAPPDATA%`, never Roaming (unit test on the
    location policy, injected environment map).
16. Regression: all 47 existing test files pass, with the two error-state expectations updated for
    the no-wipe behavior.

---

## 12. Sequencing

| Step | Deliverable | Gate |
|---|---|---|
| 1 | `CacheStore`, envelope, `.bak` protocol, `FakeCacheStore` | contract tests green; no app change |
| 2 | Codecs, form-safety gate, numeric-fidelity tests | fidelity + form-safety green |
| 3 | Platform location policy + backup exclusions (`allowBackup`, iOS/macOS flag, Windows local) | location tests green |
| 4 | Canonical `account_state_v1` binding, migration, purge on logout | cross-account and corrupt-record tests green |
| 5 | `ClassicOperationQueue` + transport fence (`transportIdle`) | interleave and logout-drain tests green; happy path unchanged |
| 6 | Tier 1 cache-first hydration + `bootstrap()` before first frame | cold start renders offline |
| 7 | Coordinator `startupWindow` and ordered startup plan | no `IndexedStack` burst in the logs |
| 8 | Grades and attendance caches with completeness validation | partial-failure + completeness tests green |
| 9 | Stale-while-revalidate, `SyncState` axes, status banner | airplane-mode pass |
| 10 | Prefetch policy and budget | budget respected in logs |
| 11 | `ChangeDetector` + `SyncNotice` | notice tests green |
| 12 | Debug inspector (metadata only) + diagnostics | debug-only; no release impact |
| 13 | Tier 2, read-only, still deferred | must not block steps 1-12 |

Steps 1-5 ship without user-visible change and carry the risk. Steps 6-9 deliver the offline
experience.

---

## 13. Risks

1. **Same-`courseCode` contamination cannot be fixed client-side.** Caching amplifies the blast
   radius: a contaminated grade could persist. Mitigation: enforce the queue and fence (steps 5)
   before grade persistence (step 8), and log an `interleaved_run` flag when a subject load overlaps
   another logical operation.
2. **Logout fencing has a bounded wait.** If the WebView never settles, logout takes the
   poisoned-transport path (detach + cookie clear + `unhealthy`). That path must be exercised in
   tests, not discovered in the field.
3. **`_begin()` no longer nulls data on error** — deliberate change with widget-test updates.
4. **Windows Roaming AppData** is a real exposure on managed devices; the `%LOCALAPPDATA%` override
   must not be dropped during implementation.
5. **iOS/macOS backup exclusion requires a small native addition.** If it is cut, the plan must fall
   back to documenting the exposure, not silently accepting it.
6. **Clock injection** (`DateTime.now()` in TTLs, schedule "today", snapshots) should be scoped to
   the cache layer first, not refactored repo-wide.
7. **Storage growth** is modest (estimate ~600 KB per account, excluding attachments). Downloaded
   attachments stay outside cache control and survive logout — a pre-existing exposure to document.

---

## 14. Decisions closed

Both platform decisions were resolved on 2026-12-12:

1. **Windows:** the cache root is `%LOCALAPPDATA%\SPIGAA\cache`. The
   `getApplicationSupportDirectory()` default (Roaming) is deliberately not used for cache data.
2. **iOS/macOS:** the cache directory is excluded from backup with `NSURLIsExcludedFromBackupKey`
   through a small `MethodChannel`. This lands with step 3; if it slips, backup exposure must be
   documented in `PRIVACY.md` rather than silently accepted.

Tier 2 is confirmed deferred. No Android background execution, no new browser runtime, and no
change to the existing scraping transport in this phase.

Implementation status (2026-12-12):

- **Step 1 — complete and verified.** `lib/data/cache/cache_key.dart` (runtime-validated keys,
  path-traversal guard), `cache_record.dart` (strict envelope, schema constant, `ageFrom` on
  `validatedAt`), `cache_store.dart` (per-target serialisation, `.bak` two-phase replace, tolerant
  reads, maintenance fencing for purge/sweep, Windows-safe key listing), plus
  `test/cache/fake_cache_store.dart` and 43 contract tests. `flutter analyze` clean; full suite
  532/532 passing.
- **Step 2 — complete and verified.** `cache_codec.dart` (lossless `num` strings, canonical JSON,
  SHA-256 digest), `cache_form_guard.dart` (structural-only form detection), and codecs for all
  Tier 1 resources (`profile`, `enrollments`, `schedule`, `courses`, `portal_news`, `activities`,
  `academic_summary`, `attendance`, `grades`). 32 codec tests. `flutter analyze` clean; suite
  564/564 passing.
- **Step 3 — complete and verified.** `cache_location.dart` (`%LOCALAPPDATA%\SPIGAA\cache` on
  Windows, `<support>/cache` elsewhere, `chmod 700` on Linux, iOS backup hook),
  `cache_backup_exclusion.dart`, Android `allowBackup="false"` plus extraction/backup rules, and
  the iOS `NSURLIsExcludedFromBackupKey` channel. The repository has no `macos/` platform folder,
  so that platform is out of scope. 14 platform tests.
- **Step 4 — complete and verified.** `account_store.dart` (canonical username-derived key,
  install-scoped salt, one atomic `account_state_v1` record) wired into `AppState`: bind on login,
  migrate from the legacy `session_json` after the first load, verify the `studentId` witness,
  purge the previous account on a switch, and purge-then-unbind on logout. 23 new tests.
  `flutter analyze` clean; suite 601/601 passing.
- **Step 5 — complete and verified.** `lib/data/sync/classic_operation_queue.dart` (one logical
  operation at a time, `user > foreground > prefetch` with FIFO ties, inline nested acquisitions,
  `runDetached` for work that must wait, cooperative cancellation, `idle/running/draining/
  rejecting/fenced` states), `classic_transport_fence.dart` (drain → transport idle → poisoned
  path), `ClassicDataController.transportIdle(timeout)` (read-only accessor over the existing
  `_requestsBusy` chain), and the `AppState` integration: the queue is owned by `AppState` and
  injected into `ClassicContentController`; `_runGradesLoad` and `retryGradeSubject` are queued;
  the relink runs exclusively; the logout rejects new work, waits for the drain and the transport,
  poisons the transport on timeout, and only then purges the cache and the binding.
  Two Step 4 corrections are included: the install salt is now validated and never silently
  replaced while cached data exists (`CacheStore.hasAnyData()`), and the cache is reachable only
  through `AppState.accountKey`, which stays null until the canonical binding succeeds.
  27 new queue/fence tests plus 10 new salt/binding tests. `flutter analyze` clean; suite
  **638/638 passing**.

**Pending release validation**

- **Android build.** The step 3 manifest change (`allowBackup="false"`, `dataExtractionRules`,
  `fullBackupContent`) is valid XML and attribute-compatible, but Gradle could not resolve the
  Flutter engine artifacts offline. A real Android build must verify it before release; the
  offline build was not retried.
- **macOS backup exclusion.** Deferred: the repository has no `macos/` platform folder. The
  `NSURLIsExcludedFromBackupKey` work must be repeated (or the channel reused) when a macOS target
  is added.
