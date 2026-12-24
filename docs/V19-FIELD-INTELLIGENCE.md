# Squatcher v19 — "Field Intelligence"

Release notes, architecture, data migration, test results and remaining work.
Firmware reference: SquatchWatch-CYD 1.56.0 (signature tables unchanged).
Distribution: free Apple ID + Sideloadly, unsigned IPA built by GitHub Actions.

## 1. What changed in v19

| Area | Change |
| --- | --- |
| Observation model | `Core/ObservationCore.swift`: typed observation records (Bluetooth, Wi-Fi host, siren, location, system), separate raw reading and classification, data-quality notes, test/production origin, deterministic advert fingerprints. |
| Classification | Confidence levels (exact, strong, partial, weak, unknown) from the firmware grade, a heuristic 0–96 match score (never a probability), and the observed advert fields that took part in the match. Legacy CSV rows import as "partial" with the reason shown. |
| Correlation | `CorrelationEngine`: same app device address → likely; same advert shape under a new address → possible; different type/manufacturer/service set → unrelated; too little shared data → insufficient. Positions use GPS accuracy; sightings over 2 km apart lose the "possible" label. Every result lists its reasons. |
| Profiles | `ProfileBuilder` and the store's `profiles` table group real field records with an app device address. Test rows and records without a stable address are kept out. |
| History store | `ObservationStore.swift`: local SQLite (WAL) at `Library/Application Support/SquachWatch/intelligence.sqlite`, schema v1 with `PRAGMA user_version` migrations, batched transactional writes on a utility queue, one-time import of existing detection and siren CSV logs (CSV files are never edited or deleted). |
| Siren subsystem | Classification moved to `Core/SirenAnalyzer.swift`: same Wail/Yelp/Hi-lo rules, plus sensitivity (Low/Normal/High), confidence, quality and a measurement summary. Tested with synthetic frames; Tester and CI run the same code. |
| Watch | Field status dashboard: Bluetooth, Location, Wi-Fi, Logging & alerts, Battery & storage, Free Apple ID build (live state and counts, not green when unavailable). Compact/expanded toggle. |
| Signals | Sort menu (signal, advert count, last heard, newest, name). Device card adds a classification panel (level badge, score, observed fields, signature catalog entry and its limits) and a stored-history panel (sessions, adverts, first stored, best signal, possibly related addresses). |
| Radar | Siren confidence/quality/measurement line, recent-siren-events list from today's siren log, sensitivity picker, "App & history" row in the pre-drive check. |
| Log | Detection search (type, vendor, name, address, raw row). Report becomes a reporting center with six kinds (Daily, Bluetooth, Wi-Fi, Siren, Area, Weekly), text or JSON output, and files saved in `SquachWatch-Logs/Reports`. |
| Alerts | Bounded local alert history (newest 40, JSON in Application Support) with acknowledge/clear in Diagnostics; storage-low warning below 600 MB (at most every 6 hours). |
| Diagnostics | The Tester sheet now runs deterministic self-tests (siren, correlation, classification, profiles, summary, report), shows permissions/hardware, build and store details, alert history, and marks demo triggers as test data (30 s window). Test rows can be removed from the history store without touching CSV logs. |
| Design | Flat charcoal cards (12 pt corners, 1 pt edge), quieter background with no coloured glows, `StatusRow`, `LevelBadge`, spacing and type tokens. |
| Build | Version 19.0 (build 190). CI runs the Core logic tests with `swiftc`, then builds the IPA, and always uploads `build.log`. |

## 2. Architecture and dependency map

