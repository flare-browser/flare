// The slim top strip (TopStripView.swift) and the sidebar toggle keys (TopStripLayout.swift).
#pragma once
#include <stdint.h>
#include <stdbool.h>
#include "SidebarBridge.h"
#ifdef __cplusplus
extern "C" {
#endif
// Main thread only. `context` is the sidebar's action box; actions arrive through `action` like the sidebar's, plus
// {"operation":"stripAddress","id":<browser>,"name":<seed>}. The returned NSView carries one retained reference.
void* FlareTopStripCreate(void* context, FlareSidebarAction action);
// The sidebar's snapshot JSON, optionally with "splitPanes" (the engine's split tree for the selected page).
bool FlareTopStripUpdate(void* view, const uint8_t* snapshot, intptr_t count);
// The sidebar's drawn width (0 hidden), macOS full screen, and whether the Create a Space panel covers the page.
bool FlareTopStripSetWindow(void* view, double sidebar, bool fullScreen, bool covered);
// While the sidebar is hidden, how much of the window the strip's chrome keeps from the page: the top band and the inset on
// the other three sides, in points. False while the sidebar shows. Call after FlareTopStripSetWindow.
bool FlareTopStripPageInsets(void* view, double* top, double* side);
// The Developer Mode bar's height while it shows over the top of the page, else 0.
double FlareTopStripDeveloperBar(void* view);
// Where the standard window buttons belong (single source: TopStripLayout.swift): `center` from the window's top, `originX` of
// the first button (<0: keep the sidebar's placement), `pitch` between buttons. False in full screen. Call after FlareTopStripSetWindow.
bool FlareTopStripTrafficLights(void* view, bool fullScreen, double* center, double* originX, double* pitch);
// Runtime checks: the strip as JSON. Free with free().
char* FlareTopStripDescribe(void* view);
// Whether a key-down toggles the sidebar: `key` is charactersIgnoringModifiers, the binding is Toggle Sidebar's current key
// equivalent, `alternateClaimed` says another menu item uses ⌃S.
bool FlareSidebarShortcutToggles(const char* key, unsigned long modifiers, bool isRepeat, const char* bindingKey,
                               unsigned long bindingModifiers, bool alternateClaimed);
#ifdef __cplusplus
}
#endif
