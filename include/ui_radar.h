// SquachWatch-CYD — RADAR screen: live scan, Flock camera log, virtual map.
//
// Replaces the old MODE button on the main bar. SCAN looks for Flock cameras
// and police radios the way a radar detector does: counts, a sweeping scope
// with a blip per target, and the strongest target's band. LOGS keeps every
// Flock camera the board has picked up (Radar, radar.h); tap a row to see it
// on the MAP, a virtual picture built from the signal strength (range) and a
// bearing hashed from the camera's MAC.
#pragma once
#include <TFT_eSPI.h>
#include <stdint.h>
#include "state.h"

class DetectionEngine;

enum class RadarTab : uint8_t { SCAN = 0, LOGS = 1, MAP = 2 };
enum class RadarTap : uint8_t { NONE, HANDLED, BACK };

void uiRadarInit(TFT_eSPI& t);
// `advance` is false on the second of the 3.5"'s two band passes.
void uiRadarTick(TFT_eSPI& t, uint32_t now, const DetectionEngine& eng, bool advance = true);

// BACK is the top-left arrow; the bottom bar switches tabs; in LOGS a row
// opens its camera on the map and CLEAR arms then wipes the log; on the map
// a tap on a pin selects it.
RadarTap uiRadarHitTest(int x, int y, int screenW, int screenH);
bool     uiRadarBackRect(int16_t& x, int16_t& y, int16_t& w, int16_t& h);
// Cursor stops for the boards with buttons: the arrow, the three tabs, the
// visible log rows, then the map pins.
uint8_t  uiRadarStopRects(TFT_eSPI& t, int16_t* rx, int16_t* ry, int16_t* rw, int16_t* rh, uint8_t cap);

// The log row under a point on LOGS, or -1. Read-only: the stick-cursor
// list sweep and the hit test both use it.
int8_t   uiRadarRowAt(int x, int y, int screenW, int screenH);

// For the emulator and tests.
void     uiRadarSetTab(uint8_t tab);
uint8_t  uiRadarTab();
void     uiRadarSelect(uint8_t idx);     // no-op past the log
void     uiRadarScroll(int delta);       // LOGS: +1 row down; big steps clamp