```
SquachWatchApp
  └─ ContentView (tabs, full screen, banner, Diagnostics sheet)
       └─ AppModel (owns and wires every long-lived object)
            ├─ EngineController ── C++ firmware engine (SquatchWatch-CYD 1.56.0)
            ├─ BleManager ── CoreBluetooth → EngineController, AreaSightingsStore, AlertCenter, AppModel capture
            ├─ LocationManager ── CoreLocation → EngineController, BleManager fix, SirenDetector fix, FieldMonitor
            ├─ LocalNetworkManager / WifiLanScanner (joined network) → EngineController.noteWifiScan, ObservationStore, FieldMonitor
            ├─ SirenDetector (AVAudioEngine + Accelerate FFT) → SirenAnalyzer (Core)
            │     ├─ onDetected → AlertCenter
            │     └─ onEnded → SirenLogStore (CSV) + ObservationStore
            ├─ FieldMonitor → AlertCenter (battery guard, tracked-lost, known spot, storage)
            ├─ AlertCenter → AVSpeechSynthesizer, haptics, banner, alert-history.json
            └─ ObservationStore (SQLite) ← 2 s capture timer, Wi-Fi sweeps, siren end, tester markers
```

Layers:

- **Presentation** (`WatchTab`, `LogTab`, `RadarTab`, `LookTab`, `SignalsTab`, `TesterTab`, `DriveReport`/`ReportCenter` view, `DeviceDetail`, `Theme`).
- **Application services** (`AppModel`, `FieldMonitor`, `AlertCenter`, `ReportCenter`, `ObservationStore` capture and queries).
- **Detection domain** (`Core/ObservationCore.swift`, `Core/SirenAnalyzer.swift`, `Core/SignatureCatalog.swift`, `Core/AnalysisCore.swift`, `Core/ReportCore.swift`; the firmware tables in `src/signatures.cpp` remain the matcher).
- **Data layer** (`ObservationStore` SQLite + profiles; existing CSV writers in the firmware engine and `SirenLogStore`; `AreaSightingsStore` JSON; alert history JSON).
- **Hardware** (CoreBluetooth, CoreLocation, AVFoundation, Network, UIKit battery/storage).
- **Diagnostics** (Diagnostics sheet self-tests, `Tests/CoreTests/main.swift`, `ios-unsigned.yml`).

### Core files (Foundation only, no UIKit/SwiftUI)

`sim/ios/App/Core/` compiles into both the app and the CI test binary:

- `ObservationCore.swift` — `AppInfo`, enums, `Classification`, `ClassificationScorer`, `QualityAssessor`, `ObservationRecord`, `TesterMarker`, `Fingerprint`, `CorrelationEngine`, `ProfileBuilder`.
- `SirenAnalyzer.swift` — sensitivity, frames, decision, analyzer, `SirenSelfTest` fixtures.
- `AnalysisCore.swift` — `PeriodWindow`, `AnalysisStats`, `AnalysisEngine.compare`, `SummaryEngine`.
- `ReportCore.swift` — `ReportKind`, `ReportDocument` text/JSON renderer and standard limitations.
- `SignatureCatalog.swift` — plain-language meaning and limits of each firmware BLE type code.

## 3. Data model and storage

### SQLite schema v1 (`intelligence.sqlite`)

- `observations`: `id` (text PK), `kind`, `source`, `origin`, `first_ts`, `last_ts`, `count`, `best_rssi`, `last_rssi`, `lat`, `lon`, `acc`, `device_key`, `session_key`, `name`, `category`, `sig_type`, `sig_title`, `sig_vendor`, `sig_grade`, `conf_level`, `match_score`, `match_factors`, `quality`, `quality_notes`, `status`, `fingerprint`, `raw_ref`, `note`, `metric`.
- Indexes: `last_ts`, `(kind, last_ts)`, `device_key`, `fingerprint`, `sig_type`.
- `profiles`: `id`, `profile_key`, `label`, `sig_type`, `first_ts`, `last_ts`, `observations`, `adverts`, `sessions`, `best_rssi`, `conf_level`, `updated_ts`; index on `last_ts`.
- `meta(k, v)`: migration and backfill markers (`backfill_v1`, `backfill_rows`).

### Writes

