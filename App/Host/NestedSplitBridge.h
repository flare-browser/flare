#pragma once
#include <array>
#include <vector>
#include <functional>
#include "FlareNestedSplitABI.h"
#include "include/cef_browser.h"

struct FlareNestedSnapshot {
  std::array<FlareSplitNodeV2, 7> nodes{};
  uint32_t count = 0;
  int32_t active = 0;
  uint64_t generation = 0;
};
bool FlareNestedSplitAvailable();
int32_t FlareNestedSplitInspect(CefRefPtr<CefBrowser> browser, FlareNestedSnapshot& result);
int32_t FlareNestedSplitApply(CefRefPtr<CefBrowser> browser, uint64_t expected,
                            const std::vector<FlareSplitNodeV2>& nodes, uint64_t& generation);
int32_t FlareNestedSplitClear(CefRefPtr<CefBrowser> browser, uint64_t expected, uint64_t& generation);

int32_t FlareNestedSplitObserve(CefRefPtr<CefBrowser> browser, std::function<void()> callback, uint64_t& owner);
int32_t FlareNestedSplitUnobserve(CefRefPtr<CefBrowser> browser, uint64_t owner);
