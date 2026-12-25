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
#include "signatures.h"
#include "ad_fields.h"
#include "remote_id.h"

extern "C" void sqw_ios_force_clear(void);   // main.cpp, SQW_IOS builds

#include <algorithm>
#include <cctype>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <ctime>
#include <fstream>
#include <map>
#include <set>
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

// One 128-bit UUID from a service UUID list (little-endian on air, as the AD
// carries it) against the usual big-endian hex form. The same compare
// NimBLEUUID::equals() makes in detection.cpp.
static bool uuid128Is(const uint8_t* le, const char* hex) {
    uint8_t be[16];
    int n = 0, hi = -1;
    for (const char* p = hex; *p; p++) {
        if (*p == '-') continue;
        const char c = (char)tolower((unsigned char)*p);
        const int v = (c >= '0' && c <= '9') ? c - '0' : (c >= 'a' && c <= 'f') ? c - 'a' + 10 : -1;
        if (v < 0 || n >= 16) return false;
        if (hi < 0) hi = v;
        else { be[n++] = (uint8_t)((hi << 4) | v); hi = -1; }
    }
    if (hi >= 0 || n != 16) return false;
    for (int k = 0; k < 16; k++) if (le[15 - k] != be[k]) return false;
    return true;
}

// ---- BLE scan sessions (see the scan section of ios_engine.h) ----------------
// One CSV per scan. Every advert the phone hears reaches sqw_ios_scan_note();
// the record for a device keeps its first and last time, advert count, best
// and last signal, its label, the advert detail and the phone's position.
namespace {

struct ScanRec {
    long long first = 0, last = 0;
    int adverts = 0, best = 0, lastRssi = 0;
    std::string id, name, category, type, vendor, conf, heading, hint, kind;
    std::string mfgId, mfgName, mfgData, services, serviceData;
    bool connectable = false;
    int tx = 128;                    // 128 = the advert gave no TX power
    std::set<std::string> payloadSet;
    std::vector<std::string> payloads;   // first 4 distinct payloads, for the file
    std::string lat, lon, acc, lastLat, lastLon, lastAcc;
};

// One device on the Wi-Fi network the phone is joined to, found by the app's
// Wi-Fi scan (router, UPnP device, host with an open camera / web / RTSP
// port). Keyed by IPv4 address.
struct ScanWifiRec {
    long long first = 0, last = 0;
    std::string address, name, kind, type, vendor, conf, heading, model, services, evidence;
};

struct ScanSessionState {
    bool active = false;
    long long started = 0, ended = 0, updated = 0, lastWrite = 0;
    int totalAdverts = 0;
    std::string file, name, reason;
    std::vector<std::string> order;
    std::map<std::string, ScanRec> recs;
    std::vector<std::string> wifiOrder;
    std::map<std::string, ScanWifiRec> wifiRecs;
};

ScanSessionState g_scan;

// Commas and control characters become dots so a name never shifts columns.
std::string scanSafe(const char* s, size_t maxLen) {
    std::string r;
    for (; s && *s && r.size() < maxLen; s++) {
        const unsigned char c = (unsigned char)*s;
        r += (c == ',' || c < 0x20 || c == 0x7F) ? '.' : (char)c;
    }
    return r;
}

std::string scanHex(const uint8_t* d, size_t n) {
    static const char H[] = "0123456789ABCDEF";
    std::string s;
    s.reserve(n * 2);
    for (size_t i = 0; i < n; i++) {
        s += H[d[i] >> 4];
        s += H[d[i] & 0x0F];
    }
    return s;
}

std::string scanIsoUtc(long long epoch) {
    time_t t = (time_t)epoch;
    struct tm tm;
    gmtime_r(&t, &tm);
    char b[32];
    snprintf(b, sizeof b, "%04d-%02d-%02dT%02d:%02d:%02dZ",
             tm.tm_year + 1900, tm.tm_mon + 1, tm.tm_mday,
             tm.tm_hour, tm.tm_min, tm.tm_sec);
    return b;
}

std::string scanIsoLocal(long long epoch) {
    time_t t = (time_t)epoch;
    struct tm tm;
    localtime_r(&t, &tm);
    char b[64];
    if (strftime(b, sizeof b, "%Y-%m-%d %H:%M:%S %z", &tm) == 0) b[0] = 0;
    return b;
}

// scan-YYYYMMDD-HHMMSS.csv in local time; bump > 1 adds a -2, -3... suffix.
std::string scanFileName(long long epoch, int bump) {
    time_t t = (time_t)epoch;
    struct tm tm;
    localtime_r(&t, &tm);
    char b[80];
    if (bump <= 1) {
        snprintf(b, sizeof b, "scan-%04d%02d%02d-%02d%02d%02d.csv",
                 tm.tm_year + 1900, tm.tm_mon + 1, tm.tm_mday,
                 tm.tm_hour, tm.tm_min, tm.tm_sec);
    } else {
        snprintf(b, sizeof b, "scan-%04d%02d%02d-%02d%02d%02d-%d.csv",
                 tm.tm_year + 1900, tm.tm_mon + 1, tm.tm_mday,
                 tm.tm_hour, tm.tm_min, tm.tm_sec, bump);
    }
    return b;
}

std::string scanCoord(double v) {
    char b[32];
    snprintf(b, sizeof b, "%.7f", v);
    return b;
}

std::string scanAcc(double v) {
    long a = (long)std::llround(v);
    if (a < 1) a = 1;
    if (a > 255) a = 255;
    return std::to_string(a);
}

const char kScanColumns[] =
    "first_seen,last_seen,seconds,adverts,best_rssi,last_rssi,category,type,"
    "vendor,conf,heading,name,id,hint,kind,connectable,tx,mfg_id,mfg_name,"
    "mfg_data,services,service_data,payloads,payload_count,lat,lon,acc,"
    "last_lat,last_lon,last_acc\n";

// The Wi-Fi scan's table, written after the Bluetooth rows only when the
// session found at least one device on the joined network.
const char kScanWifiColumns[] =
    "wifi_address,wifi_name,wifi_kind,wifi_type,wifi_vendor,wifi_conf,"
    "wifi_heading,wifi_model,wifi_services,wifi_evidence,wifi_first_seen,"
    "wifi_last_seen\n";

std::string scanBuild() {
    std::string out;
    out.reserve(2048 + g_scan.order.size() * 400);
    out += "# Squatcher BLE scan log\n";
    out += "# format,1\n";
    out += "# app,Squatcher 1.56.0\n";
    out += "# started," + scanIsoUtc(g_scan.started) + "\n";
    out += "# started_local," + scanIsoLocal(g_scan.started) + "\n";
    if (!g_scan.active && g_scan.ended > 0) {
        out += "# ended," + scanIsoUtc(g_scan.ended) + "\n";
        out += "# duration_s," + std::to_string(g_scan.ended - g_scan.started) + "\n";
        out += "# end_reason," + (g_scan.reason.empty() ? std::string("stopped") : g_scan.reason) + "\n";
    }
    out += "# updated," + scanIsoUtc(g_scan.updated > 0 ? g_scan.updated : g_scan.started) + "\n";
    out += "# adverts," + std::to_string(g_scan.totalAdverts) + "\n";
    out += "# devices," + std::to_string(g_scan.order.size()) + "\n";
    out += "# wifi_devices," + std::to_string(g_scan.wifiOrder.size()) + "\n";
    // What the scan heard, by group label, most seen first.
    std::map<std::string, int> catCount;
    for (const auto& id : g_scan.order) {
        auto it = g_scan.recs.find(id);
        if (it == g_scan.recs.end()) continue;
        const std::string& c = it->second.category.empty() ? std::string("Other") : it->second.category;
        catCount[c]++;
    }
    std::vector<std::pair<std::string, int>> cats(catCount.begin(), catCount.end());
    std::sort(cats.begin(), cats.end(), [](const std::pair<std::string, int>& a,
                                          const std::pair<std::string, int>& b) {
        if (a.second != b.second) return a.second > b.second;
        return a.first < b.first;
    });
    out += "# categories,";
    for (size_t i = 0; i < cats.size(); i++) {
        if (i) out += ';';
        out += cats[i].first + ":" + std::to_string(cats[i].second);
    }
    out += "\n# note,commas and line breaks in text fields are written as dots so columns do not shift\n";
    out += kScanColumns;
    for (const auto& id : g_scan.order) {
        auto it = g_scan.recs.find(id);
        if (it == g_scan.recs.end()) continue;
        const ScanRec& r = it->second;
        std::string row;
        bool firstField = true;
        auto add = [&row, &firstField](const std::string& v) {
            if (!firstField) row += ',';
            row += v;
            firstField = false;
        };
        add(scanIsoUtc(r.first));
        add(scanIsoUtc(r.last));
        add(std::to_string(r.last - r.first));
        add(std::to_string(r.adverts));
        add(std::to_string(r.best));
        add(std::to_string(r.lastRssi));
        add(r.category);
        add(r.type);
        add(r.vendor);
        add(r.conf);
        add(r.heading);
        add(r.name);
        add(r.id);
        add(r.hint);
        add(r.kind);
        add(r.connectable ? "true" : "false");
        add(r.tx >= -127 && r.tx <= 127 ? std::to_string(r.tx) : std::string());
        add(r.mfgId);
        add(r.mfgName);
        add(r.mfgData);
        add(r.services);
        add(r.serviceData);
        std::string pl;
        for (size_t i = 0; i < r.payloads.size(); i++) {
            if (i) pl += ';';
            pl += r.payloads[i];
        }
        add(pl);
        add(std::to_string((int)r.payloadSet.size()));
        add(r.lat);
        add(r.lon);
        add(r.acc);
        add(r.lastLat);
        add(r.lastLon);
        add(r.lastAcc);
        out += row;
        out += '\n';
    }
    if (!g_scan.wifiOrder.empty()) {
        out += kScanWifiColumns;
        for (const auto& addr : g_scan.wifiOrder) {
            auto it = g_scan.wifiRecs.find(addr);
            if (it == g_scan.wifiRecs.end()) continue;
            const ScanWifiRec& r = it->second;
            std::string row;
            bool firstField = true;
            auto add = [&row, &firstField](const std::string& v) {
                if (!firstField) row += ',';
                row += v;
                firstField = false;
            };
            add(r.address);
            add(r.name);
            add(r.kind);
            add(r.type);
            add(r.vendor);
            add(r.conf);
            add(r.heading);
            add(r.model);
            add(r.services);
            add(r.evidence);
            add(scanIsoUtc(r.first));
            add(scanIsoUtc(r.last));
            out += row;
            out += '\n';
        }
    }
    return out;
}

// Write through a .tmp file and rename, so a reader never sees half a file.
// The .tmp name does not end in .csv, so the app's list ignores it.
void scanWrite() {
    if (g_scan.file.empty()) return;
    const std::string body = scanBuild();
    const std::string tmp = g_scan.file + ".tmp";
    {
        std::ofstream f(tmp, std::ios::binary | std::ios::trunc);
        if (!f) return;
        f.write(body.data(), (std::streamsize)body.size());
        if (!f.good()) { f.close(); std::error_code ec; std::filesystem::remove(tmp, ec); return; }
    }
    std::error_code ec;
    std::filesystem::rename(tmp, g_scan.file, ec);
    if (ec) {
        std::error_code ec2;
        std::filesystem::remove(g_scan.file, ec2);
        std::filesystem::rename(tmp, g_scan.file, ec);
        if (ec) { std::filesystem::remove(tmp, ec2); return; }
    }
    g_scan.lastWrite = g_scan.updated;
}

}   // namespace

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
    // Every type in the catalogue is picked up on the phone. IBEACON and
    // LISTENER ship off in the firmware's type filter (they would flood the
    // watch's alert screen); the iPhone is used as a field scanner, so a
    // match in either is logged and alerted like the rest.
    for (uint8_t i = 0; i < CATALOGUE_N; i++) {
        const DetectionType t = catalogueAt(i);
        if (!Settings::typeEnabled(t)) Settings::toggleType(t);
    }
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
    // Demo rows carry a reserved local-use address (02:5A:51:...) so the app
    // can keep them out of field counts, profiles and reports. The row still
    // goes to the CSV log as before; no real detection is changed.
    d.mac[0] = 0x02; d.mac[1] = 0x5A; d.mac[2] = 0x51;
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

