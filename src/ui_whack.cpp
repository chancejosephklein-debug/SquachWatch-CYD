// SquachWatch-CYD — WHACK-A-TRACKER screen implementation. See ui_whack.h.
//
// A 30-second round. Trackers pop up in the six squares of the board and duck
// again after a moment; a tap while one is up scores. The round gets faster as
// the clock runs down. The best score is saved through Settings::whackBest().
#include "ui_whack.h"
#include "theme.h"
#include "settings.h"
#include <Arduino.h>
#include <stdio.h>

namespace {

const int TOP = 16;
const int GAP = 6;           // between board squares, in draw and hit test alike
const uint32_t ROUND_MS = 30000;
const uint8_t CELLS = 6;     // 3 across, 2 down
const uint8_t SLOTS = 3;     // how many trackers can be up at once
const uint32_t WHACK_FLASH_MS = 160;

enum class Phase : uint8_t { READY, PLAY, OVER };

struct Critter {
    int8_t   cell = -1;      // -1 = slot free
    int8_t   kind = 0;       // index into KINDS[]
    uint32_t from = 0;       // pop-up time
    uint32_t until = 0;      // duck time (or the end of the WHACK! flash)
    bool     hit = false;
};

Phase    s_phase = Phase::READY;
Critter  s_crit[SLOTS];
uint16_t s_score = 0;
uint16_t s_bestBefore = 0;   // best when the round started
bool     s_newBest = false;
uint32_t s_startedAt = 0;
uint32_t s_overAt = 0;       // when the bell rang: the card's tap lockout
uint32_t s_nextSpawn = 0;
uint32_t s_rng = 1;

// The trackers that pop up: the four kinds that follow people.
const DetectionType KINDS[4] = {
    DetectionType::AIRTAG, DetectionType::SAMSUNG_TAG, DetectionType::GOOGLE_TAG, DetectionType::TILE
};

uint32_t rngNext() {
    uint32_t x = s_rng ? s_rng : 1;
    x ^= x << 13;
    x ^= x >> 17;
    x ^= x << 5;
    s_rng = x;
    return x;
}

void geom(int w, int h, int& gx, int& gy, int& cw, int& ch) {
    const Theme::ButtonBarGeom bar = Theme::computeButtonBar(w, h);
    const int top    = TOP + Theme::listHeadingH() + (Theme::large() ? 3 : 0);
    const int bottom = bar.y - 6;
    const int pad = 6, gap = GAP;
    cw = (w - 2 * pad - 2 * gap) / 3;
    ch = (bottom - top - gap) / 2;
    gx = (w - (3 * cw + 2 * gap)) / 2;
    gy = top;
}

void startRound(uint32_t now) {
    s_phase = Phase::PLAY;
    s_startedAt = now;
    s_nextSpawn = now;
    s_score = 0;
    s_newBest = false;
    s_bestBefore = Settings::whackBest();
    s_rng = (now * 2654435761u) ^ 0x9E3779B9u;
    if (!s_rng) s_rng = 1;
    for (uint8_t i = 0; i < SLOTS; i++) s_crit[i].cell = -1;
}

void finishRound(uint32_t now) {
    s_phase = Phase::OVER;
    s_overAt = now;
    s_newBest = s_score > s_bestBefore;
    if (s_newBest) Settings::setWhackBest(s_score);
    for (uint8_t i = 0; i < SLOTS; i++) s_crit[i].cell = -1;
}

// The game clock: only called with advance=true, so the second band pass on
// the 3.5" never rolls the dice twice.
void step(uint32_t now) {
    if (s_phase != Phase::PLAY) return;
    if ((uint32_t)(now - s_startedAt) >= ROUND_MS) { finishRound(now); return; }
    for (uint8_t i = 0; i < SLOTS; i++) {
        Critter& c = s_crit[i];
        if (c.cell >= 0 && (int32_t)(now - c.until) >= 0) c.cell = -1;
    }
    if ((int32_t)(now - s_nextSpawn) < 0) return;

    uint8_t slot = SLOTS;
    for (uint8_t i = 0; i < SLOTS; i++) if (s_crit[i].cell < 0) { slot = i; break; }
    if (slot >= SLOTS) { s_nextSpawn = now + 60; return; }

    uint8_t used = 0;
    for (uint8_t i = 0; i < SLOTS; i++) if (s_crit[i].cell >= 0) used |= (uint8_t)(1u << s_crit[i].cell);
    int8_t cell = -1;
    for (uint8_t tries = 0; tries < 12; tries++) {
        const uint8_t c = (uint8_t)(rngNext() % CELLS);
        if (!(used & (1u << c))) { cell = (int8_t)c; break; }
    }
    if (cell < 0) { s_nextSpawn = now + 60; return; }

    const uint32_t elapsed = now - s_startedAt;
    const uint32_t up  = 1500u - (700u * elapsed) / ROUND_MS;    // 1.5 s -> 0.8 s
    const uint32_t gap = 720u  - (340u * elapsed) / ROUND_MS;    // 0.72 s -> 0.38 s
    Critter& c = s_crit[slot];
    c.cell  = cell;
    c.kind  = (int8_t)(rngNext() % 4);
    c.from  = now;
    c.until = now + up;
    c.hit   = false;
    s_nextSpawn = now + gap / 2 + (rngNext() % (gap / 2 + 1));
}

// A dark card laid over the board for READY and OVER. Returns its box.
void cardBox(int w, int h, int& px, int& py, int& pw, int& ph) {
    int gx, gy, cw, ch;
    geom(w, h, gx, gy, cw, ch);
    pw = 3 * cw + 2 * GAP - 16;
    if (pw > w - 16) pw = w - 16;
    ph = Theme::large() ? 138 : 112;
    const int boardH = 2 * ch + GAP;
    if (ph > boardH - 8) ph = boardH - 8;
    px = gx + (3 * cw + 2 * GAP - pw) / 2;
    py = gy + (boardH - ph) / 2;
}

void drawReadyCard(TFT_eSPI& t, int w, int h) {
    int px, py, pw, ph;
    cardBox(w, h, px, py, pw, ph);
    t.fillRoundRect(px, py, pw, ph, 6, Theme::BG);
    t.drawRoundRect(px, py, pw, ph, 6, Theme::AMBER);

    // The four trackers, in a row, so the board says what to whack.
    const int is = Theme::large() ? 12 : 9;
    const int istep = Theme::large() ? 34 : 24;
    const int iy = py + 8 + is + 2;
    for (uint8_t i = 0; i < 4; i++)
        Theme::drawTypeIcon(t, KINDS[i], px + pw / 2 + (int)(i * 2 - 3) * istep / 2, iy, is);

    Theme::bodyFontOn(t);
    const int lh = t.fontHeight() + (Theme::large() ? 3 : 2);
    int y = iy + is + 6;
    const char* l1 = "Tap a tracker before it ducks.";
    t.setTextColor(Theme::WHITE, Theme::BG);
    t.setCursor(px + (pw - t.textWidth(l1)) / 2, y);
    t.print(l1);
    y += lh;
    char l2[32];
    snprintf(l2, sizeof l2, "30 seconds. Best: %u.", (unsigned)Settings::whackBest());
    t.setTextColor(Theme::CYAN, Theme::BG);
    t.setCursor(px + (pw - t.textWidth(l2)) / 2, y);
    t.print(l2);
    Theme::bodyFontOff(t);

    // TAP TO START, in Bangers, sized to the card.
    const char* go = "TAP TO START!";
    const int bw = Theme::bangersTextWidth(go, Theme::BangersSize::MD);
    const int bx = px + (pw - bw) / 2;
    const int by = py + ph - (Theme::large() ? 34 : 28);
    Theme::drawBangersOutline(t, bx, by, go, Theme::BG, Theme::BangersSize::MD, 1);
    Theme::drawBangersText(t, bx, by, go, Theme::AMBER, Theme::BangersSize::MD);
}

void drawOverCard(TFT_eSPI& t, int w, int h) {
    int px, py, pw, ph;
    cardBox(w, h, px, py, pw, ph);
    t.fillRoundRect(px, py, pw, ph, 6, Theme::BG);
    t.drawRoundRect(px, py, pw, ph, 6, s_newBest ? Theme::AMBER : Theme::CYAN);

    const char* timeUp = "TIME!";
    int tw = Theme::bangersTextWidth(timeUp, Theme::BangersSize::MD);
    Theme::drawBangersText(t, px + (pw - tw) / 2, py + 8, timeUp, Theme::AMBER, Theme::BangersSize::MD);

    char score[24];
    snprintf(score, sizeof score, "SCORE %u", (unsigned)s_score);
    tw = Theme::bangersTextWidth(score, Theme::BangersSize::MD);
    Theme::drawBangersText(t, px + (pw - tw) / 2, py + 8 + (Theme::large() ? 34 : 26), score,
                           s_newBest ? Theme::GREEN : Theme::WHITE, Theme::BangersSize::MD);

    Theme::bodyFontOn(t);
    const int lh = t.fontHeight() + (Theme::large() ? 3 : 2);
    int y = py + ph - lh * 2 - (Theme::large() ? 20 : 16);
    char best[32];
    if (s_newBest) snprintf(best, sizeof best, "NEW BEST!");
    else           snprintf(best, sizeof best, "BEST %u", (unsigned)Settings::whackBest());
    t.setTextColor(s_newBest ? Theme::AMBER : Theme::CYAN, Theme::BG);
    t.setCursor(px + (pw - t.textWidth(best)) / 2, y);
    t.print(best);
    y += lh;
    const char* again = "TAP TO PLAY AGAIN";
    t.setTextColor(Theme::W95_LIGHT, Theme::BG);
    t.setCursor(px + (pw - t.textWidth(again)) / 2, y);
    t.print(again);
    Theme::bodyFontOff(t);
}

}  // namespace

