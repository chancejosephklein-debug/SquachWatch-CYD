// SquachWatch-CYD — RADAR log: the Flock cameras this board has picked up.
//
// RADAR (ui_radar.h) scans for Flock cameras and police radios the way a
// radar detector does. This is what it keeps: one record per Flock camera,
// the strongest signal ever heard from it, how many pickups, and when it
// was first and last seen. The log is one small NVS blob ("radar"/"cams")
// so a camera found on one drive is still on the virtual map after a
// reboot. Police radios are shown on the live scan and never saved.
#pragma once
#include <stdint.h>
#include <stddef.h>
#include "state.h"

class DetectionEngine;

namespace Radar {

static const uint8_t MAX_CAMS    = 12;   // oldest pickup dropped past this
static const uint8_t MAX_RANGE_M = 60;   // the map's outer ring, in metres

// 32 bytes, packed into the NVS blob as it sits.
struct Cam {
    uint8_t  mac[6];
    int8_t   bestRssi;    // strongest signal ever heard
    int8_t   lastRssi;    // the latest one
    uint8_t  hits;        // pickups: a new sighting after a gap
    uint8_t  conf;
    uint8_t  channel;
    uint8_t  pad;
    uint32_t firstSeen;   // epoch seconds, 0 while the clock was not set
    uint32_t lastSeen;
    char     label[12];   // "Flock-MA-L", the OUI name the scan gave it
};

void begin();
// Looks for Flock cameras in the engine's live list and saves what it
// finds. Call every pass from loop(); it scans about once a second.
void tick(const DetectionEngine& eng, uint32_t nowMs);
// Applies the pending save only. For tests and callers with no engine.
void tick(uint32_t nowMs);

// Records a pickup. Hits only go up when `addHit` is true; the in-place
// refresh tick() does passes false. A new camera, or one picked up again,
// moves to the front; the oldest camera is dropped past MAX_CAMS.
void note(const uint8_t mac[6], int8_t rssi, uint8_t conf, uint8_t channel,
          const char* label, uint32_t nowMs, bool addHit = true);

uint8_t     count();
const Cam*  at(uint8_t idx);             // 0 is the newest pickup
int8_t      find(const uint8_t mac[6]);  // -1 when not logged

// Forgets every camera. Saves at once.
void reset();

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
// A fixed 0..359 bearing hashed from the MAC: the map is a picture, not a
// direction finder, so a camera always sits in the same place on it.
uint16_t bearingDeg(const uint8_t mac[6]);

}  // namespace Radar
