// SquachWatch-CYD — FIELD STATS: the counters behind the stats screen.
//
// What this guards: a catch counts on the right day and hour, the daily
// streak grows and breaks at the right places, the 30-day ring drops only
// what is more than 30 days old, the numbers survive a restart, and a board
// with no clock still counts the session without inventing a date.
#include "test_util.h"
#include "field_stats.h"
#include <Preferences.h>
#include <filesystem>
#include <stdlib.h>
#include <string.h>

namespace Clock {
bool     g_set  = true;
uint32_t g_day  = 20000;
uint8_t  g_hour = 12;
bool     isSet()      { return g_set; }
uint32_t localDay()   { return g_set ? g_day : 0; }
uint8_t  hour()       { return g_hour; }
}

static void advanceDay(uint32_t days, uint8_t hour = 12) {
    Clock::g_day += days;
    Clock::g_hour = hour;
}

int main() {
    const char* dir = "field_stats_test_nvs";
    std::filesystem::remove_all(dir);
    std::filesystem::create_directory(dir);
    setenv("SQUACHSIM_NVS", dir, 1);

    FieldStats::begin();

    suite("A fresh board");
    ck("nothing today", FieldStats::today() == 0);
    ck("no streak", FieldStats::streak() == 0 && FieldStats::bestStreak() == 0);
    ck("no best day", FieldStats::bestDayCount() == 0 && FieldStats::bestDay() == 0);
    ck("no peak hour", FieldStats::peakHourCount() == 0);

    suite("Three catches in one hour");
    Clock::g_hour = 9;
    FieldStats::note(DetectionType::FLOCK);
    FieldStats::note(DetectionType::FLOCK);
    FieldStats::note(DetectionType::AIRTAG);
    FieldStats::tick(1000);
    {
        uint32_t topN = 0;
        const DetectionType top = FieldStats::topToday(topN);
        ck("today has three", FieldStats::today() == 3);
        ck("all in the 9 o'clock bin", FieldStats::hourCount(9) == 3 && FieldStats::hourCount(10) == 0);
        ck("session counts them too", FieldStats::session() == 3);
        ck("FLOCK is the top type", top == DetectionType::FLOCK && topN == 2);
        ck("peak hour is 9", FieldStats::peakHour() == 9 && FieldStats::peakHourCount() == 3);
        ck("the streak starts at one", FieldStats::streak() == 1 && FieldStats::bestStreak() == 1);
        ck("the best day is today's three", FieldStats::bestDayCount() == 3 && FieldStats::bestDay() == Clock::g_day);
        ck("the week so far is three", FieldStats::weekTotal() == 3);
    }

    suite("It survives a restart");
    FieldStats::tick(7000);          // past the 4 s save delay
    FieldStats::begin();             // as a reboot does
    ck("today is still three", FieldStats::today() == 3);
    ck("the 9 o'clock bin came back", FieldStats::hourCount(9) == 3);
    ck("the streak came back", FieldStats::streak() == 1 && FieldStats::bestStreak() == 1);
    ck("the best day came back", FieldStats::bestDayCount() == 3 && FieldStats::bestDay() == 20000);
    ck("a new boot has a fresh session", FieldStats::session() == 0);

    suite("The next day keeps the streak going");
    advanceDay(1, 10);
    FieldStats::note(DetectionType::CAMERA);
    FieldStats::tick(8000);
    ck("today has one", FieldStats::today() == 1 && FieldStats::dayCount(0) == 1);
    ck("yesterday still has three", FieldStats::dayCount(1) == 3);
    ck("the streak is two", FieldStats::streak() == 2 && FieldStats::bestStreak() == 2);
    ck("the week is four", FieldStats::weekTotal() == 4);
    ck("but not the best day", FieldStats::bestDayCount() == 3);
    {
        uint32_t n = 0;
        ck("the top type is today's", FieldStats::topToday(n) == DetectionType::CAMERA && n == 1);
    }

    suite("A missed day breaks the streak");
    // One more catch today so the day before the gap is not the last day.
    FieldStats::note(DetectionType::DRONE);
    FieldStats::tick(9000);
    advanceDay(2, 14);
    FieldStats::note(DetectionType::FLOCK);
    FieldStats::tick(10000);
    ck("today has one", FieldStats::today() == 1);
    ck("the skipped day has none", FieldStats::dayCount(1) == 0);
    ck("two days back has the two", FieldStats::dayCount(2) == 2);
    ck("three days back has the three", FieldStats::dayCount(3) == 3);
    ck("the streak restarts at one", FieldStats::streak() == 1);
    ck("the best streak still stands", FieldStats::bestStreak() == 2);
    ck("the week counts every day", FieldStats::weekTotal() == 6);

    suite("Clock set or not");
    FieldStats::reset();
    Clock::g_set = false;
    FieldStats::note(DetectionType::FLOCK);
    FieldStats::tick(20000);
    ck("a clockless catch still counts the session", FieldStats::session() == 1);
    ck("but invents no day", FieldStats::today() == 0 && FieldStats::streak() == 0);
    Clock::g_set = true;
    Clock::g_hour = 11;
    FieldStats::note(DetectionType::FLOCK);
    FieldStats::tick(21000);
    ck("with the clock back, the next one lands", FieldStats::today() == 1 && FieldStats::hourCount(11) == 1);

    suite("Thirty days of history and no more");
    FieldStats::reset();
    Clock::g_day = 20000;
    FieldStats::tick(30000);
    for (uint8_t d = 0; d < 35; d++) {
        Clock::g_day = 20000 + d;
        FieldStats::noteOn(DetectionType::FLOCK, Clock::g_day, 12);
    }
    FieldStats::tick(40000);
    ck("the newest 30 days are kept", FieldStats::dayCount(0) == 1 && FieldStats::dayCount(29) == 1);
    ck("the day before the ring is gone", FieldStats::dayCount(30) == 0);
    ck("and it counts 30 tracked days", FieldStats::trackedTotal() == 30);
    ck("the streak counts all thirty-five days", FieldStats::streak() == 35 && FieldStats::bestStreak() == 35);

    suite("A long gap leaves old days out of the tracked total");
    FieldStats::reset();
    Clock::g_day = 20000;
    FieldStats::noteOn(DetectionType::FLOCK, 20000, 12);
    FieldStats::tick(41000);
    Clock::g_day = 20045;
    FieldStats::tick(42000);
    ck("nothing in the last 30 days", FieldStats::trackedTotal() == 0 && FieldStats::today() == 0);
    ck("and the streak is over", FieldStats::streak() == 0);

    suite("A flood writes at most once a minute");
    FieldStats::reset();
    Clock::g_day = 20100;
    Clock::g_hour = 10;
    FieldStats::tick(1000);
    FieldStats::note(DetectionType::FLOCK);
    FieldStats::tick(2000);            // first save is due 4 s after the change
    FieldStats::tick(7000);            // ...so it lands here
    FieldStats::note(DetectionType::FLOCK);
    FieldStats::tick(8000);            // second change: next write is a minute after the first
    FieldStats::tick(15000);
    FieldStats::begin();               // reload what is actually on flash
    ck("the second catch is not written yet", FieldStats::today() == 1);

    suite("A clock corrected backwards");
    FieldStats::reset();
    Clock::g_day = 20010;
    FieldStats::noteOn(DetectionType::FLOCK, 20008, 12);
    FieldStats::noteOn(DetectionType::FLOCK, 20009, 12);
    FieldStats::noteOn(DetectionType::FLOCK, 20010, 12);
    FieldStats::noteOn(DetectionType::FLOCK, 20010, 12);
    FieldStats::tick(50000);
    ck("the old today has two", FieldStats::today() == 2 && FieldStats::dayCount(1) == 1 && FieldStats::dayCount(2) == 1);
    Clock::g_day = 20009;
    Clock::g_hour = 13;
    FieldStats::tick(51000);
    ck("back a day lands on its one catch", FieldStats::today() == 1);
    ck("its yesterday is the day before", FieldStats::dayCount(1) == 1 && FieldStats::dayCount(2) == 0);
    FieldStats::note(DetectionType::DRONE);
    FieldStats::tick(52000);
    ck("a new catch adds to the corrected day", FieldStats::today() == 2 && FieldStats::hourCount(13) == 1);
    ck("the old day's hour bins are gone", FieldStats::hourCount(12) == 0);

    suite("Reset clears the records");
    FieldStats::reset();
    FieldStats::begin();
    ck("today gone", FieldStats::today() == 0 && FieldStats::trackedTotal() == 0);
    ck("streak gone", FieldStats::streak() == 0 && FieldStats::bestStreak() == 0);
    ck("best day gone", FieldStats::bestDayCount() == 0 && FieldStats::bestDay() == 0);

    suite("Date labels");
    {
        char b[16];
        FieldStats::formatDay(19723, b, sizeof b);   // 1 Jan 2024
        ck("1 Jan 2024 is JAN 1", strcmp(b, "JAN 1") == 0);
        FieldStats::formatDay(0, b, sizeof b);
        ck("no day is --", strcmp(b, "--") == 0);
    }

    std::filesystem::remove_all(dir);
    return report();
}
