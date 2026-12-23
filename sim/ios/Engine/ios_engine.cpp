// SquachWatch-iOS -- firmware harness for the iPhone app.
//
// Mirrors sim/pc/main_pc.cpp, but as function calls instead of stdin/stdout:
// Swift drives the 30 Hz tick, forwards touches, and passes CoreBluetooth
// advertisements straight into the real detection engine.
#include "ios_engine.h"

#include <TFT_eSPI.h>
#include "state.h"
#include "detection.h"
#include "sim_touch.h"
#include "sim_detections.h"
#include "gnss.h"
#include "pc_bridge.h"
#include "squachy.h"
#include "settings.h"
#include "detection_info.h"
#include "device_info.h"

extern "C" void sqw_ios_force_clear(void);   // main.cpp, SQW_IOS builds

#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <strings.h>
#include <string>
#include <vector>
#include <filesystem>

void setup();
void loop();
extern TFT_eSPI tft;
extern AppState state;
extern uint8_t  screenRotation;
extern DetectionEngine engine;

static const long RAW_X_MIN = 200, RAW_X_MAX = 3800;
static const long RAW_Y_MIN = 200, RAW_Y_MAX = 3800;

static long imap(long x, long in_min, long in_max, long out_min, long out_max) {
    return (x - in_min) * (out_max - out_min) / (in_max - in_min) + out_min;
}

static void screenToRaw(int sx, int sy, uint16_t& rawX, uint16_t& rawY) {
    const int w = tft.width(), h = tft.height();
    const bool landscape = (screenRotation % 2) == 1;
    const bool flipped   = screenRotation >= 2;
    long px, py;
    if (!landscape) {
        px = flipped ? imap(sx, w, 0, RAW_X_MIN, RAW_X_MAX) : imap(sx, 0, w, RAW_X_MIN, RAW_X_MAX);
        py = flipped ? imap(sy, h, 0, RAW_Y_MIN, RAW_Y_MAX) : imap(sy, 0, h, RAW_Y_MIN, RAW_Y_MAX);
    } else {
        py = flipped ? imap(sx, w, 0, RAW_Y_MIN, RAW_Y_MAX) : imap(sx, 0, w, RAW_Y_MIN, RAW_Y_MAX);
        px = flipped ? imap(sy, 0, h, RAW_X_MIN, RAW_X_MAX) : imap(sy, h, 0, RAW_X_MIN, RAW_X_MAX);
    }
    if (px < 0) px = 0;
    if (px > 4095) px = 4095;
    if (py < 0) py = 0;
    if (py > 4095) py = 4095;
    rawX = (uint16_t)px;
    rawY = (uint16_t)py;
}

static const char* stateName(AppState s) {
    switch (s) {
        case AppState::BOOT: return "BOOT";
        case AppState::CLEAR: return "CLEAR";
        case AppState::ALERT: return "ALERT";
        case AppState::LOG: return "LOG";
        case AppState::SETTINGS: return "SETTINGS";
        case AppState::DIARY: return "DIARY";
        case AppState::CRYPTID_GUIDE: return "CRYPTID_GUIDE";
        case AppState::OUTFIT: return "OUTFIT";
        case AppState::RAWSCAN: return "RAWSCAN";
        case AppState::WATCH_ALERT: return "WATCH_ALERT";
        case AppState::DIAGNOSTICS: return "DIAGNOSTICS";
        case AppState::HUNT: return "HUNT";
        case AppState::COLOR_CHECK: return "COLOR_CHECK";
        case AppState::DETECTION_FILTER: return "DETECTION_FILTER";
        case AppState::MESH_MENU: return "MESH_MENU";
        case AppState::MESH_WARN: return "MESH_WARN";
        case AppState::BEACON_WARN: return "BEACON_WARN";
        case AppState::SECURITY: return "SECURITY";
        case AppState::LOCKED: return "LOCKED";
        case AppState::PIN_ENTRY: return "PIN_ENTRY";
        case AppState::SQUAD: return "SQUAD";
        case AppState::UPDATE: return "UPDATE";
        case AppState::WIFI_PASS: return "WIFI_PASS";
        case AppState::MESH_PHRASE: return "MESH_PHRASE";
        case AppState::MESH_COMPOSE: return "MESH_COMPOSE";
        case AppState::OUTFIT_UNLOCK: return "OUTFIT_UNLOCK";
        case AppState::IGNORE_LIST: return "IGNORE_LIST";
        case AppState::POWER_SAVER: return "POWER_SAVER";
        case AppState::PHONE: return "PHONE";
        case AppState::STATUS_LIGHT: return "STATUS_LIGHT";
        case AppState::NUDGE: return "NUDGE";
        case AppState::SQUAD_UPDATE: return "SQUAD_UPDATE";
        case AppState::INVITE: return "INVITE";
        case AppState::DESK: return "DESK";
        case AppState::WIFI_NETS: return "WIFI_NETS";
        case AppState::WIFI_ADD: return "WIFI_ADD";
        case AppState::SYS_PROPS: return "SYS_PROPS";
        case AppState::BINGO: return "BINGO";
        case AppState::DEX: return "DEX";
        case AppState::SENSING: return "SENSING";
        case AppState::MY_ALERTS: return "MY_ALERTS";
        case AppState::SIGNAL: return "SIGNAL";
        default: return "?";
    }
}

