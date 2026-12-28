// SquachWatch-CYD — radar log. See include/radar.h.
#include "radar.h"
#include "clock.h"
#include "detection.h"
#include <Arduino.h>
#include <Preferences.h>
#include <string.h>

namespace Radar {
namespace {

static const uint32_t MAGIC = 0x52444C31u;   // "RDL1"
static const uint32_t SAVE_AFTER_MS = 4000;  // as FieldStats: a burst of
static const uint32_t SAVE_MIN_INTERVAL_MS = 60000;   // picks makes one write
static const uint32_t SCAN_MS = 1000;        // walk the engine's live list once a second
static const uint32_t OBS_GAP_MS = 12000;    // unseen this long: the next sighting is a new pickup
static const uint32_t LAST_SEEN_SAVE_S = 180; // "last seen" is written when this stale, not every second

// 392 bytes; the sim's line-based NVS shim holds 1024 characters a line,
// which is 512 bytes of hex. Checked at compile time so a field added here
// cannot quietly stop the blob loading.
struct __attribute__((packed)) Blob {
    uint32_t magic;
    uint8_t  count;
    uint8_t  pad[3];
    Cam      cams[MAX_CAMS];
};
static_assert(sizeof(Cam) == 32, "Radar::Cam must stay 32 bytes");
static_assert(sizeof(Blob) == 8 + 32 * MAX_CAMS, "Radar blob size");

// Which Flock cameras the last scan pass saw, so one that drops out of the
// engine's live list and comes back later counts as a new pickup. RAM only.
struct Obs {
    uint8_t  mac[6];
    uint32_t at;
    bool     used;
};
static const uint8_t OBS_N = 24;

Preferences s_prefs;
bool     s_open = false;
bool     s_began = false;
bool     s_dirty = false;
uint32_t s_saveAt = 0;
uint32_t s_lastSaveAt = 0;
uint8_t  s_count = 0;
Cam      s_cams[MAX_CAMS];
uint32_t s_saveSeen[MAX_CAMS];   // lastSeen value the stored blob holds, per slot
bool     s_scanned = false;
uint32_t s_lastScanMs = 0;
Obs      s_obs[OBS_N];
uint8_t  s_obsNext = 0;

void clearCams() {
    s_count = 0;
    memset(s_cams, 0, sizeof s_cams);
    memset(s_saveSeen, 0, sizeof s_saveSeen);
    memset(s_obs, 0, sizeof s_obs);
    s_obsNext = 0;
}

void save() {
    if (!s_open) return;
    Blob b;
    memset(&b, 0, sizeof b);
    b.magic = MAGIC;
    b.count = s_count;
    memcpy(b.cams, s_cams, sizeof b.cams);
    s_prefs.putBytes("cams", &b, sizeof b);
    for (uint8_t i = 0; i < MAX_CAMS; i++) s_saveSeen[i] = s_cams[i].lastSeen;
}

uint32_t epochNow() {
    return Clock::isSet() ? Clock::nowEpoch() : 0;
}

void markDirty(uint32_t nowMs) {
    s_dirty = true;
    if (!s_saveAt) s_saveAt = nowMs + SAVE_AFTER_MS;
}

void obsNote(const uint8_t mac[6], uint32_t nowMs) {
    for (uint8_t i = 0; i < OBS_N; i++) {
        if (s_obs[i].used && !memcmp(s_obs[i].mac, mac, 6)) {
            s_obs[i].at = nowMs;
            return;
        }
    }
    Obs& o = s_obs[s_obsNext];
    s_obsNext = (uint8_t)((s_obsNext + 1) % OBS_N);
    memcpy(o.mac, mac, 6);
    o.at = nowMs;
    o.used = true;
}

bool obsRecent(const uint8_t mac[6], uint32_t nowMs) {
    for (uint8_t i = 0; i < OBS_N; i++) {
        if (!s_obs[i].used || memcmp(s_obs[i].mac, mac, 6)) continue;
        return (uint32_t)(nowMs - s_obs[i].at) < OBS_GAP_MS;
    }
    return false;
}

}  // namespace

bool isFlockTarget(DetectionType t)  { return t == DetectionType::FLOCK; }
bool isPoliceTarget(DetectionType t) {
    return t == DetectionType::AXON || t == DetectionType::ALPR || t == DetectionType::RAVEN;
}
bool isTarget(DetectionType t) { return isFlockTarget(t) || isPoliceTarget(t); }

uint16_t rangeM(int8_t rssi) {
    if (rssi == 0 || rssi > 0) return 0;
    // 1 m at -40 dBm; each 5 dB further out is about 1.6x the distance.
    static const uint8_t M[14] = { 1, 1, 2, 3, 4, 6, 8, 12, 18, 28, 44, 70, 110, 158 };
    int step = (-35 - (int)rssi + 4) / 5;
    if (step < 0)  step = 0;
    if (step > 13) step = 13;
    return M[step];
}

const char* rangeName(int8_t rssi) {
    if (rssi >= -58) return "NEAR";
    if (rssi >= -72) return "MID";
    return "FAR";
}

uint16_t bearingDeg(const uint8_t mac[6]) {
    uint32_t h = 2166136261u;
    for (int i = 0; i < 6; i++) { h ^= mac[i]; h *= 16777619u; }
    return (uint16_t)(h % 360u);
}

void begin() {
    if (s_open) s_prefs.end();
    s_open = s_prefs.begin("radar", false);
    clearCams();
    s_began = true;
    s_dirty = false;
    s_saveAt = 0;
    s_lastSaveAt = 0;
    s_scanned = false;
    s_lastScanMs = 0;

    if (!s_open) return;
    const size_t len = s_prefs.getBytesLength("cams");
    if (len != sizeof(Blob)) return;
    Blob b;
    if (s_prefs.getBytes("cams", &b, sizeof b) != sizeof b) return;
    if (b.magic != MAGIC || b.count > MAX_CAMS) return;
    memcpy(s_cams, b.cams, sizeof s_cams);
    s_count = b.count;
    for (uint8_t i = 0; i < MAX_CAMS; i++) s_saveSeen[i] = s_cams[i].lastSeen;
}

uint8_t count() { return s_count; }

const Cam* at(uint8_t idx) {
    return idx < s_count ? &s_cams[idx] : nullptr;
}

int8_t find(const uint8_t mac[6]) {
    for (uint8_t i = 0; i < s_count; i++)
        if (!memcmp(s_cams[i].mac, mac, 6)) return (int8_t)i;
    return -1;
}

void note(const uint8_t mac[6], int8_t rssi, uint8_t conf, uint8_t channel,
          const char* label, uint32_t nowMs, bool addHit) {
    if (!mac) return;
    int idx = find(mac);
    bool changed = false;
    if (idx < 0) {
        // A new camera goes in at the front and pushes the oldest out.
        const uint8_t keep = s_count < MAX_CAMS ? (uint8_t)(s_count + 1) : MAX_CAMS;
        for (uint8_t i = keep - 1; i > 0; i--) { s_cams[i] = s_cams[i - 1]; s_saveSeen[i] = s_saveSeen[i - 1]; }
        s_count = keep;
        memset(&s_cams[0], 0, sizeof(Cam));
        s_saveSeen[0] = 0;
        memcpy(s_cams[0].mac, mac, 6);
        s_cams[0].bestRssi = rssi;   // not 0 dBm: a new camera's best IS this reading
        idx = 0;
        addHit = true;         // a camera never logged before is a pickup
        changed = true;
    } else if (addHit && idx > 0) {
        // Picked up again: back to the top of the log.
        const Cam tmp = s_cams[idx];
        const uint32_t tmpSeen = s_saveSeen[idx];
        for (int i = idx; i > 0; i--) { s_cams[i] = s_cams[i - 1]; s_saveSeen[i] = s_saveSeen[i - 1]; }
        s_cams[0] = tmp;
        s_saveSeen[0] = tmpSeen;
        idx = 0;
    }
    Cam& c = s_cams[idx];
    const bool hadFirst = c.firstSeen != 0;
    if (addHit) {
        if (c.hits < 255) c.hits++;
        changed = true;
    }
    if (rssi > c.bestRssi) {
        c.bestRssi = rssi;
        changed = true;
    }
    c.lastRssi = rssi;
    c.conf      = conf;
    c.channel   = channel;
    if (label && label[0]) {
        const bool wasEmpty = c.label[0] == '\0';
        snprintf(c.label, sizeof c.label, "%s", label);
        if (wasEmpty && c.label[0]) changed = true;
    }
    const uint32_t epoch = epochNow();
    if (epoch && c.lastSeen != epoch) {
        c.lastSeen = epoch;
        if (!c.firstSeen) c.firstSeen = epoch;
        // The clock becoming known is worth writing home about; every
        // second of "last seen" is not. Write it again only when the stored
        // value is LAST_SEEN_SAVE_S behind (or a reboot left it claiming to
        // be in the future), so the log stays fresh without wearing the flash.
        const int32_t age = (int32_t)epoch - (int32_t)s_saveSeen[idx];
        if (!hadFirst && c.firstSeen) changed = true;
        else if (s_saveSeen[idx] == 0 || age >= (int32_t)LAST_SEEN_SAVE_S || age < 0) changed = true;
    }
    if (changed) markDirty(nowMs);
}

void tick(const DetectionEngine& eng, uint32_t nowMs) {
    if (!s_began) return;
    if (!s_scanned || (uint32_t)(nowMs - s_lastScanMs) >= SCAN_MS) {
        s_scanned = true;
        s_lastScanMs = nowMs;
        const uint8_t n = eng.logCount();
        for (uint8_t i = 0; i < n; i++) {
            const Detection* d = eng.logAt(i);
            if (!d || !d->active || !isFlockTarget(d->type)) continue;
            // Seen within OBS_GAP_MS: a refresh of the same stay. Otherwise
            // this is a fresh pickup and counts a hit.
            const bool isNew = !obsRecent(d->mac, nowMs);
            obsNote(d->mac, nowMs);
            const char* v = vendorText(*d);
            note(d->mac, d->rssi, (uint8_t)d->conf, d->channel,
                 v[0] ? v : detectionTypeName(d->type), nowMs, isNew);
        }
    }
    tick(nowMs);
}

void tick(uint32_t nowMs) {
    if (!s_dirty) return;
    if ((int32_t)(nowMs - s_saveAt) < 0) return;
    uint32_t due = s_saveAt;
    if (s_lastSaveAt && (int32_t)(s_lastSaveAt + SAVE_MIN_INTERVAL_MS - due) > 0)
        due = s_lastSaveAt + SAVE_MIN_INTERVAL_MS;
    if ((int32_t)(nowMs - due) < 0) {
        s_saveAt = due;
        return;
    }
    s_dirty = false;
    s_saveAt = 0;
    s_lastSaveAt = nowMs;
    save();
}

void reset() {
    clearCams();
    s_dirty = false;
    s_saveAt = 0;
    s_lastSaveAt = 0;
    save();
}

}  // namespace Radar
