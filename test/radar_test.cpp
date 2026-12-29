// SquachWatch-CYD — RADAR's Flock camera log.
//
// What this guards: a Flock pickup is recorded once per stay (a new sighting
// after a gap counts a hit; the once-a-second refresh does not), the
// strongest signal ever heard is kept, the newest pickup sits at the front,
// the log caps at 24 cameras by dropping the oldest, and the whole log
// survives a reboot through the Preferences shim (which is why the sim's line
// buffer was widened: 976 bytes is 1952 hex characters). It also covers the
// RDL1 -> RDL2 conversion, positions, the NEW mark, the last view, the
// geometry helpers and the CSV export.
#include "test_util.h"
#include "radar.h"
#include "detection.h"
#include "clock.h"
#include "gnss.h"
#include <Arduino.h>
#include <Preferences.h>
#include <filesystem>
#include <stdlib.h>
#include <string.h>

namespace Clock {
bool     g_set   = true;
uint32_t g_epoch = 1789560000u;   // 2026-09-16 around noon UTC
bool     isSet()    { return g_set; }
uint32_t nowEpoch() { return g_set ? g_epoch : 0; }
uint32_t localDay() { return g_epoch / 86400u; }
uint8_t  hour()     { return 12; }
}

static const uint8_t MAC_A[6] = { 0xB4, 0x1E, 0x52, 0x4F, 0x2A, 0x9C };
static const uint8_t MAC_B[6] = { 0xF4, 0x8C, 0x50, 0x1A, 0x77, 0x3B };

static void addEngine(DetectionEngine& eng, uint8_t id, DetectionType ty,
                      const char* vendor, int8_t rssi) {
    Detection d{};
    d.mac[0] = 0x02; d.mac[5] = id;
    d.rssi = rssi; d.channel = 6; d.type = ty;
    d.conf = Confidence::HIGH_CONF;
    d.vendor = vendor;
    snprintf(d.name, sizeof d.name, "%s", vendor);
    d.firstSeen = d.lastSeen = millis();
    d.hits = 1;
    d.active = true;
    eng.postBle(d);
}

static Detection* engineFlock(DetectionEngine& eng) {
    const uint8_t mac[6] = { 0x02, 0, 0, 0, 0, 1 };
    for (uint8_t i = 0; i < eng.logCount(); i++) {
        Detection* d = const_cast<Detection*>(eng.logAt(i));
        if (d && !memcmp(d->mac, mac, 6)) return d;
    }
    return nullptr;
}

