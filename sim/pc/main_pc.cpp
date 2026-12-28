// SquachWatch-PC -- interactive harness around the firmware's REAL main.cpp
// and REAL detection.cpp. Uses the same stdin/stdout protocol as
// sim/main_live.cpp, plus commands that feed observations from the PC radio
// bridge (squachwatch_pc.py):
//
//   D <x> <y>                       touch down / hold
//   M <x> <y>                       touch move
//   U                               touch up
//   S [n]                           step n loop() iterations, emit one frame
//   R                               report AppState on stderr
//   T <profile> [rssi]              synthetic detection (demo / testing)
//   Y                               detection profile catalog as JSON
//   B <addr> <type> <rssi> <advtype> <payloadhex>
//                                   raw BLE advertisement -> real engine
//   W <bssid> <rssi> <channel> <enc> <ssidhex>
//                                   Wi-Fi AP -> beacon -> real engine
//   F <framehex> <rssi> <channel>   raw 802.11 frame (without FCS) -> engine
//   C                               clear pending WLAN scan table
//   L <bssid> <rssi> <channel> <enc> <ssidhex>
//                                   add one AP to the WLAN scan table
//   Q                               quit
//
// Frame header: "FRM <w> <h> <bytes> <state>\n" + RGB888 bytes.
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <strings.h>
#include <string>
#include <vector>
#ifdef _WIN32
#include <fcntl.h>
#include <io.h>
#endif

#include <TFT_eSPI.h>
#include "state.h"
#include "detection.h"
#include "sim_touch.h"
#include "sim_detections.h"
#include "pc_bridge.h"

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
        case AppState::STATS: return "STATS";
        case AppState::WHACK: return "WHACK";
        case AppState::SAYS: return "SAYS";
        case AppState::RADAR: return "RADAR";
        default: return "?";
    }
}

static void emitFrame() {
    const int w = tft.width(), h = tft.height();
    const std::vector<uint16_t>& src = tft.pixelsRGB565();
    static std::vector<uint8_t> rgb;
    rgb.clear();
    rgb.reserve(src.size() * 3);
    for (uint16_t v : src) {
        uint8_t r = (v >> 11) & 0x1F, g = (v >> 5) & 0x3F, b = v & 0x1F;
        rgb.push_back((uint8_t)((r << 3) | (r >> 2)));
        rgb.push_back((uint8_t)((g << 2) | (g >> 4)));
        rgb.push_back((uint8_t)((b << 3) | (b >> 2)));
    }
    printf("FRM %d %d %zu %s\n", w, h, rgb.size(), stateName(state));
    fwrite(rgb.data(), 1, rgb.size(), stdout);
    fflush(stdout);
}

