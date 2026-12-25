# Squatcher v19 — "Field Intelligence"

Release notes, architecture, data migration, test results and remaining work.
Firmware reference: SquatchWatch-CYD 1.56.0 (signature tables unchanged).
Distribution: free Apple ID + Sideloadly, unsigned IPA built by GitHub Actions.

## 1. What changed in v19

| Area | Change |
| --- | --- |
| Observation model | `Core/ObservationCore.swift`: typed observation records (Bluetooth, Wi-Fi host, siren, location, system), separate raw reading and classification, data-quality notes, test/production origin, deterministic advert fingerprints. |
| Classification | Confidence levels (strong, partial, weak, unknown) from the firmware grade, a heuristic 0–96 match score (never a probability), and the observed advert fields that took part in the match. Legacy CSV rows import as "partial" with the reason shown. |
| Correlation | `CorrelationEngine`: same app device address → likely; same advert shape under a new address → possible; different type/manufacturer/service set → unrelated; too little shared data → insufficient. Positions use GPS accuracy; sightings over 2 km apart lose the "possible" label. Every result lists its reasons. The four outcomes and their reasons are covered by the Core tests and the Diagnostics self-test. The device card shows the link to other private addresses from stored rows ("Possibly related" count with the advert-shape explanation); there is no separate correlation screen or manual separation control yet. |
| Profiles | `ProfileBuilder` groups real field records (BLE and Wi-Fi hosts) with an app device address; the store's `profiles` table is rebuilt from `ProfileBuilder` output, so one implementation serves the app and the tests. Test rows and records without a stable address are kept out of profiles and field counts. |
| History store | `ObservationStore.swift`: local SQLite (WAL) at `Library/Application Support/SquachWatch/intelligence.sqlite`, schema v1 with `PRAGMA user_version` migrations, batched transactional writes on a utility queue every 2 s, statistics refreshed after a batch that changed data, profiles rebuilt after import, after test-row removal, on a 1-minute heartbeat and at most every 20 s during capture (section 13), one-time import of existing detection and siren CSV logs (CSV files are never edited or deleted). |
| Siren subsystem | Classification moved to `Core/SirenAnalyzer.swift`: same Wail/Yelp/Hi-lo rules, plus sensitivity (Low/Normal/High), confidence, quality and a measurement summary. Tested with synthetic frames; Tester and CI run the same code. |
| Watch | Field status dashboard: Bluetooth, Location, Wi-Fi, Logging & alerts, Battery & storage, Free Apple ID build (live state and counts, not green when unavailable). Compact/expanded toggle. |
| Signals | Sort menu (signal, advert count, last heard, newest, name). Device card adds a classification panel (level badge, score, observed fields, signature catalog entry and its limits) and a stored-history panel (sessions, adverts, first stored, best signal, possibly related addresses). |
| Radar | Siren confidence/quality/measurement line, recent-siren-events list from today's siren log, sensitivity picker, "App & history" row in the pre-drive check. |
| Log | Detection search (type, vendor, name, address, raw row). Report becomes a reporting center with six kinds (Daily, Bluetooth, Wi-Fi, Siren, Area, Weekly), text or JSON output, and files saved in `SquachWatch-Logs/Reports`. |
| Alerts | Bounded local alert history (newest 40, JSON in Application Support) with acknowledge/clear in Diagnostics; storage-low warning below 600 MB (at most every 6 hours). A callout switch that is off (Siren callout, Known-spot reminder, Tracked-device lost alarm) stops that alert and its history row. The Spoken alerts switch only stops the voice; detection alerts still go to history (subject to the surveillance filter) and storage alerts always do. |
| Diagnostics | The Tester sheet now runs deterministic self-tests (siren, correlation, classification, profiles, summary, report), shows permissions/hardware, build and store details, alert history. A demo trigger writes one explicit test row (`test:<uuid>`, device key `tester:demo`); live Bluetooth capture is never marked as test. Test rows can be removed from the history store without touching CSV logs. |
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

- `ObservationCore.swift` — `AppInfo`, enums, `Classification`, `ClassificationScorer`, `QualityAssessor`, `ObservationRecord`, `Fingerprint`, `CorrelationEngine`, `ProfileBuilder`.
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

