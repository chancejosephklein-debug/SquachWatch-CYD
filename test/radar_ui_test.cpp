// SquachWatch-CYD — RADAR's screen, on the host.
//
// ui_radar.cpp against a stub Theme that keeps the real button-bar geometry,
// and the sim TFT (a plain RGB565 buffer). What this guards: the bottom bar
// switches tabs, a LOGS row opens its camera on the MAP, CLEAR arms then
// wipes, a pin tap selects, FIND reports FIND only on the button, the scroll
// clamp stops at the last page, RADAR reopens on its remembered tab and
// camera, the three map modes (virtual, GPS group, GPS from YOU) all draw
// FIND and pins, and nothing leaves the screen at 320x240, 480x320 or
// 240x135.
#include "test_util.h"
#include "ui_radar.h"
#include "radar.h"
#include "detection.h"
#include "gnss.h"
#include "theme.h"
#include "clock.h"
#include <TFT_eSPI.h>
#include <Arduino.h>
#include <filesystem>
#include <stdlib.h>
#include <string.h>
#include <math.h>

// ---- stubs --------------------------------------------------------------
namespace Clock {
bool     isSet()    { return true; }
uint32_t nowEpoch() { return 1789560000u; }
uint32_t localDay() { return 1789560000u / 86400u; }
uint8_t  hour()     { return 12; }
void formatEpochStamp(uint32_t epoch, char* out, size_t n) {
    snprintf(out, n, "12:%02u", (unsigned)((epoch / 60u) % 60u));
}
}

namespace Settings {
bool privacyMode() { return false; }
}

namespace {
bool g_compact = false, g_large = false;
void stubSize(int w, int h) {
    g_compact = h < 200;
    g_large = (w < h ? w : h) >= 320;
}
}

namespace Theme {
uint16_t BG = 0x0000, TASKBAR = 0x0001, PURPLE = 0xF81F, CYAN = 0x07FF, PINK = 0xF81F,
         VAPOR_PINK = 0xF81F, VAPOR_PURPLE = 0xF81F, VAPOR_BLUE = 0x07FF, VAPOR_YELLOW = 0xFFE0,
         GREEN = 0x07E0, AMBER = 0xFD20, RED = 0xF800;

uint16_t blend(uint16_t a, uint16_t b, uint16_t t) { return t >= 128 ? b : a; }
int isin256(uint16_t a) { return (int)(sinf((float)a * 6.2831853f / 65536.0f) * 256.0f); }
bool compact() { return g_compact; }
bool large() { return g_large; }
int listHeadingH() { return 18; }
int listHeadingY(TFT_eSPI&) { return 19; }
void drawTitleBar(TFT_eSPI& t, const char*) { t.fillRect(0, 0, t.width(), 16, BG); }
void drawListHeading(TFT_eSPI& t, const char* text, uint16_t col) {
    t.fillRect(0, 16, t.width(), 20, BG);
    t.setTextFont(1); t.setTextSize(1); t.setTextColor(col, BG);
    t.setCursor(6, 20); t.print(text);
}
void bodyFontOn(TFT_eSPI& t) { t.setTextFont(1); t.setTextSize(1); }
void bodyFontOff(TFT_eSPI&) {}
void drawButton(TFT_eSPI& t, int x, int y, int w, int h, const char* label, bool pressed, uint8_t textSize) {
    t.drawRect(x, y, w, h, pressed ? AMBER : PURPLE);
    t.setTextFont(1); t.setTextSize(textSize); t.setTextColor(WHITE, BG);
    int tw = t.textWidth(label);
    t.setCursor(x + (w - tw) / 2, y + (h - 8) / 2);
    t.print(label);
}
void drawScrollbar(TFT_eSPI&, int, int, int, int, int, int) {}
Palette dimPaletteForOverlay(uint16_t) { return Palette{}; }
void restorePalette(const Palette&) {}
void drawActiveBackground(TFT_eSPI& t, uint32_t, int y0, int y1, const DetectionEngine&, bool advance) {
    (void)advance;
    t.fillRect(0, y0, t.width(), y1 - y0, BG);
}
ButtonBarGeom computeButtonBar(int screenW, int screenH) {
    ButtonBarGeom g;
    g.h = screenH >= 300 ? 30 : 26;
    const int margin = 8, gap = 8;
    g.y = screenH - g.h - 6;
    int bw = (screenW - 2 * margin - 2 * gap) / 3;
    g.w[0] = g.w[1] = g.w[2] = bw;
    g.x[0] = margin;
    g.x[1] = g.x[0] + bw + gap;
    g.x[2] = g.x[1] + bw + gap;
    return g;
}
}  // namespace Theme

