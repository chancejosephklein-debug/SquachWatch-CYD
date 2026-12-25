// SquachWatch-CYD — FIELD STATS screen, reached from Settings' FIELD STATS row.
//
// The activity picture behind the lifetime counters: today and this week,
// the daily streak, the worst hour, the best day, and a chart that switches
// between today's 24 hours and the last 14 days. Read-only; the data lives
// in FieldStats (field_stats.h).
#pragma once
#include <TFT_eSPI.h>
#include <stdint.h>
#include "state.h"

class DetectionEngine;

void uiStatsInit(TFT_eSPI& t);
// `advance` is false on the second of the 3.5"'s two band passes.
void uiStatsTick(TFT_eSPI& t, uint32_t now, const DetectionEngine& eng, bool advance = true);

enum class StatsTap : uint8_t { NONE, HANDLED, BACK };
StatsTap uiStatsHitTest(TFT_eSPI& t, int x, int y, int screenW, int screenH);
// Cursor stops for the boards with buttons or a trackball: the two view
// buttons, the chart (also switches the view) and OK.
uint8_t uiStatsStopRects(TFT_eSPI& t, int16_t* rx, int16_t* ry, int16_t* rw, int16_t* rh, uint8_t cap);
bool    uiStatsBackRect(TFT_eSPI& t, int16_t& x, int16_t& y, int16_t& w, int16_t& h);
// 0 = today by hour, 1 = last 14 days. For the emulator's shots.
void uiStatsSetView(uint8_t view);