- BLE: one row per app device address per scan session (`ble:<device>:<session>`), always `origin = 'production'`. The live devices are captured every 2 s; advert counts are summed per session; signal, position, name, category, classification and quality update in place with `ON CONFLICT` merge rules. The only test rows are the explicit `test:<uuid>` rows written by a Diagnostics demo trigger.
- Wi-Fi: one row per host per day (`wifi:<ip>:<day>`), updated on each sweep.
- Siren: one row per event (`siren:<uuid>`), with `metric` = duration in seconds.
- Batched in `BEGIN IMMEDIATE … COMMIT` every 2 s on one serial utility queue; a failed batch is requeued and the error stays visible in Diagnostics until a later commit succeeds. Statistics refresh after any commit that changed data (and once a minute as a heartbeat for the day rollover and file size), and immediately after test-row removal or a demo trigger. The profile table is rebuilt after import, after test-row removal, on the heartbeat and at most every 20 s during capture. A BLE row is queued only when at least one new advert arrived since the previous tick, so a paused scan does not rewrite rows. A device heard again after a 45 s gap returns as a new `BleDevice` with its advert count restarted; a changed first-seen time marks that case and all of its new adverts count again. Field statistics and summaries count `origin = 'production'` rows only; `stats.observations` counts production rows and `stats.testRows` counts test rows.

### Profiles

Rebuilt in `refreshOnQueue()` from production BLE and Wi-Fi host rows with a non-empty `device_key`, using `ProfileBuilder` (the same code the Core tests cover). Label is the latest non-empty name (or signature title, or "Unnamed device"), type is the latest non-empty signature type, best RSSI is the strongest stored reading, session count counts distinct session keys and the level is the best stored confidence level.

### Migration and legacy import

- `PRAGMA user_version` controls migrations; v1 creates the schema. Future versions add one block each in `openAndMigrate()` and raise `AppInfo.dbSchema`.
- On first launch with v1, existing `squachwatch-*.log` rows become `legacy:ble:<file>:<line>` observations (classification level "partial", factor "Firmware detection log row (confidence grade not stored)", fingerprint from type and name, grade recorded as `GRADE NOT RECORDED`) and existing `siren-*.log` rows become `legacy:siren:<file>:<line>` observations. Detection CSV rows that carry the demo test address (locally administered prefix `02:5A:51`) are imported with `origin = test`; rows stored by builds before `ddfe78c` carry no marker and stay as stored. The import is idempotent (same ids) and sets `meta.backfill_v1 = done`.
- CSV logs in `Documents/SquachWatch-Logs` are never modified or deleted by the store. User-visible location exports/retention controls remain unchanged.

### Privacy and retention

- The history database lives in Application Support, not in the user-visible Documents folder.
- Location values stored with observations: latest fix per BLE row (up to 2 s after the advert), siren event fix, none for Wi-Fi. Removing the app removes all of it.
- Test rows are separated by `origin`; Diagnostics can delete them from the store without touching CSV logs.

## 4. Detection and classification rules

- The firmware tables (`src/signatures.cpp`, iOS device pages) still decide matches; v19 does not duplicate or alter them.
- `ClassificationScorer` maps the firmware grade: HIGH → strong (base 80), MED → partial (55), LOW → weak (35); every observed field adds 3 up to +12, capped at 96. Missing grade → unknown (0), not a match. No level claims an "exact" identity. Scores are labelled "match score" and never shown as probabilities.
- Factors come only from fields present in the advert (manufacturer ID/name, service UUIDs, service data, local name, advert shape, manufacturer data length) or the pack's own UI (Wi-Fi rule, CSV row). Empty values add nothing.
- `Symbol` levels: severity is not inferred from quality; low quality only flags evidence limits (no fix, weak signal, single advert, rough fix).
- Correlation thresholds: likely = same app device address; possible = ≥ 0.65 evidence (type 0.25, manufacturer 0.15, service set 0.25 / overlap 0.10, name 0.25 / stem 0.15, position within GPS accuracy 0.15), with −0.35 when sightings are more than 2 km apart; conflicting type/manufacturer/service set = unrelated; anything else = insufficient.

## 5. Siren analyzer

- Input: frames from the existing 400–2400 Hz FFT peak tracker (time, dominant Hz, peak/mean tonal ratio, RMS dBFS). While the 0.8 s hold runs after the last valid frame, the last active confidence and quality text stay on screen instead of dropping to zero.
- Window: 3 s, min 24 clean frames (Low 28, High 20); tonal ratio must exceed 6.5 at normal loudness or 9.0 below −46 dBFS (High 5.5/7.5, Low 8.0/11.0); level floor −58 dBFS (High −61, Low −56).
- Patterns: Hi-lo when ≥ 80% of frames sit near the min or max tone with at least one reversal; Yelp when ≥ 3 reversals and ≥ 300 Hz swing; Wail otherwise (≥ 90 Hz swing and ≥ 1 reversal for the relaxed branch).
- Confidence = 0.40·tonal margin + 0.25·duration + 0.20·swing or dwell + 0.15·frame count (+0.05 for Yelp with ≥ 4 reversals); quality Strong ≥ 0.72, Moderate ≥ 0.5, else Weak. Heuristic, not a probability.
- Event grouping (0.7 s to fire, 0.8 s quiet to end) and the CSV columns are unchanged from v18.

## 6. Reporting center

