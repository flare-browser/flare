// The active Space's theme as plain numbers, for AppKit panels that do not host SwiftUI (Quick Window).
#pragma once
#include <stdbool.h>
#ifdef __cplusplus
extern "C" {
#endif
// Layout of the buffer FlarePanelThemeSurfaceCurrent fills (all doubles, 16 of them):
//   [0] dark (1 when the panel draws in the dark appearance, 0 for light)   [1] colour count, 0 to 3 (0: no theme)
//   [2] tint opacity 0...1                                                  [3] scrim opacity 0...1 (black when dark, white when light)
//   [4...12] up to three sRGB colours as r, g, b, top of the window first   [13...15] reserved
enum { FlarePanelThemeSurfaceLength = 16 };
// Main thread only. Reads the theme fresh. Returns false (buffer untouched) off the main thread or with a short buffer.
bool FlarePanelThemeSurfaceCurrent(double* out, int length);
#ifdef __cplusplus
}
#endif
