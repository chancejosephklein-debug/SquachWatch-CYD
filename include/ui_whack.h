// SquachWatch-CYD — WHACK-A-TRACKER: the 30-second tracker tap game.
// Trackers pop up on a 3x2 board and duck again; tap one before it ducks.
// The best score is kept in Settings::whackBest(). See ui_whack.cpp.
#pragma once
#include <TFT_eSPI.h>
#include <stdint.h>
#include "detection.h"

enum class WhackTap : uint8_t { NONE, HANDLED, BACK };

void      uiWhackInit(TFT_eSPI& t);
// `advance` is false on the second of the 3.5"'s two band passes -- the same
// frame drawn again -- so the game clock only steps on the first pass.
void      uiWhackTick(TFT_eSPI& t, uint32_t now, const DetectionEngine& eng, bool advance = true);
WhackTap  uiWhackHitTest(TFT_eSPI& t, int x, int y, int screenW, int screenH);
bool      uiWhackBackRect(TFT_eSPI& t, int16_t& x, int16_t& y, int16_t& w, int16_t& h);
// The six board squares, left to right, top row then bottom row. Used by the
// button-cursor stops and by the emulator's scripted player.
uint8_t   uiWhackCellRects(int screenW, int screenH, int16_t* rx, int16_t* ry, int16_t* rw, int16_t* rh, uint8_t cap);
uint8_t   uiWhackStopRects(TFT_eSPI& t, int16_t* rx, int16_t* ry, int16_t* rw, int16_t* rh, uint8_t cap);
