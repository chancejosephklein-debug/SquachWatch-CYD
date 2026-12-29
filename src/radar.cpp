// SquachWatch-CYD — radar log. See include/radar.h.
#include "radar.h"
#include "clock.h"
#include "detection.h"
#include "gnss.h"
#include "sd_log.h"
#include <Arduino.h>
#include <Preferences.h>
#include <math.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

namespace Radar {
namespace {

static const uint32_t MAGIC = 0x52444C32u;   // "RDL2"
static const uint32_t MAGIC1 = 0x52444C31u;  // "RDL1", the 12-camera log
static const uint32_t SAVE_AFTER_MS = 4000;  // as FieldStats: a burst of
static const uint32_t SAVE_MIN_INTERVAL_MS = 60000;   // picks makes one write
static const uint32_t SCAN_MS = 300;         // walk the engine's live list this often
static const uint32_t OBS_GAP_MS = 12000;    // unseen this long: the next sighting is a new pickup
static const uint32_t LAST_SEEN_SAVE_S = 180; // "last seen" is written when this stale, not every second

// 976 bytes; the sim's line-based NVS shim holds 2048 characters a line,
// which is 1024 bytes of hex. Checked at compile time so a field added here
// cannot quietly stop the blob loading.
struct __attribute__((packed)) Blob {
    uint32_t magic;
    uint8_t  count;
    uint8_t  unseen;      // new cameras since RADAR was last opened
    uint8_t  lastTab;     // RADAR view last left on (0 scan, 1 logs, 2 map)
    uint8_t  pad;
    uint8_t  selMac[6];   // camera last selected on the map, 0 = none
    uint8_t  pad2[2];
    Cam      cams[MAX_CAMS];
};
static_assert(sizeof(Cam) == 40, "Radar::Cam must stay 40 bytes");
static_assert(sizeof(Blob) == 16 + 40 * MAX_CAMS, "Radar blob size");

// The first log format: 12 cameras, 32 bytes each, no position, no unseen
// count. Loaded once and converted so an existing log is not lost.
struct __attribute__((packed)) Cam1 {
    uint8_t  mac[6];
    int8_t   bestRssi;
    int8_t   lastRssi;
    uint8_t  hits;
    uint8_t  conf;
    uint8_t  channel;
    uint8_t  pad;
    uint32_t firstSeen;
    uint32_t lastSeen;
    char     label[12];
};
struct __attribute__((packed)) Blob1 {
    uint32_t magic;
    uint8_t  count;
    uint8_t  pad[3];
    Cam1     cams[12];
};
static_assert(sizeof(Blob1) == 8 + 32 * 12, "legacy radar blob size");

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
bool     s_live[MAX_CAMS];       // in the engine's live list as of the last scan
bool     s_scanned = false;
uint32_t s_lastScanMs = 0;
Obs      s_obs[OBS_N];
uint8_t  s_obsNext = 0;
uint8_t  s_unseen = 0;
uint8_t  s_lastTab = 0;
uint8_t  s_selMac[6] = {0};
uint8_t  s_newPending = 0;
SdLog*   s_sd = nullptr;

void clearCams() {
    s_count = 0;
    memset(s_cams, 0, sizeof s_cams);
    memset(s_saveSeen, 0, sizeof s_saveSeen);
    memset(s_live, 0, sizeof s_live);
    memset(s_obs, 0, sizeof s_obs);
    s_obsNext = 0;
}

void save() {
    if (!s_open) return;
    Blob b;
    memset(&b, 0, sizeof b);
    b.magic = MAGIC;
    b.count = s_count;
    b.unseen = s_unseen;
    b.lastTab = s_lastTab;
    memcpy(b.selMac, s_selMac, 6);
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

bool hasNoCase(const char* s, const char* word) {
    if (!s || !word) return false;
    const size_t n = strlen(word);
    for (; *s; s++) {
        size_t i = 0;
        while (i < n && s[i] && (char)((s[i] >= 'a' && s[i] <= 'z') ? s[i] - 32 : s[i]) ==
                                    (char)((word[i] >= 'a' && word[i] <= 'z') ? word[i] - 32 : word[i])) i++;
        if (i == n) return true;
    }
    return false;
}

const double PI_D = 3.14159265358979323846;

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

bool hasPos(const Cam& c) { return (c.flags & FLAG_POS) != 0 && (c.lat7 || c.lon7); }

uint32_t geoDistM(int32_t latA, int32_t lonA, int32_t latB, int32_t lonB) {
    const double dLat = (double)(latB - latA) * 1e-7 * 111320.0;
    const double dLon = (double)(lonB - lonA) * 1e-7 * 111320.0 * cos((double)latA * 1e-7 * PI_D / 180.0);
    const double d = sqrt(dLat * dLat + dLon * dLon);
    return (uint32_t)(d + 0.5);
}

uint16_t geoBearingDeg(int32_t latA, int32_t lonA, int32_t latB, int32_t lonB) {
    const double dLat = (double)(latB - latA) * 1e-7 * 111320.0;
    const double dLon = (double)(lonB - lonA) * 1e-7 * 111320.0 * cos((double)latA * 1e-7 * PI_D / 180.0);
    double b = atan2(dLon, dLat) * 180.0 / PI_D;
    if (b < 0) b += 360.0;
    int d = (int)(b + 0.5);
    if (d >= 360) d -= 360;
    return (uint16_t)d;
}

uint32_t niceRangeM(uint32_t m) {
    static const uint32_t R[] = { 60, 100, 200, 400, 800, 1500, 3000, 6000, 12000,
                                  25000, 50000, 100000, 200000, 500000, 1000000,
                                  2500000, 5000000, 10000000 };
    for (uint8_t i = 0; i < sizeof R / sizeof R[0]; i++) if (m <= R[i]) return R[i];
    return ((m + 999999u) / 1000000u) * 1000000u;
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
    s_unseen = 0;
    s_lastTab = 0;
    memset(s_selMac, 0, sizeof s_selMac);
    s_newPending = 0;

    if (!s_open) return;
    const size_t len = s_prefs.getBytesLength("cams");
    if (len == sizeof(Blob)) {
        Blob b;
        if (s_prefs.getBytes("cams", &b, sizeof b) != sizeof b) return;
        if (b.magic != MAGIC || b.count > MAX_CAMS) return;
        memcpy(s_cams, b.cams, sizeof s_cams);
        s_count = b.count;
        s_unseen = b.unseen;
        s_lastTab = b.lastTab > 2 ? 0 : b.lastTab;
        memcpy(s_selMac, b.selMac, 6);
    } else if (len == sizeof(Blob1)) {
        Blob1 b;
        if (s_prefs.getBytes("cams", &b, sizeof b) != sizeof b) return;
        if (b.magic != MAGIC1 || b.count > 12) return;
        for (uint8_t i = 0; i < b.count; i++) {
            const Cam1& o = b.cams[i];
            Cam& c = s_cams[i];
            memcpy(c.mac, o.mac, 6);
            c.bestRssi = o.bestRssi;
            c.lastRssi = o.lastRssi;
            c.hits = o.hits;
            c.conf = o.conf;
            c.channel = o.channel;
            c.firstSeen = o.firstSeen;
            c.lastSeen = o.lastSeen;
            memcpy(c.label, o.label, sizeof c.label);
            c.label[sizeof c.label - 1] = 0;
        }
        s_count = b.count;
        s_dirty = true;          // so the next tick rewrites it in the new shape
        s_saveAt = 1;
    } else {
        return;
    }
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

bool isLive(uint8_t idx) { return idx < s_count && s_live[idx]; }

uint8_t unseen() { return s_unseen; }

void markSeen() {
    s_newPending = 0;             // seen is seen: no toast for it later
    if (!s_unseen) return;
    s_unseen = 0;
    save();
}

uint8_t takeNew() {
    const uint8_t n = s_newPending;
    s_newPending = 0;
    return n;
}

uint8_t lastTab() { return s_lastTab; }

void setLastTab(uint8_t tab) {
    if (tab > 2) tab = 0;
    if (s_lastTab == tab) return;
    s_lastTab = tab;
    save();
}

bool lastSel(uint8_t mac[6]) {
    static const uint8_t Z[6] = {0, 0, 0, 0, 0, 0};
    if (!memcmp(s_selMac, Z, 6)) return false;
    if (mac) memcpy(mac, s_selMac, 6);
    return true;
}

void setLastSel(const uint8_t mac[6]) {
    if (mac && !memcmp(s_selMac, mac, 6)) return;
    if (mac) memcpy(s_selMac, mac, 6);
    else     memset(s_selMac, 0, 6);
    save();
}

void note(const uint8_t mac[6], int8_t rssi, uint8_t conf, uint8_t channel,
          const char* label, uint32_t nowMs, bool addHit) {
    if (!mac) return;
    int idx = find(mac);
    bool changed = false;
    bool newBest = false;
    if (idx < 0) {
        // A new camera goes in at the front and pushes the oldest out.
        const uint8_t keep = s_count < MAX_CAMS ? (uint8_t)(s_count + 1) : MAX_CAMS;
        for (uint8_t i = keep - 1; i > 0; i--) {
            s_cams[i] = s_cams[i - 1];
            s_saveSeen[i] = s_saveSeen[i - 1];
            s_live[i] = s_live[i - 1];
        }
        s_count = keep;
        memset(&s_cams[0], 0, sizeof(Cam));
        memcpy(s_cams[0].mac, mac, 6);
        s_saveSeen[0] = 0;
        s_live[0] = false;
        s_cams[0].bestRssi = rssi;   // not 0 dBm: a new camera's best IS this reading
        idx = 0;
        addHit = true;         // a camera never logged before is a pickup
        newBest = true;
        changed = true;
        if (s_unseen < 255) s_unseen++;
        if (s_newPending < 255) s_newPending++;
    } else if (addHit && idx > 0) {
        // Picked up again: back to the top of the log.
        const Cam tmp = s_cams[idx];
        const uint32_t tmpSeen = s_saveSeen[idx];
        const bool tmpLive = s_live[idx];
        for (int i = idx; i > 0; i--) {
            s_cams[i] = s_cams[i - 1];
            s_saveSeen[i] = s_saveSeen[i - 1];
            s_live[i] = s_live[i - 1];
        }
        s_cams[0] = tmp;
        s_saveSeen[0] = tmpSeen;
        s_live[0] = tmpLive;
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
        newBest = true;
        changed = true;
    }
    c.lastRssi = rssi;
    c.conf      = conf;
    c.channel   = channel;
    if (label && label[0]) {
        const bool wasEmpty = c.label[0] == '\0';
        char tmp[12];
        snprintf(tmp, sizeof tmp, "%s", label);
        if (strcmp(c.label, tmp) != 0) {
            memcpy(c.label, tmp, sizeof c.label);
            if (wasEmpty && c.label[0]) changed = true;
        }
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
    // Where the camera was heard best: at its first sighting and whenever
    // it gets stronger, if the board has a position right now (its own GPS
    // or the phone's). Best signal is the closest the board got to it.
    if (newBest && Gnss::fresh(nowMs)) {
        const Gnss::Fix& f = Gnss::fix();
        if (!hasPos(c) || c.lat7 != f.lat7 || c.lon7 != f.lon7) {
            c.lat7 = f.lat7;
            c.lon7 = f.lon7;
            c.flags |= FLAG_POS;
            changed = true;
        }
    }
    if (changed) markDirty(nowMs);
}

void observe(const Detection& d, uint32_t nowMs) {
    if (!d.active || !isFlockTarget(d.type)) return;
    // Seen within OBS_GAP_MS: a refresh of the same stay. Otherwise this is
    // a fresh pickup and counts a hit.
    const bool isNew = !obsRecent(d.mac, nowMs);
    obsNote(d.mac, nowMs);
    const char* v = vendorText(d);
    note(d.mac, d.rssi, (uint8_t)d.conf, d.channel,
         v[0] ? v : detectionTypeName(d.type), nowMs, isNew);
}

void tick(DetectionEngine& eng, uint32_t nowMs) {
    if (!s_began) return;
    s_sd = &eng.sd();
    if (!s_scanned || (uint32_t)(nowMs - s_lastScanMs) >= SCAN_MS) {
        s_scanned = true;
        s_lastScanMs = nowMs;
        memset(s_live, 0, sizeof s_live);
        const uint8_t n = eng.logCount();
        for (uint8_t i = 0; i < n; i++) {
            const Detection* d = eng.logAt(i);
            if (!d || !d->active || !isFlockTarget(d->type)) continue;
            observe(*d, nowMs);
            const int8_t idx = find(d->mac);
            if (idx >= 0) s_live[idx] = true;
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
    s_unseen = 0;
    s_newPending = 0;
    memset(s_selMac, 0, sizeof s_selMac);
    s_dirty = false;
    s_saveAt = 0;
    s_lastSaveAt = 0;
    save();
}

size_t csv(char* out, size_t cap) {
    if (!out || cap < 64) return 0;
    size_t used = 0;
    auto add = [&](const char* fmt, ...) -> bool {
        va_list ap;
        va_start(ap, fmt);
        const int w = vsnprintf(out + used, cap - used, fmt, ap);
        va_end(ap);
        if (w < 0 || (size_t)w >= cap - used) { out[0] = 0; used = 0; return false; }
        used += (size_t)w;
        return true;
    };
    if (!add("label,mac,best_dbm,last_dbm,hits,channel,first_seen,last_seen,lat,lon,range_m\n")) return 0;
    for (uint8_t i = 0; i < s_count; i++) {
        const Cam& c = s_cams[i];
        char mac[20], pos[40] = "";
        snprintf(mac, sizeof mac, "%02X:%02X:%02X:%02X:%02X:%02X",
                 c.mac[0], c.mac[1], c.mac[2], c.mac[3], c.mac[4], c.mac[5]);
        if (hasPos(c)) snprintf(pos, sizeof pos, "%.6f,%.6f", (double)c.lat7 * 1e-7, (double)c.lon7 * 1e-7);
        if (!add("%s,%s,%d,%d,%u,%u,%lu,%lu,%s,%u\n", c.label, mac, (int)c.bestRssi, (int)c.lastRssi,
                 (unsigned)c.hits, (unsigned)c.channel, (unsigned long)c.firstSeen, (unsigned long)c.lastSeen,
                 pos, (unsigned)rangeM(c.bestRssi)))
            return 0;
    }
    return used;
}

void console(const char* line) {
    if (hasNoCase(line, "CSV")) {
        char* buf = (char*)malloc(8192);
        if (!buf) { Serial.println("[radar] out of memory for the CSV"); return; }
        const size_t n = csv(buf, 8192);
        if (!n) { Serial.println("[radar] CSV failed: buffer too small"); free(buf); return; }
        if (s_sd && s_sd->writeText("radar.csv", buf))
            Serial.printf("[radar] wrote %u cams to the card: radar.csv (%u bytes)\n", (unsigned)s_count, (unsigned)n);
        else
            Serial.println("[radar] no card: CSV not written (card absent or not mounted)");
        free(buf);
        return;
    }
    Serial.printf("[radar] %u cams (unseen %u)\n", (unsigned)s_count, (unsigned)s_unseen);
    for (uint8_t i = 0; i < s_count; i++) {
        const Cam& c = s_cams[i];
        Serial.printf("[radar] %u %s %02X:%02X:%02X:%02X:%02X:%02X best=%d last=%d hits=%u ch=%u%s%s live=%u\n",
                      (unsigned)(i + 1), c.label[0] ? c.label : "FLOCK",
                      c.mac[0], c.mac[1], c.mac[2], c.mac[3], c.mac[4], c.mac[5],
                      (int)c.bestRssi, (int)c.lastRssi, (unsigned)c.hits, (unsigned)c.channel,
                      c.channel == 0 ? " (ble)" : " (wifi)", "", s_live[i] ? 1u : 0u);
        if (hasPos(c))
            Serial.printf("[radar]    pos %.6f,%.6f\n", (double)c.lat7 * 1e-7, (double)c.lon7 * 1e-7);
    }
}

}  // namespace Radar