// The Signals tab's label for a live advert: what the firmware's BLE matcher
// would call it. The matching order and the vendor label chain mirror the BLE
// scan callback in src/detection.cpp step for step, using the same signature
// tables and helper predicates, so the label here and the Log tab row written
// by the engine agree. The steps: manufacturer ID (plus the Apple checks for
// AirTag, iBeacon and a HomePod's Siri block), the raw-advert AirTag patterns,
// Remote ID, Axon's BWCDEVICE tag, Google Find Hub, a known 16-bit service
// data UUID, the service UUID lists (16-bit through kUuidTable, 128-bit for
// the five named services), then the advertised name. The MAC OUI table is not
// used: iOS gives no real Bluetooth address, only a per-app pseudonym.
const char* sqw_ios_classify_ble(const uint8_t* payload, int len) {
    DetectionType type = DetectionType::UNKNOWN;
    const char* label = nullptr;
    bool matchedByName = false;
    char name[20] = {0};
    std::string hint, cat;
    std::string mfgHex, mfgName;
    if (payload && len > 0) {
        const size_t n = (size_t)(len > 255 ? 255 : len);
        AdFields::copyName(payload, n, name, sizeof name);

        // 1. Manufacturer data: the company ID, then Apple's own checks.
        const uint8_t* mfg = nullptr;
        const size_t mfgLen = AdFields::find(payload, n, 0xFF, 0, &mfg);
        if (mfgLen >= 2) {
            const uint16_t mfgId = (uint16_t)(mfg[0] | ((uint16_t)mfg[1] << 8));
            char mfgBuf[8];
            snprintf(mfgBuf, sizeof mfgBuf, "0x%04X", mfgId);
            mfgHex = mfgBuf;
            if (const char* nm = mfgIdName(mfgId)) mfgName = nm;
            type = lookupMfgId(mfgId);
            label = mfgIdName(mfgId);
            if (type == DetectionType::AIRTAG && !isAirTagPayload(payload, (uint8_t)n)) {
                type = DetectionType::UNKNOWN;
                label = nullptr;
                if (isIBeacon(mfg, (uint8_t)mfgLen)) {
                    type = DetectionType::IBEACON;
                } else if (isHomePodSiri(mfg, (uint8_t)mfgLen)) {
                    type = DetectionType::LISTENER;
                    label = "HomePod";
                }
            }
        }
        // 2. Raw-advert checks, in the firmware's order. The random-static
        // address rule for AirTags is skipped: AdPayload.pseudoAddress()
        // forces those two bits, so it always passes on iOS.
        if (type == DetectionType::UNKNOWN && isAirTagPayload(payload, (uint8_t)n))
            type = DetectionType::AIRTAG;
        if (type == DetectionType::UNKNOWN && RemoteId::present(payload, (uint8_t)n)) {
            type = DetectionType::DRONE;
            label = uuidName(0xFFFA);
        }
        if (type == DetectionType::UNKNOWN && isAxonBwcPayload(payload, (uint8_t)n)) {
            type = DetectionType::AXON;
            label = "Axon-BWC";
        }
        if (type == DetectionType::UNKNOWN && isFmdnPayload(payload, (uint8_t)n)) {
            type = DetectionType::GOOGLE_TAG;
            label = "FindHub";
        }
        // 3. A known 16-bit UUID carried as service data.
        if (type == DetectionType::UNKNOWN) {
            const uint16_t u = serviceDataUuid(payload, (uint8_t)n);
            if (u) { type = lookupUuid(u); label = uuidName(u); }
        }
        // 4. Service UUID lists: 16-bit (AD 0x02/0x03) through kUuidTable,
        // 128-bit (AD 0x06/0x07) for the five named services.
        if (type == DetectionType::UNKNOWN) {
            for (size_t i = 0; i + 1 < n; ) {
                const uint8_t l = payload[i];
                if (!l || i + 1 + l > n) break;
                const uint8_t t = payload[i + 1];
                const uint8_t* d = payload + i + 2;
                const size_t dn = (size_t)l - 1;
                if (t == 0x02 || t == 0x03) {
                    for (size_t j = 0; j + 1 < dn; j += 2) {
                        const uint16_t k = (uint16_t)(d[j] | ((uint16_t)d[j + 1] << 8));
                        if (k == 0xFEAA) continue;   // Eddystone; Find Hub is matched above
                        if (lookupUuid(k) != DetectionType::UNKNOWN) {
                            type = lookupUuid(k);
                            label = uuidName(k);
                            break;
                        }
                    }
                    if (type != DetectionType::UNKNOWN) break;
                } else if (t == 0x06 || t == 0x07) {
                    for (size_t j = 0; j + 15 < dn; j += 16) {
                        const uint8_t* u = d + j;
                        if (uuid128Is(u, "e8ccbb38-9532-46a8-9fe5-1814df172e6f")) {
                            type = DetectionType::FLOCK;
                            break;
                        }
                        if (uuid128Is(u, "7905fff0-b5ce-4e99-a40f-4b1e122d00d0")) {
                            type = DetectionType::META;
                            label = "HeyCyan";
                            break;
                        }
                        if (uuid128Is(u, "47686f73-7445-5350-4272-696467655376") ||
                            uuid128Is(u, "0547686f-7374-4553-5042-726964675354")) {
                            type = DetectionType::HACKER;
                            label = "WardriveESP";
                            break;
                        }
                        if (uuid128Is(u, "4fafc201-1fb5-459e-8fcc-c5c9c331914b") &&
                            strcmp(name, "Biscuit") == 0) {
                            type = DetectionType::HACKER;
                            label = "Biscuit";
                            break;
                        }
                    }
                    if (type != DetectionType::UNKNOWN) break;
                }
                i += 1 + l;
            }
        }
        // 5. The advertised name.
        if (type == DetectionType::UNKNOWN && name[0]) {
            type = lookupBtName(name);
            label = nullptr;
            matchedByName = (type != DetectionType::UNKNOWN);
        }
        // The shape hint: what the advert looks like when it names nothing
        // (rawBleKindOf, the same guess the watch's raw scan shows).
        const uint8_t kind = rawBleKindOf(payload, n);
        if (kind != RAW_KIND_NONE) {
            hint = rawBleKindLabel(kind);
            cat = rawBleCatLabel(rawBleCatOf(kind, false));
        }
    }
    const char* vendor = nullptr;
    Confidence conf = Confidence::LOW_CONF;
    const char* title = "";
    if (type != DetectionType::UNKNOWN) {
        // The vendor label chain from detection.cpp, so the device page found
        // by titleFor() is the page the watch shows for the same match.
        if (type == DetectionType::AIRTAG)                vendor = "Apple";
        else if (type == DetectionType::DRONE)            vendor = "DroneID";
        else if (type == DetectionType::META)             vendor = label ? label : "Meta";
        else if (type == DetectionType::RAVEN)            vendor = "Raven";
        else if (type == DetectionType::FLOCK)            vendor = "Flock-BLE";
        else if (type == DetectionType::SAMSUNG_TAG)      vendor = "Samsung";
        else if (type == DetectionType::GOOGLE_TAG)       vendor = label ? label : "Google";
        else if (type == DetectionType::TILE)             vendor = "Tile";
        else if (type == DetectionType::AXON)             vendor = label ? label : (strcasestr(name, "BodyWorn") ? "BodyWorn" : "Axon");
        else if (type == DetectionType::IBEACON)          vendor = "iBeacon";
        else if (type == DetectionType::HACKER) {
            if (label && strcmp(label, "Flipper") != 0)              vendor = label;
            else if (strncmp(name, "WardriveESP", 11) == 0 ||
                     strncmp(name, "iosESP", 6) == 0)                vendor = "WardriveESP";
            else                                                     vendor = "Flipper";
        }
        else if (type == DetectionType::LISTENER)         vendor = label ? label : "Sonos";
        else if (type == DetectionType::SKIMMER && label) vendor = label;
        else                                              vendor = "BLE";

        conf = confidenceFor(type);
        if (type == DetectionType::HACKER)
            conf = matchedByName ? Confidence::MED_CONF : Confidence::HIGH_CONF;
        if (type == DetectionType::LISTENER && label && strcmp(label, "HomePod") == 0)
            conf = Confidence::HIGH_CONF;
        if (type == DetectionType::FLOCK && matchedByName && isBareSerialName(name))
            conf = Confidence::LOW_CONF;
        title = DetectionInfo::titleFor(type, vendor, name);
    }
    static std::string out;
    out = "{\"type\":\"";
    out += type != DetectionType::UNKNOWN ? detectionTypeName(type) : "";
    out += "\",\"title\":\"";
    out += jsonEscaped(title);
    out += "\",\"vendor\":\"";
    out += jsonEscaped(vendor ? vendor : "");
    out += "\",\"conf\":\"";
    out += type != DetectionType::UNKNOWN ? confidenceLabel(conf) : "";
    out += "\",\"mfg\":\"";
    out += mfgHex;
    out += "\",\"mfgName\":\"";
    out += jsonEscaped(mfgName.c_str());
    out += "\",\"hint\":\"";
    out += jsonEscaped(hint.c_str());
    out += "\",\"cat\":\"";
    out += jsonEscaped(cat.c_str());
    out += "\"}";
    return out.c_str();
}

