---
description: PureRead (净读) workspace engineering standards, 7-layer hexagonal architecture rules, native constraints, and mandatory CI verification gates.
---

# PureRead Engineering Rules & Standards

## 1. Tech Stack & Dependency Discipline
- **Stack**: Flutter `3.47.7` (`stable`), Dart `^3.13.5`, `flutter_riverpod`, `go_router`, `drift` + `sqlite3` (Dart Native Assets), `dio` + `cookie_jar`, `qjs` (QuickJS-NG).
- **Zero Native Plugin Policy**: Core desktop/mobile system controls, TTS, and self-updating use repo-owned `MethodChannel`/`EventChannel` handlers under `windows/runner/` and `android/app/src/main/kotlin/com/pureread/pureread/`—do NOT add third-party native plugins for these features.
- **No Unnecessary Dependencies**: Do NOT add packages to `pubspec.yaml` unless explicitly requested; any new dependency must be MIT-compatible and must not reintroduce `sqlite3_flutter_libs` (redundant EOL stub).

## 2. Compliance & Security Redlines
1. **MIT License Compliance**: NEVER commit copyrighted novel text, pirate source lists/collections, or non-MIT-compatible third-party assets. Tests must use offline synthetic/public-domain fixtures.
2. **Secrets & Keys**: NEVER commit `android/key.properties`, `*.jks`, `*.keystore`, tokens, or credentials.
3. **Zero Telemetry**: NEVER add analytics, tracking SDKs, or unrequested startup/background network calls (update checks default to opt-in / user-triggered).
4. **Hardened Boundaries**: Preserve SSRF private-host blocking (`SourceHttpClient` `blockPrivateHosts: true`), bounded ZIP/GZIP extraction guards, QuickJS runtime limits/interruption, and regex ReDoS sandboxing.

## 3. Strict 7-Layer Acyclic Architecture (`lib/`)
Dependency flow is a strict DAG enforced by `test/architecture/architecture_fitness_test.dart`:

| Layer | Allowed Internal Layers | Hard Prohibitions |
| :--- | :--- | :--- |
| `lib/shared/` | `shared` only | `dart:*` only (excl. `dart:ui`), **ZERO** `package:*` imports |
| `lib/domain/` | `shared`, `domain` | **ZERO** `package:*`, **ZERO** `dart:io` or `dart:ui` |
| `lib/engine/` | `shared`, `domain`, `engine` | `source_engine/`: **ZERO** `package:flutter/*` or `dart:ui`; `reader_engine/`: only `foundation.dart` & `painting.dart` |
| `lib/application/` | `shared`, `domain`, `application` | **ZERO** `infrastructure`, `engine`, `presentation`, `app`; **ZERO** `drift`, `dio`, `cookie_jar`, `qjs`, `flutter/{material,widgets,cupertino,services}.dart` |
| `lib/infrastructure/` | `shared`, `domain`, `infrastructure` | **ZERO** `engine`, `application`, `presentation`, `app`; **ZERO** `flutter/{material,widgets,cupertino}.dart` |
| `lib/presentation/` | `shared`, `domain`, `application`, `presentation` | **ZERO** `app`, `engine`, `infrastructure`, `drift`, `dio`, `cookie_jar`, `qjs` |
| `lib/app/` + `lib/main.dart` | All 7 layers (Composition Root) | **ZERO** `package:drift/*` imports (use `Repository` / `BookRepositoryExtension` methods) |

### Standard 4-Step Wiring for Any New Capability
1. **Contract (`lib/domain/` & `lib/shared/`)**: Put pure models in `domain/entities/` or `domain/value_objects/`, abstract I/O or host ports in `domain/ports/` (exported via `domain/domain.dart`), defaults in `domain/defaults/`, and reusable zero-dependency algorithms in `lib/shared/`.
2. **Implementation (`lib/infrastructure/` or `lib/engine/`)**: Implement the domain port/service concrete driver without importing `application/`, `presentation/`, or `app/`.
3. **Application Slot (`lib/application/di/`)**: Declare Riverpod port `Provider`s with pure in-memory or no-op test stubs (`Noop*` / `_InMemory*`). Do NOT instantiate `MethodChannel*`, `Dio`, `Drift`, or `Qjs` here.
4. **Composition Root (`lib/app/di/`)**: Own long-lived resource lifecycle inside `PureReadRuntime` (`lib/app/di/runtime_container.dart`, disposed idempotently in reverse dependency order) and wire concrete overrides once in `lib/app/di/*_overrides.dart` without duplicating `ref.onDispose(...)`.

## 4. Modularity, Cycles & File-Size Ratchet
- **Zero Cyclic Imports**: Tarjan SCC check (`test/architecture/architecture_fitness_test.dart`) must stay at **0** strongly connected components > 1 across all `lib/**/*.dart`. Sub-modules/coordinators must NEVER import their parent facade back.
- **650-Line Ceiling**: Every new non-generated Dart file under `lib/` MUST stay `<= 650` lines (prefer `<= 450` lines).
- **Boy-Scout Ratchet**: 23 legacy files `> 650` lines are capped at exact ceilings in `_legacyMaxLines` inside `test/architecture/architecture_fitness_test.dart`. Whenever you touch one, prefer extracting cohesive collaborators and lowering/removing its ceiling—NEVER raise it.

## 5. Cross-Platform Native Bridges & Windows/Android Rules
- **Single Channel Truth**: All 5 native channels (`com.pureread.app/platform`, `com.pureread.app/platform/volume_keys`, `com.pureread.app/tts`, `com.pureread.app/tts/events`, `com.pureread.app/update`) and their method/event constants MUST live in `lib/infrastructure/platform/channel_contracts.dart`.
- **Three-Way Sync**: Whenever a channel method or event is added/renamed, update `channel_contracts.dart`, Windows C++ (`windows/runner/`), and Android Kotlin (`android/app/src/main/kotlin/com/pureread/pureread/`), or explicitly list justified host-only methods in `test/architecture/native_channel_contract_test.dart`.
- **Windows C++ ASCII Rule**: Every `.h` and `.cpp` under `windows/runner/` MUST contain **pure 7-bit ASCII bytes (`< 0x80`)** because MSVC builds under CP936 with `/W4 /WX` (C4819). NEVER put Chinese comments/punctuation in C++ files.

## 6. Database, Source Engine, CI & Shell Discipline
- **SQLite Schema**: Preserve `schemaVersion = 1` compatibility unless an explicit migration is planned. Any upgrade MUST hook into `DatabaseBackupGuard` (`wal_checkpoint(TRUNCATE)` + snapshot before SQL) and add real migration tests.
- **Legado Rules**: Before fixing a source rule bug, write an offline synthetic test fixture under `test/engine/source_engine/` reproducing the case; never rely on live piracy sites in tests.
- **GitHub Actions YAML**: NEVER reference `secrets.*` inside any `if:` expression in `.github/workflows/*.yml` (pass via `env:` and check inside shell).
- **Windows Shell**: Command environment uses Windows PowerShell 5.1—chain commands with `;` and check `$LASTEXITCODE`, NEVER use `&&` or `||`.

## 7. Mandatory Verification Gate Before Commit / PR
Run in order and confirm exit code `0` after the final edit:
1. `flutter test --no-pub test/architecture/ --reporter expanded`
2. `flutter analyze --no-pub --fatal-infos --fatal-warnings`
3. `flutter test --no-pub --reporter compact`
4. When touching native C++/Kotlin, `pubspec.*`, or build scripts:
   `flutter build windows --debug` and `flutter build apk --debug`
