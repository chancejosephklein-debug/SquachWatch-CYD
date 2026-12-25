// SquachWatch-CYD — field stats: what the board has caught, by day and hour.
//
// The counters the board already keeps answer "how many ever". These answer
// the questions that need a calendar: how busy is today, which hour is the
// worst, how far back does the daily streak go, and what was the best day.
// The history is a 30-day ring plus today's 24 hourly bins and today's
// per-type counts, kept in one small NVS blob ("fieldstats").
//
// Days and hours come from Clock, so a board whose clock has never been set
// only gets a session count on the screen. Calls from the radio task only
// leave a pending count; tick() (from loop()) applies it and saves.
#pragma once
#include <stdint.h>
#include <stddef.h>
#include "state.h"

namespace FieldStats {

static const uint8_t DAYS  = 30;
static const uint8_t HOURS = 24;

void begin();
// A fresh catch. Queue only; safe from the Bluetooth host task.
void note(DetectionType t);
// The same, recorded straight into a given day and hour -- for tests and the
// emulator. Days must be given oldest first; a day older than the current one
// adds to its daily total only (hour bins and type counts are kept for today),
// and a day with no slot left in the ring is ignored.
void noteOn(DetectionType t, uint32_t day, uint8_t hour);
// Applies queued catches, rolls the day over, and saves a few seconds after a
// change, then at most once a minute while catches keep arriving. Call every
// pass from loop().
void tick(uint32_t now);

// Today's catches, the 7-day total, and the 14-day total.
uint32_t today();
uint32_t weekTotal();
uint32_t fortnightTotal();
// Catches on the day `daysAgo` back: 0 is today, DAYS-1 is the oldest kept.
uint32_t dayCount(uint8_t daysAgo);
uint32_t hourCount(uint8_t hour);       // today, 0..23
uint32_t trackedTotal();                // every catch kept in the last 30 days

// Days in a row with at least one catch. The streak survives today having no
// catches yet (yesterday was the last day), and reads 0 once a whole day was
// missed. bestStreak() is the longest run ever kept.
uint16_t streak();
uint16_t bestStreak();

// The busiest day ever kept: its count and its local day number (0 = none).
uint32_t bestDayCount();
uint32_t bestDay();

// Today's most-caught type, with its count. UNKNOWN when nothing was caught.
DetectionType topToday(uint32_t& count);
// Today's busiest hour. peakHourCount() is 0 when there is nothing to show.
uint8_t  peakHour();
uint32_t peakHourCount();

// "DEC 25" for a local day number, or "--" for 0.
void formatDay(uint32_t day, char* out, size_t n);

// Catches applied since this boot, clock or no clock.
uint32_t session();
// Clears the history and the records; does not touch the lifetime counters.
void reset();

}  // namespace FieldStats