// ---- Wi-Fi labels: what the firmware's Wi-Fi rules call a network ----------
// Mirrors processWiFiQ() in src/detection.cpp: the OUI table on the BSSID with
// that row's own grade first, then lookupSsid() when that finds nothing (its
// rows have no per-row grade, so the type's grade is used). The vendor label
// comes from the table that matched and the title is the firmware's device
// page heading. The iPhone gives no BSSID for the joined network, so the app
// calls it with bssid "" and the name alone decides.
const char* sqw_ios_classify_wifi(const char* ssid, const char* bssid) {
    const char* name = ssid ? ssid : "";
    DetectionType type = DetectionType::UNKNOWN;
    Confidence conf = Confidence::HIGH_CONF;
    bool matchedBySsid = false;
    uint8_t mac[6] = {0};
    bool haveMac = false;
    if (bssid && *bssid) {
        unsigned b[6] = {0};
        int got = sscanf(bssid, "%x:%x:%x:%x:%x:%x", &b[0], &b[1], &b[2], &b[3], &b[4], &b[5]);
        if (got != 6)
            got = sscanf(bssid, "%x-%x-%x-%x-%x-%x", &b[0], &b[1], &b[2], &b[3], &b[4], &b[5]);
        if (got == 6) {
            bool ok = true;
            for (int i = 0; i < 6; i++) {
                if (b[i] > 0xFF) ok = false;
                mac[i] = (uint8_t)b[i];
            }
            haveMac = ok;
        }
    }
    if (haveMac) type = lookupOui(mac, &conf);
    if (type == DetectionType::UNKNOWN && name[0]) {
        type = lookupSsid(name);
        matchedBySsid = (type != DetectionType::UNKNOWN);
        if (matchedBySsid) conf = confidenceFor(type);
    }
    static std::string out;
    if (type == DetectionType::UNKNOWN) {
        out = "{\"type\":\"\",\"title\":\"\",\"vendor\":\"\",\"conf\":\"\"}";
        return out.c_str();
    }
    const char* vendor = nullptr;
    if (matchedBySsid) vendor = ssidVendorName(name);
    else if (haveMac) vendor = ouiVendor(mac);
    if (!vendor || !*vendor) vendor = detectionTypeName(type);
    const std::string title = DetectionInfo::titleFor(type, vendor, name);
    out = "{\"type\":\"";
    out += detectionTypeName(type);
    out += "\",\"title\":\"";
    out += jsonEscaped(title.c_str());
    out += "\",\"vendor\":\"";
    out += jsonEscaped(vendor);
    out += "\",\"conf\":\"";
    out += confidenceLabel(conf);
    out += "\"}";
    return out.c_str();
}

