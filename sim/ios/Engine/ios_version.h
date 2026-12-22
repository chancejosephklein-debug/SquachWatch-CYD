// SquachWatch-iOS -- firmware version string shown by the engine.
// Kept in a force-included header instead of GCC_PREPROCESSOR_DEFINITIONS,
// because Xcode strips the quotes from a string macro and the C++ compiler
// then sees 1.56.0-ios as a number minus an identifier.
#pragma once
#ifndef FIRMWARE_VERSION
#define FIRMWARE_VERSION "1.56.0-ios"
#endif
