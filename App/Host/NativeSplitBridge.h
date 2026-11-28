#pragma once

#include "include/cef_browser.h"

// Private version-1 wire contract with Flare's patched CEF. These values are stable.
// Directions are physical screen positions relative to the target page.
enum class FlareNativeSplitDirection : int { kRight = 0, kLeft = 1, kTop = 2, kBottom = 3 };
enum class FlareNativeSplitResult : int {
  kOk = 0,
  kWrongThread = 1,
  kUnsupported = 2,
  kInvalidArgument = 3,
  kUnavailable = 4,
  kProfileMismatch = 5,
  kWindowMismatch = 6,
  kAlreadySplit = 7,
  kPropertyMismatch = 8,
  kBusy = 9,
  // The engine changed state but could not confirm the resulting split. Refresh
  // native state before retrying; this result does not promise a rollback.
  kPostconditionFailed = 10,
};

// UI thread only. Availability means the loaded engine supports the ABI in Flare
// tabbed mode. It does not mean a particular pair of pages can be joined.
bool FlareNativeSplitAvailable();
FlareNativeSplitResult FlareNativeJoinSplit(CefRefPtr<CefBrowser> target,
                                         CefRefPtr<CefBrowser> source,
                                         FlareNativeSplitDirection direction);
const char* FlareNativeSplitResultMessage(FlareNativeSplitResult result);