void uiWhackInit(TFT_eSPI& t) {
    s_phase = Phase::READY;
    s_score = 0;
    s_bestBefore = Settings::whackBest();
    s_newBest = false;
    s_startedAt = 0;
    s_overAt = 0;
    s_nextSpawn = 0;
    s_rng = 1;
    for (uint8_t i = 0; i < SLOTS; i++) s_crit[i].cell = -1;
    t.fillRect(0, 0, t.width(), t.height(), Theme::BG);
}

uint8_t uiWhackCellRects(int screenW, int screenH, int16_t* rx, int16_t* ry, int16_t* rw, int16_t* rh, uint8_t cap) {
    int gx, gy, cw, ch;
    geom(screenW, screenH, gx, gy, cw, ch);
    uint8_t n = 0;
    for (uint8_t i = 0; i < CELLS && n < cap; i++) {
        rx[n] = (int16_t)(gx + (i % 3) * (cw + GAP));
        ry[n] = (int16_t)(gy + (i / 3) * (ch + GAP));
        rw[n] = (int16_t)cw;
        rh[n] = (int16_t)ch;
        n++;
    }
    return n;
}

void uiWhackTick(TFT_eSPI& t, uint32_t now, const DetectionEngine& eng, bool advance) {
    if (advance) step(now);

    const int w = t.width(), h = t.height();
    const Theme::ButtonBarGeom bar = Theme::computeButtonBar(w, h);

    Theme::Palette saved = Theme::dimPaletteForOverlay(179);
    Theme::drawActiveBackground(t, now, 0, h, eng, advance);
    Theme::restorePalette(saved);

    Theme::drawTitleBar(t, ">> WHACK-A-TRACKER <<");

    char head[40];
    if (s_phase == Phase::PLAY) {
        const uint32_t leftMs = (uint32_t)(now - s_startedAt) < ROUND_MS ? ROUND_MS - (uint32_t)(now - s_startedAt) : 0;
        const unsigned left = (leftMs + 999) / 1000;
        snprintf(head, sizeof head, "SCORE %u   TIME %us", (unsigned)s_score, left);
        Theme::drawListHeading(t, head, left <= 5 ? Theme::AMBER : Theme::CYAN);
    } else if (s_phase == Phase::OVER) {
        snprintf(head, sizeof head, "BEST %u", (unsigned)Settings::whackBest());
        Theme::drawListHeading(t, head, s_newBest ? Theme::AMBER : Theme::CYAN);
    } else {
        snprintf(head, sizeof head, "BEST %u   TAP TO START", (unsigned)Settings::whackBest());
        Theme::drawListHeading(t, head, Theme::CYAN);
    }

    int gx, gy, cw, ch;
    geom(w, h, gx, gy, cw, ch);

    // The board: six plates. In PLAY a plate carries its tracker; otherwise
    // it stays an empty square behind the card.
    for (uint8_t i = 0; i < CELLS; i++) {
        const int x = gx + (i % 3) * (cw + GAP);
        const int y = gy + (i / 3) * (ch + GAP);
        const Critter* c = nullptr;
        if (s_phase == Phase::PLAY)
            for (uint8_t k = 0; k < SLOTS; k++)
                if (s_crit[k].cell == (int8_t)i) { c = &s_crit[k]; break; }

        const uint16_t plate = Theme::blend(Theme::BG, Theme::PURPLE, c ? 44 : 18);
        const uint16_t edge  = c ? (c->hit ? Theme::GREEN : Theme::PURPLE)
                                 : Theme::blend(Theme::BG, Theme::PURPLE, 80);
        t.fillRoundRect(x, y, cw, ch, 5, plate);
        t.drawRoundRect(x, y, cw, ch, 5, edge);

        if (!c) {
            if (s_phase == Phase::PLAY)
                t.fillCircle(x + cw / 2, y + ch / 2, 2, Theme::blend(Theme::BG, Theme::PURPLE, 90));
            continue;
        }
        if (c->hit) {
            t.fillRoundRect(x + 2, y + 2, cw - 4, ch - 4, 4, Theme::GREEN);
            const char* ww = "WHACK!";
            Theme::BangersSize bs = Theme::BangersSize::MD;
            if (Theme::bangersTextWidth(ww, bs) > cw - 8) bs = Theme::BangersSize::SM;
            const int fw = Theme::bangersTextWidth(ww, bs);
            const int fbh = Theme::large() ? 26 : (bs == Theme::BangersSize::MD ? 20 : 14);
            Theme::drawBangersText(t, x + (cw - fw) / 2, y + (ch - fbh) / 2, ww, Theme::BLACK, bs);
            continue;
        }
        // A live tracker: its icon, and a life bar draining along the bottom.
        const int is = (cw < ch ? cw : ch) / 2 - (Theme::large() ? 10 : 5);
        if (is >= 4) Theme::drawTypeIcon(t, KINDS[c->kind], x + cw / 2, y + ch / 2 - 4, is);
        const uint32_t life = c->until - c->from;
        const uint32_t left = (int32_t)(c->until - now) > 0 ? c->until - now : 0;
        const int bw = cw - 20;
        if (bw > 8) {
            const int fw = life ? (int)((uint64_t)bw * left / life) : 0;
            t.fillRect(x + 10, y + ch - 9, bw, 3, Theme::blend(Theme::BG, Theme::PURPLE, 90));
            if (fw > 0) t.fillRect(x + 10, y + ch - 9, fw, 3, Theme::colorFor(KINDS[c->kind]));
        }
    }

    if (s_phase == Phase::READY)     drawReadyCard(t, w, h);
    else if (s_phase == Phase::OVER) drawOverCard(t, w, h);

    Theme::drawButton(t, bar.x[0], bar.y, bar.w[0], bar.h, "[ AGAIN ]", false);
    Theme::drawButton(t, bar.x[2], bar.y, bar.w[2], bar.h, "[ BACK ]", false);
}

