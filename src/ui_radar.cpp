// SquachWatch-CYD — RADAR screen. See include/ui_radar.h.
#include "ui_radar.h"
#include "radar.h"
#include "theme.h"
#include "clock.h"
#include "privacy.h"
#include "detection.h"
#include <Arduino.h>
#include <string.h>

namespace {

const int TOP = 16;
const int BACK_W = 44, BACK_H = 24;
const uint32_t CLEAR_ARM_MS = 4000;

uint8_t  s_tab = 0;
bool     s_selSet = false;
uint8_t  s_sel[6];
bool     s_clearArmed = false;
uint32_t s_clearArmedAt = 0;
int8_t   s_scroll = 0;
uint32_t s_now = 0;

// Geometry remembered from the last draw, for hit tests and cursor stops.
int      s_rowTop = 0, s_rowH = 24, s_visRows = 1;
uint16_t s_pinX[Radar::MAX_CAMS], s_pinY[Radar::MAX_CAMS];
bool     s_pinOk[Radar::MAX_CAMS];

int selIndex() {
    if (!Radar::count()) return -1;
    if (s_selSet) {
        const int8_t i = Radar::find(s_sel);
        if (i >= 0) return i;
    }
    return 0;
}

void selectIdx(int idx) {
    if (idx < 0 || idx >= (int)Radar::count()) return;
    memcpy(s_sel, Radar::at((uint8_t)idx)->mac, 6);
    s_selSet = true;
}

void clampScroll() {
    const int max = Radar::count() > s_visRows ? Radar::count() - s_visRows : 0;
    if (s_scroll > max) s_scroll = (int8_t)max;
    if (s_scroll < 0) s_scroll = 0;
}

int contentTop() { return TOP + Theme::listHeadingH() + 2; }

// The CLEAR control on LOGS: right-aligned in the heading band, stopping
// short of the title bar's rotate icon so the corner hit box never eats it.
void clearRect(int w, int& x, int& y, int& cw, int& ch) {
    cw = 84;
    x  = w - 144;
    y  = 8;
    ch = Theme::listHeadingH() + 12;
}

void drawBackArrow(TFT_eSPI& t) {
    t.fillRect(0, 0, Theme::TITLE_ICON_W, Theme::TITLE_ICON_BAND_H, Theme::BG);
    const int cy = Theme::TITLE_ICON_BAND_H / 2;
    t.fillTriangle(9, cy, 16, cy - 5, 16, cy + 5, Theme::CYAN);
    t.fillRect(15, cy - 2, 9, 4, Theme::CYAN);
}

void drawHeading(TFT_eSPI& t, int w, const char* left, const char* right, uint16_t rightColor) {
    Theme::drawListHeading(t, left, Theme::CYAN);
    if (!right || !right[0]) return;
    t.setTextFont(1);
    t.setTextSize(1);
    t.setTextColor(rightColor, Theme::BG);
    const int y = Theme::listHeadingY(t) + (Theme::large() ? 5 : 3);
    t.setCursor(w - 10 - t.textWidth(right), y);
    t.print(right);
}

int barsFor(int8_t rssi) {
    if (rssi >= -50) return 5;
    if (rssi >= -60) return 4;
    if (rssi >= -70) return 3;
    if (rssi >= -80) return 2;
    return 1;
}

const char* bandWordFor(int bars) {
    switch (bars) {
        case 5:  return "HERE";
        case 4:  return "NEAR";
        case 3:  return "CLOSE";
        case 2:  return "SIGNAL";
        default: return "WEAK";
    }
}

// The five-bar strength strip, lit to `bars` in `col` (the rest dim).
void drawBars(TFT_eSPI& t, int rightX, int baseY, int bars, uint16_t col, int hMax, int bw, int gap) {
    const uint16_t dim = Theme::blend(Theme::PURPLE, Theme::BG, 170);
    for (int i = 0; i < 5; i++) {
        const int bh = 4 + i * (hMax - 4) / 4;
        const int x  = rightX - (5 - i) * (bw + gap) + gap;
        t.fillRect(x, baseY - bh, bw, bh, i < bars ? col : dim);
    }
}

// A line of text centered in the width, in the body face on the large
// panels and the small face everywhere else. Returns the line's height.
int centeredLine(TFT_eSPI& t, int w, int y, const char* text, uint16_t col, bool body) {
    if (body) Theme::bodyFontOn(t); else { t.setTextFont(1); t.setTextSize(1); }
    t.setTextColor(col, Theme::BG);
    int tw = t.textWidth(text);
    if (tw > w - 10) {
        Theme::bodyFontOff(t);
        t.setTextFont(1); t.setTextSize(1);
        tw = t.textWidth(text);
    }
    t.setCursor((w - tw) / 2, y);
    t.print(text);
    const int h = t.fontHeight();
    Theme::bodyFontOff(t);
    return h;
}

void drawScan(TFT_eSPI& t, int w, int h, uint32_t now, const DetectionEngine& eng) {
    uint8_t flock = 0, police = 0;
    const Detection* best = nullptr;
    const Detection* list[12];
    uint8_t nl = 0;
    const uint8_t n = eng.logCount();
    for (uint8_t i = 0; i < n; i++) {
        const Detection* d = eng.logAt(i);
        if (!d || !d->active || !Radar::isTarget(d->type)) continue;
        if (Radar::isFlockTarget(d->type)) flock++; else police++;
        if (!best || d->rssi > best->rssi) best = d;
        if (nl < 12) list[nl++] = d;
    }

    char count[28];
    snprintf(count, sizeof count, "FLOCK %u  POLICE %u", (unsigned)flock, (unsigned)police);
    drawHeading(t, w, "LIVE SCAN", count, (flock || police) ? Theme::WHITE : Theme::W95_LIGHT);

    const Theme::ButtonBarGeom bar = Theme::computeButtonBar(w, h);
    const bool big = Theme::large();
    const bool tiny = Theme::compact();
    const int top = contentTop();
    const int bot = bar.y - 4;

    const bool isFlock = best && Radar::isFlockTarget(best->type);
    const int bars = best ? barsFor(best->rssi) : 0;
    const uint16_t sc = best ? (isFlock ? Theme::CYAN : Theme::RED) : Theme::GREEN;

    // Status band: target class and band word on the left, five-bar meter on
    // the right, on an opaque strip so it reads over any background. Body
    // face on the large panels, the small face elsewhere.
    if (big) Theme::bodyFontOn(t); else { t.setTextFont(1); t.setTextSize(1); }
    char status[32];
    if (best) {
        if (!isFlock) snprintf(status, sizeof status, "POLICE %s %s", detectionTypeName(best->type), bandWordFor(bars));
        else          snprintf(status, sizeof status, "FLOCK %s", bandWordFor(bars));
    } else {
        snprintf(status, sizeof status, "ALL CLEAR");
    }
    const int stFontH = t.fontHeight();
    const int bandH = stFontH + (big ? 6 : 5);
    const int bandY = top - 2;
    t.fillRect(6, bandY, w - 12, bandH, Theme::BG);
    t.drawRoundRect(6, bandY, w - 12, bandH, 3, best ? sc : Theme::PURPLE);
    t.setTextColor(sc, Theme::BG);
    t.setCursor(12, bandY + (bandH - stFontH) / 2);
    t.print(status);
    Theme::bodyFontOff(t);
    const int barH = bandH - (big ? 9 : 8);
    drawBars(t, w - 12, bandY + bandH - (big ? 4 : 3), bars, sc, barH, big ? 5 : 4, 2);

    // Info panel at the bottom: two lines, body face on the large panels.
    const int bodyH = big ? 16 : 8;
    const int linePitch = bodyH + (big ? 4 : 3);
    const int infoPanH = 2 * linePitch + (big ? 6 : 4);
    const int infoTop = bot - infoPanH;
    t.fillRect(6, infoTop, w - 12, infoPanH, Theme::BG);
    t.drawRoundRect(6, infoTop, w - 12, infoPanH, 3, Theme::PURPLE);

    // Scope between the two panels. The compact 135-row screens have no room
    // for a circle worth looking at, so they keep the band and the two lines.
    const int scopeTop = bandY + bandH + 3;
    const int scopeBot = infoTop - 3;
    const int scopeH = scopeBot - scopeTop;
    int R = (scopeH < w - 24 ? scopeH : w - 24) / 2;
    if (R > 96) R = 96;
    if (R >= 16 && !tiny) {
        const int cx = w / 2, cy = scopeTop + scopeH / 2;
        const uint16_t disc = Theme::blend(Theme::BG, sc, 18);
        t.fillCircle(cx, cy, R, disc);
        const uint16_t ring = Theme::blend(Theme::PURPLE, disc, 130);
        for (int k = 1; k <= 3; k++) t.drawCircle(cx, cy, R * k / 3, ring);
        t.drawFastHLine(cx - R, cy, 2 * R + 1, ring);
        t.drawFastVLine(cx, cy - R, 2 * R + 1, ring);
        // Sweep: one turn every three seconds, with a dimmer trailing line.
        const uint16_t a = (uint16_t)(((uint32_t)now * 21845u) >> 10);   // now * 65536 / 3000
        const int sx = Theme::isin256(a), sy = Theme::isin256((uint16_t)(a + 16384u));
        t.drawLine(cx, cy, cx + (sx * R) / 256, cy - (sy * R) / 256, sc);
        const uint16_t a2 = (uint16_t)(a - 1100);
        const int tx = Theme::isin256(a2), ty = Theme::isin256((uint16_t)(a2 + 16384u));
        t.drawLine(cx, cy, cx + (tx * R) / 256, cy - (ty * R) / 256, Theme::blend(sc, disc, 150));
        // Blips: nearer targets sit closer to YOU in the middle.
        const bool pulse = ((now / 300) & 1u) != 0;
        for (uint8_t i = 0; i < nl; i++) {
            const Detection* d = list[i];
            const int b = barsFor(d->rssi);
            int level = (int)d->rssi + 95;
            if (level < 0) level = 0;
            if (level > 55) level = 55;
            int rr = R * (90 - level * 72 / 55) / 100;
            if (rr > R - 3) rr = R - 3;
            if (rr < 3) rr = 3;
            const uint16_t ba = (uint16_t)((uint32_t)Radar::bearingDeg(d->mac) * 65536u / 360u);
            const int px = cx + (Theme::isin256(ba) * rr) / 256;
            const int py = cy - (Theme::isin256((uint16_t)(ba + 16384u)) * rr) / 256;
            const uint16_t col = Radar::isFlockTarget(d->type) ? Theme::CYAN : Theme::RED;
            const int br = 2 + (b >= 4 ? 2 : b >= 3 ? 1 : 0);
            t.fillCircle(px, py, br, col);
            if (d == best && pulse) t.drawCircle(px, py, br + 3, col);
        }
        // YOU, in the middle.
        t.fillCircle(cx, cy, 3, Theme::GREEN);
        t.drawCircle(cx, cy, 5, Theme::blend(Theme::GREEN, disc, 120));
    }

    // Target info.
    int y = infoTop + (big ? 3 : 2);
    char l1[44], l2[52];
    if (best) {
        const int dtr = (int)best->rssi - (int)best->prevRssi;
        const char* trend = dtr >= 3 ? "CLOSER" : dtr <= -3 ? "FARTHER" : "STEADY";
        const char* nm = vendorText(*best);
        char nmBuf[16];
        const char* pn = Privacy::name(nm[0] ? nm : detectionTypeName(best->type), nmBuf, sizeof nmBuf);
        if (isFlock) snprintf(l1, sizeof l1, "FLOCK  %d dBm  %s", (int)best->rssi, bandWordFor(bars));
        else         snprintf(l1, sizeof l1, "POLICE %s  %d dBm", detectionTypeName(best->type), (int)best->rssi);
        snprintf(l2, sizeof l2, "%s  ~%u M  %s", pn, (unsigned)Radar::rangeM(best->rssi), trend);
        centeredLine(t, w, y, l1, sc, big);
        y += linePitch;
        centeredLine(t, w, y, l2, Theme::WHITE, big);
    } else {
        centeredLine(t, w, y, "NO TARGETS IN RANGE", Theme::GREEN, big);
        y += linePitch;
        centeredLine(t, w, y, tiny ? "FLOCK CAMS SAVE TO LOGS" : "FLOCK CAMS ARE SAVED TO LOGS", Theme::W95_LIGHT, big);
    }
}

void drawLogs(TFT_eSPI& t, int w, int h) {
    const uint8_t n = Radar::count();
    const int sel = selIndex();
    const Theme::ButtonBarGeom bar = Theme::computeButtonBar(w, h);
    const bool tiny = Theme::compact();

    char head[24];
    if (n) snprintf(head, sizeof head, "FLOCK CAMS %u", (unsigned)n);
    else   snprintf(head, sizeof head, "FLOCK CAMS");
    drawHeading(t, w, head, nullptr, Theme::W95_LIGHT);

    // CLEAR, on the right of the heading band: arms first, wipes on the
    // second tap inside four seconds. Nothing to clear with an empty log.
    if (n) {
        int cx0, cy0, cw, ch;
        clearRect(w, cx0, cy0, cw, ch);
        const char* label = s_clearArmed ? "TAP AGAIN" : "CLEAR";
        t.setTextFont(1);
        t.setTextSize(1);
        t.setTextColor(s_clearArmed ? Theme::AMBER : Theme::W95_LIGHT, Theme::BG);
        const int ry = Theme::listHeadingY(t) + (Theme::large() ? 5 : 3);
        t.setCursor(cx0 + cw - 6 - t.textWidth(label), ry);
        t.print(label);
    }

    s_rowTop = contentTop();
    s_rowH = tiny ? 20 : (h >= 300 ? 30 : 26);
    const int avail = bar.y - 4 - s_rowTop;
    s_visRows = avail / s_rowH;
    if (s_visRows < 1) s_visRows = 1;

    if (!n) {
        s_visRows = 1;
        s_scroll = 0;
        t.setTextFont(1);
        t.setTextSize(1);
        const char* lines[3] = { "NO FLOCK CAMS YET", "SCAN LISTS ONE WHEN THIS BOARD", "PICKS IT UP. IT IS SAVED HERE." };
        const int pitch = Theme::large() ? 17 : 12;
        int y = s_rowTop + 12;
        for (int i = 0; i < 3; i++) {
            t.setTextColor(i == 0 ? Theme::CYAN : Theme::W95_LIGHT, Theme::BG);
            const int tw = t.textWidth(lines[i]);
            t.setCursor((w - tw) / 2, y);
            t.print(lines[i]);
            y += pitch;
        }
        return;
    }

    clampScroll();
    const int rx0 = 6, rw = w - 12;
    const int ry1 = s_rowH >= 30 ? 5 : 4;
    const int ry2 = s_rowH >= 30 ? 17 : 14;
    for (int row = 0; row < s_visRows; row++) {
        const int idx = (int)s_scroll + row;
        if (idx >= n) break;
        const Radar::Cam* c = Radar::at((uint8_t)idx);
        const int y = s_rowTop + row * s_rowH;
        const bool isSel = idx == sel;
        t.fillRect(rx0, y + 1, rw, s_rowH - 3, Theme::BG);
        t.drawRoundRect(rx0, y + 1, rw, s_rowH - 3, 3, isSel ? Theme::AMBER : Theme::PURPLE);
        t.fillRect(rx0 + 2, y + 4, 3, s_rowH - 9, isSel ? Theme::AMBER : Theme::CYAN);

        char nmBuf[16];
        const char* lab = Privacy::name(c->label[0] ? c->label : "FLOCK", nmBuf, sizeof nmBuf);
        t.setTextFont(1);
        t.setTextSize(1);
        if (s_rowH < 24) {
            char right[20];
            snprintf(right, sizeof right, "%d dBm  %uX", (int)c->bestRssi, (unsigned)c->hits);
            t.setTextColor(Theme::WHITE, Theme::BG);
            t.setCursor(rx0 + 9, y + 6);
            t.print(lab);
            t.setTextColor(Theme::CYAN, Theme::BG);
            t.setCursor(rx0 + rw - 6 - t.textWidth(right), y + 6);
            t.print(right);
            continue;
        }
        char rssi[12];
        snprintf(rssi, sizeof rssi, "%d dBm", (int)c->bestRssi);
        t.setTextColor(Theme::WHITE, Theme::BG);
        t.setCursor(rx0 + 9, y + ry1);
        t.print(lab);
        t.setTextColor(Theme::CYAN, Theme::BG);
        t.setCursor(rx0 + rw - 6 - t.textWidth(rssi), y + ry1);
        t.print(rssi);

        char mac[20], when[12];
        Privacy::mac(mac, sizeof mac, c->mac);
        if (c->lastSeen) Clock::formatEpochStamp(c->lastSeen, when, sizeof when);
        else             snprintf(when, sizeof when, "NO CLOCK");
        char meta[24];
        snprintf(meta, sizeof meta, "%uX  %s", (unsigned)c->hits, when);
        t.setTextColor(Theme::W95_LIGHT, Theme::BG);
        t.setCursor(rx0 + 9, y + ry2);
        t.print(mac);
        t.setTextColor(Theme::AMBER, Theme::BG);
        t.setCursor(rx0 + rw - 6 - t.textWidth(meta), y + ry2);
        t.print(meta);
    }
    if (n > s_visRows)
        Theme::drawScrollbar(t, w - 5, s_rowTop, s_visRows * s_rowH, n, s_visRows, s_scroll);
}

void drawMap(TFT_eSPI& t, int w, int h) {
    const int n = Radar::count();
    const int sel = selIndex();
    for (int i = 0; i < Radar::MAX_CAMS; i++) s_pinOk[i] = false;

    drawHeading(t, w, "FLOCK CAM MAP", n ? "VIRTUAL MAP" : "NO CAMS", Theme::W95_LIGHT);

    const Theme::ButtonBarGeom bar = Theme::computeButtonBar(w, h);
    const bool big = Theme::large();
    const int bodyH = big ? 16 : 8;
    const int linePitch = bodyH + (big ? 4 : 3);
    const int infoH = 2 * linePitch + (big ? 6 : 4);
    const int bot = bar.y - 5;
    const int mx = 8, mw = w - 16;
    const int my = contentTop();
    const int mh = bot - infoH - my - 4;
    if (mh < 24) return;

    const uint16_t mapBg = Theme::blend(Theme::BG, Theme::CYAN, 14);
    t.fillRect(mx, my, mw, mh, mapBg);
    t.drawRoundRect(mx, my, mw, mh, 4, Theme::PURPLE);

    // Caption strip along the bottom of the panel when there is room.
    const int capH = mh >= 64 ? (big ? 15 : 11) : 0;
    const int areaH = mh - capH;
    const int cx = mx + mw / 2, cy = my + areaH / 2;
    int R = ((areaH < mw ? areaH : mw) / 2) - 6;
    if (R < 8) R = 8;

    // Grid, every half ring.
    const uint16_t grid = Theme::blend(Theme::PURPLE, mapBg, 175);
    const int step = R / 2 > 4 ? R / 2 : 4;
    for (int gx = cx - R; gx <= cx + R; gx += step) t.drawFastVLine(gx, cy - R, 2 * R + 1, grid);
    for (int gy = cy - R; gy <= cy + R; gy += step) t.drawFastHLine(cx - R, gy, 2 * R + 1, grid);

    // Rings: 20, 40 and 60 m.
    const uint16_t ring = Theme::blend(Theme::CYAN, mapBg, 120);
    for (int k = 1; k <= 3; k++) t.drawCircle(cx, cy, R * k / 3, ring);

    // YOU at the centre.
    t.fillCircle(cx, cy, 3, Theme::GREEN);
    t.drawCircle(cx, cy, 6, Theme::blend(Theme::GREEN, mapBg, 110));
    if (areaH >= 70) {
        t.setTextFont(1);
        t.setTextSize(1);
        const int tw = t.textWidth("YOU");
        t.fillRect(cx - tw / 2 - 2, cy + 9, tw + 4, 9, mapBg);
        t.setTextColor(Theme::GREEN, mapBg);
        t.setCursor(cx - tw / 2, cy + 10);
        t.print("YOU");
    }

    // Camera pins: radius from the best RSSI, bearing hashed from the MAC.
    // The selected pin is drawn last so its ring sits on top of any cluster.
    auto drawPin = [&](uint8_t i) {
        const Radar::Cam* c = Radar::at(i);
        int m = (int)Radar::rangeM(c->bestRssi);
        if (m < 1) m = 1;
        if (m > Radar::MAX_RANGE_M) m = Radar::MAX_RANGE_M;
        int rr = (int)((uint32_t)R * (uint32_t)m * 94u / (100u * Radar::MAX_RANGE_M));
        if (rr < 8) rr = 8;
        if (rr > R - 3) rr = R - 3;
        const uint16_t a = (uint16_t)((uint32_t)Radar::bearingDeg(c->mac) * 65536u / 360u);
        const int px = cx + (Theme::isin256(a) * rr) / 256;
        const int py = cy - (Theme::isin256((uint16_t)(a + 16384u)) * rr) / 256;
        s_pinX[i] = (uint16_t)px;
        s_pinY[i] = (uint16_t)py;
        s_pinOk[i] = true;

        const bool isSel = i == sel;
        const uint16_t col = isSel ? Theme::AMBER : Theme::CYAN;
        // A little camera: body, lens hole and a stand under it.
        t.fillRect(px - 4, py - 4, 9, 7, col);
        t.fillCircle(px, py - 1, 1, mapBg);
        t.fillRect(px - 1, py + 3, 3, 3, col);
        if (isSel) t.drawCircle(px, py, 9, Theme::AMBER);
        if (R < 24) return;   // too small for numbers: the info line names the pick
        // Its number, so the pin and the info line can be read together.
        char num[4];
        snprintf(num, sizeof num, "%u", (unsigned)(i + 1));
        t.setTextFont(1);
        t.setTextSize(1);
        int lx = px + 7, ly = py - 11;
        int tw = t.textWidth(num);
        if (lx + tw + 2 > mx + mw - 1) { lx = px - 7 - tw - 2; }
        if (ly < cy - R + 2) ly = cy - R + 2;
        t.fillRect(lx - 1, ly, tw + 3, 9, mapBg);
        t.setTextColor(col, mapBg);
        t.setCursor(lx, ly + 1);
        t.print(num);
    };
    for (uint8_t i = 0; i < n; i++)
        if (i != sel) drawPin(i);
    if (sel >= 0 && sel < (int)n) drawPin((uint8_t)sel);

    // Caption: what the picture is and is not.
    if (capH) {
        t.setTextFont(1);
        t.setTextSize(1);
        t.setTextColor(Theme::W95_LIGHT, mapBg);
        const int ty = my + mh - capH + (capH - 8) / 2;
        t.setCursor(mx + 5, ty);
        t.print("RINGS 20/40/60 M");
        const char* r = "RANGE FROM SIGNAL";
        t.setCursor(mx + mw - 5 - t.textWidth(r), ty);
        t.print(r);
    }

    // Info panel under the map.
    const int iy = my + mh + 4;
    t.fillRect(mx, iy, mw, infoH, Theme::BG);
    t.drawRoundRect(mx, iy, mw, infoH, 3, Theme::PURPLE);
    char l1[44], l2[56];
    uint16_t c1 = Theme::W95_LIGHT, c2 = Theme::W95_LIGHT;
    if (n && sel >= 0) {
        const Radar::Cam* c = Radar::at((uint8_t)sel);
        char nmBuf[16];
        const char* lab = Privacy::name(c->label[0] ? c->label : "FLOCK", nmBuf, sizeof nmBuf);
        snprintf(l1, sizeof l1, "CAM %u  %s  %d dBm", (unsigned)(sel + 1), lab, (int)c->bestRssi);
        char mac[20], when[12];
        Privacy::mac(mac, sizeof mac, c->mac);
        if (c->lastSeen) Clock::formatEpochStamp(c->lastSeen, when, sizeof when);
        else             snprintf(when, sizeof when, "NO CLOCK");
        // The 135-row screens have no room for the time as well: MAC, range
        // and pickups only, so the line never spills the panel.
        if (Theme::compact())
            snprintf(l2, sizeof l2, "%s ~%uM %uX", mac, (unsigned)Radar::rangeM(c->bestRssi), (unsigned)c->hits);
        else
            snprintf(l2, sizeof l2, "%s  ~%u M  %uX  %s", mac, (unsigned)Radar::rangeM(c->bestRssi),
                     (unsigned)c->hits, when);
        c1 = Theme::AMBER;
        c2 = Theme::WHITE;
    } else {
        snprintf(l1, sizeof l1, "NO CAMS TO MAP YET");
        snprintf(l2, sizeof l2, "SCAN SAVES FLOCK CAMS TO LOGS");
        c1 = Theme::CYAN;
    }
    // Long lines drop a step down to the small face rather than spill out.
    if (big) Theme::bodyFontOn(t); else { t.setTextFont(1); t.setTextSize(1); }
    t.setTextColor(c1, Theme::BG);
    t.setCursor(mx + 6, iy + (big ? 3 : 2));
    t.print(l1);
    t.setTextColor(c2, Theme::BG);
    const int y2 = iy + (big ? 3 : 2) + linePitch;
    if (t.textWidth(l2) > mw - 12) {
        Theme::bodyFontOff(t);
        t.setTextFont(1); t.setTextSize(1);
        t.setCursor(mx + 6, y2 + (big ? 6 : 2));
    } else {
        t.setCursor(mx + 6, y2);
    }
    t.print(l2);
    Theme::bodyFontOff(t);
}

}  // namespace