// ---- BLE scan sessions: every advert the phone hears, one CSV per scan ------
int sqw_ios_scan_begin(long long epoch_sec) {
    if (g_scan.active) return 0;
    if (epoch_sec <= 0 || g_log_dir.empty()) return 0;
    const std::string dir = g_log_dir + "/Scans";
    std::error_code ec;
    std::filesystem::create_directories(dir, ec);
    if (!std::filesystem::is_directory(dir, ec)) return 0;
    g_scan = ScanSessionState();
    g_scan.started = epoch_sec;
    g_scan.updated = epoch_sec;
    g_scan.lastWrite = epoch_sec;
    for (int bump = 1; bump < 1000; bump++) {
        const std::string nm = scanFileName(epoch_sec, bump);
        if (!std::filesystem::exists(dir + "/" + nm, ec)) {
            g_scan.name = nm;
            break;
        }
    }
    if (g_scan.name.empty()) return 0;
    g_scan.file = dir + "/" + g_scan.name;
    g_scan.active = true;
    scanWrite();          // the file exists from the first second of the scan
    return 1;
}

int sqw_ios_scan_note(long long epoch_sec, const char* id, const char* name, int rssi,
                      const char* category, const char* type, const char* vendor,
                      const char* conf, const char* heading, const char* hint,
                      const char* kind, int connectable, int tx,
                      const char* mfg_id, const char* mfg_name, const char* mfg_data,
                      const char* services, const char* service_data,
                      const uint8_t* payload, int payload_len,
                      double lat, double lon, double acc) {
    if (!g_scan.active || !id || !*id || epoch_sec <= 0) return 0;
    if (epoch_sec < g_scan.started) epoch_sec = g_scan.started;
    auto ins = g_scan.recs.emplace(id, ScanRec());
    ScanRec& r = ins.first->second;
    if (ins.second) {
        g_scan.order.push_back(id);
        r.first = epoch_sec;
        r.best = rssi;
    }
    r.last = epoch_sec;
    r.adverts++;
    r.lastRssi = rssi;
    if (rssi > r.best) r.best = rssi;
    r.id = scanSafe(id, 32);
    if (name && *name) r.name = scanSafe(name, 64);
    if (category && *category) r.category = scanSafe(category, 32);
    if (type && *type) r.type = scanSafe(type, 24);
    if (vendor && *vendor) r.vendor = scanSafe(vendor, 32);
    if (conf && *conf) r.conf = scanSafe(conf, 16);
    if (heading && *heading) r.heading = scanSafe(heading, 32);
    if (hint && *hint && strcmp(hint, "(unnamed)") != 0) r.hint = scanSafe(hint, 24);
    if (kind && *kind) r.kind = scanSafe(kind, 16);
    r.connectable = connectable != 0;
    if (tx >= -127 && tx <= 127) r.tx = tx;
    if (mfg_id && *mfg_id) r.mfgId = scanSafe(mfg_id, 12);
    if (mfg_name && *mfg_name) r.mfgName = scanSafe(mfg_name, 32);
    if (mfg_data && *mfg_data) r.mfgData = scanSafe(mfg_data, 510);
    if (services && *services) r.services = scanSafe(services, 240);
    if (service_data && *service_data) r.serviceData = scanSafe(service_data, 240);
    if (payload && payload_len > 0) {
        const size_t pn = (size_t)(payload_len > 255 ? 255 : payload_len);
        // 64 different payloads is plenty for one device; the count stops
        // there so a chatty device cannot grow memory all drive.
        if (r.payloadSet.size() < 64) {
            const std::string hx = scanHex(payload, pn);
            if (r.payloadSet.insert(hx).second && r.payloads.size() < 4) r.payloads.push_back(hx);
        }
    }
    if (std::isfinite(lat) && std::isfinite(lon) && std::isfinite(acc) &&
        acc > 0.0 && lat >= -90.0 && lat <= 90.0 && lon >= -180.0 && lon <= 180.0) {
        const std::string ls = scanCoord(lat), os = scanCoord(lon), as = scanAcc(acc);
        if (r.lat.empty()) {
            r.lat = ls;
            r.lon = os;
            r.acc = as;
        }
        r.lastLat = ls;
        r.lastLon = os;
        r.lastAcc = as;
    }
    g_scan.totalAdverts++;
    if (epoch_sec > g_scan.updated) g_scan.updated = epoch_sec;
    // A snapshot about every 3 s (and always at the end), so the file on disk
    // is never far behind a running scan.
    if (epoch_sec - g_scan.lastWrite >= 3) scanWrite();
    return 1;
}

