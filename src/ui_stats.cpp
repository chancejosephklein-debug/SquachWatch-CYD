// SquachWatch-CYD — FIELD STATS screen. See ui_stats.h.
#include "ui_stats.h"
#include "field_stats.h"
#include "clock.h"
#include "theme.h"
#include <Arduino.h>

namespace {

const int TOP = 16;
uint8_t s_view = 0;   // 0 hours, 1 days

struct Geom {
    int top, tilesY, tileW, tileH, chartX, chartY, chartW, chartH;
};

void geom(TFT_eSPI& t, int w, int h, Geom& g) {
    (void)t;
    const Theme::ButtonBarGeom bar = Theme::computeButtonBar(w, h);
    const int pad = w >= 400 ? 12 : 8;
    g.top    = TOP + Theme::listHeadingH() + (Theme::large() ? 3 : 0);
    g.tilesY = g.top;
    g.tileW  = (w - 2 * pad - 5) / 2;
    g.tileH  = Theme::large() ? 42 : 30;
    g.chartX = pad;
    g.chartW = w - 2 * pad;
    g.chartY = g.tilesY + 2 * g.tileH + 10;
    g.chartH = bar.y - 6 - g.chartY;
    if (g.chartH < 24) g.chartH = 24;
}

void tile(TFT_eSPI& t, int x, int y, int w, int h, const char* label,
          const char* value, const char* sub, uint16_t accent) {
    t.fillRect(x, y, w, h, Theme::BG);
    t.drawRect(x, y, w, h, Theme::PURPLE);
    const bool big = Theme::large();
    const int labelY = y + (big ? 3 : 2);
    const int valueY = labelY + 9;
    const int subY   = big ? y + h - 11 : y + h - 9;

    t.setTextFont(1); t.setTextSize(1);
    t.setTextColor(accent, Theme::BG);
    t.setCursor(x + 5, labelY);
    t.print(label);

    // The value is the body face, stepping down to the small face if a long
    // type name would run out of a narrow tile (SAMSUNG_TAG in portrait).
    Theme::bodyFontOn(t);
    int tw = t.textWidth(value);
    if (tw > w - 10) {
        Theme::bodyFontOff(t);
        tw = t.textWidth(value);
        t.setTextColor(Theme::WHITE, Theme::BG);
        t.setCursor(x + 5, valueY + (big ? 4 : 0));
    } else {
        t.setTextColor(Theme::WHITE, Theme::BG);
        t.setCursor(x + 5, valueY);
    }
    t.print(value);
    Theme::bodyFontOff(t);

    t.setTextFont(1); t.setTextSize(1);
    t.setTextColor(Theme::W95_LIGHT, Theme::BG);
    t.setCursor(x + 5, subY);
    t.print(sub);
}

void drawChart(TFT_eSPI& t, const Geom& g) {
    const int x = g.chartX, y = g.chartY, w = g.chartW, h = g.chartH;
    t.fillRect(x, y, w, h, Theme::BG);
    t.drawRoundRect(x, y, w, h, 5, Theme::PURPLE);

    const bool hours = s_view == 0;
    t.setTextFont(1); t.setTextSize(1);
    t.setTextColor(Theme::CYAN, Theme::BG);
    t.setCursor(x + 7, y + 4);
    t.print(hours ? "TODAY BY HOUR" : "LAST 14 DAYS");

    char right[24] = {0};
    if (hours) {
        if (FieldStats::peakHourCount())
            snprintf(right, sizeof right, "PEAK %02u:00", (unsigned)FieldStats::peakHour());
    } else {
        snprintf(right, sizeof right, "14-DAY %lu", (unsigned long)FieldStats::fortnightTotal());
    }
    if (right[0]) {
        t.setTextColor(Theme::AMBER, Theme::BG);
        t.setCursor(x + w - 7 - t.textWidth(right), y + 4);
        t.print(right);
    }

    const int plotX = x + 8;
    const int plotW = w - 16;
    const int plotTop = y + 17;
    const int plotBot = y + h - 12;
    const int maxBarH = plotBot - plotTop - 8;
    t.drawFastHLine(plotX, plotBot + 1, plotW, Theme::W95_SHADOW);
    if (maxBarH < 4) return;

    if (!Clock::isSet()) {
        t.setTextColor(Theme::W95_LIGHT, Theme::BG);
        const char* a = "SET THE CLOCK TO TRACK DAYS";
        t.setCursor(plotX + (plotW - t.textWidth(a)) / 2, plotTop + 8);
        t.print(a);
        char b[36];
        snprintf(b, sizeof b, "THIS SESSION: %lu CATCHES", (unsigned long)FieldStats::session());
        t.setTextColor(Theme::CYAN, Theme::BG);
        t.setCursor(plotX + (plotW - t.textWidth(b)) / 2, plotTop + 22);
        t.print(b);
        return;
    }

    // Values for this view, and the tallest bar to scale by.
    uint32_t vals[24];
    uint8_t n = 0;
    uint32_t total = 0, peak = 0;
    if (hours) {
        n = 24;
        for (uint8_t i = 0; i < n; i++) {
            vals[i] = FieldStats::hourCount(i);
            total += vals[i];
            if (vals[i] > peak) peak = vals[i];
        }
    } else {
        n = 14;
        for (uint8_t i = 0; i < n; i++) {
            // Oldest on the left, today on the right.
            vals[i] = FieldStats::dayCount((uint8_t)(n - 1 - i));
            total += vals[i];
            if (vals[i] > peak) peak = vals[i];
        }
    }

    if (!total) {
        t.setTextColor(Theme::W95_LIGHT, Theme::BG);
        const char* a = hours ? "NOTHING CAUGHT YET TODAY" : "NOTHING CAUGHT IN 14 DAYS";
        t.setCursor(plotX + (plotW - t.textWidth(a)) / 2, plotTop + maxBarH / 2 - 3);
        t.print(a);
    }

    const int slot = plotW / n;
    int bw = slot - (hours ? 2 : 4);
    if (bw < 2) bw = 2;
    int peakBar = -1;
    for (uint8_t i = 0; i < n; i++) {
        const uint32_t v = vals[i];
        if (!v) continue;
        int bh = peak ? (int)((uint64_t)v * (uint32_t)maxBarH / peak) : 0;
        if (bh < 2) bh = 2;
        const int bx = plotX + (int)i * slot + (slot - bw) / 2;
        const int by = plotBot - bh + 1;
        uint16_t col = Theme::CYAN;
        if (hours) {
            if (v == peak) { col = Theme::AMBER; if (peakBar < 0) peakBar = i; }
        } else {
            if (i == n - 1) col = Theme::AMBER;                    // today
            else if (v == peak) { col = Theme::VAPOR_PINK; if (peakBar < 0) peakBar = i; }
        }
        t.fillRect(bx, by, bw, bh, col);
    }

    // One number on the tallest bar, so the chart reads as data and not just
    // a shape. The scale leaves eight pixels above the tallest bar for it.
    if (peak && peakBar >= 0) {
        char num[8];
        snprintf(num, sizeof num, "%lu", (unsigned long)peak);
        const int bx = plotX + peakBar * slot + (slot - t.textWidth(num)) / 2;
        t.setTextColor(Theme::WHITE, Theme::BG);
        t.setCursor(bx, plotTop + 1);
        t.print(num);
    }

    // Axis labels.
    t.setTextColor(Theme::W95_SHADOW, Theme::BG);
    if (hours) {
        static const uint8_t HRS[4] = { 0, 6, 12, 18 };
        for (uint8_t k = 0; k < 4; k++) {
            char lab[4];
            snprintf(lab, sizeof lab, "%u", (unsigned)HRS[k]);
            const int lx = plotX + (int)HRS[k] * slot + (slot - t.textWidth(lab)) / 2;
            t.setCursor(lx, plotBot + 4);
            t.print(lab);
        }
    } else {
        const char* labs[3] = { "13D", "7D", "NOW" };
        static const uint8_t AT[3] = { 0, 6, 13 };
        for (uint8_t k = 0; k < 3; k++) {
            const int lx = plotX + (int)AT[k] * slot + (slot - t.textWidth(labs[k])) / 2;
            t.setCursor(lx, plotBot + 4);
            t.print(labs[k]);
        }
    }
}

}  // namespace