void uiRadarInit(TFT_eSPI& t) {
    s_tab = 0;
    s_selSet = false;
    memset(s_sel, 0, sizeof s_sel);
    s_clearArmed = false;
    s_scroll = 0;
    s_now = 0;
    s_rowTop = 0;
    s_rowH = 24;
    s_visRows = 1;
    for (int i = 0; i < Radar::MAX_CAMS; i++) s_pinOk[i] = false;
    t.fillRect(0, 0, t.width(), t.height(), Theme::BG);
}

void uiRadarSetTab(uint8_t tab) { s_tab = tab > (uint8_t)RadarTab::MAP ? (uint8_t)RadarTab::MAP : tab; }
uint8_t uiRadarTab() { return s_tab; }

void uiRadarSelect(uint8_t idx) { selectIdx((int)idx); }

void uiRadarScroll(int delta) {
    if (s_tab != (uint8_t)RadarTab::LOGS) return;
    int next = (int)s_scroll + delta;
    const int max = Radar::count() > s_visRows ? Radar::count() - s_visRows : 0;
    if (next > max) next = max;
    if (next < 0) next = 0;
    s_scroll = (int8_t)next;
}

int8_t uiRadarRowAt(int x, int y, int screenW, int screenH) {
    (void)x; (void)screenW; (void)screenH;
    if (s_tab != (uint8_t)RadarTab::LOGS || s_rowH <= 0) return -1;
    if (y < s_rowTop || y >= s_rowTop + s_visRows * s_rowH) return -1;
    const int idx = (int)s_scroll + (y - s_rowTop) / s_rowH;
    return idx >= 0 && idx < (int)Radar::count() ? (int8_t)idx : -1;
}

