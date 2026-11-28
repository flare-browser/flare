#pragma once
#include <string>
#include "include/cef_browser.h"
#include "include/cef_request_context.h"

// Quick Window: small floating windows for a quick lookup, as in the WebKit app. Each holds one page that shares the source
// page's request context (cookies and sign-ins). Closing a window, or leaving it unused past Flare's Archive interval, keeps
// its page in the Archive; Open in Flare hands its address to a new tab. Called only on CEF's browser/UI thread.
struct FlareQuickWindowHooks {
  // What was typed in an empty window, as an address; empty when it resolves to nothing.
  std::string (*resolve)(const std::string& typed);
  void (*openInFlare)(const std::string& url);
  // `lastUsed` is seconds since 1970. The page is kept only if the layout accepts it.
  void (*archive)(const std::string& url, const std::string& title, double lastUsed);
  // The layout's decision: a window last used at `lastUsed` is due for archiving at `now`.
  bool (*due)(double lastUsed, double now);
};
// Opens a window; `url` empty shows an address field. `activate` brings Flare forward (the global shortcut).
void FlareQuickWindowOpen(CefRefPtr<CefRequestContext> context, const std::string& url, const FlareQuickWindowHooks& hooks, bool activate);
size_t FlareQuickWindowCount();
// Closes (and archives) the frontmost window. False when none is open.
bool FlareQuickWindowCloseFront();
// Closes and archives every window; windows already closing are left alone.
void FlareQuickWindowCloseAll();
// Closes the windows unused and due at `now`; returns how many closed.
size_t FlareQuickWindowSweep(double now);
// Runs `done` once every window's page has closed. False when none is open.
bool FlareQuickWindowCloseThen(void (*done)());
#ifdef __OBJC__
@class NSWindow;
bool FlareQuickWindowOwnsWindow(NSWindow* window);
#endif
// "quick window none" or "quick window open <n> <url>…" on stderr, for runtime checks.
void FlareQuickWindowReportStatus();
