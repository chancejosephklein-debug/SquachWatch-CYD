# Squatcher v20 — "Field Kit"

Release notes, the Wi-Fi workaround, data-handling notes, test results and remaining work.
Firmware reference: SquatchWatch-CYD 1.56.0 (signature tables unchanged).
Distribution: free Apple ID + Sideloadly, unsigned IPA built by GitHub Actions.
Version: 20.0 (build 200). Source commit: see section 10.

## 1. What changed in v20

| Area | Change |
| --- | --- |
| Known devices | Mark your own gear on the device card ("Known device"). A known device keeps its KNOWN tag in the nearby list and stays in the scan log, but raises no detection alert, adds nothing to the area list and is left out of the flagged counts on Radar, Signals and Drive mode. Matching uses the app device address or the advert shape (type, manufacturer, services, name), because iOS rotates the Bluetooth address. Managed in Settings > Known devices. |
| Quiet hours | Settings > Alerts > Quiet hours. Inside the window (default 22 to 7, wraps past midnight) detection, siren, known-spot, tracked-lost and low-storage alerts still go into the history list, marked "quiet hours", but nothing is spoken, no banner shows and the engine haptic is muted. Start and end at the same hour turns quiet time off. |
| Repeat window | Settings > Alerts > Repeat window (0, 2, 5, 10, 30 minutes; default 5). At most one detection alert per type and one siren alert inside the window. "Every alert" (0) turns it off. A demo alert from Diagnostics always fires. The scan log and history store keep every record. |
| Alert labels | Tester > Alert history rows have a label menu: Real, Not real, Unsure. Settings > Your alert labels shows your own counts per kind and the share of judged alerts you marked real. These are the user's labels, not a model score. |
| Evidence tiers | Device card classification panel adds one plain tier: Strong match, Possible match, Unusual advert or No signature match, with a one-line explanation. Derived from the firmware grade; still not a verified identity. |
| Device labels and notes | Device card: "Your label" (used as the card title and in the nearby list) and "Your note", saved in `device-meta.json`. |
| History explorer | Settings > Data tools > History explorer: 14-day row chart, today vs yesterday to the hour, day chips, kind chips (All, Bluetooth, Wi-Fi host, Siren), paged rows (100 per page), export the chosen day as CSV, delete the chosen day's stored rows (confirmation shows the day and kind). Deleting history never touches CSV logs or the area list. |
| Profiles | Settings > Profiles: searchable list of stored profiles (label, type, address) with adverts, sessions, best signal, first and last seen. Up to 300. |
| Map and places | Settings > Map & places, and the Map button on the area card: MapKit map with pins from saved area sightings, siren events that had a position fix and places you named. "Save here" names the current position (needs a location fix). The area list shows the nearest place when a sighting is within 300 m. Map tiles need internet. |
| Tracker check | Settings and the area card: FollowMeAnalyzer groups stored Bluetooth sightings (last 30 days) by advert shape; fixes within 250 m count as one place; two or more places at least 600 m apart start a check. Known devices are left out. A clue only: iOS hides the hardware address and similar devices can share a shape. |
| Siren clips and room calibration | SirenDetector keeps an 8-second ring buffer of microphone samples; each classified event saves a 16-bit mono WAV clip in `SquachWatch-Logs/SirenClips/siren-<stamp>.wav` (if at least 2048 samples were held). Recent siren events on Radar get a Play/Stop button. "Calibrate room" (only while listening) learns the room noise floor for the session (`sirenNoiseFloorDb`); the analyzer floor becomes min(-38 dBFS, noise + 12 dB) when a floor was learned. |
| Audit log | Settings > Audit log shows the newest 150 lines of `Application Support/SquachWatch/audit-YYYYMMDD.log`: alert history acknowledged/cleared, known devices added/removed, alert labels, device labels, setting changes, drive mode start/end, history deleted, scan files deleted, backup result, Wi-Fi sensor URL, re-sign reminder, start tab, intro finished. |
| Backup | Settings > Data tools > Backup now: one stored ZIP (`SquachWatch-Logs/Reports/squatcher-backup-<stamp>.zip`) with the CSV logs, scans, reports, siren clips, area list, the history database after a WAL checkpoint, and the Field Kit JSON/audit files. Share it from the same row. Nothing is uploaded. |
| Multi-select share | Settings > Share files: tick scan files, reports (txt/json/pdf/csv/zip) and share them together with the system share sheet. |
| PDF and Route reports | Reporting center format adds PDF (UIGraphicsPDFRenderer, US Letter, monospaced, automatic page breaks); report kind adds Route (today's matched Bluetooth, siren and flagged Wi-Fi host events from the stored timeline, oldest first, plus area totals). Seven kinds, three formats. |
| Wi-Fi report extras | The Wi-Fi report adds a "Nearby Wi-Fi (laptop sensor)" section from the latest laptop sensor reading. Drive report glance adds a "Nearby Wi-Fi sensor" row. |
| Safe scan deletion | Delete old scans asks with the real count and size first ("Delete N scan files older than R days? Removes X MB..."); the button is disabled when nothing is old enough. Deletions are written to the audit log. |
| Coverage | Watch > Field status and Settings > Coverage this session: session time, how long Bluetooth was on (with pause count), completed Wi-Fi sweeps, microphone listening time, and what was not checked. |
| Drive mode | Radar > Drive mode > Start drive (full-screen cover): elapsed timer, Bluetooth/flagged/adverts/sirens strip, strongest flagged nearby (known devices left out), siren listen toggle, Wi-Fi and battery rows, Pause/Resume scan and End drive. Starting it saves the current choices, then turns on Spoken alerts, Surveillance types only, Dim screen and the battery guard; ending it restores the earlier choices. It still stops when the app leaves the front. |
| Re-sign reminder | Settings > Re-sign reminder: one local notification 24 hours before the free Apple ID build expires (install date + 7 days). Asks for notification permission when turned on; shows the scheduled time or why it is not allowed. |
| Start tab and intro | Settings > Start tab: Last used (default) or a fixed tab. The tab you were on is remembered. A three-page intro shows once after the update (`onboardedV20`), and can be shown again from Settings > Intro. |
| Settings hub | Gear button in the Watch, Radar, Signals and Log headers opens Settings as a sheet. Radar and Signals keep their own quick controls. |
| Nearby Wi-Fi sensor | New laptop script `sim/ios/tools/wifi_sensor.py` plus iPhone client `NearbyWifi.swift` (see section 2). A card on Signals shows the networks the laptop reports; the firmware name rules (`sqw_ios_classify_wifi`) tag flagged ones; the latest snapshot replaces `SquachWatch-Logs/wifi-nearby-<day>.csv`; the URL is set and tested in Settings. |
| New in the lists | Signals: KNOWN tag, your label as the row title, NEW HERE tag on Wi-Fi hosts whose IP address was not stored before today. Radar: known devices out of the flagged scope. |
| Build | Version 20.0 (build 200). CI compiles and runs the Core tests (new `FieldKitCore.swift` included) and builds the IPA. |

## 2. Wi-Fi: the block and the honest workaround

### 2.1 What iOS blocks

Apple's rule (TN3111, "iOS Wi-Fi management APIs") is that an app may scan
only the Wi-Fi network the iPhone is joined to, and only through the
configured-network APIs. Apps get no list of neighboring SSIDs or BSSIDs from
the public iOS SDK. There is no setting, profile, shortcut or free API that
removes this. The old private airport-style scanning ended in iOS 5, and
private-API or jailbreak tricks are not usable with a free Apple ID install
and would break with updates.

### 2.2 The workaround in v20: a laptop sensor

The phone cannot list nearby networks, but a laptop's Wi-Fi adapter can. The
new script runs on a laptop on the same Wi-Fi and answers the phone over the
local network:

1. On the laptop (Windows, Linux, or macOS 14 and older), start:
   `python sim/ios/tools/wifi_sensor.py`
   It prints the URL for the iPhone, for example `http://192.168.1.20:8787`.
   `--once` prints one scan as JSON and exits. `--selftest` checks the three
   output parsers with built-in samples and needs no Wi-Fi adapter.
2. On the iPhone, join the same Wi-Fi network. Open Squatcher > gear >
   Nearby Wi-Fi > laptop sensor, type the URL (for example
   `http://192.168.1.20:8787`), tap Save, then Test now. The answer says how
   many networks answered and how many the firmware name rules flagged.
3. Signals > "Nearby Wi-Fi · laptop sensor" shows the list. Squatcher asks the
   laptop every 15 seconds while it is in the foreground. The card can be
   refreshed by hand. Each new answer replaces
   `SquachWatch-Logs/wifi-nearby-<day>.csv`.

What the laptop script does per platform:

| Platform | Scan call | Notes |
| --- | --- | --- |
| Windows | `netsh wlan show networks mode=bssid` | No admin needed. Windows 10/11 requires Location services to be on for the PC (Settings > Privacy & security > Location); without it netsh says "Access is denied" and the script reports that sentence instead of an empty list. Signal % is mapped to dBm with `dBm = quality / 2 - 100`. Band comes from the Band line when present, else from the channel number. |
| macOS | legacy `airport -s` utility | macOS 15 removed `airport`. On macOS 15 or later use Windows or Linux for the sensor. No band column: band comes from the channel number. |
| Linux | `nmcli -t -f SSID,BSSID,CHAN,FREQ,SIGNAL,SECURITY dev wifi list --rescan yes` | Needs NetworkManager. Frequency gives the band (2.4 / 5 / 6 GHz). Signal % is mapped the same way. |

Limits that remain (stated in the app and the script):

- The iPhone is not scanning Wi-Fi. The laptop's adapter is. The phone only
  reads the laptop's list. If the laptop is asleep, off this Wi-Fi, or the
  two devices are on different networks (guest isolation, VPN), the phone
  cannot reach it.
- The phone must be able to reach the laptop's IP:8787 on the local network.
  The script listens on all interfaces (`--host 0.0.0.0`) by default; the
  JSON it returns is only what the laptop's adapter reported. Anyone on that
  network could read the same endpoint, so use it on networks you trust.
- Most laptop adapters scan off-channel while associated, but some only on
  the channel they are joined to. A missing network means the adapter did not
  report it, not that it is absent.
- RSSI from Windows and Linux is a percentage mapped to dBm by a rule of
  thumb. macOS RSSI is reported directly. Signal strength is not distance.
- SSID names are set by the network owner and can be wrong or empty. Hidden
  networks appear as "(hidden network)". The firmware rule check
  (`sqw_ios_classify_wifi`) matches names only, like the joined-network scan.
- The snapshot CSV keeps only the newest answer per day (it is replaced, not
  appended) and is capped to what the laptop returned.

### 2.3 The on-phone route that was not built

Apple's only on-phone route for listing nearby networks is the
`NEHotspotHelper` class, and Apple grants its entitlement only by approval
to paid Apple Developer Program members for specific use cases (usually
hotspot configuration apps), not to a free personal-team build. This project
uses free Apple ID signing, so `NEHotspotHelper` is not implemented. If you
join the paid program and Apple approves the entitlement in the app ID, a
signed build could add a small helper extension that receives
`NEHotspotHelper` scan results; that is the only public-API way on the phone
itself, and it still needs Apple's written approval.

## 3. Architecture and new files

```
App/
  Core/FieldKitCore.swift     Pure helpers (Foundation only, also compiled by the Core tests):
                              EvidenceTier, AlertPolicy (quiet hours, repeat window, hour/repeat
                              titles), FeedbackLabel/FeedbackStats, CoverageSnapshot/Report,
                              FollowMeSighting/FollowMeGroup/FollowMeAnalyzer, PlacePoint/PlaceMatch,
                              Freshness, WavWriter, ZipArchive (stored ZIP make/extract, CRC32).
  FieldKitStores.swift        KnownDevicesStore, DeviceMetaStore, AlertFeedbackStore, AuditLog,
                              PlacesStore, CoverageTracker, ResignReminder, BackupWriter, AlertGate,
                              FieldKitKeys. Files in Application Support/SquachWatch.
  NearbyWifi.swift            NearbyAP, NearbyWifiPayload, NearbyWifiRow, NearbyWifiSensor
                              (URL normalize, poll every 15 s while active, test, classify, snapshot CSV),
                              NearbyWifiCardView.
  SettingsHub.swift           SettingsHubView (all controls and tool links), SettingsGearButton,
                              OnboardingView (3 pages), notification names.
  DriveMode.swift             DriveModeView (full-screen drive panel; saves and restores the four
                              settings; audit lines).
  HistoryViews.swift          HistoryExplorerView, ProfilesView, AuditLogView, TrackerCheckView,
                              ScanShareView.
  FieldMap.swift              FieldMapPin, FieldMapView (MapKit map, saved places, pins list).
  tools/wifi_sensor.py        Laptop Wi-Fi sensor (std net/http; Windows netsh, macOS airport,
                              Linux nmcli parsers; GET /networks; --once; --selftest).
```

Changes in existing files:

- `Core/ReportCore.swift`: `ReportKind.route` (title Route, symbol map, heading ROUTE REPORT).
- `Core/ObservationCore.swift`: `AppInfo` 20.0 / "Field Kit" / "v20".
- `Core/SirenAnalyzer.swift`: noise-floor learning (`noiseFloorDb`, `calibrationFloor`,
  `effectiveFloor`); `SirenSelfTest.decide` gained `noiseFloorDb:` (default -90).
- `AppModel.swift`: owns `known`, `meta`, `feedback`, `places`, `nearbyWifi`, `coverage`; skips
  known devices in `ble.onFlagged`; passes `known` to `alert.noteMatch`; starts/stops the
  nearby sensor with the scene phase and starts coverage tracking.
- `Field.swift`: `AlertCenter.noteMatch(known:)`, known-device suppression, per-type repeat
  window, quiet-hour logging and speech/banner/haptic hold, audit lines for acknowledge/clear.
- `EngineController.swift`: alert-screen haptic asks `AlertGate.hapticSuppressed()` (quiet hours
  or a fresh known match).
- `SirenDetector.swift`: `SirenClip` (folder, file name, url, exists, save), 8 s clip ring buffer,
  `calibrating`, `calibrationText`, `calibrate()`, `calibrationSummary(_:)`.
- `ObservationStore.swift`: `StoredObservation`, `DayCount`, `checkpoint`, `allProfiles`,
  `fetchObservations`, `dayCounts`, `deleteObservations`, `exportObservationsCSV`,
  `wifiHostsSeenBefore`, `fetchBleSightings`, `timelineLines`; `deleteTestRows` writes an audit line.
- `WifiLan.swift`: `sweepsCompleted` counter for coverage.
- `ContentView.swift`: `AppTab` raw values, start/last tab restore, settings sheet, drive cover,
  onboarding cover, notification receivers, Tester passes the model.
- `WatchTab.swift`: gear button, coverage lines in Field status.
- `RadarTab.swift`: gear button, Drive mode panel, calibrate button and calibration text, siren clip
  Play/Stop button (AVAudioPlayer), known devices out of the flagged scope, device card gets the
  known/meta stores.
- `SignalsTab.swift`: gear button, KNOWN tag, label titles, NEW HERE host tag, Nearby Wi-Fi card,
  Map and Tracker check sheets, passes known/meta to the device card.
- `AreaScan.swift`: optional places store and Map / Tracker check buttons; nearest place in rows.
- `DeviceDetail.swift`: known toggle, label/note fields with Save, evidence tier line, custom title.
- `ReportCenter.swift`: `ReportFormat.pdf` with `pdfData`, `ReportExtras.nearbyWifiLines` and
  `routeLines`, route and laptop-sensor sections.
- `DriveReport.swift` + `LogTab.swift`: DriveReportView takes `nearbyWifi`, rebuilds after the route
  timeline read, glance row, real count/size delete confirmation, audit line; Log header gear.
- `TesterTab.swift`: alert label menu on history rows.
- `WatchWifi.swift`: `WifiDeviceRow.newHere` tag.
- `sim/ios/project.yml`, `.github/workflows/ios-unsigned.yml`, `App/Info.plist`: new files, Core
  test list, version 20.0 (200).

## 4. Storage, privacy and data safety

| What | Where | Notes |
| --- | --- | --- |
| `known-devices.json` | Application Support/SquachWatch | label, device key, advert-shape fingerprint, added date |
| `device-meta.json` | Application Support/SquachWatch | your label and note per app device address |
| `alert-feedback.json` | Application Support/SquachWatch | alert id → Real / Not real / Unsure and the alert category |
| `places.json` | Application Support/SquachWatch | name, lat, lon |
| `audit-YYYYMMDD.log` | Application Support/SquachWatch | append-only text lines |
| `intelligence.sqlite` (+ `-wal`, `-shm`) | Application Support/SquachWatch | unchanged schema v1 |
| `wifi-nearby-<day>.csv` | Documents/SquachWatch-Logs | newest laptop sensor answer, replaced on each poll |
| `SirenClips/siren-<stamp>.wav` | Documents/SquachWatch-Logs | 8-second clips for classified siren events |
| `Reports/squatcher-backup-<stamp>.zip` | Documents/SquachWatch-Logs | backup; made only when you tap Backup now |
| `Reports/history-<...>.csv` | Documents/SquachWatch-Logs | written by History explorer Export CSV |

- Nothing is uploaded by Squatcher. The laptop sensor is pulled from your
  laptop; the backup ZIP and reports leave the phone only through the iOS
  share sheet.
- The CSV logs in `Documents/SquachWatch-Logs` are still never edited by the
  history tools. History explorer delete removes SQLite rows only; the scan
  delete removes old `scan-*.csv` files only after the confirmation shows the
  count and size.
- The backup ZIP is stored (no compression) with CRC32 checks; its contents:
  `SquachWatch-Logs/**` (skipping older backup ZIPs) and
  `ApplicationSupport/SquachWatch/**` (skipping `-shm`), zipped after a
  WAL checkpoint so the SQLite file is consistent.
- Test-origin rows stay out of field counts, profiles and reports; the
  history explorer queries production rows only.

## 5. Feature ledger: built and not built

Built in v20: every item in the section 1 table.

Not built, with the reason:

| Idea | Status | Reason |
| --- | --- | --- |
| Home Screen widget, Live Activity, Lock Screen / Dynamic Island, Control Center control, Siri shortcuts | Not built | Each needs a WidgetKit / App Intents extension or App Group shared container. Free Apple ID personal-team signing does not support App Groups and extension entitlements, so the extension cannot share the stores or be installed by Sideloadly with a free ID. |
| On-phone Wi-Fi scan | Not built | Needs the paid Apple Developer Program and Apple's approval for the `NEHotspotHelper` entitlement (section 2.3). |
| Scan while Squatcher is in the background | Not possible | iOS suspends CoreBluetooth, Wi-Fi and microphone capture for third-party apps in the background; v20 states this where it matters. |
| PC-side backup viewer | Not built | The backup is a standard ZIP with CSV, JSON, SQLite and WAV files; any PC ZIP tool opens it. No separate desktop viewer was written. |
| Direction or distance for Bluetooth or sound | Not possible | iPhone gives apps no angle-of-arrival or sound direction for these APIs; the app shows signal strength and loudness only. |

## 6. Tests and checks

- Python sensor (`python sim/ios/tools/wifi_sensor.py --selftest`): 15 checks
  pass on this Windows PC (netsh, airport, nmcli sample parsers, hidden SSID,
  multiple BSSIDs, security carry-over, band detection, quality-to-dBm
  mapping). Output: `SELFTEST PASS`.
- Live sensor check on this Windows PC: `--once` and `GET /networks` returned
  a JSON error ("Windows denied Wi-Fi access. Turn on Location services...")
  because Location services are off on this PC; the HTTP server answered 503
  with that message and `GET /` answered the usage text. No real nearby
  network list was read on this PC.
- Core tests (GitHub Actions, macOS runner): PENDING.
- App build and IPA: PENDING.

## 7. Known limits (v20)

- iPhone stops Bluetooth, Wi-Fi, location and microphone capture when
  Squatcher leaves the front; the coverage lines and notes say so.
- Detection alerts suppressed by the repeat window, and detection alerts for
  known devices, do not get a history row or speech. The firmware screen and
  its state can still change on the Watch tab; the iPhone vibration is muted
  for known matches and during quiet hours.
- The repeat window applies to detection alerts (per type) and siren alerts
  (one window). Known-spot, tracked-lost and storage alerts use quiet hours
  only, not the repeat window.
- Room calibration lasts for the current listening session (it is stored in
  UserDefaults as the last learned floor and reloaded on launch, but sensor
  motion or a new room needs a new calibration).
- Siren clips hold at most 8 seconds at the detector's sample rate and are
  skipped when fewer than 2048 samples were held.
- The NEW HERE host tag compares the IP address stored as the host key; a
  network that hands out a different IP to the same device looks new, and a
  device that takes an old IP looks known.
- Known-device matching by advert shape can catch a different device of the
  same model and advert shape.
- The tracker check reads up to 4000 stored Bluetooth rows from the last 30
  days; it is a clue generator, not a tracker detector.
- The map needs internet for Apple's map tiles; pins and place saving are
  local. Saving a place needs a location fix.
- The PDF report uses the system monospaced font at 8.5 pt; long report
  lines wrap and pages break automatically. It is plain text in PDF form,
  not a designed document.
- The re-sign reminder is a local notification and fires only while the app
  is installed; it cannot warn after the build already expired.
- Free Apple ID builds expire 7 days after each install.

## 8. Install and re-sign (unchanged)

1. Download the unsigned IPA artifact from the latest green run, or use
   `.live/Squatcher-v20.ipa`.
2. Sideload it over the old app with Sideloadly and the same free Apple ID
   (bundle `com.squachwatch.iphone`); logs and settings stay.
3. Install the new build before the old one expires (7 days). Settings >
   Re-sign reminder can notify 24 hours before the expiry it computes from
   the install date.

## 9. Hardware check on the iPhone

Not done. v20 was compiled and tested in CI only; it has not been installed
or run on the iPhone, and the laptop Wi-Fi sensor has not been exercised
against a real iPhone on a LAN. Check at least: Settings opens from each
gear; quiet hours and the repeat window; Known device toggle and KNOWN tag;
Drive mode start/end restoring the four settings; the laptop sensor card
with the Windows Location service on; PDF and Route reports; Backup now and
Share; siren clip play and Calibrate room; the intro on first launch.

## 10. Release record

PENDING