WhackTap uiWhackHitTest(TFT_eSPI& t, int x, int y, int screenW, int screenH) {
    (void)t;
    const Theme::ButtonBarGeom bar = Theme::computeButtonBar(screenW, screenH);
    const uint32_t now = millis();

    if (y >= bar.y && y < bar.y + bar.h) {
        if (x >= bar.x[2] && x < bar.x[2] + bar.w[2]) return WhackTap::BACK;
        if (x >= bar.x[0] && x < bar.x[0] + bar.w[0]) { startRound(now); return WhackTap::HANDLED; }
        return WhackTap::NONE;
    }
    if (y < TOP + Theme::listHeadingH()) return WhackTap::NONE;

    if (s_phase == Phase::READY || s_phase == Phase::OVER) {
        // A reflex tap as the bell rings must not skip the score card: for a
        // moment after the bell, OVER takes no board tap (AGAIN and BACK
        // still work). SQUACHY SAYS does the same on WRONG.
        if (s_phase == Phase::OVER && (int32_t)(now - s_overAt) < 450) return WhackTap::HANDLED;
        startRound(now);
        return WhackTap::HANDLED;
    }

    // PLAY: a tap on a live tracker whacks it; a tap anywhere else on the
    // board is just a tap -- nothing is lost but the moment.
    int gx, gy, cw, ch;
    geom(screenW, screenH, gx, gy, cw, ch);
    for (uint8_t i = 0; i < CELLS; i++) {
        const int cx = gx + (i % 3) * (cw + GAP);
        const int cy = gy + (i / 3) * (ch + GAP);
        if (x < cx || x >= cx + cw || y < cy || y >= cy + ch) continue;
        for (uint8_t k = 0; k < SLOTS; k++) {
            Critter& c = s_crit[k];
            if (c.cell == (int8_t)i && !c.hit && (int32_t)(now - c.until) < 0) {
                c.hit = true;
                c.until = now + WHACK_FLASH_MS;
                s_score++;
                break;
            }
        }
        return WhackTap::HANDLED;
    }
    return WhackTap::HANDLED;
}

uint8_t uiWhackStopRects(TFT_eSPI& t, int16_t* rx, int16_t* ry, int16_t* rw, int16_t* rh, uint8_t cap) {
    uint8_t n = uiWhackCellRects(t.width(), t.height(), rx, ry, rw, rh, cap);
    auto add = [&](int x, int y, int w, int h) {
        if (w > 0 && h > 0 && n < cap) { rx[n] = (int16_t)x; ry[n] = (int16_t)y; rw[n] = (int16_t)w; rh[n] = (int16_t)h; n++; }
    };
    const Theme::ButtonBarGeom bar = Theme::computeButtonBar(t.width(), t.height());
    add(bar.x[0], bar.y, bar.w[0], bar.h);
    add(bar.x[2], bar.y, bar.w[2], bar.h);
    return n;
}

bool uiWhackBackRect(TFT_eSPI& t, int16_t& x, int16_t& y, int16_t& w, int16_t& h) {
    const Theme::ButtonBarGeom bar = Theme::computeButtonBar(t.width(), t.height());
    x = (int16_t)bar.x[2]; y = (int16_t)bar.y; w = (int16_t)bar.w[2]; h = (int16_t)bar.h;
    return true;
}
