// SquachWatch-CYD PC port — MinGW/Windows compatibility for POSIX calls
// used by the firmware sources. Force-included in the PC and emulator builds.
#pragma once

#ifdef _WIN32
#include <time.h>
#include <ctype.h>
#include <string.h>
#include <strings.h>
#include <stdlib.h>
#include <direct.h>

#ifndef M_PI
#define M_PI 3.14159265358979323846
#endif

static inline struct tm* localtime_r(const time_t* t, struct tm* out) {
    return (t && out && localtime_s(out, t) == 0) ? out : nullptr;
}
static inline struct tm* gmtime_r(const time_t* t, struct tm* out) {
    return (t && out && gmtime_s(out, t) == 0) ? out : nullptr;
}

// POSIX strcasestr() is missing from MinGW's CRT. ASCII case-insensitive
// substring search, matching the firmware's use on SSIDs and names.
static inline char* strcasestr(const char* haystack, const char* needle) {
    if (!haystack || !needle) return nullptr;
    const size_t n = strlen(needle);
    if (n == 0) return (char*)haystack;
    for (const char* p = haystack; *p; ++p) {
        size_t i = 0;
        while (i < n && p[i] &&
               tolower((unsigned char)p[i]) == tolower((unsigned char)needle[i])) ++i;
        if (i == n) return (char*)p;
    }
    return nullptr;
}

// MinGW has no POSIX setenv/unsetenv. _putenv_s is the CRT equivalent.
static inline int setenv(const char* name, const char* value, int overwrite) {
    if (!overwrite && getenv(name)) return 0;
    return _putenv_s(name, value ? value : "");
}
static inline int unsetenv(const char* name) { return _putenv_s(name, ""); }

// POSIX mkdir(path, mode) has two arguments; Windows _mkdir takes one.
// Use a C++ overload so headers that declare a member named mkdir (SD.h)
// are not rewritten by a preprocessor macro.
#include <sys/stat.h>
static inline int mkdir(const char* path, int) { return _mkdir(path); }
#endif