- Kinds: Daily (history summary + scans today + the v18 drive report), Bluetooth, Wi-Fi, Siren, Area, Weekly (last 7 days).
- Every document has a heading, UTC generation time, app/firmware versions, sections, the standard limitations block, and `END OF REPORT`.
- Output: text and pretty-printed JSON; files `report-<kind>-<timestamp>.txt|json` in `Documents/SquachWatch-Logs/Reports`, shared with `ShareLink`. CSV log formats are unchanged. The Area report shows the saved area list; other report kinds do not include area counts. Test rows are kept out of report summaries.

## 7. Tests and checks

- **CI Core tests** (`sim/ios/Tests/CoreTests/main.swift`): compiled with `xcrun swiftc -O` against `App/Core/*.swift` on the macOS runner before the IPA build. Covers classification levels/scores/factors, quality notes, fingerprint stability, correlation outcomes and reasons, distance math, profile grouping/exclusions, period windows, comparison lines, summary wording (including singular/plural and empty cases), report text/JSON rendering, signature catalog completeness, and the siren analyzer with synthetic Wail/Yelp/Hi-lo/noise/steady/brief/quiet fixtures plus sensitivity and reset behavior.
- **Diagnostics self-tests** (on the iPhone, Diagnostics sheet): runs the same siren fixtures plus correlation, classification, profile, summary and report checks; no logs are written.
- **Live checks on the iPhone** are listed in the v19 section of `README-iPhone.md` (watch, status dashboard, history store counts/backfill, Signals detail, reporting center, diagnostics, Radar sensitivity).
- Not covered by automated tests (need a physical iPhone or real signals): CoreBluetooth scanning, CoreLocation fixes, AVFoundation microphone capture, FFT timing, speech/haptics, Sideloadly install, background transitions, real siren audio.
- The existing C++ engine host test (`make ios-test` in `sim/`) is unchanged and was not modified in v19.

## 8. Known limits and remaining work

- Detection matching itself is still the firmware matcher (`src/signatures.cpp`); v19 adds a catalog, scoring wrapper and visible factors, not a new matching pipeline with per-signature required/optional fields and exclusions. `.location` and `.system` observation kinds exist in the model but nothing writes them yet (there is no open-port record kind either).
- The correlation engine is exercised in Core tests and Diagnostics; the only in-app view of it is the "Possibly related" line in the device card (count of other stored addresses with the same advert shape). There is no list of relationship outcomes with reasons and no manual "separate" control.
- Area intelligence (search, notes, rename, delete, export) and the Look tab are unchanged from v18. Alert quiet periods and per-category policies are not implemented. There is no history pagination, compact/integrity check or per-kind location retention toggle yet. No performance profiling was done on the phone.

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

## 10. Engineering review pass (after the audit)

Fixes made in the review of the overhaul (commits `0b7f285`, `69e3d8d`, `9aad2b1`, `db62704`):

- `ObservationStore.captureBle` queues a BLE row only when at least one new
  advert arrived since the last 2 s tick; a paused scan no longer rewrites the
  same rows. Per-device advert counters are kept across scan sessions, so a new
  session row counts only the adverts heard after the scan restarted. A device
  heard again after a 45 s gap returns as a new `BleDevice`; a changed
  first-seen time per device marks that case so its new adverts count again.
- Statistics and the profile table are rebuilt only when a commit changed data
  (`needsRefresh`), with a once-a-minute heartbeat, instead of every 10 s.
  (Section 13 adds: profiles are rebuilt at most every 20 s during capture.)
- Test rows are left out of store field counts (`bleGroups`, `matches`,
  `todayAdverts`, `todayGroups`, `todayMatches`) and of every summary/report
  count (`origin = 'production'`). `stats.observations` and `stats.testRows`
  still count every row so the Diagnostics sheet can show and remove them.
- The Siren callout, Known-spot reminder and Tracked-device lost alarm switches
  now gate the alert itself, so an alert that is switched off does not add a
  history row either. The Spoken alerts switch still only gates the voice.
- `DeviceDetailView` observes the history store directly (non-optional store)
  and reloads its history when the store publishes new statistics (after new
  rows are saved); the empty-history text is accurate. Signals and Log no
  longer observe the store because they only pass it on, so their lists do not
  redraw on statistics updates.
- Radar's recent siren rows are labelled CLASSIFIED TONE (heuristic), not
  CONFIRMED TONE. The Tester demo note describes the explicit test row.
- The Area report is the only report that carries area counts.

Known remaining limits found in the review (not fixed; documented):

- Store SQL is not covered by the CI Core tests (they compile only Core files
  without SQLite); it has been checked by inspection, not by an executed test.
- Summary totals attribute a BLE row's whole session advert count to the
  period that holds its last advert (a session that crosses midnight).
- Relationship outcomes (likely / possible / unrelated / insufficient) run in
  the Core tests and Diagnostics only; the device card shows the advert-shape
  clue as a count, with no manual separation control.
