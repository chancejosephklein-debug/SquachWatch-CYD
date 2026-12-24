// Host-side self-test for the SquachWatch-iOS C++ engine layer.
//
// This is NOT the iPhone app. It builds the same firmware + iOS shim sources
// with the host compiler so the engine API (boot, tick, touch, RGBA frame,
// BLE input, demo catalog, CSV log) can be checked on Windows/Linux. The
// Swift/CoreBluetooth/Xcode layer still needs a Mac to build.
#include "ios_engine.h"
#include "settings.h"
#include "signatures.h"

#include <cstdio>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <iterator>
#include <string>
#include <vector>

static bool contains(const std::string& hay, const char* needle) {
    return hay.find(needle) != std::string::npos;
}

static std::string g_logText;
static void testLogSink(const char* text) {
    if (text) g_logText += text;
}

static std::string rowWith(const std::string& csv, const char* needle) {
    const size_t p = csv.find(needle);
    if (p == std::string::npos) return std::string();
    size_t a = csv.rfind('\n', p);
    a = (a == std::string::npos) ? 0 : a + 1;
    size_t b = csv.find('\n', p);
    if (b == std::string::npos) b = csv.size();
    return csv.substr(a, b - a);
}

static std::string readLogs(const std::string& logs) {
    std::string all;
    std::error_code ec;
    if (!std::filesystem::exists(logs, ec)) return all;
    for (const auto& ent : std::filesystem::directory_iterator(logs, ec)) {
        if (!ent.is_regular_file(ec)) continue;
        std::ifstream f(ent.path(), std::ios::binary);
        all.append((std::istreambuf_iterator<char>(f)), std::istreambuf_iterator<char>());
    }
    return all;
}