void uiStatsInit(TFT_eSPI& t) {
    s_view = 0;
    t.fillRect(0, 0, t.width(), t.height(), Theme::BG);
}

void uiStatsSetView(uint8_t view) { s_view = view ? 1 : 0; }

void uiStatsTick(TFT_eSPI& t, uint32_t now, const DetectionEngine& eng, bool advance) {
    const int w = t.width(), h = t.height();

    Theme::Palette saved = Theme::dimPaletteForOverlay(179);
    Theme::drawActiveBackground(t, now, 0, h, eng, advance);
    Theme::restorePalette(saved);
    Theme::drawTitleBar(t, ">> FIELD STATS <<");

    const bool clockSet = Clock::isSet();
    char head[48];
    if (clockSet) {
        snprintf(head, sizeof head, "TODAY %lu   7-DAY %lu",
                 (unsigned long)FieldStats::today(), (unsigned long)FieldStats::weekTotal());
    } else {
        snprintf(head, sizeof head, "NO CLOCK YET");
    }
    Theme::drawListHeading(t, head, clockSet ? Theme::CYAN : Theme::AMBER);

    Geom g;
    geom(t, w, h, g);

    const int gap = 5;
    const int tx[2] = { g.chartX, g.chartX + g.tileW + gap };
    const int ty[2] = { g.tilesY, g.tilesY + g.tileH + gap };

    char v[24], sub[24];

    // Streak.
    snprintf(v, sizeof v, "%u DAY%s", (unsigned)FieldStats::streak(),
             FieldStats::streak() == 1 ? "" : "S");
    snprintf(sub, sizeof sub, "BEST %u", (unsigned)FieldStats::bestStreak());
    tile(t, tx[0], ty[0], g.tileW, g.tileH, "STREAK", v, sub, Theme::AMBER);

    // Top type today.
    uint32_t topN = 0;
    const DetectionType topT = FieldStats::topToday(topN);
    if (topN) {
        snprintf(v, sizeof v, "%s", detectionTypeName(topT));
        snprintf(sub, sizeof sub, "%lu CAUGHT", (unsigned long)topN);
    } else {
        snprintf(v, sizeof v, "NONE");
        snprintf(sub, sizeof sub, "NO CATCHES");
    }
    tile(t, tx[1], ty[0], g.tileW, g.tileH, "TOP TODAY", v, sub, Theme::VAPOR_PINK);

    // Peak hour today.
    if (FieldStats::peakHourCount()) {
        snprintf(v, sizeof v, "%02u:00", (unsigned)FieldStats::peakHour());
        snprintf(sub, sizeof sub, "%lu CAUGHT", (unsigned long)FieldStats::peakHourCount());
    } else {
        snprintf(v, sizeof v, "--:--");
        snprintf(sub, sizeof sub, "NO CATCHES");
    }
    tile(t, tx[0], ty[1], g.tileW, g.tileH, "PEAK HOUR", v, sub, Theme::CYAN);

    // Best day ever kept.
    if (FieldStats::bestDayCount()) {
        snprintf(v, sizeof v, "%lu", (unsigned long)FieldStats::bestDayCount());
        if (clockSet && FieldStats::bestDay() == Clock::localDay()) snprintf(sub, sizeof sub, "TODAY");
        else FieldStats::formatDay(FieldStats::bestDay(), sub, sizeof sub);
    } else {
        snprintf(v, sizeof v, "--");
        snprintf(sub, sizeof sub, "NO CATCHES");
    }
    tile(t, tx[1], ty[1], g.tileW, g.tileH, "BEST DAY", v, sub, Theme::GREEN);

    drawChart(t, g);

    const Theme::ButtonBarGeom bar = Theme::computeButtonBar(w, h);
    Theme::drawButton(t, bar.x[0], bar.y, bar.w[0], bar.h, "[ HOURS ]", s_view == 0);
    Theme::drawButton(t, bar.x[1], bar.y, bar.w[1], bar.h, "[ 14 DAYS ]", s_view == 1);
    Theme::drawButton(t, bar.x[2], bar.y, bar.w[2], bar.h, "[ OK ]", false);
}

