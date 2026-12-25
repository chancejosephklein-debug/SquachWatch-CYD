// SquachWatch-CYD — SQUACHY SAYS screen implementation. See ui_says.h.
//
// Four pads, each a piece of kit Squachy watches for: an AirTag, a camera,
// a Flock camera and a drone. A round starts with one pad lit; repeat it and
// one more step is added. Tap the wrong pad and the run ends. The longest
// round cleared is saved through Settings::saysBest().
#include "ui_says.h"
#include "theme.h"
#include "settings.h"
#include <Arduino.h>
#include <stdio.h>

namespace {

const int TOP = 16;
const int GAP = 6;                   // between pads, in draw and hit test alike
const uint8_t PADS = 4;
const uint8_t MAX_SEQ = 24;          // the board holds a 24-step sequence
const uint32_t PAD_ON  = 460;        // a lit pad
const uint32_t PAD_OFF = 180;        // the gap after it
const uint32_t READY_DELAY = 350;    // after START, before the first pad
const uint32_t NICE_MS = 550;        // pause before the next sequence

enum class Phase : uint8_t { READY, SHOW, REPEAT, OVER };

uint8_t  s_seq[MAX_SEQ];
uint8_t  s_len = 0;          // steps in the current sequence (== the round)
uint8_t  s_step = 0;         // how many the player has repeated so far
Phase    s_phase = Phase::READY;
uint32_t s_showFrom = 0;     // when the current SHOW starts lighting pads
int8_t   s_pressPad = -1;    // the pad under the finger (or the wrong one)
uint32_t s_pressUntil = 0;
uint8_t  s_bestBefore = 0;   // best when the run started
bool     s_newBest = false;
bool     s_won = false;      // cleared the last round the board holds
uint32_t s_rng = 1;

const DetectionType PAD_TYPE[PADS] = {
    DetectionType::AIRTAG, DetectionType::CAMERA, DetectionType::FLOCK, DetectionType::DRONE
};
const char* PAD_NAME[PADS] = { "AIR TAG", "CAMERA", "FLOCK", "DRONE" };

uint16_t padColor(uint8_t i) {
    switch (i) {
        case 0:  return Theme::VAPOR_PINK;
        case 1:  return Theme::CYAN;
        case 2:  return Theme::AMBER;
        default: return Theme::GREEN;
    }
}

uint32_t rngNext() {
    uint32_t x = s_rng ? s_rng : 1;
    x ^= x << 13;
    x ^= x >> 17;
    x ^= x << 5;
    s_rng = x;
    return x;
}

int stripH() { return Theme::large() ? 22 : 15; }

void geom(int w, int h, int& gx, int& gy, int& cw, int& ch) {
    const Theme::ButtonBarGeom bar = Theme::computeButtonBar(w, h);
    const int top    = TOP + Theme::listHeadingH() + stripH() + (Theme::large() ? 3 : 2);
    const int bottom = bar.y - 6;
    const int pad = 6, gap = GAP;
    cw = (w - 2 * pad - gap) / 2;
    ch = (bottom - top - gap) / 2;
    gx = (w - (2 * cw + gap)) / 2;
    gy = top;
}

// Which pad the SHOW is lighting right now, or -1 for the gap between pads.
int8_t showPadAt(uint32_t now) {
    if (s_phase != Phase::SHOW) return -1;
    const int32_t el = (int32_t)(now - s_showFrom);
    if (el < 0) return -1;
    const uint32_t stepMs = PAD_ON + PAD_OFF;
    const uint32_t idx = (uint32_t)el / stepMs;
    if (idx >= s_len) return -1;
    return ((uint32_t)el % stepMs) < PAD_ON ? (int8_t)s_seq[idx] : -1;
}

void startRun(uint32_t now) {
    s_rng = (now * 2654435761u) ^ 0x51ED270Bu;
    if (!s_rng) s_rng = 1;
    s_bestBefore = Settings::saysBest();
    s_newBest = false;
    s_won = false;
    s_len = 1;
    s_seq[0] = (uint8_t)(rngNext() % PADS);
    s_step = 0;
    s_phase = Phase::SHOW;
    s_showFrom = now + READY_DELAY;
    s_pressPad = -1;
    s_pressUntil = 0;
}

// The game clock: only called with advance=true, so the second band pass on
// the 3.5" never steps the show twice.
void step(uint32_t now) {
    if (s_phase != Phase::SHOW) return;
    const int32_t el = (int32_t)(now - s_showFrom);
    if (el >= 0 && (uint32_t)el / (PAD_ON + PAD_OFF) >= s_len) {
        s_phase = Phase::REPEAT;
        s_step = 0;
    }
}

int8_t padAt(int x, int y, int screenW, int screenH) {
    int gx, gy, cw, ch;
    geom(screenW, screenH, gx, gy, cw, ch);
    for (uint8_t i = 0; i < PADS; i++) {
        const int px = gx + (i % 2) * (cw + GAP);
        const int py = gy + (i / 2) * (ch + GAP);
        if (x >= px && x < px + cw && y >= py && y < py + ch) return (int8_t)i;
    }
    return -1;
}

// The pads, with icons and names. Lit pad: its own colour, solid. Wrong tap:
// red. bodyFontOn() is in force when this is called.
void drawPads(TFT_eSPI& t, uint32_t now, int gx, int gy, int cw, int ch) {
    int8_t lit = -1;
    bool wrong = false;
    if (s_phase == Phase::SHOW) {
        lit = showPadAt(now);
    } else if (s_phase == Phase::REPEAT || s_phase == Phase::OVER) {
        if (s_pressPad >= 0 && (int32_t)(now - s_pressUntil) < 0) {
            lit = s_pressPad;
            wrong = s_phase == Phase::OVER;
        }
    }
    const int fh = t.fontHeight();
    for (uint8_t i = 0; i < PADS; i++) {
        const int x = gx + (i % 2) * (cw + GAP);
        const int y = gy + (i / 2) * (ch + GAP);
        const uint16_t c = padColor(i);
        const bool on = lit == (int8_t)i;
        const uint16_t fill = on ? (wrong ? Theme::RED : c) : Theme::blend(Theme::BG, c, 36);
        const uint16_t edge = on ? Theme::WHITE : Theme::blend(Theme::BG, c, 190);
        t.fillRoundRect(x, y, cw, ch, 6, fill);
        t.drawRoundRect(x, y, cw, ch, 6, edge);

        const int s = (cw < ch ? cw : ch) / 2 - (Theme::large() ? 18 : 12);
        if (s >= 4) {
            Theme::drawTypeIcon(t, PAD_TYPE[i], x + cw / 2, y + ch / 2 - (Theme::large() ? 11 : 7), s);
        }
        const char* name = PAD_NAME[i];
        const int tw = t.textWidth(name);
        t.setTextColor(on ? Theme::labelOn(fill) : c, fill);
        t.setCursor(x + (cw - tw) / 2, y + ch - fh - (Theme::large() ? 6 : 4));
        t.print(name);
    }
}

}  // namespace