int main(int argc, char** argv) {
    const std::string base = argc > 1 ? argv[1] : "ios-test-data";
    std::error_code ec;
    std::filesystem::remove_all(base, ec);
    const std::string nvs = base + "/nvs";
    const std::string logs = base + "/logs";

    sqw_ios_set_log_sink(testLogSink);
    sqw_ios_set_paths(nvs.c_str(), logs.c_str());
    sqw_ios_boot();

    for (int i = 0; i < 205; i++) sqw_ios_tick();
    if (!contains(g_logText, "[boot] heap at the first loop") ||
        !contains(g_logText, "starting Bluetooth")) {
        std::fprintf(stderr, "log sink missing expected firmware lines (%zu chars)\n",
                     g_logText.size());
        return 1;
    }
    // The phone build turns every detection type on at boot, including the
    // two (IBEACON, LISTENER) that ship off in the firmware's type filter.
    if (!Settings::typeEnabled(DetectionType::IBEACON) ||
        !Settings::typeEnabled(DetectionType::LISTENER)) {
        std::fprintf(stderr, "boot did not enable every detection type\n");
        return 1;
    }
    const std::string before = sqw_ios_state();
    if (before != "COLOR_CHECK" && before != "CLEAR") {
        std::fprintf(stderr, "unexpected early state: %s\n", before.c_str());
        return 1;
    }

    // Touch [ LOOKS GOOD ] on the colour check screen (160, 212).
    sqw_ios_touch(0, 160, 212);
    sqw_ios_tick();
    sqw_ios_touch(2, 0, 0);
    sqw_ios_tick();
    const std::string cleared = sqw_ios_state();
    if (cleared != "CLEAR") {
        std::fprintf(stderr, "colour-check touch did not reach CLEAR: %s\n", cleared.c_str());
        return 1;
    }

    if (sqw_ios_width() != 320 || sqw_ios_height() != 240) {
        std::fprintf(stderr, "bad frame size: %dx%d\n", sqw_ios_width(), sqw_ios_height());
        return 1;
    }
    const uint8_t* rgba = sqw_ios_rgba();
    if (!rgba || sqw_ios_rgba_size() != 320 * 240 * 4) {
        std::fprintf(stderr, "bad RGBA buffer: size=%d\n", sqw_ios_rgba_size());
        return 1;
    }
    bool nonBlack = false;
    for (int i = 0; i + 3 < sqw_ios_rgba_size(); i += 4) {
        if (rgba[i] || rgba[i + 1] || rgba[i + 2]) { nonBlack = true; break; }
    }
    if (!nonBlack) {
        std::fprintf(stderr, "frame is all black\n");
        return 1;
    }

    // Rotation through the firmware's own corner rotate button on CLEAR.
    // The touch debounce is 200 ms, so wait >200 ms of virtual time first.
    for (int i = 0; i < 10; i++) sqw_ios_tick();
    sqw_ios_touch(0, 300, 20);          // top-right of the 320-wide screen
    sqw_ios_tick();
    sqw_ios_touch(2, 0, 0);
    for (int i = 0; i < 10; i++) sqw_ios_tick();
    if (sqw_ios_width() != 240 || sqw_ios_height() != 320 ||
        sqw_ios_rgba_size() != 240 * 320 * 4) {
        std::fprintf(stderr, "rotation to portrait failed: %dx%d rgba=%d\n",
                     sqw_ios_width(), sqw_ios_height(), sqw_ios_rgba_size());
        return 1;
    }
    sqw_ios_touch(0, 225, 20);          // top-right of the 240-wide screen
    sqw_ios_tick();
    sqw_ios_touch(2, 0, 0);
    for (int i = 0; i < 10; i++) sqw_ios_tick();
    if (sqw_ios_width() != 320 || sqw_ios_height() != 240 ||
        sqw_ios_rgba_size() != 320 * 240 * 4) {
        std::fprintf(stderr, "rotation back to landscape failed: %dx%d rgba=%d\n",
                     sqw_ios_width(), sqw_ios_height(), sqw_ios_rgba_size());
        return 1;
    }

    // iPhone GPS -> firmware phone-position path (Gnss::phone). Bad values
    // must be rejected; a good fix must reach the CSV row's lat/lon/acc columns.
    if (sqw_ios_set_location(91.0, 0.0, 10.0, 0) != 0 ||
        sqw_ios_set_location(0.0, -181.0, 10.0, 0) != 0 ||
        sqw_ios_set_location(0.0, 0.0, -1.0, 0) != 0) {
        std::fprintf(stderr, "invalid location was accepted\n");
        return 1;
    }
    if (!sqw_ios_set_location(49.123456, -121.987654, 12.4, 1790000000LL)) {
        std::fprintf(stderr, "valid location was rejected\n");
        return 1;
    }

    // One merged CoreBluetooth advertisement: flags plus a set-up AirTag's
    // Find My manufacturer block, with a valid 30-byte AD length (0x1E).
    // Printable address is C0:11:22:33:44:55 and the NimBLE-order bytes are
    // reversed, as AdPayload.pseudoAddress() returns them. 0xC0 has top bits
    // 11, the random-static rule detection.cpp checks for set-up AirTags.
    const uint8_t addr[6] = { 0x55, 0x44, 0x33, 0x22, 0x11, 0xC0 };
    uint8_t adv[34];
    size_t n = 0;
    adv[n++] = 0x02; adv[n++] = 0x01; adv[n++] = 0x06;                  // flags
    adv[n++] = 0x1E; adv[n++] = 0xFF; adv[n++] = 0x4C; adv[n++] = 0x00; // Apple
    adv[n++] = 0x12; adv[n++] = 0x19;                                   // Find My
    while (n < sizeof adv) adv[n++] = 0x30;
    if (!sqw_ios_feed_ble(addr, 1, -48, 0x00, adv, (int)n)) {
        std::fprintf(stderr, "sqw_ios_feed_ble was rejected\n");
        return 1;
    }
    for (int i = 0; i < 6; i++) sqw_ios_tick();

    // Check the BLE row BEFORE any demo trigger, so the demo cannot hide a
    // broken BLE -> engine -> CSV path.
    const std::string bleCsv = readLogs(logs);
    const std::string bleRow = rowWith(bleCsv, "AIRTAG,-48,C0:11:22:33:44:55");
    if (bleRow.empty()) {
        std::fprintf(stderr, "BLE AirTag row missing from CSV: %.400s\n", bleCsv.c_str());
        return 1;
    }
    if (!contains(bleRow, ",49.1234560,-121.9876540,12")) {
        std::fprintf(stderr, "BLE row has no phone location: %s\n", bleRow.c_str());
        return 1;
    }
    if (contains(bleCsv, "AIRTAG,-45")) {
        std::fprintf(stderr, "demo row appeared before demo trigger\n");
        return 1;
    }

    const char* cat = sqw_ios_catalog();
    if (!cat || cat[0] != '[' || !contains(cat, "Apple AirTag")) {
        std::fprintf(stderr, "bad catalog: %.80s\n", cat ? cat : "(null)");
        return 1;
    }
    // Swift sends the catalog index as text; also test the type-name form.
    if (!sqw_ios_demo("0", -46)) {
        std::fprintf(stderr, "demo trigger by index failed\n");
        return 1;
    }
    sqw_ios_tick();
    if (!sqw_ios_demo("AIRTAG", -45)) {
        std::fprintf(stderr, "demo trigger by name failed\n");
        return 1;
    }
    sqw_ios_tick();

    const std::string all = readLogs(logs);
    if (!contains(all, "AIRTAG,-48,C0:11:22:33:44:55") || !contains(all, "AIRTAG,-45")) {
        std::fprintf(stderr, "CSV is missing the BLE or demo AIRTAG row: %.500s\n", all.c_str());
        return 1;
    }
    // ---- Look: characters, outfits, seasonal switch ----
    const char* chars = sqw_ios_chars();
    const char* outfits = sqw_ios_outfits();
    if (!chars || !outfits || !contains(chars, "[\"YETI\",") ||
        !contains(outfits, "[\"TUXEDO\",") || !contains(outfits, "[\"SANTA\",")) {
        std::fprintf(stderr, "bad look lists: %.120s / %.200s\n",
                     chars ? chars : "(null)", outfits ? outfits : "(null)");
        return 1;
    }
    if (sqw_ios_set_char(-1) || sqw_ios_set_char(99) || sqw_ios_set_outfit(-1) || sqw_ios_set_outfit(99)) {
        std::fprintf(stderr, "out-of-range look index was accepted\n");
        return 1;
    }
    if (!sqw_ios_set_char(5) || !sqw_ios_set_outfit(22)) {
        std::fprintf(stderr, "valid look pick was rejected\n");
        return 1;
    }
    for (int i = 0; i < 4; i++) sqw_ios_tick();
    // The lists now report the picks.
    chars = sqw_ios_chars();
    outfits = sqw_ios_outfits();
    if (!contains(chars, "[\"FOX\",1]") || !contains(outfits, "[\"TUXEDO\",1]")) {
        std::fprintf(stderr, "look pick not reported: %.120s / %.200s\n", chars, outfits);
        return 1;
    }
    // The CLEAR frame changes when the character or outfit changes, the same
    // way it does when he simply idles: compare the buffer across two draws
    // with no ticks in between (one tick = one drawn frame at most).
    uint8_t beforeFrame[320 * 240 * 4];
    sqw_ios_tick();
    memcpy(beforeFrame, sqw_ios_rgba(), sizeof beforeFrame);
    if (!sqw_ios_set_outfit(0)) return 1;
    sqw_ios_tick();
    if (memcmp(beforeFrame, sqw_ios_rgba(), sizeof beforeFrame) == 0) {
        std::fprintf(stderr, "changing the outfit did not change the frame\n");
        return 1;
    }
    if (!sqw_ios_set_char(0) || !sqw_ios_set_outfit(22)) return 1;
    // Seasonal overlay: off, then on again; both accepted.
    if (!sqw_ios_set_seasonal(0) || !sqw_ios_set_seasonal(1)) {
        std::fprintf(stderr, "seasonal switch failed\n");
        return 1;
    }
    // Back to CLEAR from wherever the firmware is (it may be CLEAR already).
    sqw_ios_show_clear();
    for (int i = 0; i < 3; i++) sqw_ios_tick();
    if (std::string(sqw_ios_state()) != "CLEAR" && std::string(sqw_ios_state()) != "ALERT") {
        std::fprintf(stderr, "show_clear left state %s\n", sqw_ios_state());
        return 1;
    }
    // ---- Log detail text: the Log tab's detail card reads this ---------------
    {
        const char* cam = sqw_ios_detect_info("FLOCK", "Flock-MA-L", "");
        if (!cam || !contains(cam, "\"title\":\"FLOCK CAMERA\"") ||
            !contains(cam, "A Flock Safety camera") || !contains(cam, "\"tip\":\"")) {
            std::fprintf(stderr, "FLOCK camera info wrong: %.300s\n", cam ? cam : "(null)");
            return 1;
        }
        // A bare serial name on a Flock battery wins over the vendor label.
        const char* batt = sqw_ios_detect_info("FLOCK", "Flock-BLE", "FS Ext Battery");
        if (!batt || !contains(batt, "\"title\":\"FLOCK POWER\"") || !contains(batt, "external battery")) {
            std::fprintf(stderr, "FLOCK battery info wrong: %.300s\n", batt ? batt : "(null)");
            return 1;
        }
        const char* ble = sqw_ios_detect_info("FLOCK", "Flock-BLE", "");
        if (!ble || !contains(ble, "\"title\":\"FLOCK BLE\"") || !contains(ble, "XUNTONG")) {
            std::fprintf(stderr, "FLOCK BLE info wrong: %.300s\n", ble ? ble : "(null)");
            return 1;
        }
        const char* hot = sqw_ios_detect_info("FLOCK", "Flock-Cam", "");
        if (!hot || !contains(hot, "\"title\":\"FLOCK HOTSPOT\"") ||
            !contains(hot, "\\\"Flock Camera net.\\\"")) {
            std::fprintf(stderr, "FLOCK hotspot info wrong: %.300s\n", hot ? hot : "(null)");
            return 1;
        }
        // No device page: the type's own paragraph and the type's card lines.
        const char* tag = sqw_ios_detect_info("AIRTAG", "Apple", "AirTag");
        if (!tag || !contains(tag, "\"title\":\"AIRTAG\"") || !contains(tag, "Find My network") ||
            !contains(tag, "\"head\":\"")) {
            std::fprintf(stderr, "AIRTAG info wrong: %.300s\n", tag ? tag : "(null)");
            return 1;
        }
        const char* odd = sqw_ios_detect_info("NOT_A_TYPE", "", "");
        if (!odd || !contains(odd, "\"title\":\"UNKNOWN\"")) {
            std::fprintf(stderr, "unknown type info wrong: %.200s\n", odd ? odd : "(null)");
            return 1;
        }
    }
    // ---- BLE scan labels: the Signals tab's label for each live advert -------
    {
        auto ad = [](std::vector<uint8_t>& v, uint8_t type, std::vector<uint8_t> data) {
            v.push_back((uint8_t)(data.size() + 1));
            v.push_back(type);
            v.insert(v.end(), data.begin(), data.end());
        };
        auto classify = [&](const std::vector<uint8_t>& p) {
            return std::string(sqw_ios_classify_ble(p.data(), (int)p.size()));
        };
        // Flock's radio supplier company ID (0x09C8, XUNTONG).
        std::vector<uint8_t> flock;
        ad(flock, 0x01, {0x06});
        ad(flock, 0xFF, {0xC8, 0x09, 0x00, 0x01, 0x02});
        std::string r = classify(flock);
        if (!contains(r, "\"type\":\"FLOCK\"") || !contains(r, "\"title\":\"FLOCK BLE\"") ||
            !contains(r, "\"vendor\":\"Flock-BLE\"") || !contains(r, "\"conf\":\"HIGH CONF\"")) {
            std::fprintf(stderr, "FLOCK BLE label wrong: %s\n", r.c_str());
            return 1;
        }
        // A Flock external battery names itself "FS Ext Battery".
        std::vector<uint8_t> batt;
        ad(batt, 0x01, {0x06});
        std::string fsName = "FS Ext Battery";
        ad(batt, 0x09, std::vector<uint8_t>(fsName.begin(), fsName.end()));
        r = classify(batt);
        if (!contains(r, "\"type\":\"FLOCK\"") || !contains(r, "\"title\":\"FLOCK POWER\"")) {
            std::fprintf(stderr, "FLOCK POWER label wrong: %s\n", r.c_str());
            return 1;
        }
        // Flock's accessory 128-bit service UUID, little-endian on air.
        static const uint8_t flockSvcLE[16] = {
            0x6f, 0x2e, 0x17, 0xdf, 0x14, 0x18, 0xe5, 0x9f,
            0xa8, 0x46, 0x32, 0x95, 0x38, 0xbb, 0xcc, 0xe8
        };
        std::vector<uint8_t> flockUuid;
        ad(flockUuid, 0x01, {0x06});
        ad(flockUuid, 0x07, std::vector<uint8_t>(flockSvcLE, flockSvcLE + 16));
        r = classify(flockUuid);
        if (!contains(r, "\"type\":\"FLOCK\"") || !contains(r, "\"title\":\"FLOCK BLE\"") ||
            !contains(r, "\"conf\":\"HIGH CONF\"")) {
            std::fprintf(stderr, "FLOCK service label wrong: %s\n", r.c_str());
            return 1;
        }
        // Ray-Ban Meta's service UUID 0xFD5F (little-endian 5F FD).
        std::vector<uint8_t> rayban;
        ad(rayban, 0x01, {0x06});
        ad(rayban, 0x03, {0x5F, 0xFD});
        r = classify(rayban);
        if (!contains(r, "\"type\":\"META\"") || !contains(r, "\"title\":\"RAY-BAN META\"") ||
            !contains(r, "\"vendor\":\"RayBanMeta\"")) {
            std::fprintf(stderr, "META label wrong: %s\n", r.c_str());
            return 1;
        }
        // Meta's company ID 0x01AB: a Meta radio, not the specific glasses.
        std::vector<uint8_t> meta;
        ad(meta, 0x01, {0x06});
        ad(meta, 0xFF, {0xAB, 0x01, 0x00});
        r = classify(meta);
        if (!contains(r, "\"type\":\"META\"") || !contains(r, "\"title\":\"META DEVICE\"") ||
            !contains(r, "\"vendor\":\"Meta\"") || !contains(r, "\"conf\":\"MED CONF\"")) {
            std::fprintf(stderr, "META device label wrong: %s\n", r.c_str());
            return 1;
        }
        // Axon's body-cam tag "BWCDEVICE" inside a 128-bit UUID field.
        std::vector<uint8_t> axon;
        ad(axon, 0x01, {0x06});
        std::vector<uint8_t> bwc(16, 0);
        memcpy(bwc.data(), "ECIVEDCWB", 9);   // little-endian on air
        ad(axon, 0x07, bwc);
        r = classify(axon);
        if (!contains(r, "\"type\":\"AXON\"") || !contains(r, "\"title\":\"AXON BODY CAM\"") ||
            !contains(r, "\"vendor\":\"Axon-BWC\"")) {
            std::fprintf(stderr, "AXON body cam label wrong: %s\n", r.c_str());
            return 1;
        }
        // HC-05: a skimmer module, matched on its advertised name.
        std::vector<uint8_t> skim;
        ad(skim, 0x01, {0x06});
        std::string hc = "HC-05";
        ad(skim, 0x09, std::vector<uint8_t>(hc.begin(), hc.end()));
        r = classify(skim);
        if (!contains(r, "\"type\":\"SKIMMER\"") || !contains(r, "\"title\":\"HC-05 MODULE\"") ||
            !contains(r, "\"vendor\":\"BLE\"")) {
            std::fprintf(stderr, "SKIMMER label wrong: %s\n", r.c_str());
            return 1;
        }
        // An unnamed iPhone: Apple's Nearby Info frame (0x10) gives the shape
        // hint and the Phones category without a detection.
        std::vector<uint8_t> iphone;
        ad(iphone, 0x01, {0x06});
        ad(iphone, 0xFF, {0x4C, 0x00, 0x10, 0x05, 0x00, 0x00, 0x00, 0x00, 0x00});
        r = classify(iphone);
        if (!contains(r, "\"type\":\"\"") || !contains(r, "\"hint\":\"(iPhone?)\"") ||
            !contains(r, "\"cat\":\"PHONES\"")) {
            std::fprintf(stderr, "iPhone hint wrong: %s\n", r.c_str());
            return 1;
        }
        // A device named like a speaker: the kind comes from the name.
        std::vector<uint8_t> speaker;
        ad(speaker, 0x01, {0x06});
        std::string sp = "Bob's Speaker";
        ad(speaker, 0x09, std::vector<uint8_t>(sp.begin(), sp.end()));
        r = classify(speaker);
        if (!contains(r, "\"type\":\"\"") || !contains(r, "\"hint\":\"(audio?)\"") ||
            !contains(r, "\"cat\":\"AUDIO\"")) {
            std::fprintf(stderr, "speaker hint wrong: %s\n", r.c_str());
            return 1;
        }
        // Nothing to go on: empty label, no hint.
        std::vector<uint8_t> plain;
        ad(plain, 0x01, {0x06});
        r = classify(plain);
        if (!contains(r, "\"type\":\"\"") || !contains(r, "\"hint\":\"\"") ||
            !contains(r, "\"cat\":\"\"")) {
            std::fprintf(stderr, "plain advert label wrong: %s\n", r.c_str());
            return 1;
        }
    }
    // ---- Label parity: the same advert through the real engine writes a CSV
    // row whose type and vendor label match sqw_ios_classify_ble() ------------
    {
        auto ad = [](std::vector<uint8_t>& v, uint8_t type, std::vector<uint8_t> data) {
            v.push_back((uint8_t)(data.size() + 1));
            v.push_back(type);
            v.insert(v.end(), data.begin(), data.end());
        };
        auto jsonField = [](const std::string& json, const char* key) -> std::string {
            const std::string pat = std::string("\"") + key + "\":\"";
            const size_t p = json.find(pat);
            if (p == std::string::npos) return "";
            const size_t a = p + pat.size();
            const size_t b = json.find('"', a);
            return b == std::string::npos ? "" : json.substr(a, b - a);
        };
        auto csvField = [](const std::string& row, int idx) -> std::string {
            size_t a = 0;
            for (int i = 0; i < idx; i++) {
                const size_t c = row.find(',', a);
                if (c == std::string::npos) return "";
                a = c + 1;
            }
            const size_t b = row.find(',', a);
            return row.substr(a, b == std::string::npos ? std::string::npos : b - a);
        };
        auto parity = [&](const std::vector<uint8_t>& payload, uint8_t tag,
                          const char* expectType, const char* expectVendor) -> bool {
            const uint8_t addr[6] = { 0x11, 0x22, 0x33, 0x44, 0x55, tag };
            if (!sqw_ios_feed_ble(addr, 1, -55, 0x00, payload.data(), (int)payload.size())) {
                std::fprintf(stderr, "parity: feed rejected for %s\n", expectType);
                return false;
            }
            for (int i = 0; i < 4; i++) sqw_ios_tick();
            char mac[18];
            snprintf(mac, sizeof mac, "%02X:%02X:%02X:%02X:%02X:%02X",
                     addr[5], addr[4], addr[3], addr[2], addr[1], addr[0]);
            const std::string csv = readLogs(logs);
            if (!expectType) {
                if (!rowWith(csv, mac).empty()) {
                    std::fprintf(stderr, "parity: unexpected CSV row for plain advert %s\n", mac);
                    return false;
                }
                return true;
            }
            const std::string needle = std::string(",") + expectType + ",-55," + mac + ",";
            const std::string row = rowWith(csv, needle.c_str());
            if (row.empty()) {
                std::fprintf(stderr, "parity: no CSV row for %s (%s)\n", expectType, mac);
                return false;
            }
            const std::string json(sqw_ios_classify_ble(payload.data(), (int)payload.size()));
            const std::string type = jsonField(json, "type");
            const std::string vendor = jsonField(json, "vendor");
            const std::string rowType = csvField(row, 1);
            const std::string rowVendor = csvField(row, 5);
            if (type != expectType || vendor != expectVendor ||
                rowType != expectType || rowVendor != expectVendor) {
                std::fprintf(stderr,
                             "parity mismatch for %s: classifier %s/%s, CSV %s/%s (%s)\n",
                             expectType, type.c_str(), vendor.c_str(), rowType.c_str(),
                             rowVendor.c_str(), row.c_str());
                return false;
            }
            return true;
        };
        std::vector<uint8_t> p;
        ad(p, 0x01, {0x06});
        ad(p, 0xFF, {0xC8, 0x09, 0x00, 0x01, 0x02});
        if (!parity(p, 0xC2, "FLOCK", "Flock-BLE")) return 1;
        p.clear();
        ad(p, 0x01, {0x06});
        ad(p, 0x03, {0x5F, 0xFD});
        if (!parity(p, 0xC3, "META", "RayBanMeta")) return 1;
        p.clear();
        ad(p, 0x01, {0x06});
        std::vector<uint8_t> bwc(16, 0);
        memcpy(bwc.data(), "ECIVEDCWB", 9);
        ad(p, 0x07, bwc);
        if (!parity(p, 0xC4, "AXON", "Axon-BWC")) return 1;
        p.clear();
        ad(p, 0x01, {0x06});
        std::string hc = "HC-05";
        ad(p, 0x09, std::vector<uint8_t>(hc.begin(), hc.end()));
        if (!parity(p, 0xC5, "SKIMMER", "BLE")) return 1;
        p.clear();
        ad(p, 0x01, {0x06});
        ad(p, 0x16, {0xED, 0xFE, 0x00, 0x00});   // Tile service data 0xFEED
        if (!parity(p, 0xC6, "TILE", "Tile")) return 1;
        p.clear();
        ad(p, 0x01, {0x06});
        ad(p, 0x16, {0xAA, 0xFE, 0x40, 0x01, 0x02});   // Find Hub frame 0x40
        if (!parity(p, 0xC7, "GOOGLE_TAG", "FindHub")) return 1;
        // An unnamed iPhone (Apple Nearby Info) is not a detection: label only.
        p.clear();
        ad(p, 0x01, {0x06});
        ad(p, 0xFF, {0x4C, 0x00, 0x10, 0x05, 0x00, 0x00, 0x00, 0x00, 0x00});
        if (!parity(p, 0xC8, nullptr, nullptr)) return 1;
    }
    // ---- Scan session log: every advert (matched or not) goes into a CSV ----
    {
        auto readFile = [](const std::string& p) -> std::string {
            std::ifstream f(p, std::ios::binary);
            return std::string((std::istreambuf_iterator<char>(f)), std::istreambuf_iterator<char>());
        };
        auto field = [](const std::string& row, int idx) -> std::string {
            size_t a = 0;
            for (int i = 0; i < idx; i++) {
                const size_t c = row.find(',', a);
                if (c == std::string::npos) return "";
                a = c + 1;
            }
            const size_t b = row.find(',', a);
            return row.substr(a, b == std::string::npos ? std::string::npos : b - a);
        };
        auto fail = [](const char* what) -> int {
            std::fprintf(stderr, "scan log: %s\n", what);
            return 1;
        };
        const long long t0 = 1798065600LL;
        if (sqw_ios_scan_end(t0, "test") != 0) return fail("end with no session was accepted");
        if (!sqw_ios_scan_begin(t0)) return fail("begin failed");
        if (sqw_ios_scan_begin(t0)) return fail("second begin was accepted");
        const std::string f1 = sqw_ios_scan_file();
        if (f1.find("/Scans/scan-") == std::string::npos || f1.size() < 4 ||
            f1.substr(f1.size() - 4) != ".csv" || !std::filesystem::exists(f1)) {
            return fail("session file name or path wrong");
        }
        // Only an active session reports its file: the app uses this to tell a
        // running scan from an ended one.
        if (std::string(sqw_ios_scan_file()) != f1) return fail("active session did not report its file");
        std::string s = readFile(f1);
        if (!contains(s, "# format,1\n") || !contains(s, "# started,20") ||
            !contains(s, "# adverts,0\n") || !contains(s, "# devices,0\n") ||
            !contains(s, "first_seen,last_seen,seconds,adverts,best_rssi,last_rssi,category,type,") ||
            !contains(s, "last_lat,last_lon,last_acc\n") || contains(s, "# ended,")) {
            return fail("fresh session header wrong");
        }

        // FLOCK advert (manufacturer 0x09C8 + the battery name). Its classify
        // JSON now carries the company ID and the firmware's name for it.
        std::vector<uint8_t> flock = {0x02, 0x01, 0x06, 0x05, 0xFF, 0xC8, 0x09, 0x00, 0x01, 0x02,
                                      0x0F, 0x09, 'F','S',' ','E','x','t',' ','B','a','t','t','e','r','y'};
        std::string j = sqw_ios_classify_ble(flock.data(), (int)flock.size());
        const char* flockMfgPtr = mfgIdName(0x09C8);
        const std::string flockMfg = flockMfgPtr ? flockMfgPtr : "";
        if (j.find("\"mfg\":\"0x09C8\"") == std::string::npos ||
            j.find("\"mfgName\":\"" + flockMfg + "\"") == std::string::npos ||
            j.find("\"type\":\"FLOCK\"") == std::string::npos) {
            return fail("classify JSON missing mfg fields");
        }
        std::string emptyJson = sqw_ios_classify_ble(nullptr, 0);
        if (emptyJson.find("\"mfg\":\"\"") == std::string::npos ||
            emptyJson.find("\"mfgName\":\"\"") == std::string::npos) {
            return fail("classify JSON mfg fields not empty for an empty payload");
        }
        const std::string flockHex = "02010605FFC8090001020F094653204578742042617474657279";

        // Wi-Fi labels: the firmware's own Wi-Fi rules on a network or device
        // name, in processWiFiQ() order (OUI on the BSSID first, then SSID).
        std::string wj = sqw_ios_classify_wifi("Flock Camera net", "");
        if (wj.find("\"type\":\"FLOCK\"") == std::string::npos ||
            wj.find("\"vendor\":\"Flock-Cam\"") == std::string::npos ||
            wj.find("\"conf\":\"HIGH CONF\"") == std::string::npos ||
            wj.find("\"title\":\"\"") != std::string::npos) {
            std::fprintf(stderr, "wifi classify Flock Camera wrong: %s\n", wj.c_str());
            return fail("wifi classify Flock Camera wrong");
        }
        wj = sqw_ios_classify_wifi("AXON-1234", "");
        if (wj.find("\"type\":\"AXON\"") == std::string::npos ||
            wj.find("\"vendor\":\"Axon-Field\"") == std::string::npos) {
            std::fprintf(stderr, "wifi classify AXON wrong: %s\n", wj.c_str());
            return fail("wifi classify AXON wrong");
        }
        wj = sqw_ios_classify_wifi("flock-ABCD", "");
        if (wj.find("\"type\":\"FLOCK\"") == std::string::npos ||
            wj.find("\"vendor\":\"Flock-Setup\"") == std::string::npos) {
            return fail("wifi classify flock- prefix wrong");
        }
        wj = sqw_ios_classify_wifi("Flock", "");
        if (wj.find("\"type\":\"FLOCK\"") == std::string::npos) {
            return fail("wifi classify bare Flock wrong");
        }
        wj = sqw_ios_classify_wifi("VIOFO_A119", "");
        if (wj.find("\"type\":\"CAMERA\"") == std::string::npos ||
            wj.find("\"vendor\":\"Viofo\"") == std::string::npos) {
            return fail("wifi classify dashcam wrong");
        }
        // A BSSID in the OUI table wins over the name and carries its own grade.
        wj = sqw_ios_classify_wifi("Home WiFi", "B4:1E:52:A0:00:5C");
        if (wj.find("\"type\":\"FLOCK\"") == std::string::npos ||
            wj.find("\"vendor\":\"Flock-MA-L\"") == std::string::npos ||
            wj.find("\"conf\":\"HIGH CONF\"") == std::string::npos) {
            std::fprintf(stderr, "wifi classify OUI wrong: %s\n", wj.c_str());
            return fail("wifi classify OUI wrong");
        }
        wj = sqw_ios_classify_wifi("Home WiFi 5G", "");
        if (wj != "{\"type\":\"\",\"title\":\"\",\"vendor\":\"\",\"conf\":\"\"}") {
            std::fprintf(stderr, "wifi classify matched an ordinary network: %s\n", wj.c_str());
            return fail("wifi classify matched an ordinary network");
        }
        wj = sqw_ios_classify_wifi(nullptr, nullptr);
        if (wj.find("\"type\":\"\"") == std::string::npos) return fail("wifi classify null input wrong");

        // Same FLOCK device three times (stronger later, a longer payload, a
        // new fix), an unnamed iPhone advert (no detection) with no fix, and a
        // name with a comma and a line break.
        if (!sqw_ios_scan_note(t0 + 1, "A1:B2:C3:D4:E5:F6", "FS Ext Battery", -60, "FLOCK", "FLOCK",
                               "Flock-BLE", "HIGH CONF", "FLOCK POWER", "", "",
                               1, -59, "0x09C8", flockMfg.c_str(), "C809000102", "", "",
                               flock.data(), (int)flock.size(), 49.1234567, -121.9876543, 12.4)) {
            return fail("note 1 rejected");
        }
        std::vector<uint8_t> flock2 = flock;
        flock2.push_back(0x02); flock2.push_back(0x0A); flock2.push_back(0xC4);   // TX power AD
        if (!sqw_ios_scan_note(t0 + 2, "A1:B2:C3:D4:E5:F6", "", -52, "FLOCK", "", "", "", "", "", "",
                               1, -60, "", "", "", "", "", flock2.data(), (int)flock2.size(),
                               49.2, -121.9, 8.0)) {
            return fail("note 2 rejected");
        }
        std::vector<uint8_t> iphone = {0x02, 0x01, 0x06, 0x0A, 0xFF, 0x4C, 0x00, 0x10, 0x05, 0x00, 0x00, 0x00, 0x00, 0x00};
        const std::string iname = "Alice's Phone";
        iphone.push_back((uint8_t)(iname.size() + 1));
        iphone.push_back(0x09);
        iphone.insert(iphone.end(), iname.begin(), iname.end());
        const char* applePtr = mfgIdName(0x004C);
        const std::string appleName = applePtr ? applePtr : "";
        if (!sqw_ios_scan_note(t0 + 2, "C0:11:22:33:44:55", iname.c_str(), -67, "Phones", "", "", "", "",
                               "(iPhone?)", "PHONES", 0, 128, "0x004C", appleName.c_str(), "4C00100500000000",
                               "", "", iphone.data(), (int)iphone.size(), 0.0, 0.0, 0.0)) {
            return fail("note iPhone rejected");
        }
        if (!sqw_ios_scan_note(t0 + 2, "AA:BB:CC:DD:EE:01", "Bad,Name\nX", -80, "Phones", "", "", "", "",
                               "", "", 0, 128, "", "", "", "", "",
                               iphone.data(), (int)iphone.size(), 0.0, 0.0, 0.0)) {
            return fail("note 4 rejected");
        }
        // Wi-Fi scan rows travel in the same session file, in their own table.
        if (sqw_ios_scan_wifi(t0 + 2, "192.168.1.10", "Flock Camera net", "Camera", "FLOCK",
                              "Flock-Cam", "HIGH CONF", "FLOCK CAMERA", "", "UPnP;HTTP:80",
                              "UPnP: Flock Camera") != 1) {
            return fail("scan wifi note rejected");
        }
        // 4 s after the start: this note also writes the mid-scan snapshot.
        if (!sqw_ios_scan_note(t0 + 4, "A1:B2:C3:D4:E5:F6", "", -49, "FLOCK", "", "", "", "", "", "",
                               1, -60, "", "", "", "", "", flock2.data(), (int)flock2.size(), 0.0, 0.0, 0.0)) {
            return fail("note 3 rejected");
        }
        // A snapshot went out mid-scan (3 s passed): rows are on disk, no end yet.
        s = readFile(f1);
        if (!contains(s, "# devices,3\n") || contains(s, "# ended,") ||
            !contains(s, "# adverts,5\n") || !contains(s, "# wifi_devices,1\n") ||
            !contains(s, "wifi_address,wifi_name,wifi_kind,wifi_type,wifi_vendor,wifi_conf,") ||
            !contains(s, "\n192.168.1.10,Flock Camera net,Camera,FLOCK,Flock-Cam,HIGH CONF,FLOCK CAMERA,,UPnP;HTTP:80,UPnP: Flock Camera,") ||
            !contains(s, ",FLOCK,FLOCK,Flock-BLE,HIGH CONF,FLOCK POWER,FS Ext Battery,A1:B2:C3:D4:E5:F6,")) {
            return fail("mid-scan snapshot missing rows");
        }
        // A second Wi-Fi device, and an update to the first: the first time is
        // kept, empty fields do not erase what was known, the rest is replaced.
        if (sqw_ios_scan_wifi(t0 + 6, "192.168.1.10", "", "", "", "", "", "", "",
                              "UPnP;HTTP:80;RTSP:554", "HTTP title: Flock Camera") != 1) {
            return fail("scan wifi update rejected");
        }
        if (sqw_ios_scan_wifi(t0 + 6, "192.168.1.1", "Router, Inc.\nModel", "Router", "", "", "", "",
                              "WAX610", "UPnP;HTTP:80", "UPnP: InternetGatewayDevice") != 1) {
            return fail("scan wifi second device rejected");
        }
        // 65 s after the start: the end writes the final file.
        if (!sqw_ios_scan_end(t0 + 65, "background")) return fail("end failed");
        if (sqw_ios_scan_file()[0] != 0) return fail("active file reported after end");
        if (sqw_ios_scan_end(t0 + 66, "background")) return fail("second end was accepted");
        s = readFile(f1);
        if (!contains(s, "# ended,20") || !contains(s, "# duration_s,65\n") ||
            !contains(s, "# end_reason,background\n") || !contains(s, "# adverts,5\n") ||
            !contains(s, "# devices,3\n") || !contains(s, "# categories,Phones:2;FLOCK:1\n")) {
            return fail("ended session header wrong");
        }
        std::string row = rowWith(s, ",A1:B2:C3:D4:E5:F6,");
        if (row.empty() || field(row, 2) != "3" || field(row, 3) != "3" || field(row, 4) != "-49" ||
            field(row, 5) != "-49" || field(row, 6) != "FLOCK" || field(row, 7) != "FLOCK" ||
            field(row, 8) != "Flock-BLE" || field(row, 9) != "HIGH CONF" ||
            field(row, 10) != "FLOCK POWER" || field(row, 11) != "FS Ext Battery" ||
            field(row, 12) != "A1:B2:C3:D4:E5:F6" || field(row, 15) != "true" ||
            field(row, 16) != "-60" || field(row, 17) != "0x09C8" || field(row, 18) != flockMfg ||
            field(row, 19) != "C809000102" || field(row, 22) != flockHex + ";" + flockHex + "020AC4" ||
            field(row, 23) != "2" || field(row, 24) != "49.1234567" || field(row, 25) != "-121.9876543" ||
            field(row, 26) != "12" || field(row, 27) != "49.2000000" || field(row, 28) != "-121.9000000" ||
            field(row, 29) != "8") {
            std::fprintf(stderr, "scan log FLOCK row wrong: %s\n", row.c_str());
            return 1;
        }
        row = rowWith(s, ",C0:11:22:33:44:55,");
        if (row.empty() || field(row, 3) != "1" || field(row, 4) != "-67" || field(row, 6) != "Phones" ||
            field(row, 7) != "" || field(row, 8) != "" || field(row, 11) != iname ||
            field(row, 13) != "(iPhone?)" || field(row, 14) != "PHONES" ||
            field(row, 15) != "false" || field(row, 16) != "" || field(row, 17) != "0x004C" ||
            field(row, 18) != appleName || field(row, 19) != "4C00100500000000" ||
            field(row, 23) != "1" || field(row, 24) != "" || field(row, 29) != "") {
            std::fprintf(stderr, "scan log iPhone row wrong: %s\n", row.c_str());
            return 1;
        }
        row = rowWith(s, ",AA:BB:CC:DD:EE:01,");
        if (row.empty() || field(row, 11) != "Bad.Name.X") {
            return fail("comma or line break was not replaced with a dot");
        }
        // Wi-Fi table: two rows after the Bluetooth rows, first session times.
        if (!contains(s, "# wifi_devices,2\n")) return fail("ended session wifi count wrong");
        std::string wrow = rowWith(s, "192.168.1.10,Flock Camera net,");
        if (wrow.empty() || field(wrow, 0) != "192.168.1.10" || field(wrow, 1) != "Flock Camera net" ||
            field(wrow, 2) != "Camera" || field(wrow, 3) != "FLOCK" || field(wrow, 4) != "Flock-Cam" ||
            field(wrow, 5) != "HIGH CONF" || field(wrow, 6) != "FLOCK CAMERA" || field(wrow, 7) != "" ||
            field(wrow, 8) != "UPnP;HTTP:80;RTSP:554" || field(wrow, 9) != "HTTP title: Flock Camera" ||
            field(wrow, 10) != "2026-12-23T22:40:02Z" || field(wrow, 11) != "2026-12-23T22:40:06Z") {
            std::fprintf(stderr, "scan log wifi row wrong: %s\n", wrow.c_str());
            return 1;
        }
        wrow = rowWith(s, "192.168.1.1,");
        if (wrow.empty() || field(wrow, 0) != "192.168.1.1" || field(wrow, 1) != "Router. Inc..Model" ||
            field(wrow, 2) != "Router" || field(wrow, 3) != "" || field(wrow, 7) != "WAX610" ||
            field(wrow, 8) != "UPnP;HTTP:80" || field(wrow, 9) != "UPnP: InternetGatewayDevice" ||
            field(wrow, 10) != "2026-12-23T22:40:06Z" || field(wrow, 11) != "2026-12-23T22:40:06Z") {
            std::fprintf(stderr, "scan log wifi router row wrong: %s\n", wrow.c_str());
            return 1;
        }
        if (sqw_ios_scan_wifi(t0 + 70, "192.168.1.99", "Late", "Device", "", "", "", "", "", "", "") != 0) {
            return fail("wifi note accepted with no session");
        }

        // A second session is a second file; the first file is left as it was.
        const long long t1 = t0 + 100;
        if (!sqw_ios_scan_begin(t1)) return fail("second session begin failed");
        const std::string f2 = sqw_ios_scan_file();
        if (f2 == f1 || !std::filesystem::exists(f2)) return fail("second session reused the first file");
        if (!sqw_ios_scan_note(t1 + 1, "11:22:33:44:55:66", "TV", -70, "TV", "", "", "", "", "", "TVS",
                               0, 128, "", "", "", "", "", iphone.data(), (int)iphone.size(), 0, 0, 0)) {
            return fail("second session note rejected");
        }
        if (!sqw_ios_scan_end(t1 + 10, "paused")) return fail("second session end failed");
        if (sqw_ios_scan_file()[0] != 0) return fail("active file reported after the second end");
        s = readFile(f2);
        row = rowWith(s, ",11:22:33:44:55:66,");
        if (!contains(s, "# end_reason,paused\n") || !contains(s, "# devices,1\n") ||
            !contains(s, "# adverts,1\n") || row.empty() || field(row, 6) != "TV" ||
            field(row, 7) != "" || field(row, 11) != "TV" || field(row, 14) != "TVS") {
            return fail("second session file wrong");
        }
        s = readFile(f1);
        if (!contains(s, "# end_reason,background\n") || contains(s, "# end_reason,paused")) {
            return fail("first session file changed after the second session");
        }
        // Same second again: the name gets a -2 suffix instead of overwriting.
        if (!sqw_ios_scan_begin(t1)) return fail("third session begin failed");
        const std::string f3 = sqw_ios_scan_file();
        if (f3 == f2 || f3.find("-2.csv") == std::string::npos) {
            return fail("same-second session did not get a -2 name");
        }
        if (!sqw_ios_scan_end(t1 + 5, "stopped")) return fail("third session end failed");
        if (sqw_ios_scan_file()[0] != 0) return fail("active file reported after the third end");
    }
    std::printf("IOS_ENGINE_OK state=%s log_dir=%s csv_bytes=%zu fw_log_bytes=%zu\n",
                sqw_ios_state(), sqw_ios_log_dir(), all.size(), g_logText.size());
    return 0;
}