StatsTap uiStatsHitTest(TFT_eSPI& t, int x, int y, int screenW, int screenH) {
    const Theme::ButtonBarGeom bar = Theme::computeButtonBar(screenW, screenH);
    if (y >= bar.y && y < bar.y + bar.h) {
        if (x >= bar.x[2]) return StatsTap::BACK;
        if (x >= bar.x[1]) { s_view = 1; return StatsTap::HANDLED; }
        s_view = 0;
        return StatsTap::HANDLED;
    }
    Geom g;
    geom(t, screenW, screenH, g);
    if (x >= g.chartX && x < g.chartX + g.chartW && y >= g.chartY && y < g.chartY + g.chartH) {
        s_view = s_view ? 0 : 1;
        return StatsTap::HANDLED;
    }
    return StatsTap::NONE;
}

uint8_t uiStatsStopRects(TFT_eSPI& t, int16_t* rx, int16_t* ry, int16_t* rw, int16_t* rh, uint8_t cap) {
    uint8_t n = 0;
    auto add = [&](int x, int y, int w, int h) {
        if (w > 0 && h > 0 && n < cap) { rx[n] = (int16_t)x; ry[n] = (int16_t)y; rw[n] = (int16_t)w; rh[n] = (int16_t)h; n++; }
    };
    const int w = t.width(), h = t.height();
    Geom g;
    geom(t, w, h, g);
    add(g.chartX, g.chartY, g.chartW, g.chartH);
    const Theme::ButtonBarGeom bar = Theme::computeButtonBar(w, h);
    for (int b = 0; b < 3; b++) add(bar.x[b], bar.y, bar.w[b], bar.h);
    return n;
}

bool uiStatsBackRect(TFT_eSPI& t, int16_t& x, int16_t& y, int16_t& w, int16_t& h) {
    const Theme::ButtonBarGeom bar = Theme::computeButtonBar(t.width(), t.height());
    x = (int16_t)bar.x[2]; y = (int16_t)bar.y; w = (int16_t)bar.w[2]; h = (int16_t)bar.h;
    return true;
}