- Detection matching is still the firmware table matcher; the catalog and the
  score are explanations, not a new matching pipeline.
- `.location` and `.system` observation kinds exist in the model but nothing
  writes them. No map screen, quiet hours, session comparison UI, history
  pagination, per-kind location retention or PDF export.

## 11. Interface overhaul

A product-design and interaction pass rebuilt the five tabs on one shared set
of components. No detection algorithm, stored format, CSV log, report builder
or working control changed.

Shared components (`Theme.swift`): `ReadoutStrip` (with `Metric` and
`StripDivider`) is the one instrument row; `PanelLabel` is the one small caps
label inside a panel; `InstrumentSection` is one page section (section header,
panel, optional one-line note). Radar uses it for every section, and the
Watch Wi-Fi card, the Signals Wi-Fi card and the Look wardrobe use it too;
the other tabs keep the same header-panel-note stack. `Readout` labels use
the secondary text colour
so the small caps stay readable. The tab order in `ContentView` is Watch,
Radar, Signals, Log, Look (live display, instruments, observations, records,
character).

- **Watch (command interface)**: brand header, display bezel, Full Screen
  button, then one Field status card. The card starts with three readouts
  (Bluetooth, adverts, location: the accuracy when there is a fix, else
  Waiting in amber or Denied in coral) and one live radio line (groups,
  classified, last advert). The expanded rows cover only what the strip does not show:
  Wi-Fi scan, logging and alerts, battery and storage, free Apple ID signing.
  Compact keeps the strip and the radio line. The Wi-Fi card under it is
  unchanged except for a shorter note.
- **Signals (observation workstation)**: sensor rows (Bluetooth with
  Pause/Resume, location), then the Nearby Bluetooth table: tracked-device
  card, search / Flagged / sort row, category sidebar, column header
  (Device, dBm) and device rows. Area scan puts its radius and scope chips
  inside its panel. Wi-Fi and the local network share one card: Wi-Fi scan row
  with Scan button, local network row, host summary, Wi-Fi host rows and
  Bonjour devices.
- **Radar (instrumentation)**: the siren card adds a meter strip (level, tone,
  heuristic confidence, pattern) and one line that shows the quality text or
  the tone rule, always with the note that confidence is a heuristic and not
  a probability. Recent events carry a CLASSIFIED TONE badge. Flagged blip rows
  open the device card. Field controls are grouped as Siren sensitivity,
  Alerts and Power. The pre-drive check keeps its rows.
- **Log (records)**: Detections opens with a ledger strip (records, types,
  strongest) and a First-last detection line with both clock times, then a
  toolbar row with the search field and a file menu that lists every day log.
  Type chips and the records list follow. The Report screen keeps its sections
  and adds a Report kind label.
- **Look (character)**: live CLEAR preview, a "NOW ON THE WATCH" strip with the
  current character, outfit and holiday state, and one Wardrobe panel with a
  sideways chip row for the character, a sideways chip row for the outfit, and
  the holiday overlay switch. Each chip row scrolls to the current pick when
  it appears, so the default tuxedo at the end of the outfit row is in view.

Notes on every tab were shortened to one limitation line per section. The
detail sheets (device, log record, Wi-Fi device, scan session, scan device,
area sighting, Diagnostics) keep their panel layout. The README feature
descriptions written before v19 describe the v18 layout where they differ
from this section.

## 12. Release record

- Source: commit `e10558f` (v19 with the interface overhaul, the release
  hardening and the audit fixes in section 13). CI run `51703546152` on
  `macos-15` succeeded: Core logic tests **164 passed, 0 failed** (read from
  the uploaded `tests.log` artifact; the earlier hardening run `51699917556`
  at `2656512` gave the same 164 passed, 0 failed, and run `51697530961` at
  `ddfe78c` gave 163 passed, 1 failed from a fixture error in the new scale
  test, fixed in `2656512`), unsigned IPA built and uploaded. A docs-only
  commit on top adds this release record.
- IPA: 5,677,385 bytes, md5 `2ed383a1f9722c4747cd8cd62279509b`
  (`.live/Squatcher-v19.ipa`), Info.plist 19.0 (190). v19 strings
  (`intelligence.sqlite`, `alert-history.json`, `Reporting center`,
  `Remove test rows`, `First–last detection`, `Test row`) and the engine
  symbols (`sqw_ios_demo`, `sqw_ios_scan_file`) are in the binary.
- Audit follow-up in `7e16acd`: Watch shows `Waiting` / `Denied` for
  location when there is no fix; the Radar meter line keeps "confidence is a
  heuristic, not a probability" while a siren is detected; the Log ledger
  restores the First-last detection time; each Look chip row scrolls to the
  current pick; the Watch Wi-Fi card, Signals Wi-Fi card and Look wardrobe use
  `InstrumentSection`.