void uiRadarTick(TFT_eSPI& t, uint32_t now, const DetectionEngine& eng, bool advance) {
    s_now = now;
    const int w = t.width(), h = t.height();
    if (s_clearArmed && (int32_t)(now - s_clearArmedAt) >= (int32_t)CLEAR_ARM_MS) s_clearArmed = false;

    Theme::Palette saved = Theme::dimPaletteForOverlay(179);
    Theme::drawActiveBackground(t, now, 0, h, eng, advance);
    Theme::restorePalette(saved);
    Theme::drawTitleBar(t, ">> RADAR <<");
    drawBackArrow(t);

    switch (s_tab) {
        case (uint8_t)RadarTab::LOGS: drawLogs(t, w, h); break;
        case (uint8_t)RadarTab::MAP:  drawMap(t, w, h);  break;
        default:                      drawScan(t, w, h, now, eng); break;
    }

    const Theme::ButtonBarGeom bar = Theme::computeButtonBar(w, h);
    Theme::drawButton(t, bar.x[0], bar.y, bar.w[0], bar.h, "[ SCAN ]", s_tab == (uint8_t)RadarTab::SCAN);
    Theme::drawButton(t, bar.x[1], bar.y, bar.w[1], bar.h, "[ LOGS ]", s_tab == (uint8_t)RadarTab::LOGS);
    Theme::drawButton(t, bar.x[2], bar.y, bar.w[2], bar.h, "[ MAP ]",  s_tab == (uint8_t)RadarTab::MAP);
}

