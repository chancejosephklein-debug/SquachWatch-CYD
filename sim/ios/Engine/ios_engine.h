// SquachWatch-iOS -- C interface between the firmware engine and Swift.
//
// The iPhone app compiles the same firmware UI and detection engine as the
// PC build. This header hides the C++ details behind plain C calls:
//
//   sqw_ios_set_paths()  choose NVS and CSV log folders (call before boot)
//   sqw_ios_boot()       runs the firmware's setup()
//   sqw_ios_tick()       advances 33 ms and runs one firmware loop()
//   sqw_ios_touch()      finger down / move / up in 320x240 screen pixels
//   sqw_ios_rgba()       latest frame as 320x240 RGBA bytes
//   sqw_ios_feed_ble()   one CoreBluetooth advertisement -> real engine
//   sqw_ios_demo()       synthetic detection profile for testing
//   sqw_ios_set_location() iPhone GPS -> firmware's phone-position path
//   sqw_ios_set_log_sink() forward firmware Serial lines to the app (NSLog)
#pragma once
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

void sqw_ios_set_paths(const char* nvs_dir, const char* log_dir);
void sqw_ios_boot(void);
void sqw_ios_tick(void);
void sqw_ios_touch(int phase, int x, int y);   // 0 down, 1 move, 2 up

int sqw_ios_width(void);
int sqw_ios_height(void);
const uint8_t* sqw_ios_rgba(void);
int sqw_ios_rgba_size(void);
const char* sqw_ios_state(void);
const char* sqw_ios_log_dir(void);

// addr is 6 bytes (LSB-first, like NimBLE); payload is AD structures.
// adv_type uses the HCI values the firmware switches on:
// 0x00 connectable, 0x03 non-connectable.
int sqw_ios_feed_ble(const uint8_t* addr, int addr_type, int rssi,
                     int adv_type, const uint8_t* payload, int len);

// Profile is an index from sqw_ios_catalog() or a detection type name.
// Returns 1 on success, 0 if the profile was not found.
int sqw_ios_demo(const char* profile, int rssi);
const char* sqw_ios_catalog(void);

// iPhone location (degrees, accuracy in metres, UTC epoch seconds; epoch may be
// 0). Hands the position to the firmware's existing phone-position path,
// Gnss::phone(), so CSV rows, alert cards and Places can use it. Returns 1 if
// accepted, 0 for an invalid latitude, longitude or accuracy.
int sqw_ios_set_location(double lat_deg, double lon_deg, double accuracy_m,
                         long long epoch_sec);

// ---- Look: the character, his outfit, the holiday overlay -------------------
// The Look tab previews the real firmware CLEAR screen, so it changes the same
// state the watch uses. All outfits are unlocked at boot (allowAllOutfits).
// sqw_ios_chars() / sqw_ios_outfits() return JSON [[name, selected], ...].
const char* sqw_ios_chars(void);
const char* sqw_ios_outfits(void);
int sqw_ios_set_char(int idx);       // 1 on success, 0 when out of range
int sqw_ios_set_outfit(int idx);     // 1 on success, 0 when out of range
int sqw_ios_set_seasonal(int on);    // holiday hat/snow, Dec 1-26 (Settings::seasonal)
void sqw_ios_show_clear(void);       // bring the firmware back to CLEAR now

// ---- Log detail: what the firmware knows about a log row --------------------
// type is the CSV type code ("FLOCK", "AIRTAG", ...), vendor and name are the
// row's vendor label and advertised name. Returns JSON:
//   {"title", "head", "why", "tip", "explain"}
// title and explain come from the device page whose vendor label or name the
// row matches (FLOCK -> FLOCK CAMERA, FLOCK BLE, FLOCK POWER, ...), else the
// type's own paragraph; head/why/tip are the info card's three lines. Never
// null; an unknown type code falls back to UNKNOWN.
const char* sqw_ios_detect_info(const char* type, const char* vendor, const char* name);