int sqw_ios_scan_wifi(long long epoch_sec, const char* address, const char* name,
                      const char* kind, const char* type, const char* vendor,
                      const char* conf, const char* heading, const char* model,
                      const char* services, const char* evidence) {
    if (!g_scan.active || !address || !*address || epoch_sec <= 0) return 0;
    if (epoch_sec < g_scan.started) epoch_sec = g_scan.started;
    auto ins = g_scan.wifiRecs.emplace(address, ScanWifiRec());
    ScanWifiRec& r = ins.first->second;
    if (ins.second) {
        g_scan.wifiOrder.push_back(address);
        r.first = epoch_sec;
    }
    r.last = epoch_sec;
    r.address = scanSafe(address, 40);
    if (name && *name) r.name = scanSafe(name, 64);
    if (kind && *kind) r.kind = scanSafe(kind, 24);
    if (type && *type) r.type = scanSafe(type, 24);
    if (vendor && *vendor) r.vendor = scanSafe(vendor, 40);
    if (conf && *conf) r.conf = scanSafe(conf, 16);
    if (heading && *heading) r.heading = scanSafe(heading, 40);
    if (model && *model) r.model = scanSafe(model, 64);
    if (services && *services) r.services = scanSafe(services, 160);
    if (evidence && *evidence) r.evidence = scanSafe(evidence, 240);
    if (epoch_sec > g_scan.updated) g_scan.updated = epoch_sec;
    // Same snapshot rule as the Bluetooth notes: the file on disk stays a few
    // seconds behind a running scan.
    if (epoch_sec - g_scan.lastWrite >= 3) scanWrite();
    return 1;
}

int sqw_ios_scan_end(long long epoch_sec, const char* reason) {
    if (!g_scan.active) return 0;
    g_scan.active = false;
    long long ended = epoch_sec;
    if (ended < g_scan.updated) ended = g_scan.updated;
    if (ended < g_scan.started) ended = g_scan.started;
    g_scan.ended = ended;
    g_scan.updated = ended;
    g_scan.reason = scanSafe(reason && *reason ? reason : "stopped", 24);
    scanWrite();
    return 1;
}

const char* sqw_ios_scan_file(void) {
    // Only while a session is active: an empty string means no scan is
    // running, so the app can tell the live session from an ended one.
    return (g_scan.active && !g_scan.file.empty()) ? g_scan.file.c_str() : "";
}

}   // extern "C"