- Release hardening in `ddfe78c` and `2656512` (section 13): demo test-row
  isolation, full-file log totals, siren interruption handling, throttled
  profile rebuilds, background flush, disabled local ATS, iPhone-only device
  family, test-log capture in CI, 38 new Core checks.
- Packaging of the final IPA (`e10558f`): `Payload/SquachWatch.app` only
  (8 entries, no path traversal); no `_CodeSignature`, no embedded
  provisioning profile, no embedded frameworks, extensions or watch app;
  arm64 executable with minimum iOS 16.0, linked only to system libraries and
  frameworks (`libsqlite3`, SwiftUI, UIKit, CoreBluetooth, CoreLocation,
  AVFAudio, Accelerate, Combine, `libswiftNetwork`); `UIDeviceFamily` [1]
  (iPhone only; the asset catalog still emits an unused iPad icon file); `NSAllowsLocalNetworking` true; Bluetooth, location, microphone and
  local network usage strings and the 12 Bonjour services present; icon and
  launch assets present. build.log has zero warning lines from `sim/ios`
  sources (the 135 warning lines are in shared `src/` firmware files).
  Sideloadly: unsigned IPA for re-signing with a free Apple ID; no restricted
  entitlements are used; the build expires after 7 days.
- Install and live checks: **not done** for v19 or for the interface
  overhaul. The iPhone was not connected over USB or Wi-Fi during the build
  (ping and usbmux found no phone), so the phone still has v18 (`1a423e5`).
  The new layouts were not viewed on a device; the checks that did run are the
  CI build and Core tests, the tree-sitter syntax parse of all Swift files and
  the brace balance check. Steps when the phone is connected: keep it on the
  Home screen, run `.live/start_v17.ps1`, read `Get-Process sideloadly |
  Select Id, MainWindowHandle`, put those in `PROC`/`HWND` of
  `.live/install_v18.py`, run `python .live/install_v18.py`, then check every
  tab and detail sheet, the tab order, every sheet open and close, the new
  Radar blip row device card, the Log file menu, the Look wardrobe rows, the
  Watch compact and expanded states, and that v18 behavior still works (scan,
  CSV logs, alerts, battery guard, full screen, area scan).
- Earlier v19 build attempts:
  - `44c0918` run `51671917728`: Core test compile failed (fixture names
    shadowed functions in `SirenSelfTest.runAll()`).
  - `911bd4c` run `51673639088`: compile failed (argument order in a test).
  - `ee33090` run `51676312153`: 125 passed, 1 failed (Wi-Fi host profile key).
  - `9630768` run `51676709437`: success; superseded by the review fixes.
  - `24cbdcf` run `51681758675`: success; superseded by the review fixes.
  - `9aad2b1` run `51683886933`: success; superseded by the audit follow-up.
  - `db62704` run `51686755346`: success; superseded by the interface overhaul.
  - `53dc9b6` run `51690106234`: success (interface overhaul); superseded
    by the audit follow-up.
  - `7e16acd` run `51693051692`: success (interface overhaul and audit
    follow-up); superseded by the release hardening.
  - `ddfe78c` run `51697530961`: Core tests compiled and ran; 163 passed,
    1 failed (the new scale test compared a FLOCK profile with the AIRTAG
    sample); fixed in `2656512`. This run was the redispatch after run
    `51695521238` hit the 15 min queue timeout.
  - `2656512` run `51699917556`: success; 164 passed, 0 failed; first build
    with `UIDeviceFamily` [1] and local ATS; superseded by the audit fixes in
    `e10558f`. Run `51697935851` hit the 15 min queue timeout before it.
  - Runs `51669802339`, `51674011638`, `51679642563`, `51681758675` (before
    its start), `51683869406`, `51686747649`, `51690097578`, `51693039542`,
    `51695521238` and `51697935851` (duplicate dispatches or 15 min queue
    timeouts) were cancelled in the runner queue and dispatched again.

## 13. Release readiness audit (December 25, 2026)

Scope: final code audit, regression pass, performance review, storage
integrity review, permission review and build verification for v19
(`e10558f`). No iPhone was connected during this work, so nothing here was
run on hardware. Everything below was checked by reading the code, by the
Core tests on the macOS CI runner, and by inspecting the built IPA. In the
lists below, "Tests added" items are executed on CI; items under "Reviewed
and found sound" are code review unless they also appear under "Tests
added".