void uiSaysInit(TFT_eSPI& t) {
    s_phase = Phase::READY;
    s_len = 0;
    s_step = 0;
    s_showFrom = 0;
    s_pressPad = -1;
    s_pressUntil = 0;
    s_bestBefore = Settings::saysBest();
    s_newBest = false;
    s_won = false;
    s_rng = 1;
    t.fillRect(0, 0, t.width(), t.height(), Theme::BG);
}

uint8_t uiSaysPadRects(int screenW, int screenH, int16_t* rx, int16_t* ry, int16_t* rw, int16_t* rh, uint8_t cap) {
    int gx, gy, cw, ch;
    geom(screenW, screenH, gx, gy, cw, ch);
    uint8_t n = 0;
    for (uint8_t i = 0; i < PADS && n < cap; i++) {
        rx[n] = (int16_t)(gx + (i % 2) * (cw + GAP));
        ry[n] = (int16_t)(gy + (i / 2) * (ch + GAP));
        rw[n] = (int16_t)cw;
        rh[n] = (int16_t)ch;
        n++;
    }
    return n;
}

void uiSaysTick(TFT_eSPI& t, uint32_t now, const DetectionEngine& eng, bool advance) {
    if (advance) step(now);

    const int w = t.width(), h = t.height();
    const Theme::ButtonBarGeom bar = Theme::computeButtonBar(w, h);

    Theme::Palette saved = Theme::dimPaletteForOverlay(179);
    Theme::drawActiveBackground(t, now, 0, h, eng, advance);
    Theme::restorePalette(saved);

    Theme::drawTitleBar(t, ">> SQUACHY SAYS <<");

    char head[40];
    if (s_phase == Phase::READY) snprintf(head, sizeof head, "BEST %u", (unsigned)Settings::saysBest());
    else snprintf(head, sizeof head, "ROUND %u   BEST %u", (unsigned)s_len, (unsigned)Settings::saysBest());
    uint16_t hc = Theme::VAPOR_PINK;
    if (s_phase == Phase::SHOW) hc = Theme::CYAN;
    else if (s_phase == Phase::REPEAT) hc = Theme::AMBER;
    else if (s_phase == Phase::OVER) hc = (s_newBest || s_won) ? Theme::AMBER : Theme::RED;
    Theme::drawListHeading(t, head, hc);

    Theme::bodyFontOn(t);
    const int fh = t.fontHeight();
    const int stripY = TOP + Theme::listHeadingH() + (stripH() - fh) / 2;
    char stat[48];
    uint16_t sc = Theme::W95_LIGHT;
    switch (s_phase) {
        case Phase::READY:
            snprintf(stat, sizeof stat, "TAP A PAD TO START");
            sc = Theme::WHITE;
            break;
        case Phase::SHOW:
            snprintf(stat, sizeof stat, "WATCH CLOSELY...");
            sc = Theme::CYAN;
            break;
        case Phase::REPEAT:
            snprintf(stat, sizeof stat, "YOUR TURN  %u OF %u", (unsigned)s_step, (unsigned)s_len);
            sc = Theme::AMBER;
            break;
        default:
            if (s_won)          snprintf(stat, sizeof stat, "MAX ROUND CLEARED!");
            else if (s_newBest) snprintf(stat, sizeof stat, "NEW BEST! TAP TO PLAY AGAIN");
            else                snprintf(stat, sizeof stat, "WRONG! TAP TO PLAY AGAIN");
            sc = (s_won || s_newBest) ? Theme::AMBER : Theme::RED;
            break;
    }
    // A dark pill behind the status line so it reads over the moving
    // background, the way the board's own labels sit on plates.
    const int stw = t.textWidth(stat);
    const int spx = (w - stw) / 2 - 5;
    t.fillRoundRect(spx, stripY - 2, stw + 10, fh + 4, 3, Theme::BG);
    t.drawRoundRect(spx, stripY - 2, stw + 10, fh + 4, 3, sc);
    t.setTextColor(sc, Theme::BG);
    t.setCursor((w - stw) / 2, stripY);
    t.print(stat);

    int gx, gy, cw, ch;
    geom(w, h, gx, gy, cw, ch);
    drawPads(t, now, gx, gy, cw, ch);
    Theme::bodyFontOff(t);

    Theme::drawButton(t, bar.x[0], bar.y, bar.w[0], bar.h, "[ AGAIN ]", false);
    Theme::drawButton(t, bar.x[2], bar.y, bar.w[2], bar.h, "[ BACK ]", false);
}