RadarTap uiRadarHitTest(int x, int y, int screenW, int screenH) {
    if (x >= 0 && x < BACK_W && y >= 0 && y < BACK_H) return RadarTap::BACK;

    const Theme::ButtonBarGeom bar = Theme::computeButtonBar(screenW, screenH);
    if (y >= bar.y && y < bar.y + bar.h) {
        if (x >= bar.x[2])      s_tab = (uint8_t)RadarTab::MAP;
        else if (x >= bar.x[1]) s_tab = (uint8_t)RadarTab::LOGS;
        else                    s_tab = (uint8_t)RadarTab::SCAN;
        s_clearArmed = false;
        return RadarTap::HANDLED;
    }

    if (s_tab == (uint8_t)RadarTab::LOGS) {
        int cx0, cy0, cw, ch;
        clearRect(screenW, cx0, cy0, cw, ch);
        if (x >= cx0 && x < cx0 + cw && y >= cy0 && y < cy0 + ch && Radar::count()) {
            if (s_clearArmed && (int32_t)(s_now - s_clearArmedAt) < (int32_t)CLEAR_ARM_MS) {
                s_clearArmed = false;
                Radar::reset();
                s_scroll = 0;
                s_selSet = false;
            } else {
                s_clearArmed = true;
                s_clearArmedAt = s_now;
            }
            return RadarTap::HANDLED;
        }
        const int8_t idx = uiRadarRowAt(x, y, screenW, screenH);
        if (idx >= 0) {
            selectIdx(idx);
            s_tab = (uint8_t)RadarTab::MAP;
            s_clearArmed = false;
            return RadarTap::HANDLED;
        }
    } else if (s_tab == (uint8_t)RadarTab::MAP) {
        int best = -1, bestD = 18 * 18;
        for (uint8_t i = 0; i < Radar::count(); i++) {
            if (!s_pinOk[i]) continue;
            const int dx = x - (int)s_pinX[i], dy = y - (int)s_pinY[i];
            const int d = dx * dx + dy * dy;
            if (d < bestD) { bestD = d; best = i; }
        }
        if (best >= 0) {
            selectIdx(best);
            return RadarTap::HANDLED;
        }
    }
    return RadarTap::NONE;
}