// ---- BLE scan labels: what the firmware's BLE matcher calls one advert ------
// payload is the advertisement's AD structures (the same bytes sqw_ios_feed_ble
// takes). Runs the firmware's own signature tables through the matching order
// of the BLE scan callback in src/detection.cpp (manufacturer ID, AirTag raw
// patterns, Remote ID, Axon's BWCDEVICE tag, Find Hub, service data UUID,
// service UUID lists, name) and the vendor label chain that follows it. iOS
// hides the real Bluetooth address, so the MAC OUI table is not used.
// Returns JSON:
//   {"type":"FLOCK","title":"FLOCK BLE","vendor":"Flock-BLE",
//    "conf":"HIGH CONF","mfg":"0x09C8","mfgName":"Flock Safety",
//    "hint":"(iPhone?)","cat":"PHONES"}
// type, title, vendor and conf are empty when nothing matched (title is the
// device page heading: FLOCK BLE, FLOCK POWER, RAY-BAN META, HC-05 MODULE...).
// mfg is the manufacturer company ID the advert carried ("0x004C") and mfgName
// the firmware's name for it ("Apple"), both empty when the advert has no
// manufacturer data; mfgName is also empty for an ID not in the table.
// hint and cat are the raw-scan guess from the advert's shape (rawBleKindOf):
// "(iPhone?)" / "(Android?)" / "(audio?)" ... and PHONES / AUDIO / TVS / MICS /
// BEDS / WEARABLE / COMPUTERS / TOYS / HOME / CARS / OTHER; both empty when the
// advert gives no clue. Never null.
const char* sqw_ios_classify_ble(const uint8_t* payload, int len);

// ---- Scan sessions: every advert the phone hears, in one CSV per scan ------
// A scan session starts when CoreBluetooth scanning starts (app start, resume
// from pause, return to the foreground) and ends on pause, background or
// Bluetooth off. Each session is one CSV file in <log_dir>/Scans named
// scan-YYYYMMDD-HHMMSS.csv (local start time; -2, -3... when that name is
// taken). Every device heard in the session gets one row; the file is rewritten
// about every 3 s while adverts arrive and once more at the end, so a scan cut
// short by the app closing keeps its last snapshot. Every advert counts, not
// only detections: phones, TVs and other unmatched devices are rows too.
//
//   sqw_ios_scan_begin(epoch_sec)  start a session; 1 ok, 0 if one is active
//   sqw_ios_scan_note(...)         one advert heard; 1 noted, 0 if no session
//   sqw_ios_scan_end(epoch, why)   end and write the final file; 1 ok, 0 if no
//                                  session is active
//   sqw_ios_scan_file()            path of the session file while a scan is
//                                  active; "" when no scan is running or after
//                                  sqw_ios_scan_end()
//
// File layout: comment lines "# key,value" (format, app, started,
// started_local, ended, duration_s, end_reason, updated, adverts, devices,
// categories, note), one column header line, then one row per device:
//   first_seen,last_seen,seconds,adverts,best_rssi,last_rssi,category,type,
//   vendor,conf,heading,name,id,hint,kind,connectable,tx,mfg_id,mfg_name,
//   mfg_data,services,service_data,payloads,payload_count,lat,lon,acc,
//   last_lat,last_lon,last_acc
// Times are UTC (YYYY-MM-DDTHH:MM:SSZ). payloads holds up to 4 distinct AD
// payloads as hex joined with ';' (payload_count is the distinct count, counted
// up to 64); commas and control characters in text fields are written as dots
// so columns never shift.
//
// id is the printable app pseudonym (iOS gives no Bluetooth address). rssi is
// in dBm. tx is the advert's TX power in dBm, or 128 when the advert gave none.
// lat/lon/acc are the phone's position at the first advert heard with a fix;
// last_lat/last_lon/last_acc at the latest. Empty when there was no fix.
// type, vendor, conf, heading are the firmware match (empty for an unmatched
// device); category is the app's group label (FLOCK, AXON, Phones, Audio...).
int sqw_ios_scan_begin(long long epoch_sec);
int sqw_ios_scan_note(long long epoch_sec, const char* id, const char* name, int rssi,
                      const char* category, const char* type, const char* vendor,
                      const char* conf, const char* heading, const char* hint,
                      const char* kind, int connectable, int tx,
                      const char* mfg_id, const char* mfg_name, const char* mfg_data,
                      const char* services, const char* service_data,
                      const uint8_t* payload, int payload_len,
                      double lat, double lon, double acc);
int sqw_ios_scan_end(long long epoch_sec, const char* reason);
const char* sqw_ios_scan_file(void);

// Called with each piece of firmware Serial output (text is NUL-terminated).
// Pass NULL to remove the sink. The host test uses this to check log capture;
// the iPhone app forwards lines to NSLog for live `pymobiledevice3 syslog`.
typedef void (*sqw_ios_log_sink_fn)(const char* text);
void sqw_ios_set_log_sink(sqw_ios_log_sink_fn sink);

#ifdef __cplusplus
}
#endif