- BLE: one row per app device address per scan session (`ble:<device>:<session>`). The live devices are captured every 2 s; advert counts are summed per session; signal, position, name, category, classification and quality update in place with `ON CONFLICT` merge rules. Rows written within 30 s of a Diagnostics demo trigger get `origin = 'test'`.
- Wi-Fi: one row per host per day (`wifi:<ip>:<day>`), updated on each sweep.
- Siren: one row per event (`siren:<uuid>`), with `metric` = duration in seconds.
- Batched in `BEGIN IMMEDIATE … COMMIT` every 2 s on one serial utility queue; a failed batch is requeued.

### Profiles

Rebuilt after each successful batch: production BLE rows with a non-empty `device_key` grouped by address. Label, type, best RSSI, session count and best confidence level are derived from the stored rows.

### Migration and legacy import

- `PRAGMA user_version` controls migrations; v1 creates the schema. Future versions add one block each in `openAndMigrate()` and raise `AppInfo.dbSchema`.
- On first launch with v1, existing `squachwatch-*.log` rows become `legacy:ble:<file>:<line>` observations (classification level "partial", factor "Firmware detection log row (confidence grade not stored)", fingerprint from type and name, grade recorded as `GRADE NOT RECORDED`) and existing `siren-*.log` rows become `legacy:siren:<file>:<line>` observations. The import is idempotent (same ids) and sets `meta.backfill_v1 = done`.
- CSV logs in `Documents/SquachWatch-Logs` are never modified or deleted by the store. User-visible location exports/retention controls remain unchanged.

### Privacy and retention

- The history database lives in Application Support, not in the user-visible Documents folder.
- Location values stored with observations: latest fix per BLE row (up to 2 s after the advert), siren event fix, none for Wi-Fi. Removing the app removes all of it.
- Test rows are separated by `origin`; Diagnostics can delete them from the store without touching CSV logs.

## 4. Detection and classification rules

- The firmware tables (`src/signatures.cpp`, iOS device pages) still decide matches; v19 does not duplicate or alter them.
- `ClassificationScorer` maps the firmware grade: HIGH → strong (base 80), MED → partial (55), LOW → weak (35); every observed field adds 3 up to +12, capped at 96. Missing grade → unknown (0), not a match. Scores are labelled "match score" and never shown as probabilities.
- Factors come only from fields present in the advert (manufacturer ID/name, service UUIDs, service data, local name, advert shape, manufacturer data length) or the pack's own UI (Wi-Fi rule, CSV row). Empty values add nothing.
- `Symbol` levels: severity is not inferred from quality; low quality only flags evidence limits (no fix, weak signal, single advert, rough fix).
- Correlation thresholds: likely = same app device address; possible = ≥ 0.65 evidence (type 0.25, manufacturer 0.15, service set 0.25 / overlap 0.10, name 0.25 / stem 0.15, position within GPS accuracy 0.15), with −0.35 when sightings are more than 2 km apart; conflicting type/manufacturer/service set = unrelated; anything else = insufficient.

## 5. Siren analyzer

- Input: frames from the existing 400–2400 Hz FFT peak tracker (time, dominant Hz, peak/mean tonal ratio, RMS dBFS).
- Window: 3 s, min 24 clean frames (Low 28, High 20); tonal ratio must exceed 6.5 at normal loudness or 9.0 below −46 dBFS (High 5.5/7.5, Low 8.0/11.0); level floor −58 dBFS (High −61, Low −56).
- Patterns: Hi-lo when ≥ 80% of frames sit near the min or max tone with at least one reversal; Yelp when ≥ 3 reversals and ≥ 300 Hz swing; Wail otherwise (≥ 90 Hz swing and ≥ 1 reversal for the relaxed branch).
- Confidence = 0.40·tonal margin + 0.25·duration + 0.20·swing or dwell + 0.15·frame count (+0.05 for Yelp with ≥ 4 reversals); quality Strong ≥ 0.72, Moderate ≥ 0.5, else Weak. Heuristic, not a probability.
- Event grouping (0.7 s to fire, 0.8 s quiet to end) and the CSV columns are unchanged from v18.

## 6. Reporting center

