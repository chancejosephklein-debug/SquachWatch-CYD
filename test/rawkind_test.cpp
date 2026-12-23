// SquachWatch-CYD — the raw BLE scan's phone labels (rawBleKindOf in
// include/detection.h): what an unnamed device's advert says it is.
#include "test_util.h"
#include "detection.h"
#include <cstring>

#define KIND(arr) rawBleKindOf(arr, sizeof arr)

int main() {
    suite("Apple Continuity");
    const uint8_t nearby[]  = { 0x02, 0x01, 0x1A, 0x0A, 0xFF, 0x4C, 0x00, 0x10, 0x05, 0x03, 0x1C, 0x12, 0x34, 0x56 };
    const uint8_t handoff[] = { 0x0F, 0xFF, 0x4C, 0x00, 0x0C, 0x0E, 0x00, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13 };
    const uint8_t airpods[] = { 0x0B, 0xFF, 0x4C, 0x00, 0x07, 0x06, 0x01, 0x0E, 0x20, 0x55, 0xAA, 0x01 };
    const uint8_t findmy[]  = { 0x05, 0xFF, 0x4C, 0x00, 0x12, 0x00 };
    // Find My first, then Nearby Info in the same advert: the phone wins.
    const uint8_t both[]    = { 0x0A, 0xFF, 0x4C, 0x00, 0x12, 0x00, 0x10, 0x03, 0x01, 0x02, 0x03 };
    ck("Nearby Info is an iPhone", KIND(nearby) == RAW_KIND_IPHONE);
    ck("Handoff is an iPhone", KIND(handoff) == RAW_KIND_IPHONE);
    ck("proximity pairing is AirPods", KIND(airpods) == RAW_KIND_AIRPODS);
    ck("Find My alone is just Apple", KIND(findmy) == RAW_KIND_APPLE);
    ck("the phone outranks Find My in one advert", KIND(both) == RAW_KIND_IPHONE);

    suite("Android and Samsung");
    const uint8_t uuidList[] = { 0x02, 0x01, 0x06, 0x05, 0x03, 0x0F, 0x18, 0xF3, 0xFE };
    const uint8_t svcData[]  = { 0x05, 0x16, 0xF3, 0xFE, 0x01, 0x02 };
    const uint8_t otherSvc[] = { 0x05, 0x16, 0x2C, 0xFE, 0xF3, 0xFE };   // Fast Pair, 0xFEF3 only in its data
    const uint8_t galaxy[]   = { 0x07, 0xFF, 0x75, 0x00, 0x42, 0x09, 0x01, 0x02 };
    ck("0xFEF3 in a UUID list is Android", KIND(uuidList) == RAW_KIND_ANDROID);
    ck("0xFEF3 service data is Android", KIND(svcData) == RAW_KIND_ANDROID);
    ck("service data's own UUID only, not its payload", KIND(otherSvc) == RAW_KIND_NONE);
    ck("Samsung's company ID", KIND(galaxy) == RAW_KIND_SAMSUNG);

    suite("Nothing to go on, and broken adverts");
    const uint8_t flags[]    = { 0x02, 0x01, 0x06 };
    const uint8_t cut[]      = { 0x0A, 0xFF, 0x4C, 0x00, 0x10 };          // says 10 bytes, has 4
    const uint8_t badTlv[]   = { 0x06, 0xFF, 0x4C, 0x00, 0x05, 0x7F, 0x10 }; // a TLV running off the end
    const uint8_t zeroLen[]  = { 0x00, 0xFF, 0x4C, 0x00, 0x10 };
    ck("flags only: nothing", KIND(flags) == RAW_KIND_NONE);
    ck("a field longer than the advert stops the walk", KIND(cut) == RAW_KIND_NONE);
    ck("a Continuity TLV off the end is not read past", KIND(badTlv) == RAW_KIND_APPLE);
    ck("a zero length stops the walk", KIND(zeroLen) == RAW_KIND_NONE);
    ck("empty", rawBleKindOf(nullptr, 0) == RAW_KIND_NONE);

    suite("Labels");
    ck("iPhone label", strcmp(rawBleKindLabel(RAW_KIND_IPHONE), "(iPhone?)") == 0);
    ck("none is (unnamed)", strcmp(rawBleKindLabel(RAW_KIND_NONE), "(unnamed)") == 0);
        ck("every label is bracketed, so Privacy Mode leaves it be", rawBleKindLabel(RAW_KIND_ANDROID)[0] == '('
       && rawBleKindLabel(RAW_KIND_SAMSUNG)[0] == '(' && rawBleKindLabel(RAW_KIND_AIRPODS)[0] == '('
       && rawBleKindLabel(RAW_KIND_APPLE)[0] == '(');
    for (uint8_t k = 0; k < RAW_KIND_COUNT; k++)
        ck("every kind label is bracketed", rawBleKindLabel(k)[0] == '(');

    suite("A name says what a device is");
    // flags, then a complete local name (0x09), the way an advert carries one.
    uint8_t named[64];
    auto withName = [&](const char* nm) {
        size_t n = 0;
        named[n++] = 0x02; named[n++] = 0x01; named[n++] = 0x06;
        const size_t l = strlen(nm);
        named[n++] = (uint8_t)(l + 1); named[n++] = 0x09;
        memcpy(named + n, nm, l);
        n += l;
        return rawBleKindOf(named, n);
    };
    ck("Samsung Smart TV is a TV", withName("Samsung Smart TV") == RAW_KIND_TV);
    ck("BRAVIA is a TV", withName("BRAVIA 4K") == RAW_KIND_TV);
    ck("Roku is a TV", withName("Roku Express") == RAW_KIND_TV);
    ck("Google TV is a TV", withName("Google TV Streamer") == RAW_KIND_TV);
    ck("DJI Mic is a mic", withName("DJI Mic 2") == RAW_KIND_MIC);
    ck("a wireless microphone is a mic", withName("Wireless Microphone") == RAW_KIND_MIC);
    ck("Sleep Number bed is a bed", withName("Sleep Number Bed") == RAW_KIND_BED);
    ck("Eight Sleep is a bed", withName("Eight Sleep Base") == RAW_KIND_BED);
    ck("Galaxy Buds are audio, not a phone", withName("Galaxy Buds2 Pro") == RAW_KIND_AUDIO);
    ck("Pixel Buds are audio, not a phone", withName("Pixel Buds") == RAW_KIND_AUDIO);
    ck("Galaxy Watch is a wearable", withName("Galaxy Watch6") == RAW_KIND_WEARABLE);
    ck("Galaxy S24 is a phone", withName("Galaxy S24") == RAW_KIND_PHONE);
    ck("Pixel 8 is a phone", withName("Pixel 8") == RAW_KIND_PHONE);
    ck("a named iPhone is a phone", withName("Bob's iPhone") == RAW_KIND_PHONE);
    ck("MacBook is a computer", withName("MacBook Pro") == RAW_KIND_COMPUTER);
    ck("a keyboard is a computer", withName("MX Keys Keyboard") == RAW_KIND_COMPUTER);
    ck("DJI Mini is a toy", withName("DJI Mini 3") == RAW_KIND_TOY);
    ck("DualSense is a toy", withName("DualSense Wireless Controller") == RAW_KIND_TOY);
    ck("a Tesla is a car", withName("Tesla Model 3") == RAW_KIND_CAR);
    ck("a Hue bulb is home", withName("Hue color bulb") == RAW_KIND_HOME);
    ck("a bedside lamp is home, not a bed", withName("Bedside lamp") == RAW_KIND_HOME);
    ck("dynamic is not a mic", withName("Dynamic Sound") != RAW_KIND_MIC);
    ck("an unknown name stays NONE", withName("Zxqv") == RAW_KIND_NONE);
    // A maker ID plus a name: the name wins (TV beats Samsung's company ID).
    {
        uint8_t a[64];
        const uint8_t pre[] = { 0x02, 0x01, 0x06, 0x07, 0xFF, 0x75, 0x00, 0x42, 0x09, 0x01, 0x0E };
        memcpy(a, pre, sizeof pre);
        size_t n = sizeof pre;
        const char nm[] = "Samsung TV";
        a[n++] = (uint8_t)sizeof nm;          // 1 + the name's length
        a[n++] = 0x09;
        memcpy(a + n, nm, sizeof nm - 1);
        n += sizeof nm - 1;
        ck("a name raises a Samsung ID to TV", rawBleKindOf(a, n) == RAW_KIND_TV);
    }
    {
        uint8_t a[64];
        const uint8_t pre[] = { 0x02, 0x01, 0x06, 0x09, 0xFF, 0x4C, 0x00, 0x10, 0x04, 0x01, 0x02, 0x03, 0x04 };
        memcpy(a, pre, sizeof pre);
        size_t n = sizeof pre;
        const char nm[] = "Apple TV";
        a[n++] = (uint8_t)sizeof nm;
        a[n++] = 0x09;
        memcpy(a + n, nm, sizeof nm - 1);
        n += sizeof nm - 1;
        ck("a name raises an iPhone advert to TV when it says Apple TV", rawBleKindOf(a, n) == RAW_KIND_TV);
    }

    suite("BY KIND categories");
    ck("iPhone is a phone", rawBleCatOf(RAW_KIND_IPHONE, false) == RAW_CAT_PHONE);
    ck("AirPods are audio", rawBleCatOf(RAW_KIND_AIRPODS, false) == RAW_CAT_AUDIO);
    ck("TV is a TV", rawBleCatOf(RAW_KIND_TV, false) == RAW_CAT_TV);
    ck("mic is a mic", rawBleCatOf(RAW_KIND_MIC, false) == RAW_CAT_MIC);
    ck("bed is a bed", rawBleCatOf(RAW_KIND_BED, false) == RAW_CAT_BED);
    ck("a tracker is a tracker whatever its kind", rawBleCatOf(RAW_KIND_TV, true) == RAW_CAT_TRACKER);
    ck("an unnamed Apple advert is other", rawBleCatOf(RAW_KIND_APPLE, false) == RAW_CAT_OTHER);
    ck("every category has a label", rawBleCatLabel(RAW_CAT_PHONE)[0] && rawBleCatLabel(RAW_CAT_COUNT - 1)[0]);
    ck("the TV category says TV", strstr(rawBleCatLabel(RAW_CAT_TV), "TV") != nullptr);
    return report();
}