// ---- helpers ------------------------------------------------------------
static const uint8_t MAC_A[6] = { 0xB4, 0x1E, 0x52, 0x4F, 0x2A, 0x9C };
static const uint8_t MAC_B[6] = { 0xF4, 0x8C, 0x50, 0x1A, 0x77, 0x3B };
static const uint8_t MAC_C[6] = { 0x70, 0x08, 0x94, 0x11, 0x22, 0x33 };

static void seedOne(uint8_t k, const uint8_t mac[6], int8_t rssi, uint32_t now) {
    char lab[12];
    snprintf(lab, sizeof lab, "Flock-%c", 'A' + k);
    Radar::note(mac, rssi, 2, 6, lab, now);
}

static bool rectInScreen(int16_t x, int16_t y, int16_t w, int16_t h, int W, int H) {
    return x >= 0 && y >= 0 && w > 0 && h > 0 && x + w <= W && y + h <= H;
}

// Draw one frame per tab at a size and check nothing leaves the screen.
static void sweepSize(int W, int H, DetectionEngine& eng, uint32_t now) {
    stubSize(W, H);
    TFT_eSPI tt(W, H);
    tt.init();
    tt.setRotation(1);
    uiRadarInit(tt);
    for (uint8_t tab = 0; tab < 3; tab++) {
        uiRadarSetTab(tab);
        uiRadarTick(tt, now, eng, true);
        int16_t rx[48], ry[48], rw[48], rh[48];
        const uint8_t n = uiRadarStopRects(tt, rx, ry, rw, rh, 48);
        bool inside = true;
        for (uint8_t i = 0; i < n; i++)
            if (!rectInScreen(rx[i], ry[i], rw[i], rh[i], W, H)) inside = false;
        char what[64];
        snprintf(what, sizeof what, "%dx%d tab %u: stops stay on screen", W, H, (unsigned)tab);
        ck(what, n >= 4 && inside);
    }
}