bool uiRadarBackRect(int16_t& x, int16_t& y, int16_t& w, int16_t& h) {
    x = 0; y = 0; w = (int16_t)BACK_W; h = (int16_t)BACK_H;
    return true;
}

uint8_t uiRadarStopRects(TFT_eSPI& t, int16_t* rx, int16_t* ry, int16_t* rw, int16_t* rh, uint8_t cap) {
    uint8_t n = 0;
    auto add = [&](int x, int y, int w, int h) {
        if (w > 0 && h > 0 && n < cap) { rx[n] = (int16_t)x; ry[n] = (int16_t)y; rw[n] = (int16_t)w; rh[n] = (int16_t)h; n++; }
    };
    const int w = t.width(), h = t.height();
    add(0, 0, BACK_W, BACK_H);
    if (s_tab == (uint8_t)RadarTab::LOGS && Radar::count()) {
        int cx0, cy0, cw, ch;
        clearRect(w, cx0, cy0, cw, ch);
        add(cx0, cy0, cw, ch);
    }
    const Theme::ButtonBarGeom bar = Theme::computeButtonBar(w, h);
    for (int b = 0; b < 3; b++) add(bar.x[b], bar.y, bar.w[b], bar.h);
    if (s_tab == (uint8_t)RadarTab::LOGS) {
        for (int row = 0; row < s_visRows && (int)s_scroll + row < (int)Radar::count(); row++)
            add(6, s_rowTop + row * s_rowH, w - 12, s_rowH);
    } else if (s_tab == (uint8_t)RadarTab::MAP) {
        for (uint8_t i = 0; i < Radar::count(); i++)
            if (s_pinOk[i]) add((int)s_pinX[i] - 12, (int)s_pinY[i] - 12, 24, 24);
    }
    return n;
}
