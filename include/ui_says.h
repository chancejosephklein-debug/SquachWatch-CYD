// SquachWatch-CYD — SQUACHY SAYS: the four-pad memory game.
// Squachy lights the pads in a growing sequence; tap them back in order.
// The longest round repeated is kept in Settings::saysBest(). See ui_says.cpp.
#pragma once
#include <TFT_eSPI.h>
#include <stdint.h>
#include "detection.h"

enum class SaysTap : uint8_t { NONE, HANDLED, BACK };

void      uiSaysInit(TFT_eSPI& t);
// `advance` is false on the second of the 3.5"'s two band passes -- the same
// frame drawn again -- so the game clock only steps on the first pass.
void      uiSaysTick(TFT_eSPI& t, uint32_t now, const DetectionEngine& eng, bool advance = true);
SaysTap   uiSaysHitTest(TFT_eSPI& t, int x, int y, int screenW, int screenH);
bool      uiSaysBackRect(TFT_eSPI& t, int16_t& x, int16_t& y, int16_t& w, int16_t& h);
// The four pads, in sequence order: 0 top-left, 1 top-right, 2 bottom-left,
// 3 bottom-right. Used by the button-cursor stops and the emulator's player.
uint8_t   uiSaysPadRects(int screenW, int screenH, int16_t* rx, int16_t* ry, int16_t* rw, int16_t* rh, uint8_t cap);
uint8_t   uiSaysStopRects(TFT_eSPI& t, int16_t* rx, int16_t* ry, int16_t* rw, int16_t* rh, uint8_t cap);