SaysTap uiSaysHitTest(TFT_eSPI& t, int x, int y, int screenW, int screenH) {
    (void)t;
    const Theme::ButtonBarGeom bar = Theme::computeButtonBar(screenW, screenH);
    const uint32_t now = millis();

    if (y >= bar.y && y < bar.y + bar.h) {
        if (x >= bar.x[2] && x < bar.x[2] + bar.w[2]) return SaysTap::BACK;
        if (x >= bar.x[0] && x < bar.x[0] + bar.w[0]) { startRun(now); return SaysTap::HANDLED; }
        return SaysTap::NONE;
    }
    if (y < TOP + Theme::listHeadingH()) return SaysTap::NONE;
    const int8_t pad = padAt(x, y, screenW, screenH);
    if (pad < 0 && (s_phase == Phase::READY || s_phase == Phase::OVER)) {
        // Between the pads on READY or OVER: only a pad or AGAIN starts a run.
        return SaysTap::NONE;
    }

    if (s_phase == Phase::READY) { startRun(now); return SaysTap::HANDLED; }
    if (s_phase == Phase::OVER) {
        if ((int32_t)(now - s_pressUntil) < 0) return SaysTap::HANDLED;   // let the red pad show first
        startRun(now);
        return SaysTap::HANDLED;
    }
    if (s_phase == Phase::SHOW) return SaysTap::HANDLED;   // watch; taps are not taken yet

    // REPEAT
    if (pad < 0) return SaysTap::NONE;
    s_pressPad = pad;
    s_pressUntil = now + 160;
    if (pad == s_seq[s_step]) {
        s_step++;
        if (s_step >= s_len) {
            const uint8_t cleared = s_len;
            if (cleared > Settings::saysBest()) Settings::setSaysBest(cleared);
            if (cleared > s_bestBefore) s_newBest = true;
            if (s_len >= MAX_SEQ) {
                s_phase = Phase::OVER;
                s_won = true;
                s_pressPad = -1;
                return SaysTap::HANDLED;
            }
            s_len++;
            s_seq[s_len - 1] = (uint8_t)(rngNext() % PADS);
            s_step = 0;
            s_phase = Phase::SHOW;
            s_showFrom = now + NICE_MS;
        }
    } else {
        s_phase = Phase::OVER;
        s_pressUntil = now + 450;     // hold the wrong pad red so it reads
    }
    return SaysTap::HANDLED;
}

uint8_t uiSaysStopRects(TFT_eSPI& t, int16_t* rx, int16_t* ry, int16_t* rw, int16_t* rh, uint8_t cap) {
    uint8_t n = uiSaysPadRects(t.width(), t.height(), rx, ry, rw, rh, cap);
    auto add = [&](int x, int y, int w, int h) {
        if (w > 0 && h > 0 && n < cap) { rx[n] = (int16_t)x; ry[n] = (int16_t)y; rw[n] = (int16_t)w; rh[n] = (int16_t)h; n++; }
    };
    const Theme::ButtonBarGeom bar = Theme::computeButtonBar(t.width(), t.height());
    add(bar.x[0], bar.y, bar.w[0], bar.h);
    add(bar.x[2], bar.y, bar.w[2], bar.h);
    return n;
}

bool uiSaysBackRect(TFT_eSPI& t, int16_t& x, int16_t& y, int16_t& w, int16_t& h) {
    const Theme::ButtonBarGeom bar = Theme::computeButtonBar(t.width(), t.height());
    x = (int16_t)bar.x[2]; y = (int16_t)bar.y; w = (int16_t)bar.w[2]; h = (int16_t)bar.h;
    return true;
}
