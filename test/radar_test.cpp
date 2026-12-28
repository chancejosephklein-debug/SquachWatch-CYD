// SquachWatch-CYD — RADAR's Flock camera log.
//
// What this guards: a Flock pickup is recorded once per stay (a new sighting
// after a gap counts a hit; the once-a-second refresh does not), the
// strongest signal ever heard is kept, the newest pickup sits at the front,
// the log caps at twelve cameras by dropping the oldest, and the whole log
// survives a reboot through the Preferences shim (which is why the sim's line
// buffer was widened: 392 bytes is 784 hex characters).
#include "test_util.h"
#include "radar.h"
#include "detection.h"
#include "clock.h"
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

    suite("Twelve cameras, oldest dropped");
    Radar::reset();
    for (uint8_t i = 0; i < 14; i++) {
        uint8_t m[6] = { 0xAA, 0x00, 0x00, 0x00, 0x00, i };
        Radar::note(m, (int8_t)(-60 - i), 2, 6, "Flock-X", 100000 + i);
    }
    ck("capped at twelve", Radar::count() == Radar::MAX_CAMS);
    {
        const uint8_t m0[6] = { 0xAA, 0, 0, 0, 0, 0 };
        const uint8_t m1[6] = { 0xAA, 0, 0, 0, 0, 1 };
        const uint8_t m2[6] = { 0xAA, 0, 0, 0, 0, 2 };
        const uint8_t m13[6] = { 0xAA, 0, 0, 0, 0, 13 };
        ck("the two oldest are gone", Radar::find(m0) < 0 && Radar::find(m1) < 0);
        ck("newest first, oldest kept last", Radar::find(m13) == 0 && Radar::find(m2) == Radar::MAX_CAMS - 1);
    }
    Radar::tick(104013);          // past the save delay
    Radar::begin();               // as a reboot does: 392 bytes out and back
    ck("all twelve survive a reboot", Radar::count() == Radar::MAX_CAMS);
    {
        const uint8_t m13[6] = { 0xAA, 0, 0, 0, 0, 13 };
        const uint8_t m2[6] = { 0xAA, 0, 0, 0, 0, 2 };
        ck("in the same order", Radar::find(m13) == 0 && Radar::find(m2) == Radar::MAX_CAMS - 1);
        ck("with their best signals", Radar::at(0)->bestRssi == -73 && Radar::at(11)->bestRssi == -62);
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

    std::filesystem::remove_all(dir);
    return report();
}