int main() {
    const char* dir = "radar_ui_test_nvs";
    std::filesystem::remove_all(dir);
    std::filesystem::create_directory(dir);
    setenv("SQUACHSIM_NVS", dir, 1);
    SimClock::virtualTime = true;
    SimClock::nowMs = 500000;

    DetectionEngine eng;
    eng.init();
    Gnss::reset();
    Radar::begin();

    const int W = 320, H = 240;
    stubSize(W, H);
    TFT_eSPI tft(W, H);
    tft.init();
    tft.setRotation(1);

    seedOne(0, MAC_A, -60, 500000);
    seedOne(1, MAC_B, -66, 500001);
    seedOne(2, MAC_C, -72, 500002);
    ck("three cameras seeded, newest first", Radar::count() == 3 && Radar::find(MAC_C) == 0);

    suite("Tabs and BACK");
    uiRadarInit(tft);
    ck("opens on the remembered tab (SCAN)", uiRadarTab() == (uint8_t)RadarTab::SCAN);
    uiRadarTick(tft, 500100, eng, true);
    const Theme::ButtonBarGeom bar = Theme::computeButtonBar(W, H);
    ck("bottom bar LOGS switches tab", uiRadarHitTest(bar.x[1] + 10, bar.y + 5, W, H) == RadarTap::HANDLED &&
                                     uiRadarTab() == (uint8_t)RadarTab::LOGS && Radar::lastTab() == 1);
    ck("bottom bar MAP switches tab", uiRadarHitTest(bar.x[2] + 10, bar.y + 5, W, H) == RadarTap::HANDLED &&
                                     uiRadarTab() == (uint8_t)RadarTab::MAP && Radar::lastTab() == 2);
    ck("bottom bar SCAN switches tab", uiRadarHitTest(bar.x[0] + 10, bar.y + 5, W, H) == RadarTap::HANDLED &&
                                      uiRadarTab() == (uint8_t)RadarTab::SCAN);
    ck("top-left corner is BACK", uiRadarHitTest(20, 10, W, H) == RadarTap::BACK);

    suite("LOGS: rows, selection and CLEAR");
    uiRadarSetTab((uint8_t)RadarTab::LOGS);
    uiRadarTick(tft, 500200, eng, true);
    ck("row 0 is the newest camera", uiRadarRowAt(150, 36 + 13, W, H) == 0 && uiRadarRowAt(150, 36 + 26 + 13, W, H) == 1);
    ck("above the list is no row", uiRadarRowAt(150, 20, W, H) == -1);
    // Tap row 1 (camera B) -> selects it and opens MAP.
    ck("tapping a row opens its camera on MAP", uiRadarHitTest(150, 36 + 26 + 13, W, H) == RadarTap::HANDLED &&
                                               uiRadarTab() == (uint8_t)RadarTab::MAP && uiRadarSelected() == 1 &&
                                               Radar::lastTab() == 2);
    uiRadarTick(tft, 500300, eng, true);
    int16_t fx, fy, fw, fh;
    ck("MAP draws FIND with a camera selected", uiRadarFindRect(fx, fy, fw, fh) && fw > 0 && fh > 0);
    ck("FIND centre reports FIND", uiRadarHitTest(fx + fw / 2, fy + fh / 2, W, H) == RadarTap::FIND);
    ck("a corner of the map is empty", uiRadarHitTest(W - 2, 2, W, H) == RadarTap::NONE);
    {
        int16_t rx[48], ry[48], rw[48], rh[48];
        const uint8_t n = uiRadarStopRects(tft, rx, ry, rw, rh, 48);
        // BACK + 3 tabs + 3 pins + FIND
        ck("cursor stops: back, bar, pins, FIND", n == 1 + 3 + 3 + 1);
        // README says pins are tappable: hit one of the pin stops and the
        // selection changes to that camera.
        int pinStop = -1;
        for (uint8_t i = 0; i < n; i++)
            if (rw[i] == 24 && rh[i] == 24 && rx[i] >= 8 && rx[i] + 24 <= W - 8) { pinStop = i; break; }
        ck("pins are in the stop list", pinStop >= 0);
        if (pinStop >= 0) {
            const int16_t px = rx[pinStop] + 12, py = ry[pinStop] + 12;
            const int8_t before = uiRadarSelected();
            const RadarTap t = uiRadarHitTest(px, py, W, H);
            const int8_t after = uiRadarSelected();
            ck("a pin tap selects a camera", t == RadarTap::HANDLED && after >= 0 && after < 3);
            // If the tap landed on the already-selected pin, tap another one.
            if (after == before && n > 0) {
                bool other = false;
                for (uint8_t i = 0; i < n && !other; i++) {
                    if (rw[i] != 24 || rh[i] != 24) continue;
                    const int16_t ox = rx[i] + 12, oy = ry[i] + 12;
                    if (ox == px && oy == py) continue;
                    if (uiRadarHitTest(ox, oy, W, H) == RadarTap::HANDLED && uiRadarSelected() != before) other = true;
                }
                ck("another pin switches the selection", other);
            }
        }
        ck("FIND is a cursor stop too", [&]() {
            for (uint8_t i = 0; i < n; i++)
                if (rx[i] == fx && ry[i] == fy && rw[i] == fw && rh[i] == fh) return true;
            return false;
        }());
    }

    suite("LOGS: CLEAR arms then wipes");
    uiRadarSetTab((uint8_t)RadarTab::LOGS);
    uiRadarTick(tft, 500400, eng, true);
    {
        const int cx = (W - 144) + 84 - 10, cy = 20;   // inside the CLEAR rect
        ck("first tap arms CLEAR", uiRadarHitTest(cx, cy, W, H) == RadarTap::HANDLED && Radar::count() == 3);
        ck("second tap wipes the log", uiRadarHitTest(cx, cy, W, H) == RadarTap::HANDLED && Radar::count() == 0);
    }
    uiRadarTick(tft, 500500, eng, true);
    ck("empty LOGS has no rows", uiRadarRowAt(150, 36 + 13, W, H) == -1);

    suite("MAP with an empty log");
    uiRadarSetTab((uint8_t)RadarTab::MAP);
    uiRadarTick(tft, 500600, eng, true);
    ck("no camera selected, no FIND", uiRadarSelected() < 0 && !uiRadarFindRect(fx, fy, fw, fh));
    ck("tap where FIND was is nothing", uiRadarHitTest(260, 190, W, H) == RadarTap::NONE);

    suite("Scroll clamp on a full log");
    for (uint8_t i = 0; i < 24; i++) {
        uint8_t m[6] = { 0x02, 0, 0, 0, 0, (uint8_t)(0x40 + i) };
        Radar::note(m, (int8_t)(-50 - (i % 20)), 2, 6, "Flock-Lot", 501000 + i);
    }
    uiRadarSetTab((uint8_t)RadarTab::LOGS);
    uiRadarTick(tft, 501100, eng, true);
    uiRadarScroll(1000);
    // 320x240: contentTop 36, rowH 26, bar.y 208 -> avail 168 -> 6 visible rows.
    ck("scroll clamps to count - visible rows", uiRadarRowAt(150, 36 + 13, W, H) == 24 - 6);
    uiRadarScroll(-1000);
    ck("and back to the top", uiRadarRowAt(150, 36 + 13, W, H) == 0);
    {
        int16_t rx[48], ry[48], rw[48], rh[48];
        const uint8_t n = uiRadarStopRects(tft, rx, ry, rw, rh, 48);
        ck("LOGS stops: back, CLEAR, 3 tabs, 6 rows", n == 1 + 1 + 3 + 6);
    }
    uiRadarSetTab((uint8_t)RadarTab::MAP);
    uiRadarTick(tft, 501150, eng, true);
    {
        int16_t rx[48], ry[48], rw[48], rh[48];
        const uint8_t n = uiRadarStopRects(tft, rx, ry, rw, rh, 48);
        ck("24 cams on MAP: back, bar, FIND and 24 pins", n == 1 + 3 + 1 + 24);
        ck("FIND stays in the stop list", uiRadarFindRect(fx, fy, fw, fh) && [&]() {
            for (uint8_t i = 0; i < n; i++)
                if (rx[i] == fx && ry[i] == fy && rw[i] == fw && rh[i] == fh) return true;
            return false;
        }());
    }

    suite("Reopen restores the tab and the selected camera");
    uiRadarInit(tft);
    uiRadarSetTab((uint8_t)RadarTab::LOGS);
    uiRadarTick(tft, 501200, eng, true);
    uiRadarSelect(3);
    uiRadarSetTab((uint8_t)RadarTab::MAP);
    uiRadarTick(tft, 501300, eng, true);
    uiRadarInit(tft);                       // as RADAR opened again
    ck("last tab restored", uiRadarTab() == (uint8_t)RadarTab::MAP);
    ck("last camera restored", uiRadarSelected() == 3);
    uiRadarTick(tft, 501400, eng, true);
    ck("FIND shows on the restored camera", uiRadarFindRect(fx, fy, fw, fh));

    suite("Map modes: virtual, GPS group, GPS from YOU");
    Radar::reset();
    Gnss::reset();
    uiRadarInit(tft);
    seedOne(0, MAC_A, -58, 502000);         // no fix: virtual map
    seedOne(1, MAC_B, -64, 502001);
    uiRadarSetTab((uint8_t)RadarTab::MAP);
    uiRadarTick(tft, 502100, eng, true);
    ck("virtual map: FIND and pins", uiRadarFindRect(fx, fy, fw, fh) && uiRadarHitTest(fx + 5, fy + 5, W, H) == RadarTap::FIND);
    {
        int16_t rx[48], ry[48], rw[48], rh[48];
        ck("virtual map: back + bar + 2 pins + FIND", uiRadarStopRects(tft, rx, ry, rw, rh, 48) == 1 + 3 + 2 + 1);
    }
    // Positions with a phone fix, then the fix goes with us.
    const int32_t lat0 = 277000000, lon0 = -820000000;
    Radar::reset();
    Gnss::phone(lat0, lon0, 5, 1789560000u, 503000);
    seedOne(2, MAC_C, -55, 503000);                       // heard at lat0/lon0
    Gnss::phone(lat0 + 18000, lon0 + 6000, 5, 1789560001u, 503100);   // ~2 km north-east
    seedOne(0, MAC_A, -61, 503100);                       // heard there
    Gnss::phone(lat0 + 4000, lon0 - 2000, 5, 1789560002u, 503200);    // now stand elsewhere
    uiRadarInit(tft);
    uiRadarSetTab((uint8_t)RadarTab::MAP);
    uiRadarTick(tft, 503300, eng, true);
    ck("GPS from YOU: FIND works", uiRadarFindRect(fx, fy, fw, fh) && uiRadarHitTest(fx + fw / 2, fy + fh / 2, W, H) == RadarTap::FIND);
    {
        int16_t rx[48], ry[48], rw[48], rh[48];
        ck("GPS from YOU: both positioned pins drawn", uiRadarStopRects(tft, rx, ry, rw, rh, 48) == 1 + 3 + 2 + 1);
    }
    // Let the phone fix go stale: same positions, group mode (no fix here).
    uiRadarTick(tft, 503300 + Gnss::PHONE_FRESH_MS + 5000, eng, true);
    ck("GPS group (no fix): FIND works", uiRadarFindRect(fx, fy, fw, fh) && uiRadarHitTest(fx + fw / 2, fy + fh / 2, W, H) == RadarTap::FIND);
    {
        int16_t rx[48], ry[48], rw[48], rh[48];
        ck("GPS group (no fix): both positioned pins drawn", uiRadarStopRects(tft, rx, ry, rw, rh, 48) == 1 + 3 + 2 + 1);
    }

    suite("Other panel sizes");
    Gnss::reset();
    Radar::reset();
    for (uint8_t i = 0; i < 6; i++) {
        uint8_t m[6] = { 0x02, 0, 0, 0, 0, (uint8_t)(0x60 + i) };
        char lab[12];
        snprintf(lab, sizeof lab, "Flock-S%u", (unsigned)i);
        Radar::note(m, (int8_t)(-55 - i * 3), 2, 6, lab, 504000 + i);
    }
    sweepSize(480, 320, eng, 504100);
    sweepSize(240, 135, eng, 504200);
    sweepSize(320, 240, eng, 504300);
    // 480x320 draws MAP with the big layout; FIND must sit fully on screen.
    stubSize(480, 320);
    {
        TFT_eSPI big(480, 320);
        big.init();
        uiRadarInit(big);
        uiRadarSetTab((uint8_t)RadarTab::MAP);
        uiRadarTick(big, 504400, eng, true);
        int16_t bx, by, bw, bh;
        ck("480x320 MAP: FIND on screen", uiRadarFindRect(bx, by, bw, bh) && rectInScreen(bx, by, bw, bh, 480, 320));
    }
    stubSize(240, 135);
    {
        TFT_eSPI small(240, 135);
        small.init();
        uiRadarInit(small);
        uiRadarSetTab((uint8_t)RadarTab::LOGS);
        uiRadarTick(small, 504500, eng, true);
        ck("240x135 LOGS: a row is tappable", uiRadarRowAt(120, 36 + 10, 240, 135) == 0);
        uiRadarSetTab((uint8_t)RadarTab::MAP);
        uiRadarTick(small, 504600, eng, true);
        int16_t bx, by, bw, bh;
        ck("240x135 MAP: FIND on screen", uiRadarFindRect(bx, by, bw, bh) && rectInScreen(bx, by, bw, bh, 240, 135));
    }

    uiRadarInit(tft);
    Radar::setLastTab(0);
    Radar::markSeen();
    Radar::reset();
    std::filesystem::remove_all(dir);

    printf("\n%s\n", g_fails ? "FAILED" : "ALL OK");
    return g_fails ? 1 : 0;
}
