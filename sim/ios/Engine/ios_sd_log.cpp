// SquachWatch-iOS -- SdLog backed by the app's Documents log folder.
//
// Same firmware CSV rows and daily file names as the SD card on the device.
// The folder is $SQUACHSIM_SD (set by the app to Documents/SquachWatch-Logs),
// which is visible in the Files app because the Info.plist enables file
// sharing and opening documents in place.
#include "sd_log.h"
#include "sd_row.h"
#include "clock.h"
#include "gnss.h"

#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <string>

void sdBusRestore() {}

namespace {
std::string logDir() {
    const char* env = getenv("SQUACHSIM_SD");
    if (env && *env) return std::string(env);
    return "logs";
}

void ensureDir(const std::string& dir) {
    std::error_code ec;
    std::filesystem::create_directories(dir, ec);
}

std::string join(const std::string& dir, const char* file) {
    if (!file || !*file) return dir;
    std::string f(file);
    while (!f.empty() && (f[0] == '/' || f[0] == '\\')) f.erase(0, 1);
    return (std::filesystem::path(dir) / f).string();
}
}   // namespace

bool SdLog::begin() {
    if (_ready) return true;
    _released = false;
    const std::string dir = logDir();
    ensureDir(dir);
    _ready = true;
    openDaily();
    Serial.printf("[sd] log folder: %s\n", dir.c_str());
    return true;
}

void SdLog::openDaily() {
    if (!_ready) return;
    _day = Clock::trusted() ? Clock::localDay() : 0;
    SdRow::fileName(_filename, sizeof(_filename), _day);
}

void SdLog::logEvent(const Detection& d) {
    if (!_ready) return;
    if (_filename[0] == '\0') openDaily();
    char line[SdRow::ROW_MAX];
    SdRow::line(line, sizeof(line), d,
                Clock::trusted() ? Clock::nowEpoch() : 0, millis(),
                &Gnss::fix(), Gnss::faked(), millis());
    const std::string path = join(logDir(), _filename);
    FILE* f = fopen(path.c_str(), "ab");
    if (!f) return;
    fwrite(line, 1, strlen(line), f);
    fclose(f);
}

void SdLog::release() {
    if (!_ready) return;
    _ready = false;
    _released = true;
    _filename[0] = '\0';
}

bool SdLog::resume() {
    if (!_released) return _ready;
    _released = false;
    return begin();
}

void SdLog::wipe() {
    if (!_ready) return;
    const std::string dir = logDir();
    std::error_code ec;
    for (const auto& ent : std::filesystem::directory_iterator(dir, ec)) {
        if (!ent.is_regular_file(ec)) continue;
        const std::string name = ent.path().filename().string();
        if (name.rfind("squachwatch-", 0) == 0 && name.size() > 4 &&
            name.compare(name.size() - 4, 4, ".log") == 0)
            std::filesystem::remove(ent.path(), ec);
    }
    _filename[0] = '\0';
}

void SdLog::tick() {
    if (!_ready) return;
    const uint32_t now = millis();
    if (now - _lastFlush > 5000) {
        _lastFlush = now;
        const uint32_t day = Clock::trusted() ? Clock::localDay() : 0;
        if (day != _day || _filename[0] == '\0') openDaily();
    }
}

bool SdLog::writeText(const char* name, const char* text) {
    if (!_ready || !name || !*name || !text) return false;
    const std::string path = join(logDir(), name);
    FILE* f = fopen(path.c_str(), "wb");
    if (!f) return false;
    const size_t n = strlen(text);
    const bool ok = fwrite(text, 1, n, f) == n;
    fclose(f);
    return ok;
}