### Fixed in this pass
- **Test data in field records.** The Diagnostics demo trigger wrote a
  firmware CSV row that looked like a real detection. Demo rows now carry
  a locally administered test prefix `02:5A:51:xx:xx:xx` (`sqw_ios_demo` in
  `sim/ios/Engine/ios_engine.cpp`; it is not an IEEE-reserved range, so a
  real private address can collide only with negligible chance). The detection parser (now in
  `Core/DetectionCore.swift` with `TestMarker`) marks those rows. The Log tab
  hides them and says how many it left out, the file menu and ledger count
  field rows only, the drive report leaves them out and counts them, legacy
  import stores them as `origin = test`, and history counts exclude test
  rows. Demo alerts are logged in alert history as `DEMO`: the trigger sets a
  pending flag that the next alert screen consumes (3 s expiry), so a real
  alert is not marked test. CSV files are never edited, so demo rows written
  by builds before `ddfe78c` stay in old CSV files and cannot be told apart
  from real rows; stored rows and alerts from those builds are unchanged.
- **Long detection logs.** The Log ledger, filter counts and drive report
  now use totals over every field row of the open log (records, types,
  strongest signal, first-last time), not only the newest 250 rows kept for
  the list.
- **Siren audio interruptions.** A call, Siri or media services reset no
  longer leaves a siren event open across the gap: the event closes at the
  last audio frame and the analysis window is cleared. A media services
  reset discards the invalidated engine without calling into it (no stop,
  isRunning or removeTap), builds a new engine and restarts the listener if
  it was on. A closed event is delivered to the siren CSV and history even
  when stop() or a restart races the hand-off to the main thread. The gap
  logic in `SirenAnalyzer` is tested; the detector handler is code-reviewed
  only.
- **History store performance.** The derived profiles table is rebuilt
  after import, after test-row removal, on the one-minute heartbeat and at
  most every 20 s during live capture (it was rebuilt on every 2 s batch).
  Pending records are flushed when the app goes to the background.
- **iPhone-only packaging.** The target now sets TARGETED_DEVICE_FAMILY=1
  (the XcodeGen preset had overridden the project setting, so earlier IPAs
  listed UIDeviceFamily [1,2] and carried an iPad icon).
- **Local networking.** Info.plist sets NSAllowsLocalNetworking so the HTTP
  banner reads on the joined network are not subject to ATS.
- **Log filter chips.** The type chips and the All chip count every field
  row of the open file, like the ledger and drive report (they counted the
  listed rows only).
- **Found by the independent audit of this pass and fixed in `e10558f`:**
  the media-reset handler called into the invalidated audio engine, a
  closed siren event could be dropped when stop() ran before the main-thread
  hand-off, and the demo alert was marked by a 3 s wall-clock window.

### Tests added (Core, macOS runner; 164 pass, 0 fail)
- demo test-row marker; detection CSV columns, missing columns, CRLF, header
  row, FAKE accuracy, undated rows, totals and hidden test rows;
- advert delta counting for repeated adverts, quiet ticks, reappearance and
  restarted counters;
- 12,000 records across 1,500 addresses and 8 sessions plus 500 test rows and
  a Wi-Fi host: profile counts, exact advert totals, test rows excluded,
  ordering, first/last seen, session counts;
- missing GPS: correlation reasons and quality label;
- siren audio gap: frames before a long gap dropped, no detection from one
  frame after a gap, fresh sweep after a gap detected, reset starts clean;
- large report export: a 4,000-line report keeps every line in text and JSON;
- scan session files: interrupted (no end line), live, ended with reason
  (permission, background), Wi-Fi table, malformed row skipped, empty file.

### Reviewed and found sound
- SQLite store: WAL, one serial queue, batched upsert in one transaction with
  rollback and requeue on failure, cumulative counts via MAX, COALESCE for
  missing fixes, atomic legacy import, profile rebuild inside a transaction.
- Record files: area-sightings.json and alert-history.json are written
  atomically; the siren CSV is appended on a serial queue; scan CSV snapshots
  are written about every 3 s and at the end; CSV logs are never edited or
  deleted by the app.
- Permissions: Info.plist has Bluetooth, when-in-use location, microphone and
  local network usage strings and the Bonjour service list. Bluetooth state
  changes close the scan session with a reason and restart the scan when
  power returns; location stops in the background and handles permission
  changes; the microphone stops when Radar closes or the app backgrounds.
- Wi-Fi failures: no Wi-Fi interface, empty subnets and /16 masks are handled
  (scan capped to /24, 254 hosts, 40 s hard cap); no Wi-Fi publishes
  "Not on Wi-Fi" and writes no rows into the next sweep.
- Low battery: the battery guard pauses automatic Wi-Fi sweeps at 20% or in
  Low Power Mode. The battery part (20% or less, not charging) clears when
  the phone charges or the level rises; Low Power Mode clears when the user
  turns it off. An unknown battery level is treated as healthy.
- Repeated adverts: per-device delta counts, 0.4 s publish timer, advert cache
  keyed on payload bytes, 45 s device expiry.
- Restarts: history store, area list, alert history and siren log reload from
  disk; a new scan opens a new session file; an interrupted session stays
  marked Interrupted.