- Kinds: Daily (history summary + scans today + the v18 drive report), Bluetooth, Wi-Fi, Siren, Area, Weekly (last 7 days).
- Every document has a heading, UTC generation time, app/firmware versions, sections, the standard limitations block, and `END OF REPORT`.
- Output: text and pretty-printed JSON; files `report-<kind>-<timestamp>.txt|json` in `Documents/SquachWatch-Logs/Reports`, shared with `ShareLink`. CSV log formats are unchanged.

## 7. Tests and checks

- **CI Core tests** (`sim/ios/Tests/CoreTests/main.swift`): compiled with `xcrun swiftc -O` against `App/Core/*.swift` on the macOS runner before the IPA build. Covers classification levels/scores/factors, quality notes, fingerprint stability, correlation outcomes and reasons, distance math, profile grouping/exclusions, period windows, comparison lines, summary wording (including singular/plural and empty cases), report text/JSON rendering, signature catalog completeness, and the siren analyzer with synthetic Wail/Yelp/Hi-lo/noise/steady/brief/quiet fixtures plus sensitivity and reset behavior.
- **Diagnostics self-tests** (on the iPhone, Diagnostics sheet): runs the same siren fixtures plus correlation, classification, profile, summary and report checks; no logs are written.
- **Live checks on the iPhone** are listed in the v19 section of `README-iPhone.md` (watch, status dashboard, history store counts/backfill, Signals detail, reporting center, diagnostics, Radar sensitivity).
- Not covered by automated tests (need a physical iPhone or real signals): CoreBluetooth scanning, CoreLocation fixes, AVFoundation microphone capture, FFT timing, speech/haptics, Sideloadly install, background transitions, real siren audio.
- The existing C++ engine host test (`make ios-test` in `sim/`) is unchanged and was not modified in v19.

## 8. Known limits and remaining work

- iOS gives apps no raw BLE packet, no direction and no hardware address. Correlation can say "possibly related" only; it never merges records automatically.
- History import from older CSV logs does not carry the original confidence grade (shown as partial with the reason).
- Wi-Fi history is per host per day; it does not model DHCP lease changes or vendor OUIs beyond what the firmware scan reports.
- Quiet periods for alerts, user-editable alert policies, session-to-session comparison UI and pagination of the history list are not implemented yet. The store already indexes the data for them.
- No map screen (no map service was added; the offline area list stays).
- Location retention controls for the history store are limited to deleting test rows and the existing scan retention; there is no per-kind purge UI yet.
- The siren analyzer remains a loudness-and-tone heuristic; real Yelp/Hi-lo audio and spoken callouts still need a live check.
- PDF export is not implemented; text and JSON are.
- Profiles are rebuilt from rows (not incrementally updated); on very large histories this cost grows linearly with the number of BLE rows and should move to incremental updates when needed.

## 9. Build, install and re-sign

- Build: push to `master`, run `.live/gh_dispatch.py` (workflow_dispatch, unsigned IPA), wait for the run, fetch the artifact with `.live/get_artifact.py <run_id>`, copy to `.live/Squatcher-v19.ipa`.
- Install (free Apple ID): keep the iPhone on the Home screen, start Sideloadly from `.live/start_v17.ps1`, update `PROC`/`HWND` in `.live/install_v18.py` from `Get-Process sideloadly | Select Id, MainWindowHandle`, run `python .live/install_v18.py`. It checks the label and Start button, waits for the hash and 100%.
- Re-sign: a free Apple ID provisioning profile expires 7 days after install. The app reads the real expiry from `embedded.mobileprovision` and shows it on Watch, Radar (Pre-drive check) and Diagnostics. Install the current IPA again with Sideloadly before that date.
- Workflow changes: `ios-unsigned.yml` now runs the Core logic tests before the build, captures `build.log`, uploads it with `if: always()`, and fails on test or build errors.

## 10. Release record

Fill in after the final build and live checks:
- Built commit: `44c0918` + fixes (see README-iPhone.md v19 record for the final hash and run).
- CI run: see README-iPhone.md.
- IPA size/md5 and install time: see README-iPhone.md.
