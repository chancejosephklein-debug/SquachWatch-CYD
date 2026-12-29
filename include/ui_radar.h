// SquachWatch-CYD — RADAR screen: live scan, Flock camera log, map.
//
// Replaces the old MODE button on the main bar. SCAN looks for Flock cameras
// and police radios the way a radar detector does: counts, a sweeping scope
// with a blip per target, and the strongest target's band. LOGS keeps every
// Flock camera the board has picked up (Radar, radar.h); tap a row to see it
// on the MAP. The map uses real positions when a camera has one (heard with a
// GPS or phone fix) and a current fix, else positions relative to the other
// positioned cameras, else the virtual picture built from signal strength and
// a bearing hashed from the camera's MAC. FIND starts HUNT on the selected
// camera.
#pragma once
#include <TFT_eSPI.h>
#include <stdint.h>
#include "state.h"

class DetectionEngine;

enum class RadarTab : uint8_t { SCAN = 0, LOGS = 1, MAP = 2 };
enum class RadarTap : uint8_t { NONE, HANDLED, BACK, FIND };

void uiRadarInit(TFT_eSPI& t);
// `advance` is false on the second of the 3.5"'s two band passes.
void uiRadarTick(TFT_eSPI& t, uint32_t now, const DetectionEngine& eng, bool advance = true);

// BACK is the top-left arrow; the bottom bar switches tabs; in LOGS a row
// opens its camera on the map and CLEAR arms then wipes the log; on the map
// a tap on a pin selects it and FIND asks for HUNT on the selected camera.
RadarTap uiRadarHitTest(int x, int y, int screenW, int screenH);
bool     uiRadarBackRect(int16_t& x, int16_t& y, int16_t& w, int16_t& h);
// The FIND button on MAP, when it was drawn (a camera is selected).
bool     uiRadarFindRect(int16_t& x, int16_t& y, int16_t& w, int16_t& h);
// Cursor stops for the boards with buttons: the arrow, the three tabs, the
// visible log rows, then the map pins and FIND.
uint8_t  uiRadarStopRects(TFT_eSPI& t, int16_t* rx, int16_t* ry, int16_t* rw, int16_t* rh, uint8_t cap);

// The log row under a point on LOGS, or -1. Read-only: the stick-cursor
// list sweep and the hit test both use it.
int8_t   uiRadarRowAt(int x, int y, int screenW, int screenH);
// The camera selected on the map (0 = newest pickup when none is), -1 for
// an empty log. FIND acts on this one.
int8_t   uiRadarSelected();

// Tab, selection and scrolling. The tab and the selected camera are
// remembered by Radar (lastTab / lastSel), so RADAR reopens where it was.
void     uiRadarSetTab(uint8_t tab);
uint8_t  uiRadarTab();
void     uiRadarSelect(uint8_t idx);     // no-op past the log
void     uiRadarScroll(int delta);       // LOGS: +1 row down; big steps clamp

// What the simulated / scripted runs use: true when the scan's smoothed
// reading for a target is steady (used by the tests through the sim).
// Internal to the screen otherwise.