int main() {
    const char* dir = "radar_test_nvs";
    std::filesystem::remove_all(dir);
    std::filesystem::create_directory(dir);
    setenv("SQUACHSIM_NVS", dir, 1);
    SimClock::virtualTime = true;
    SimClock::nowMs = 500000;

    suite("Targets and geometry helpers");
    ck("FLOCK is the log target", Radar::isFlockTarget(DetectionType::FLOCK) && !Radar::isPoliceTarget(DetectionType::FLOCK));
    ck("AXON, ALPR and RAVEN are police radios",
       Radar::isPoliceTarget(DetectionType::AXON) && Radar::isPoliceTarget(DetectionType::ALPR) &&
       Radar::isPoliceTarget(DetectionType::RAVEN) && !Radar::isFlockTarget(DetectionType::AXON));
    ck("an AirTag is neither", !Radar::isTarget(DetectionType::AIRTAG) && !Radar::isTarget(DetectionType::META));
    ck("every target is one or the other",
       Radar::isTarget(DetectionType::FLOCK) && Radar::isTarget(DetectionType::ALPR) && Radar::isTarget(DetectionType::RAVEN));
    ck("no signal reads 0 m", Radar::rangeM(0) == 0);
    ck("range grows as the signal falls",
       Radar::rangeM(-45) >= 1 && Radar::rangeM(-55) > Radar::rangeM(-45) &&
       Radar::rangeM(-70) > Radar::rangeM(-55) && Radar::rangeM(-90) > Radar::rangeM(-70) &&
       Radar::rangeM(-110) == Radar::rangeM(-100));
    ck("bands are NEAR, MID, FAR", !strcmp(Radar::rangeName(-55), "NEAR") &&
       !strcmp(Radar::rangeName(-65), "MID") && !strcmp(Radar::rangeName(-85), "FAR"));
    ck("bearing is fixed per camera, 0..359, and not all the same",
       Radar::bearingDeg(MAC_A) == Radar::bearingDeg(MAC_A) && Radar::bearingDeg(MAC_A) < 360 &&
       Radar::bearingDeg(MAC_B) < 360 && Radar::bearingDeg(MAC_A) != Radar::bearingDeg(MAC_B));

    Radar::begin();

    suite("A fresh board");
    ck("no cameras", Radar::count() == 0 && Radar::at(0) == nullptr);
    ck("and none found", Radar::find(MAC_A) < 0);

    suite("Pickups, best signal and hits");
    Radar::note(MAC_A, -70, 2, 6, "Flock-MA-L", 1000);
    {
        const Radar::Cam* c = Radar::at(0);
        ck("one camera, first pickup", Radar::count() == 1 && c && Radar::find(MAC_A) == 0);
        ck("stamped with the clock", c->firstSeen == Clock::g_epoch && c->lastSeen == Clock::g_epoch);
        ck("best and last are the first reading", c->bestRssi == -70 && c->lastRssi == -70);
        ck("one hit, label kept", c->hits == 1 && !strcmp(c->label, "Flock-MA-L") && c->channel == 6 && c->conf == 2);
    }
    Radar::note(MAC_A, -55, 1, 11, nullptr, 2000);
    {
        const Radar::Cam* c = Radar::at(0);
        ck("a new sighting adds a hit", c->hits == 2);
        ck("stronger signal becomes the best", c->bestRssi == -55 && c->lastRssi == -55);
        ck("channel and confidence follow it", c->channel == 11 && c->conf == 1);
        ck("no label does not wipe the old one", !strcmp(c->label, "Flock-MA-L"));
    }
    Radar::note(MAC_A, -80, 2, 11, "Flock-MA-L", 3000, false);
    {
        const Radar::Cam* c = Radar::at(0);
        ck("a passive refresh is not a pickup", c->hits == 2);
        ck("but last follows it and best does not", c->lastRssi == -80 && c->bestRssi == -55);
    }

    suite("Newest pickup first");
    Radar::note(MAC_B, -60, 2, 1, "Flock-Setup", 4000);
    ck("B is at the front", Radar::count() == 2 && Radar::find(MAC_B) == 0 && Radar::find(MAC_A) == 1);
    Radar::note(MAC_A, -50, 2, 6, "Flock-MA-L", 5000);
    ck("picked up again, A is back in front", Radar::find(MAC_A) == 0 && Radar::find(MAC_B) == 1);
    ck("and its hits went up", Radar::at(0)->hits == 3 && Radar::at(0)->bestRssi == -50);

    suite("No clock: signal kept, stamps stay empty");
    Clock::g_set = false;
    const uint8_t MAC_C[6] = { 0x10, 0x20, 0x30, 0x40, 0x50, 0x60 };
    Radar::note(MAC_C, -64, 2, 6, "Flock-NC", 6000);
    ck("a fresh camera is logged without a clock", Radar::find(MAC_C) == 0 && Radar::at(0)->bestRssi == -64 && Radar::at(0)->hits == 1);
    Radar::note(MAC_C, -66, 2, 6, "Flock-NC", 7000);
    ck("best stays the stronger of the two", Radar::at(0)->bestRssi == -64 && Radar::at(0)->hits == 2);
    ck("no epoch is invented", Radar::at(0)->firstSeen == 0 && Radar::at(0)->lastSeen == 0);
    Clock::g_set = true;

    suite("Twenty-four cameras, oldest dropped");
    ck("the cap is 24", Radar::MAX_CAMS == 24);
    Radar::reset();
    for (uint8_t i = 0; i < 26; i++) {
        uint8_t m[6] = { 0xAA, 0x00, 0x00, 0x00, 0x00, i };
        Radar::note(m, (int8_t)(-55 - i), 2, 6, "Flock-X", 100000 + i);
    }
    ck("capped at 24", Radar::count() == Radar::MAX_CAMS);
    {
        const uint8_t m0[6] = { 0xAA, 0, 0, 0, 0, 0 };
        const uint8_t m1[6] = { 0xAA, 0, 0, 0, 0, 1 };
        const uint8_t m2[6] = { 0xAA, 0, 0, 0, 0, 2 };
        const uint8_t m25[6] = { 0xAA, 0, 0, 0, 0, 25 };
        ck("the two oldest are gone", Radar::find(m0) < 0 && Radar::find(m1) < 0);
        ck("newest first, oldest kept last", Radar::find(m25) == 0 && Radar::find(m2) == Radar::MAX_CAMS - 1);
    }
    Radar::tick(126013);          // past the save delay
    {
        Preferences p;
        p.begin("radar", true);
        ck("the stored blob is 976 bytes", p.getBytesLength("cams") == 976);
        p.end();
    }
    Radar::begin();               // as a reboot does: 976 bytes out and back
    ck("all 24 survive a reboot", Radar::count() == Radar::MAX_CAMS);
    {
        const uint8_t m25[6] = { 0xAA, 0, 0, 0, 0, 25 };
        const uint8_t m2[6] = { 0xAA, 0, 0, 0, 0, 2 };
        ck("in the same order", Radar::find(m25) == 0 && Radar::find(m2) == Radar::MAX_CAMS - 1);
        ck("with their best signals", Radar::at(0)->bestRssi == -80 && Radar::at(Radar::MAX_CAMS - 1)->bestRssi == -57);
        ck("and their labels", !strcmp(Radar::at(0)->label, "Flock-X"));
    }

    suite("Reset");
    Radar::reset();
    ck("empty at once", Radar::count() == 0);
    Radar::begin();
    ck("and still empty after a reboot", Radar::count() == 0);

    suite("tick() picks up Flock from the engine");
    DetectionEngine eng;
    eng.init();
    addEngine(eng, 1, DetectionType::FLOCK, "Flock-MA-L", -64);
    addEngine(eng, 2, DetectionType::AXON, "Axon", -52);
    addEngine(eng, 3, DetectionType::RAVEN, "ShotSpotter", -70);
    addEngine(eng, 4, DetectionType::ALPR, "ALPR-Mtrla", -66);
    Radar::tick(eng, 500000);
    ck("only the Flock is logged", Radar::count() == 1);
    {
        const Radar::Cam* c = Radar::at(0);
        ck("with its reading and label", c && c->bestRssi == -64 && c->hits == 1 && !strcmp(c->label, "Flock-MA-L"));
        ck("and its first/last stamp", c && c->firstSeen == Clock::g_epoch && c->lastSeen == Clock::g_epoch);
    }
    ck("a police radio is not in the log", Radar::find((const uint8_t[]){ 0x02, 0, 0, 0, 0, 2 }) < 0);

    suite("tick() adds a hit only after the gap");
    ck("the Flock row is in the engine", engineFlock(eng) != nullptr);
    if (engineFlock(eng)) engineFlock(eng)->rssi = -58;
    Radar::tick(eng, 501000);     // one second on: same stay
    {
        const Radar::Cam* c = Radar::at(0);
        ck("still one hit", c->hits == 1);
        ck("best moved closer", c->bestRssi == -58 && c->lastRssi == -58);
    }
    Clock::g_epoch += 60;
    if (engineFlock(eng)) engineFlock(eng)->rssi = -70;
    Radar::tick(eng, 520000);     // nineteen seconds on: a fresh pickup
    ck("nineteen seconds later it counts again", Radar::at(0)->hits == 2 && Radar::at(0)->lastRssi == -70);
    ck("best stays at the closest", Radar::at(0)->bestRssi == -58);
    ck("last seen moved with the clock", Radar::at(0)->lastSeen == Clock::g_epoch);
    Radar::tick(524000);          // the save delay
    Radar::begin();
    ck("the engine-fed log survives a reboot", Radar::count() == 1 && Radar::at(0)->hits == 2 && Radar::at(0)->bestRssi == -58);

    suite("A Bluetooth row is remembered as Bluetooth, a WiFi row as WiFi");
    Radar::reset();
    {
        Detection ble{};
        ble.mac[0] = 0x02; ble.mac[5] = 0x51; ble.rssi = -61; ble.channel = 0;
        ble.type = DetectionType::FLOCK; ble.conf = Confidence::HIGH_CONF;
        ble.vendor = "Flock-BLE"; ble.active = true;
        ble.firstSeen = ble.lastSeen = 600000;
        Radar::observe(ble, 600000);
        const uint8_t m[6] = { 0x02, 0, 0, 0, 0, 0x51 };
        const Radar::Cam* c = Radar::at(0);
        ck("channel 0 marks Bluetooth", Radar::find(m) == 0 && c && c->channel == 0);
        ck("the first observe is one hit", c->hits == 1 && Radar::unseen() == 1);
        Radar::observe(ble, 601000);
        ck("a second observe this soon is only a refresh", Radar::at(0)->hits == 1 && Radar::unseen() == 1);
    }

    suite("Live rows");
    {
        DetectionEngine e2;
        e2.init();
        Detection d{};
        d.mac[0] = 0x02; d.mac[5] = 0x77; d.rssi = -57; d.channel = 6;
        d.type = DetectionType::FLOCK; d.conf = Confidence::HIGH_CONF;
        d.vendor = "Flock-MA-L"; d.active = true;
        d.firstSeen = d.lastSeen = 700000;
        e2.postBle(d);
        Radar::tick(e2, 700000);
        const uint8_t m[6] = { 0x02, 0, 0, 0, 0, 0x77 };
        const int8_t i = Radar::find(m);
        ck("a camera in the engine log is live", i >= 0 && Radar::isLive((uint8_t)i));
        Detection* row = const_cast<Detection*>(e2.logAt(0));
        if (row) row->active = false;
        Radar::tick(e2, 700400);
        ck("one that went quiet is not", i >= 0 && !Radar::isLive((uint8_t)i));
    }

    suite("NEW mark (unseen)");
    Radar::reset();
    ck("reset clears it", Radar::unseen() == 0 && Radar::takeNew() == 0);
    Radar::note(MAC_A, -60, 2, 0, "Flock-A", 800000);
    ck("a new camera is unseen and announced once", Radar::unseen() == 1 && Radar::takeNew() == 1 && Radar::takeNew() == 0);
    Radar::note(MAC_A, -58, 2, 0, "Flock-A", 801000);
    ck("a pickup of a logged camera is not new", Radar::unseen() == 1 && Radar::takeNew() == 0);
    Radar::note(MAC_B, -62, 2, 6, "Flock-B", 802000);
    ck("a second camera counts twice", Radar::unseen() == 2 && Radar::takeNew() == 1);
    Radar::markSeen();
    ck("opening RADAR clears it", Radar::unseen() == 0);
    Radar::note(MAC_C, -64, 2, 6, "Flock-C", 803000);
    Radar::tick(810000);
    Radar::begin();
    ck("and it survives a reboot", Radar::unseen() == 1);
    Radar::reset();
    Radar::note(MAC_A, -60, 2, 0, "Flock-A", 850000);
    Radar::markSeen();            // opened before the loop got to announce it
    ck("opening RADAR also drops a waiting announcement", Radar::unseen() == 0 && Radar::takeNew() == 0);

    suite("Last view and selected camera");
    Radar::reset();
    ck("nothing remembered after a reset", Radar::lastTab() == 0 && !Radar::lastSel(nullptr));
    Radar::note(MAC_A, -60, 2, 0, "Flock-A", 900000);
    Radar::note(MAC_B, -61, 2, 0, "Flock-B", 900100);
    const int8_t ia = Radar::find(MAC_A);
    const uint8_t mAC[6] = { MAC_A[0], MAC_A[1], MAC_A[2], MAC_A[3], MAC_A[4], MAC_A[5] };
    Radar::setLastTab(2);
    Radar::setLastSel(mAC);
    ck("tab and selection kept", Radar::lastTab() == 2);
    Radar::setLastTab(9);
    ck("a bad tab clamps to scan", Radar::lastTab() == 0);
    Radar::setLastTab(1);
    Radar::begin();
    uint8_t got[6] = {0};
    ck("both survive a reboot", Radar::lastTab() == 1 && Radar::lastSel(got) && !memcmp(got, MAC_A, 6));
    ck("and name the right camera", ia >= 0 && Radar::find(got) == ia);

    suite("Positions (GPS or phone fix)");
    Radar::reset();
    Gnss::reset();
    {
        // 27.70 N, 82.00 W; the phone supplies the fix (no GPS on the test board).
        const int32_t lat0 = 277000000, lon0 = -820000000;
        Gnss::phone(lat0, lon0, 5, 1789560000u, 100000);
        Radar::note(MAC_A, -70, 2, 0, "Flock-A", 100000);
        const Radar::Cam* c = Radar::at(0);
        ck("a new camera heard with a fix gets its position", c && Radar::hasPos(*c) && c->lat7 == lat0 && c->lon7 == lon0);
        // A stronger reading at a new place: the position follows the best reading.
        const int32_t lat1 = lat0 + 5000;   // ~55 m north
        Gnss::phone(lat1, lon0, 5, 1789560001u, 101000);
        Radar::note(MAC_A, -52, 2, 0, "Flock-A", 101000);
        ck("a new best updates it", Radar::at(0)->bestRssi == -52 && Radar::at(0)->lat7 == lat1);
        // Weaker: stays where the best was.
        Gnss::phone(lat0, lon0, 5, 1789560002u, 102000);
        Radar::note(MAC_A, -75, 2, 0, "Flock-A", 102000, false);
        ck("a weaker reading leaves it alone", Radar::at(0)->lat7 == lat1);
        // Fix stale (phone fixes last 60 s): a stronger reading adds no position.
        Radar::note(MAC_B, -50, 2, 0, "Flock-B", 200000);
        ck("no fresh fix, no position", Radar::at(0) && !Radar::hasPos(*Radar::at(0)));
        Radar::tick(204000);
        Radar::begin();
        ck("positions survive a reboot", Radar::find(MAC_A) >= 0 && Radar::hasPos(*Radar::at((uint8_t)Radar::find(MAC_A))));
    }
    ck("distance: 0.001 deg of latitude is about 111 m", Radar::geoDistM(0, 0, 10000, 0) >= 110 && Radar::geoDistM(0, 0, 10000, 0) <= 113);
    ck("distance: north-east of a point", Radar::geoDistM(0, 0, 10000, 10000) >= 155 && Radar::geoDistM(0, 0, 10000, 10000) <= 160);
    ck("bearing: north is 0", Radar::geoBearingDeg(0, 0, 10000, 0) == 0);
    ck("bearing: east is 90", Radar::geoBearingDeg(0, 0, 0, 10000) == 90);
    ck("bearing: south is 180", Radar::geoBearingDeg(0, 0, -10000, 0) == 180);
    ck("bearing: west is 270", Radar::geoBearingDeg(0, 0, 0, -10000) == 270);
    ck("nice ring: 60 holds 30, 61 grows to 100", Radar::niceRangeM(0) == 60 && Radar::niceRangeM(30) == 60 && Radar::niceRangeM(61) == 100);
    ck("nice ring: exact and past the table", Radar::niceRangeM(200) == 200 && Radar::niceRangeM(2000000) == 2500000 && Radar::niceRangeM(12000000) == 12000000 && Radar::niceRangeM(13500000) == 14000000);

    suite("CSV export");
    Radar::reset();
    Gnss::reset();
    Gnss::phone(277000000, -820000000, 5, 1789560000u, 300000);
    Radar::note(MAC_A, -64, 2, 0, "Flock-MA-L", 300000);
    {
        char buf[1024];
        const size_t n = Radar::csv(buf, sizeof buf);
        ck("csv returns the length", n > 0 && n == strlen(buf));
        ck("with a header", strstr(buf, "label,mac,best_dbm,last_dbm,hits,channel,first_seen,last_seen,lat,lon,range_m") != nullptr);
        ck("and the camera row", strstr(buf, "Flock-MA-L,B4:1E:52:4F:2A:9C,-64,-64,1,0,") != nullptr);
        ck("with its position", strstr(buf, "27.700000,-82.000000") != nullptr);
        ck("a buffer too small reports 0", Radar::csv(buf, 40) == 0);
    }

    suite("A legacy 12-camera log (RDL1) is converted, not lost");
    Radar::reset();
    {
        struct __attribute__((packed)) Cam1 {
            uint8_t mac[6]; int8_t bestRssi, lastRssi; uint8_t hits, conf, channel, pad;
            uint32_t firstSeen, lastSeen; char label[12];
        };
        struct __attribute__((packed)) Blob1 { uint32_t magic; uint8_t count; uint8_t pad[3]; Cam1 cams[12]; };
        Blob1 b;
        memset(&b, 0, sizeof b);
        b.magic = 0x52444C31u; b.count = 2;
        memcpy(b.cams[0].mac, MAC_A, 6); b.cams[0].bestRssi = -58; b.cams[0].lastRssi = -60;
        b.cams[0].hits = 4; b.cams[0].conf = 2; b.cams[0].channel = 0;
        b.cams[0].firstSeen = 111; b.cams[0].lastSeen = 222; memcpy(b.cams[0].label, "Flock-Old", 9);
        memcpy(b.cams[1].mac, MAC_B, 6); b.cams[1].bestRssi = -66; b.cams[1].lastRssi = -66;
        b.cams[1].hits = 1; b.cams[1].conf = 1; b.cams[1].channel = 6;
        b.cams[1].firstSeen = 333; b.cams[1].lastSeen = 444; memcpy(b.cams[1].label, "Flock-Setup", 11);
        Preferences p;
        p.begin("radar", false);
        p.putBytes("cams", &b, sizeof b);
        p.end();
        Radar::begin();
        ck("both cameras come back", Radar::count() == 2 && Radar::find(MAC_A) == 0 && Radar::find(MAC_B) == 1);
        const Radar::Cam* c = Radar::at(0);
        ck("with their fields", c && c->bestRssi == -58 && c->lastRssi == -60 && c->hits == 4 && c->channel == 0 &&
           c->firstSeen == 111 && c->lastSeen == 222 && !strcmp(c->label, "Flock-Old"));
        ck("no position was invented", !Radar::hasPos(*c));
        Radar::tick(400000);
        Radar::begin();
        ck("the converted log is saved in the new format", Radar::count() == 2 && !strcmp(Radar::at(1)->label, "Flock-Setup"));
    }

    std::filesystem::remove_all(dir);
    return report();
}