### Limits that remain (iOS and scope)
- No iPhone was exercised in the audit pass itself. A separate hardware
  check after the audit installed this build on an iPhone and checked the
  screens, gestures and files listed in section 14; call interruption,
  permission dialogs and battery events were still not observed live.
- iOS stops BLE scanning, location and the Wi-Fi sweep when the app is in the
  background; the siren listener and spoken alerts run only in the foreground.
- A scan session cut off by a crash is readable as Interrupted, but its last
  snapshot can be up to 3 s old; a siren event in progress is saved only when
  it ends or an interruption closes it.
- The history store is not pruned automatically, and a scan session keeps one
  record per unique address for the whole session; very long sessions in
  dense areas grow memory and storage. Old scan files are removed only by the
  Delete old scans action.
- Demo rows written by builds before `ddfe78c` look like real rows in CSV
  logs, and rows or alerts those builds already stored are not changed; only
  new demo rows carry the test address.
- The open detection log is re-read and parsed in full on the main thread
  each time the file changes (about every 2 s while detection logging runs),
  and parsed rows of older log files stay in memory until the file is
  deleted, so very large detection logs slow the Log tab and cost memory.
- Lists are capped: alert history 40 rows, siren events shown today 20, area
  list 500 entries.
- A free Apple ID build expires after 7 days and must be re-signed with
  Sideloadly.

## 14. Hardware check on the iPhone (24–25 December 2026)

First run of v19 on a physical iPhone. Device: iPhone14,7, iOS 27.2.1
(build 24B156), USB. Build: `.live/Squatcher-v19.ipa` (md5
`2ed383a1f9722c4747cd8cd62279509b`, the CI artifact of run `51703546152`),
installed over v18 with Sideloadly under the same bundle ID so the data
container was kept. `apps list` after install: version 19.0, build 190,
display name Squatcher, `UIDeviceFamily` [1]. No source file was changed for
this check.

### Setup and data safety

- All 63 files in the v18 Documents folder were hashed before the install
  and compared after the first launch: 63 of 63 md5 values identical
  (`SquachWatch-Logs` detection logs, siren log state, area list, Wigle
  CSV, drive report and 58 scan files).
- The first launch created `Library/Application Support/SquachWatch/` with
  `intelligence.sqlite` (+ WAL/SHM) and `nvs/`. `PRAGMA user_version` 1,
  `PRAGMA quick_check` ok, tables `meta`, `observations`, `profiles`.
  `meta`: `backfill_v1 = done`, `backfill_rows = 12`.
- Legacy import: 12 rows `legacy:ble:squachwatch-YYYYMMDD.log:N` (11 from
  `squachwatch-20261222.log`, 1 from `squachwatch-20261223.log`), level
  `partial`, scores 67 (AIRTAG) and 64 (FLOCK), quality Fair, note
  "Imported from a firmware detection log"; times, RSSI -50, positions and
  accuracy match the CSV rows. No legacy siren rows (the siren log did not
  exist yet). CSV files were not edited.
- Live capture wrote production rows while the app ran: 252 BLE session
  rows, 20 Wi-Fi host rows and 2 siren rows at the last pull (7:46 PM),
  with 135 profiles at that time. Example BLE row:
  `ble:<MAC>:s<session>`, adverts counted per 2 s tick, RSSI, position
  ±2–7 m, session key.

### What was checked on the phone

- **Watch**: header "SquatchWatch 1.56.0 · 19.0 Field Intelligence" and
  the Field status card live: Bluetooth scanning with growing advert
  counts, location ±6–8 m, Wi-Fi sweep progress (`Checking 59 of 253
  hosts · 23%` to 253 hosts), Wi-Fi summary (`Wi-Fi · 10.0.0.145 · router
  10.0.0.1 · 20 hosts · 0 flagged`), Logging & alerts (`Scan file open`,
  speech/siren callout on), Battery & storage (percent, Charging, guard,
  free space), Free Apple ID build row, Compact/Expand.
- **Signals**: Nearby Bluetooth table and counts, sort menu (choosing
  Advert count reordered the rows), category chips, device card
  classification panel (`NONE`, "No signature match", heuristic score note,
  level, signal, sparkline) and the History on this iPhone panel
  (sessions, adverts, first stored, best stored signal, possibly related),
  which refreshed while the card stayed open; Wi-Fi & network card with
  20 hosts and a fresh sweep.
- **Radar**: siren radar off state; Listen meter live (level, tone);
  Recent siren events list with the CLASSIFIED TONE badge; Field controls
  (siren sensitivity Low/Normal/High, alert switches, Power) and that High
  stayed selected after a force-quit and relaunch. The microphone test
  classified 4.6 s and 12.3 s of room sound as Yelp (peak -10.8 and
  -10.3 dBFS, Close): a false positive from ambient sound, within the
  heuristic's stated limits. Both events were stored as production siren
  rows, written to `siren-20261224.log`, and logged two alert-history
  entries ("Siren detected · Yelp").