static const SimDetectionProfile* parseProfile(const char* s) {
    while (*s == ' ') s++;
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

static int hexNibble(char c) {
    if (c >= '0' && c <= '9') return c - '0';
    if (c >= 'a' && c <= 'f') return c - 'a' + 10;
    if (c >= 'A' && c <= 'F') return c - 'A' + 10;
    return -1;
}

// Decode an even-length hex string. Returns false on any bad byte.
static bool hexDecode(const char* s, uint8_t* out, size_t cap, size_t& len) {
    len = 0;
    while (*s == ' ' || *s == '\t') s++;
    const size_t n = strlen(s);
    if (n % 2) return false;
    for (size_t i = 0; i < n; i += 2) {
        const int hi = hexNibble(s[i]), lo = hexNibble(s[i + 1]);
        if (hi < 0 || lo < 0 || len >= cap) return false;
        out[len++] = (uint8_t)((hi << 4) | lo);
    }
    return true;
}

// Parse "aabbccddeeff" (or with colons) into 6 bytes in display order
// (aa, bb, ...). Returns false unless exactly six bytes were given.
static bool parseMac(const char* s, uint8_t out[6]) {
    uint8_t bytes[6];
    size_t n = 0;
    int hi = -1;
    for (const char* p = s; *p; ++p) {
        if (*p == ':' || *p == '-' || *p == '.') continue;
        const int v = hexNibble(*p);
        if (v < 0) return false;
        if (hi < 0) hi = v;
        else {
            if (n >= 6) return false;
            bytes[n++] = (uint8_t)((hi << 4) | v);
            hi = -1;
        }
    }
    if (hi >= 0 || n != 6) return false;
    memcpy(out, bytes, 6);
    return true;
}

static const uint32_t STEP_MS = 33;

int main() {
#ifdef _WIN32
    // RGB888 frames are binary: stop the CRT turning 0x0A into CRLF.
    _setmode(_fileno(stdout), _O_BINARY);
#endif
    SimClock::virtualTime = true;
    TFT_eSPI::rotates = getenv("SQUACHSIM_ROTATE") != nullptr;
    setup();
    // Tell the orchestrator this process is ready for observations.
    fprintf(stderr, "[pc] squachwatch-pc ready\n");
    fflush(stderr);

    char line[4096];
    while (fgets(line, sizeof(line), stdin)) {
        size_t len = strlen(line);
        while (len && (line[len - 1] == '\n' || line[len - 1] == '\r')) line[--len] = 0;
        char cmd = line[0];
        if (cmd == 'Q') break;

        if (cmd == 'D' || cmd == 'M') {
            int x = 0, y = 0;
            if (sscanf(line + 1, "%d %d", &x, &y) == 2) {
                screenToRaw(x, y, SimTouch::rawX, SimTouch::rawY);
                SimTouch::down = true;
            }
        } else if (cmd == 'U') {
            SimTouch::down = false;
        } else if (cmd == 'T') {
            char* arg = line + 1;
            while (*arg == ' ' || *arg == '\t') arg++;
            char* sp = strpbrk(arg, " \t");
            int rssi = 0;
            if (sp) { *sp = 0; rssi = atoi(sp + 1); }
            if (const SimDetectionProfile* p = parseProfile(arg)) {
                static uint16_t serial = 0;
                Detection d;
                simMakeDetection(d, *p, millis(), rssi, serial++);
                engine.postBle(d);
                fprintf(stderr, "[demo] %s (%s) %s %ddBm\n",
                        detectionTypeName(p->type), p->label, d.name, d.rssi);
            } else {
                fprintf(stderr, "[demo] unknown profile: %s\n", arg);
            }
        } else if (cmd == 'B') {
            // B <addr> <addrType> <rssi> <advType> <payloadhex>
            char addrS[32] = {0}, payS[256] = {0};
            int at = 0, rssi = -127, advType = 0;
            if (sscanf(line + 1, "%31s %d %d %d %255s", addrS, &at, &rssi, &advType, payS) == 5) {
                uint8_t disp[6], payload[64];
                size_t plen = 0;
                if (!parseMac(addrS, disp) || !hexDecode(payS, payload, sizeof payload, plen)) {
                    fprintf(stderr, "[pc] bad B line\n");
                } else {
                    // WLAN/BLE helpers print the address MSB first; NimBLE's
                    // val array is least-significant byte first.
                    uint8_t lsb[6];
                    for (int i = 0; i < 6; i++) lsb[i] = disp[5 - i];
                    if (plen > 62) plen = 62;
                    pcradio::feedBle(lsb, (uint8_t)at, (int8_t)rssi, (uint8_t)advType, payload, plen);
                }
            }
        } else if (cmd == 'W') {
            // W <bssid> <rssi> <channel> <enc> <ssidhex>
            char macS[32] = {0}, ssidS[128] = {0};
            int rssi = -127, ch = 1, enc = 0;
            if (sscanf(line + 1, "%31s %d %d %d %127s", macS, &rssi, &ch, &enc, ssidS) == 5) {
                uint8_t mac[6], ssid[33];
                size_t slen = 0;
                if (!parseMac(macS, mac) || !hexDecode(ssidS, ssid, 32, slen)) {
                    fprintf(stderr, "[pc] bad W line\n");
                } else {
                    pcradio::feedBeacon(mac, (int8_t)rssi, (uint8_t)ch, enc != 0,
                                        (const char*)ssid, slen);
                }
            } else {
                // Hidden SSID has an empty hex field and may be omitted.
                if (sscanf(line + 1, "%31s %d %d %d", macS, &rssi, &ch, &enc) == 4) {
                    uint8_t mac[6];
                    if (parseMac(macS, mac))
                        pcradio::feedBeacon(mac, (int8_t)rssi, (uint8_t)ch, enc != 0, "", 0);
                }
            }
        } else if (cmd == 'F') {
            // F <framehex> <rssi> <channel>
            char frameS[8400] = {0};
            int rssi = -127, ch = 1;
            if (sscanf(line + 1, "%8399s %d %d", frameS, &rssi, &ch) == 3) {
                static uint8_t frame[4200];
                size_t flen = 0;
                if (hexDecode(frameS, frame, sizeof frame, flen))
                    pcradio::feedFrame(frame, flen, (int8_t)rssi, (uint8_t)ch);
            }
        } else if (cmd == 'C') {
            pcradio::clearWifiScanRecords();
        } else if (cmd == 'L') {
            // L <bssid> <rssi> <channel> <enc> <ssidhex>
            char macS[32] = {0}, ssidS[128] = {0};
            int rssi = -127, ch = 0, enc = 0;
            if (sscanf(line + 1, "%31s %d %d %d %127s", macS, &rssi, &ch, &enc, ssidS) == 5) {
                uint8_t mac[6], ssid[33];
                size_t slen = 0;
                if (parseMac(macS, mac) && hexDecode(ssidS, ssid, 32, slen)) {
                    pcradio::ScanAp ap{};
                    memcpy(ap.bssid, mac, 6);
                    memcpy(ap.ssid, ssid, slen);
                    ap.ssid[slen] = 0;
                    ap.rssi = (int8_t)rssi;
                    ap.channel = (uint8_t)ch;
                    ap.privacy = enc != 0;
                    pcradio::addWifiScanRecord(ap);
                }
            }
        } else if (cmd == 'Y') {
            printf("DETS %s\n", simProfileCatalog());
            fflush(stdout);
        } else if (cmd == 'R') {
            fprintf(stderr, "[state] %s\n", stateName(state));
        } else if (cmd == 'S') {
            int n = 1;
            sscanf(line + 1, "%d", &n);
            if (n < 1) n = 1;
            for (int i = 0; i < n; i++) {
                SimClock::nowMs += STEP_MS;
                pcradio::pump();
                loop();
            }
            emitFrame();
        }
    }
    return 0;
}
