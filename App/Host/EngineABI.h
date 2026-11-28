// Names Flare's patched CEF exports (Chromium/cef-patches): C symbols found with dlsym and command-line switches the engine reads.
// The prefix is a build setting (CMake FLARE_ENGINE_PREFIX, default "flare") so a shell can match the engine it is built against.
#pragma once
#ifndef FLARE_ENGINE_PREFIX
#define FLARE_ENGINE_PREFIX "flare"
#endif
#define FLARE_ENGINE_SYMBOL(name) FLARE_ENGINE_PREFIX "_" name
#define FLARE_ENGINE_SWITCH(name) FLARE_ENGINE_PREFIX "-" name
