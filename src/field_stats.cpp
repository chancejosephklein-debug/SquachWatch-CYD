// SquachWatch-CYD — field stats. See include/field_stats.h.
#include "field_stats.h"
#include "clock.h"
#include <Arduino.h>
#include <Preferences.h>
#include <string.h>

#if defined(ESP_PLATFORM)
static portMUX_TYPE s_mux = portMUX_INITIALIZER_UNLOCKED;
#define STATS_LOCK()   portENTER_CRITICAL(&s_mux)
#define STATS_UNLOCK() portEXIT_CRITICAL(&s_mux)
#else
#define STATS_LOCK()   do {} while (0)
#define STATS_UNLOCK() do {} while (0)
#endif

namespace FieldStats {
namespace {

static const uint32_t MAGIC = 0x46535431u;   // "FST1"
static const uint8_t  TYPES = (uint8_t)DetectionType::COUNT;
static const uint32_t SAVE_AFTER_MS = 4000;
static const uint32_t SAVE_MIN_INTERVAL_MS = 60000;   // at most one write a minute in a flood
static const uint8_t  NO_AGE = 0xFF;         // ring slot never used

// The persisted shape. Kept under about 210 bytes so even the PC
// emulator's line-based NVS shim (576 characters per line) holds its hex.
// A ring slot stores its AGE -- how many days back from curDay it sits --
// rather than a full date: only the last 30 days matter, so a byte is plenty
// and skipped days simply have no slot.
struct __attribute__((packed)) Blob {
    uint32_t magic;
    uint32_t curDay;
    uint32_t lastDay;        // the most recent day with a catch, for the streak
    uint32_t bestDay;
    uint32_t bestCount;
    uint16_t streak;
    uint16_t bestStreak;
    uint16_t hours[HOURS];
    uint16_t types[TYPES];
    uint16_t counts[DAYS];
    uint8_t  age[DAYS];
    uint8_t  head;
};

Preferences s_prefs;
bool s_open     = false;
bool s_began    = false;
bool s_dirty    = false;
uint32_t s_saveAt = 0;
uint32_t s_lastSaveAt = 0;

uint32_t s_curDay = 0;
uint32_t s_lastDay = 0;
uint32_t s_bestDay = 0;
uint32_t s_bestCount = 0;
uint16_t s_streak = 0;
uint16_t s_bestStreak = 0;
uint16_t s_hours[HOURS];
uint16_t s_types[TYPES];
uint16_t s_counts[DAYS];
uint8_t  s_age[DAYS];
uint8_t  s_head = DAYS - 1;   // the next roll starts at slot 0
uint32_t s_session = 0;
uint32_t s_lastCheckMs = 0;
bool     s_checked = false;

// Handed over by note() and applied by tick(). Small enough to stay in RAM;
// the lock is a no-op on the PC emulator and tests, which are single-threaded.
uint16_t s_pend[TYPES];
uint16_t s_pendTotal = 0;

int slotForAge(uint8_t age) {
    for (uint8_t i = 0; i < DAYS; i++) if (s_age[i] == age) return i;
    return -1;
}

void clearTodayBins() {
    memset(s_hours, 0, sizeof s_hours);
    memset(s_types, 0, sizeof s_types);
}

// Make `day` the current day. Moving forward ages every kept slot by the
// number of days that passed; a slot already inside the ring is reused with
// its total intact, and otherwise the next slot is cleared and becomes the
// head.
void ageBy(uint32_t delta) {
    for (uint8_t i = 0; i < DAYS; i++) {
        if (s_age[i] == NO_AGE) continue;
        const uint32_t a = (uint32_t)s_age[i] + delta;
        s_age[i] = (a > 254u) ? 254u : (uint8_t)a;
    }
}

void setCurrentDay(uint32_t day) {
    if (!day || day == s_curDay) return;
    if (!s_curDay) {
        s_head = (uint8_t)((s_head + 1) % DAYS);
        s_age[s_head]    = 0;
        s_counts[s_head] = 0;
        s_curDay = day;
        clearTodayBins();
        return;
    }
    if (day > s_curDay) {
        // A new forward day never matches an existing age; the ring moves.
        ageBy(day - s_curDay);
        s_head = (uint8_t)((s_head + 1) % DAYS);
        s_age[s_head]    = 0;
        s_counts[s_head] = 0;
        s_curDay = day;
        clearTodayBins();
        return;
    }
    // The clock moved back (a zone change, or a guess corrected): every age
    // shrinks by the shift, and a slot that would now sit in the future no
    // longer means anything. The day we land on was `back` days old; if the
    // ring still has it, reuse it, otherwise start a fresh slot.
    const uint32_t back = s_curDay - day;
    for (uint8_t i = 0; i < DAYS; i++) {
        if (s_age[i] == NO_AGE) continue;
        s_age[i] = (s_age[i] >= back && back <= 254u)
                 ? (uint8_t)(s_age[i] - back) : 254u;
    }
    s_curDay = day;
    const int found = slotForAge(0);
    // A slot with age 0 exists only if some kept day equals the new day
    // (the old today was dropped above, so found is that day or nothing).
    if (found >= 0) {
        s_head = (uint8_t)found;
    } else {
        s_head = (uint8_t)((s_head + 1) % DAYS);
        s_age[s_head]    = 0;
        s_counts[s_head] = 0;
    }
    clearTodayBins();
}

void addSat(uint16_t& v, uint16_t add) {
    const uint32_t sum = (uint32_t)v + add;
    v = (uint16_t)(sum > 0xFFFFu ? 0xFFFFu : sum);
}

void recordBest(uint32_t count, uint32_t day) {
    if (count > s_bestCount) { s_bestCount = count; s_bestDay = day; }
}

// Today's count changed: keep the best day and the running streak in step.
// One owner for both so the live path, the queued path and reset cannot
// disagree about what a day with catches means.
void recordDay() {
    recordBest(s_counts[s_head], s_curDay);
    if (s_lastDay == s_curDay) return;
    if (s_lastDay && s_curDay == s_lastDay + 1) {
        if (s_streak < 0xFFFF) s_streak++;
    } else {
        s_streak = 1;
    }
    s_lastDay = s_curDay;
    if (s_streak > s_bestStreak) s_bestStreak = s_streak;
}

// Add `n` catches of type `type` to the current day. `hour` is stripped to
// 0..23 so a bad caller cannot write outside the bins.
void addToday(DetectionType type, uint8_t hour, uint16_t n, bool trackType) {
    if (!n || !s_curDay) return;
    addSat(s_hours[hour % HOURS], n);
    if (trackType && (uint8_t)type < TYPES) addSat(s_types[(uint8_t)type], n);
    addSat(s_counts[s_head], n);
    recordDay();
    s_dirty = true;
}

void save() {
    if (!s_open) return;
    Blob b;
    memset(&b, 0, sizeof b);
    b.magic       = MAGIC;
    b.curDay      = s_curDay;
    b.lastDay     = s_lastDay;
    b.bestDay     = s_bestDay;
    b.bestCount   = s_bestCount;
    b.streak      = s_streak;
    b.bestStreak  = s_bestStreak;
    memcpy(b.hours, s_hours, sizeof b.hours);
    memcpy(b.types, s_types, sizeof b.types);
    memcpy(b.counts, s_counts, sizeof b.counts);
    memcpy(b.age, s_age, sizeof b.age);
    b.head = s_head;
    s_prefs.putBytes("data", &b, sizeof b);
}

}  // namespace

void begin() {
    s_open = s_prefs.begin("fieldstats", false);
    memset(s_hours, 0, sizeof s_hours);
    memset(s_types, 0, sizeof s_types);
    memset(s_counts, 0, sizeof s_counts);
    memset(s_age, NO_AGE, sizeof s_age);
    memset(s_pend, 0, sizeof s_pend);
    s_pendTotal = 0;
    s_curDay = s_lastDay = s_bestDay = s_bestCount = 0;
    s_streak = s_bestStreak = 0;
    s_head = DAYS - 1;
    s_session = 0;
    s_lastCheckMs = 0;
    s_checked = false;
    s_dirty = false;
    s_saveAt = 0;
    s_lastSaveAt = 0;

    if (s_open) {
        const size_t len = s_prefs.getBytesLength("data");
        if (len == sizeof(Blob)) {
            Blob b;
            if (s_prefs.getBytes("data", &b, sizeof b) == sizeof b &&
                b.magic == MAGIC && b.head < DAYS) {
                s_curDay     = b.curDay;
                s_lastDay    = b.lastDay;
                s_bestDay    = b.bestDay;
                s_bestCount  = b.bestCount;
                s_streak     = b.streak;
                s_bestStreak = b.bestStreak;
                memcpy(s_hours, b.hours, sizeof s_hours);
                memcpy(s_types, b.types, sizeof s_types);
                memcpy(s_counts, b.counts, sizeof s_counts);
                memcpy(s_age, b.age, sizeof s_age);
                s_head = b.head;
            }
        }
    }
    s_began = true;
}

void note(DetectionType t) {
    const uint8_t i = (uint8_t)t;
    if (i >= TYPES) return;
    STATS_LOCK();
    if (s_pendTotal < 0xFFFF) s_pendTotal++;
    if (s_pend[i] < 0xFFFF) s_pend[i]++;
    STATS_UNLOCK();
}

void noteOn(DetectionType t, uint32_t day, uint8_t hour) {
    if (!day || !s_began) return;
    const uint8_t i = (uint8_t)t;
    if (i >= TYPES) return;
    if (day > s_curDay) {
        setCurrentDay(day);
    } else if (day < s_curDay) {
        // Older than the current day: only recorded if the ring still has it.
        // (Seeding is oldest first, so this is the normal path for history.)
        if (s_curDay - day > 254u) return;
        const int slot = slotForAge((uint8_t)(s_curDay - day));
        if (slot < 0) return;
        addSat(s_counts[slot], 1);
        recordBest(s_counts[slot], day);
        s_dirty = true;
        return;
    }
    addToday(t, hour, 1, true);
}

void tick(uint32_t now) {
    if (!s_began) return;

    uint16_t pend = 0;
    uint16_t byType[TYPES];
    STATS_LOCK();
    pend = s_pendTotal;
    s_pendTotal = 0;
    memcpy(byType, s_pend, sizeof byType);
    memset(s_pend, 0, sizeof s_pend);
    STATS_UNLOCK();
    s_session += pend;

    // Reading the clock costs a localtime_r call; once a second is plenty for
    // a midnight roll, and a catch still checks it right away.
    const bool checkClock = !s_checked || pend || (now - s_lastCheckMs) >= 1000u;
    if (checkClock) {
        s_checked = true;
        s_lastCheckMs = now;
        if (Clock::isSet()) {
            const uint32_t day = Clock::localDay();
            if (day && day != s_curDay) {
                setCurrentDay(day);
                s_dirty = true;
            }
            // A missed day ends the running streak, even before the next
            // catch arrives -- so the screen does not show a stale number.
            if (s_curDay && s_lastDay && s_lastDay + 1 < s_curDay && s_streak) {
                s_streak = 0;
                s_dirty = true;
            }
        }
    }

    if (pend && s_curDay && Clock::isSet() && s_age[s_head] == 0) {
        const uint8_t hr = Clock::hour();
        addSat(s_hours[hr % HOURS], pend);
        for (uint8_t i = 0; i < TYPES; i++) {
            if (!byType[i]) continue;
            addSat(s_types[i], byType[i]);
        }
        const uint32_t sum = (uint32_t)s_counts[s_head] + pend;
        s_counts[s_head] = (uint16_t)(sum > 0xFFFFu ? 0xFFFFu : sum);
        recordDay();
        s_dirty = true;
    }

    if (s_dirty) {
        if (!s_saveAt) s_saveAt = now + SAVE_AFTER_MS;
        if ((int32_t)(now - s_saveAt) >= 0) {
            // The first save waits a few seconds for the burst to settle;
            // after that a flood writes at most once a minute, the same
            // reason the engine's lifetime counter saves slowly: these blobs
            // go to the same flash page and a write stalls both cores.
            const uint32_t due = s_lastSaveAt ? s_lastSaveAt + SAVE_MIN_INTERVAL_MS : s_saveAt;
            if ((int32_t)(now - due) >= 0) {
                s_saveAt = 0;
                s_dirty = false;
                s_lastSaveAt = now;
                save();
            } else {
                s_saveAt = due;
            }
        }
    }
}

uint32_t today() { return s_curDay ? s_counts[s_head] : 0; }

uint32_t dayCount(uint8_t daysAgo) {
    if (!s_curDay || daysAgo >= DAYS) return 0;
    const int slot = slotForAge(daysAgo);
    return slot >= 0 ? s_counts[slot] : 0;
}

uint32_t weekTotal() {
    uint32_t sum = 0;
    for (uint8_t d = 0; d < 7; d++) sum += dayCount(d);
    return sum;
}

uint32_t fortnightTotal() {
    uint32_t sum = 0;
    for (uint8_t d = 0; d < 14; d++) sum += dayCount(d);
    return sum;
}

uint32_t hourCount(uint8_t hour) { return hour < HOURS ? s_hours[hour] : 0; }

uint32_t trackedTotal() {
    uint32_t sum = 0;
    for (uint8_t i = 0; i < DAYS; i++)
        if (s_age[i] != NO_AGE && s_age[i] < DAYS) sum += s_counts[i];
    return sum;
}

uint16_t streak() {
    if (!s_curDay || !s_lastDay || !s_streak) return 0;
    if (s_lastDay > s_curDay || s_lastDay + 1 < s_curDay) return 0;
    return s_streak;
}

uint16_t bestStreak() { return s_bestStreak; }
uint32_t bestDayCount() { return s_bestCount; }
uint32_t bestDay() { return s_bestDay; }

DetectionType topToday(uint32_t& count) {
    uint8_t best = 0;
    uint16_t bestN = 0;
    for (uint8_t i = 1; i < TYPES; i++) {
        if (s_types[i] > bestN) { bestN = s_types[i]; best = i; }
    }
    count = bestN;
    if (!bestN) return DetectionType::UNKNOWN;
    return (DetectionType)best;
}

uint8_t peakHour() {
    uint8_t at = 0;
    uint16_t best = 0;
    for (uint8_t h = 0; h < HOURS; h++) {
        if (s_hours[h] > best) { best = s_hours[h]; at = h; }
    }
    return at;
}

uint32_t peakHourCount() {
    uint32_t best = 0;
    for (uint8_t h = 0; h < HOURS; h++) if (s_hours[h] > best) best = s_hours[h];
    return best;
}

void formatDay(uint32_t day, char* out, size_t n) {
    if (!out || !n) return;
    if (!day) { snprintf(out, n, "--"); return; }
    // Local day number -> civil date (Howard Hinnant's civil-from-days).
    const int32_t z = (int32_t)day + 719468, era = (z >= 0 ? z : z - 146096) / 146097;
    const uint32_t doe = (uint32_t)(z - era * 146097);
    const uint32_t yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365;
    const uint32_t doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    const uint32_t mp = (5 * doy + 2) / 153;
    const uint32_t d = doy - (153 * mp + 2) / 5 + 1;
    const uint32_t m = mp < 10 ? mp + 3 : mp - 9;
    static const char* const MONTH[12] = { "JAN", "FEB", "MAR", "APR", "MAY", "JUN",
                                           "JUL", "AUG", "SEP", "OCT", "NOV", "DEC" };
    snprintf(out, n, "%s %u", MONTH[(m - 1) % 12], (unsigned)d);
}

uint32_t session() { return s_session; }

void reset() {
    memset(s_hours, 0, sizeof s_hours);
    memset(s_types, 0, sizeof s_types);
    memset(s_counts, 0, sizeof s_counts);
    memset(s_age, NO_AGE, sizeof s_age);
    STATS_LOCK();
    memset(s_pend, 0, sizeof s_pend);
    s_pendTotal = 0;
    STATS_UNLOCK();
    s_curDay = s_lastDay = s_bestDay = s_bestCount = 0;
    s_streak = s_bestStreak = 0;
    s_head = DAYS - 1;
    s_session = 0;
    s_dirty = false;
    s_saveAt = 0;
    s_lastSaveAt = 0;
    save();
}

}  // namespace FieldStats