static std::vector<uint8_t> g_rgba;
static std::vector<uint16_t> g_pixels;
static std::string g_log_dir;

static void captureFrame() {
    const int w = tft.width(), h = tft.height();
    const std::vector<uint16_t>& src = tft.pixelsRGB565();
    g_pixels.assign(src.begin(), src.end());
    g_rgba.resize((size_t)w * (size_t)h * 4);
    for (size_t i = 0; i < g_pixels.size() && (i * 4 + 3) < g_rgba.size(); i++) {
        const uint16_t v = g_pixels[i];
        const uint8_t r = (uint8_t)((((v >> 11) & 0x1F) << 3) | (((v >> 11) & 0x1F) >> 2));
        const uint8_t g = (uint8_t)((((v >> 5) & 0x3F) << 2) | (((v >> 5) & 0x3F) >> 4));
        const uint8_t b = (uint8_t)(((v & 0x1F) << 3) | ((v & 0x1F) >> 2));
        g_rgba[i * 4 + 0] = r;
        g_rgba[i * 4 + 1] = g;
        g_rgba[i * 4 + 2] = b;
        g_rgba[i * 4 + 3] = 255;
    }
}

static const SimDetectionProfile* parseProfile(const char* s) {
    while (*s == ' ' || *s == '\t') s++;
    if (!*s) return nullptr;
    if (*s >= '0' && *s <= '9') {
        const int n = atoi(s);
        return (n >= 0 && (size_t)n < kSimProfileCount) ? &kSimProfiles[n] : nullptr;
    }
    for (uint8_t i = 1; i < (uint8_t)DetectionType::COUNT; i++) {
        const char* nm = detectionTypeName((DetectionType)i);
        if (nm && strcasecmp(nm, s) == 0) return simProfileFor((DetectionType)i);
    }
    return nullptr;
}

static std::string jsonEscaped(const char* s) {
    std::string r;
    for (; s && *s; s++) {
        const unsigned char c = (unsigned char)*s;
        switch (c) {
            case '"': r += "\\\""; break;
            case '\\': r += "\\\\"; break;
            case '\n': r += "\\n"; break;
            case '\r': r += "\\r"; break;
            case '\t': r += "\\t"; break;
            default:
                if (c < 0x20) {
                    char buf[8];
                    snprintf(buf, sizeof buf, "\\u%04x", c);
                    r += buf;
                } else {
                    r += (char)c;
                }
        }
    }
    return r;
}

