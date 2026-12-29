// SquachWatch-CYD — RADAR log: the Flock cameras this board has picked up.
//
// RADAR (ui_radar.h) scans for Flock cameras and police radios the way a
// radar detector does. This is what it keeps: one record per Flock camera,
// the strongest signal ever heard from it, how many pickups, when it was
// first and last seen, and where the board was when it heard it best (when
// a position was known: a GPS fix, or the phone's). The log is one small
// NVS blob ("radar"/"cams") so a camera found on one drive is still on the
// map after a reboot. Police radios are shown on the live scan and never
// saved.
#pragma once
#include <stdint.h>
#include <stddef.h>
#include "state.h"

class DetectionEngine;

namespace Radar {

static const uint8_t MAX_CAMS    = 24;   // oldest pickup dropped past this
static const uint8_t MAX_RANGE_M = 60;   // the virtual map's outer ring, in metres
static const uint8_t FLAG_POS    = 0x01; // lat7/lon7 hold a real position

// 40 bytes, packed into the NVS blob as it sits.
struct Cam {
    uint8_t  mac[6];
    int8_t   bestRssi;    // strongest signal ever heard
    int8_t   lastRssi;    // the latest one
    uint8_t  hits;        // pickups: a new sighting after a gap
    uint8_t  conf;
    uint8_t  channel;     // 0 = Bluetooth (HUNT uses huntBle), else WiFi
    uint8_t  flags;       // FLAG_POS
    uint32_t firstSeen;   // epoch seconds, 0 while the clock was not set
    uint32_t lastSeen;
    int32_t  lat7;        // where it was heard best, degrees x 10^7
    int32_t  lon7;
    char     label[12];   // "Flock-MA-L", the OUI name the scan gave it
};

void begin();
// Looks for Flock cameras in the engine's live list and saves what it
// finds. Call every pass from loop(); it scans about three times a second.
void tick(DetectionEngine& eng, uint32_t nowMs);
// Applies the pending save only. For tests and callers with no engine.
void tick(uint32_t nowMs);

// Records a pickup. Hits only go up when `addHit` is true; the in-place
// refresh tick() does passes false. A new camera, or one picked up again,
// moves to the front; the oldest camera is dropped past MAX_CAMS. When a
// position is known at that moment (Gnss::fresh), a new camera or a new
// best signal also records where the board was.
void note(const uint8_t mac[6], int8_t rssi, uint8_t conf, uint8_t channel,
          const char* label, uint32_t nowMs, bool addHit = true);

// One Flock row from the engine, as tick() feeds it: a pickup after a gap
// counts a hit, otherwise a refresh. Safe to call twice for one sighting.
void observe(const Detection& d, uint32_t nowMs);

uint8_t     count();
const Cam*  at(uint8_t idx);             // 0 is the newest pickup
int8_t      find(const uint8_t mac[6]);  // -1 when not logged
// The camera is in the engine's live list right now (as of the last scan).
bool        isLive(uint8_t idx);

// Forgets every camera. Saves at once.
void reset();

// New cameras saved since RADAR was last opened, and clearing that mark.
// The count is kept in the blob, so a reboot does not hide it.
uint8_t unseen();
void    markSeen();
// A new pickup waiting for the loop to announce (0 if none). Taken once.
uint8_t takeNew();

// Last RADAR view (0 scan, 1 logs, 2 map) and camera, remembered so RADAR
// opens where it was left. Saved at once.
uint8_t lastTab();
void    setLastTab(uint8_t tab);
bool    lastSel(uint8_t mac[6]);         // false when none was remembered
void    setLastSel(const uint8_t mac[6]);

// FLOCK is the only type saved to the log; AXON, ALPR and RAVEN are the
// police radios the live scan watches for.
bool isFlockTarget(DetectionType t);
bool isPoliceTarget(DetectionType t);
bool isTarget(DetectionType t);

// Estimated metres from the strongest RSSI: about 24 dB per decade, 1 m at
// -40 dBm, in 5 dB steps. 0 for no signal.
uint16_t rangeM(int8_t rssi);
// NEAR / MID / FAR.
const char* rangeName(int8_t rssi);
// A fixed 0..359 bearing hashed from the MAC, for the virtual map (when no
// position is known).
uint16_t bearingDeg(const uint8_t mac[6]);

// True when the camera carries a position (heard best with a fix).
bool hasPos(const Cam& c);
// Metres between two positions (equirectangular, good for the distances a
// drive covers), and degrees clockwise from north from A to B, 0..359.
uint32_t geoDistM(int32_t latA, int32_t lonA, int32_t latB, int32_t lonB);
uint16_t geoBearingDeg(int32_t latA, int32_t lonA, int32_t latB, int32_t lonB);
// The smallest map ring that holds `m` metres (60, 100, 200, 400, ...).
uint32_t niceRangeM(uint32_t m);

// The whole log as CSV (header and one row per camera). Returns the length
// written, or 0 when `cap` is too small.
size_t csv(char* out, size_t cap);
// Console: prints the log. "RADAR CSV" also writes it to the SD card as
// radar.csv (needs the card mounted).
void console(const char* line);

}  // namespace Radar
