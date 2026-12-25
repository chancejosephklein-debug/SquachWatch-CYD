// SquachWatch-CYD — the saved half of an easter-egg hunt.
//
// What this guards: the unlocks have always been saved, but the PROGRESS
// towards one used to live in memory alone. The starfield eye wants two big
// eyes caught in a row, and big eyes are minutes apart -- so a restart in
// between silently threw the first one away and nothing on the board said
// so. This checks the counter goes to the settings store, comes back after a
// restart, is written only when it changes, and does not come back stale
// once the hunt is finished.
#include "test_util.h"
#include "settings.h"
#include "theme.h"
#include "clock.h"
#include <Preferences.h>
#include <cstdlib>

// The two things settings.cpp reaches for that are not under test.
namespace Theme { void applyPalette(uint8_t) {} }
namespace Clock {
uint8_t     zoneCount()        { return 1; }
uint8_t     zoneStep(uint8_t, int) { return 0; }
const char* zoneName(uint8_t)  { return "UTC"; }
void        applyZone(uint8_t) {}
}

int main() {
    // A real file behind the store, so "a restart" means what it says.
    setenv("SQUACHSIM_NVS", "out", 1);
    remove("out/settings.nvs");

    suite("A fresh device");
    Settings::load();
    ck("no hunt is under way", Settings::huntProgress(Settings::Hunt::EYE_STREAK) == 0);

    suite("One eye caught");
    Settings::setHuntProgress(Settings::Hunt::EYE_STREAK, 1);
    ck("the board knows", Settings::huntProgress(Settings::Hunt::EYE_STREAK) == 1);

    suite("And then it restarts");
    Settings::load();                       // as a reboot does
    ck("the first eye still counts", Settings::huntProgress(Settings::Hunt::EYE_STREAK) == 1);

    suite("The second eye finishes it");
    Settings::setHuntProgress(Settings::Hunt::EYE_STREAK, 0);
    Settings::load();
    ck("nothing stale is kept", Settings::huntProgress(Settings::Hunt::EYE_STREAK) == 0);

    suite("Writing the same value again");
    Settings::setHuntProgress(Settings::Hunt::EYE_STREAK, 2);
    Settings::setHuntProgress(Settings::Hunt::EYE_STREAK, 2);
    ck("the value stands", Settings::huntProgress(Settings::Hunt::EYE_STREAK) == 2);

    suite("A counter that does not exist");
    Settings::setHuntProgress(Settings::Hunt::COUNT, 7);
    ck("is ignored, not written over a real one",
       Settings::huntProgress(Settings::Hunt::EYE_STREAK) == 2 &&
       Settings::huntProgress(Settings::Hunt::COUNT) == 0);

    suite("Quiet hours");
    {
        ck("off from new", Settings::quietHours() == 0 && !Settings::quietHoursCovers(23));
        Settings::cycleQuietHours();                 // 21-05
        ck("21-05 holds at 21 and 4",
           Settings::quietHoursCovers(21) && Settings::quietHoursCovers(23) &&
           Settings::quietHoursCovers(0) && Settings::quietHoursCovers(4));
        ck("21-05 lets 5 and 20 through",
           !Settings::quietHoursCovers(5) && !Settings::quietHoursCovers(20));
        Settings::cycleQuietHours();                 // 22-06
        ck("22-06 holds at 22, lets 6 through", Settings::quietHoursCovers(22) && !Settings::quietHoursCovers(6));
        Settings::cycleQuietHours();                 // 23-07
        Settings::cycleQuietHours();                 // 00-08
        ck("00-08 holds 0 to 7, lets 8 and 23 through",
           Settings::quietHoursCovers(0) && Settings::quietHoursCovers(7) &&
           !Settings::quietHoursCovers(8) && !Settings::quietHoursCovers(23));
        Settings::load();
        ck("the window survives a restart", Settings::quietHours() == 4 && Settings::quietHoursCovers(3));
        Settings::cycleQuietHours();                 // wraps to off
        ck("the cycle wraps back to off", Settings::quietHours() == 0 && !Settings::quietHoursCovers(3));
    }

    return report();
}