extern "C" {

void sqw_ios_set_log_sink(sqw_ios_log_sink_fn sink) {
    g_simLogSink = sink;
}

void sqw_ios_set_paths(const char* nvs_dir, const char* log_dir) {
    if (nvs_dir && *nvs_dir) {
        std::error_code ec;
        std::filesystem::create_directories(nvs_dir, ec);
        setenv("SQUACHSIM_NVS", nvs_dir, 1);
    }
    if (log_dir && *log_dir) {
        std::error_code ec;
        std::filesystem::create_directories(log_dir, ec);
        setenv("SQUACHSIM_SD", log_dir, 1);
        g_log_dir = log_dir;
    }
    unsetenv("SQUACHSIM_ROTATE");
}

void sqw_ios_boot(void) {
    // SwiftUI can create a view struct more than once; boot the firmware once.
    static bool booted = false;
    if (booted) return;
    SimClock::virtualTime = true;
    TFT_eSPI::rotates = true;   // the corner rotate button swaps 320x240 <-> 240x320
    setup();
    // The Look tab lets the player wear anything from the start, quietly (no
    // unlock party on every launch).
    Squachy::allowAllOutfits();
    booted = true;
    captureFrame();
}

void sqw_ios_tick(void) {
    SimClock::nowMs += 33;
    pcradio::pump();
    loop();
    captureFrame();
}

void sqw_ios_touch(int phase, int x, int y) {
    if (phase == 2) {
        SimTouch::down = false;
        return;
    }
    screenToRaw(x, y, SimTouch::rawX, SimTouch::rawY);
    SimTouch::down = true;
}

int sqw_ios_width(void) { return tft.width(); }
int sqw_ios_height(void) { return tft.height(); }
const uint8_t* sqw_ios_rgba(void) { return g_rgba.empty() ? nullptr : g_rgba.data(); }
int sqw_ios_rgba_size(void) { return (int)g_rgba.size(); }

const char* sqw_ios_state(void) {
    static char buf[32];
    snprintf(buf, sizeof buf, "%s", stateName(state));
    return buf;
}

const char* sqw_ios_log_dir(void) {
    return g_log_dir.empty() ? "" : g_log_dir.c_str();
}

int sqw_ios_feed_ble(const uint8_t* addr, int addr_type, int rssi,
                     int adv_type, const uint8_t* payload, int len) {
    if (!addr || !payload || len <= 0) return 0;
    uint8_t a[6];
    memcpy(a, addr, 6);
    return pcradio::feedBle(a, (uint8_t)addr_type, (int8_t)rssi,
                            (uint8_t)adv_type, payload, (size_t)len) ? 1 : 0;
}

int sqw_ios_demo(const char* profile, int rssi) {
    if (!profile) return 0;
    const SimDetectionProfile* p = parseProfile(profile);
    if (!p) return 0;
    static uint16_t serial = 0;
    Detection d;
    simMakeDetection(d, *p, millis(), rssi, serial++);
    engine.postBle(d);
    return 1;
}

const char* sqw_ios_catalog(void) {
    return simProfileCatalog();
}

// ---- Look ------------------------------------------------------------------
const char* sqw_ios_chars(void) {
    static std::string out;
    out = "[";
    const uint8_t n = Squachy::characterCount();
    const uint8_t cur = Squachy::characterIndex();
    for (uint8_t i = 0; i < n; i++) {
        if (i) out += ",";
        out += "[\"";
        out += Squachy::characterNameAt(i);
        out += "\",";
        out += (i == cur) ? "1" : "0";
        out += "]";
    }
    out += "]";
    return out.c_str();
}

const char* sqw_ios_outfits(void) {
    static std::string out;
    out = "[";
    const uint8_t n = Squachy::outfitCount();
    const char* cur = Squachy::outfitName();
    for (uint8_t i = 0; i < n; i++) {
        const char* nm = Squachy::outfitNameAt(i);
        if (i) out += ",";
        out += "[\"";
        out += nm;
        out += "\",";
        out += (strcmp(nm, cur) == 0) ? "1" : "0";
        out += "]";
    }
    out += "]";
    return out.c_str();
}

int sqw_ios_set_char(int idx) {
    if (idx < 0 || idx >= (int)Squachy::characterCount()) return 0;
    Squachy::setCharacter((uint8_t)idx);
    return 1;
}

int sqw_ios_set_outfit(int idx) {
    if (idx < 0 || idx >= (int)Squachy::outfitCount()) return 0;
    Squachy::setOutfit((uint8_t)idx);
    return 1;
}

int sqw_ios_set_seasonal(int on) {
    Settings::setSeasonal(on != 0);
    return 1;
}

void sqw_ios_show_clear(void) {
    sqw_ios_force_clear();
    captureFrame();
}

int sqw_ios_set_location(double lat_deg, double lon_deg, double accuracy_m,
                         long long epoch_sec) {
    if (!(lat_deg >= -90.0 && lat_deg <= 90.0)) return 0;
    if (!(lon_deg >= -180.0 && lon_deg <= 180.0)) return 0;
    if (!(accuracy_m >= 0.0 && accuracy_m <= 100000.0)) return 0;
    const int32_t lat7 = (int32_t)std::llround(lat_deg * 10000000.0);
    const int32_t lon7 = (int32_t)std::llround(lon_deg * 10000000.0);
    int acc = (int)std::llround(accuracy_m);
    if (acc < 1) acc = 1;
    if (acc > 255) acc = 255;
    uint32_t epoch = 0;
    if (epoch_sec > 0) {
        epoch = epoch_sec > 0xFFFFFFFFLL ? 0xFFFFFFFFu : (uint32_t)epoch_sec;
    }
    Gnss::phone(lat7, lon7, (uint8_t)acc, epoch, millis());
    return 1;
}

// The firmware's own text for one log row, for the Log tab's detail card.
// A row only carries the type code, the vendor label and the name, which is
// exactly what DeviceInfo::find() uses on the watch, so a FLOCK row resolves
// to its device page (FLOCK CAMERA, FLOCK BLE, FLOCK POWER, ...) or falls
// back to the type's paragraph. Card lines come from the same table the
// watch's info card draws.
const char* sqw_ios_detect_info(const char* type, const char* vendor, const char* name) {
    DetectionType t = DetectionType::UNKNOWN;
    if (type) {
        for (uint8_t i = 1; i < (uint8_t)DetectionType::COUNT; i++) {
            const char* nm = detectionTypeName((DetectionType)i);
            if (nm && strcasecmp(nm, type) == 0) { t = (DetectionType)i; break; }
        }
    }
    const char* v = vendor ? vendor : "";
    const char* n = name ? name : "";
    const DeviceInfo::Device* dev = DeviceInfo::find(t, v, n);
    const char* title = DetectionInfo::titleFor(t, v, n);
    const char* explain = dev ? dev->text : DetectionInfo::explain(t);
    const DetectionInfo::CardLines card = DetectionInfo::cardLines(t, v, n);
    static std::string out;
    out = "{\"title\":\"";
    out += jsonEscaped(title ? title : "");
    out += "\",\"head\":\"";
    out += jsonEscaped(card.head);
    out += "\",\"why\":\"";
    out += jsonEscaped(card.why);
    out += "\",\"tip\":\"";
    out += jsonEscaped(card.tip);
    out += "\",\"explain\":\"";
    out += jsonEscaped(explain);
    out += "\"}";
    return out.c_str();
}

}   // extern "C"