- **Log**: Detections ledger; legacy days selectable (Dec 23: 1 FLOCK;
  Dec 22: 11 detections, 2 types, FLOCK 9, AIRTAG 2); chips filter
  (AIRTAG → 2 rows); typed search (virtual keyboard, "flock": no-match
  message with AIRTAG selected, matching FLOCK rows with All); detail sheet
  with every column and the raw log row; Scans list with `Scanning now`,
  `App went to background` and `Interrupted` states; Report center preview
  for Daily (Text and JSON) and Weekly (JSON), files
  `report-daily-*.txt`, `report-daily-*.json`, `report-weekly-*.json` in
  `SquachWatch-Logs/Reports`; the JSON parsed with keys `app_version`,
  `firmware_version`, `generated_at`, `report`, `sections`, `title`,
  `limitations` (7 entries); the share sheet opened for the JSON file; a
  Daily report rebuilt while a demo row existed said "No detections in this
  log." and "Test rows left out: 1".
- **Tester (Diagnostics)**: Run self-tests gave 20/20 pass (8 diagnostics +
  12 siren checks, "1 run"); Permissions & hardware rows (Bluetooth
  Scanning, Location ±2–4 m, Microphone Off/Allowed, battery and free
  space); Build & history store rows (schema v1, file size, counts); Demo
  trigger twice: each run opened the Watch alert screen with test address
  `02:5A:51:...`, wrote one `test:<uuid>` row (`origin = test`, device key
  `tester:demo`, no position) and one row in `squachwatch-20261224.log`; the
  test rows stayed out of the field observation count and profiles; Log
  Detections for Today showed 0 rows with the test-row note. Alert history:
  1 DEMO entry (`demo: true` in `alert-history.json`); Ack marked one row
  ACKNOWLEDGED; in a second run (one DEMO entry) Acknowledge all marked the
  row ACKNOWLEDGED and Clear history removed the panel and wrote `[]`.
  Remove test rows deleted the test rows (DB pulled: 0 test rows, legacy
  rows still 12) and left the CSV file untouched.
- **Background and relaunch**: bringing another app to the front closed
  the scan with reason `background` and returning opened a new scan; a
  SIGKILL of the app left the live scan without an end line and the Scans
  list showed `Interrupted`; launching again started on Watch, resumed
  scanning in a new session and wrote a new scan file, ran the Wi-Fi sweep,
  kept `backfill_v1 = done` / `backfill_rows = 12`, kept the 12 legacy rows
  without duplicates, kept alert history `[]`, and rebuilt profiles without
  test rows (0 test rows).

### Cleanup after the check

- Removed from the phone: the six test report files created by the Report
  center checks and `squachwatch-20261224.log` (2 rows, both demo rows with
  the test address). `Reports` again holds only `drive-report-20261224.txt`.
- Kept: 63 of 63 original files with the pre-install hashes; the live
  session data (history rows, 8 new scan files opened between 6:16 PM and
  7:39 PM, `siren-20261224.log` with the two Yelp events, which remain as
  production siren rows). Alert history was cleared to `[]`.
- After the final relaunch (7:46 PM) the phone was taken over by the user
  (another app came to the foreground), so no more input was sent.

### Not checked live

- Real call/Siri interruption and the media-services reset; battery guard
  at 20% or less and Low Power Mode; tracked-device lost alarm (50 s);
  known-spot reminder (200 m); Surveillance types only; a real siren (Wail
  or Hi-lo; only room sound classified as Yelp); spoken callout audio
  heard; haptics felt; permission dialogs and a first-run prompt (no
  permission reset was done); Wi-Fi failure; low-storage warning; Full
  Screen enter/exit; Dim screen; Delete old scans; Light scan files; area
  scan and Track this device; the Bluetooth, Wi-Fi, Siren and Area report
  previews; and all v18 items still unverified.
- Diagnostics "Today" row shows `flushed 6:16:25 PM`: the value is
  `store.lastUpdated`, set when the store starts, not on later flushes
  (wording only; the store kept writing rows during the session).
- One event was not explained: between 7:24 and 7:28 PM
  `alert-history.json` became `[]` (file mtime 7:25 PM) and the app went to
  the background and back at 7:25:29–7:25:37 PM (scan headers). A repeat
  test (demo entry, Tester sheet, the same drag-to-dismiss, file pulled at
  once) kept the entry, and in the app only the Clear history button writes
  an empty array. The phone was also put into other apps by the user at
  7:09 PM and 7:46 PM, so a tap on Clear history while the sheet was open
  cannot be excluded. Treat this as unexplained, not as a confirmed defect;
  the alert-history controls were then verified directly.
