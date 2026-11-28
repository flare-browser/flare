#pragma once
#include <cstdint>
#include <functional>
#include <string>
#include "include/cef_browser.h"

// UI thread only. Zero means the engine refused or lacks the optional export.
// Cancel releases the callback; Chromium still owns its permission dialog/install.
uint64_t FlareWebStoreInstall(CefRefPtr<CefBrowser> browser,
                           std::function<void(bool, std::string)> completion);
void FlareWebStoreCancelCallback(uint64_t request);
