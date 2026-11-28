#import <Cocoa/Cocoa.h>
#include "EngineABI.h"
#include <dlfcn.h>
#include <map>
#include <limits>
#include "NestedSplitBridge.h"
#include "include/cef_task.h"

static_assert(sizeof(FlareSplitNodeV2) == 80);
namespace {
struct Functions {
  FlareSplitLayoutVersionFn version = nullptr;
  FlareSplitApplyLayoutV2Fn apply = nullptr;
  FlareSplitInspectLayoutV2Fn inspect = nullptr;
  FlareSplitClearLayoutV2Fn clear = nullptr;
  FlareSplitObserveResizeV2Fn observe = nullptr;
};
const Functions& API() {
  static const Functions api = [] {
    Functions found;
    NSString* path = [NSBundle.mainBundle.privateFrameworksPath stringByAppendingPathComponent:@"Chromium Embedded Framework.framework/Chromium Embedded Framework"];
    void* framework = dlopen(path.fileSystemRepresentation, RTLD_LAZY | RTLD_NOLOAD);
    if (!framework) return found;
    // engine ABI name, kept (dlsym targets exported by Chromium/cef-patches).
    found.version = reinterpret_cast<FlareSplitLayoutVersionFn>(dlsym(framework, FLARE_ENGINE_SYMBOL("split_layout_version")));
    found.apply = reinterpret_cast<FlareSplitApplyLayoutV2Fn>(dlsym(framework, FLARE_ENGINE_SYMBOL("split_apply_layout_v2")));
    found.inspect = reinterpret_cast<FlareSplitInspectLayoutV2Fn>(dlsym(framework, FLARE_ENGINE_SYMBOL("split_inspect_layout_v2")));
    found.clear = reinterpret_cast<FlareSplitClearLayoutV2Fn>(dlsym(framework, FLARE_ENGINE_SYMBOL("split_clear_layout_v2")));
    found.observe = reinterpret_cast<FlareSplitObserveResizeV2Fn>(dlsym(framework, FLARE_ENGINE_SYMBOL("split_observe_resize_v2")));
    dlclose(framework);
    if (!found.version || !found.apply || !found.inspect || !found.clear) return Functions();
    return found;
  }();
  return api;
}
int32_t Ready(CefRefPtr<CefBrowser> browser) {
  if (!CefCurrentlyOn(TID_UI)) return 1;
  if (!FlareNestedSplitAvailable()) return 2;
  if (!browser || !browser->IsValid()) return 4;
  return 0;
}
}
bool FlareNestedSplitAvailable() {
  return CefCurrentlyOn(TID_UI) && API().version && API().version() == 2;
}
int32_t FlareNestedSplitInspect(CefRefPtr<CefBrowser> browser, FlareNestedSnapshot& result) {
  if (auto status = Ready(browser)) return status;
  FlareNestedSnapshot candidate;
  auto status = API().inspect(browser->GetIdentifier(), candidate.nodes.data(), candidate.nodes.size(),
                              &candidate.count, &candidate.active, &candidate.generation);
  if (status) return status;
  if (candidate.count > candidate.nodes.size()) return 10;
  result = candidate;
  return 0;
}
int32_t FlareNestedSplitApply(CefRefPtr<CefBrowser> browser, uint64_t expected,
                            const std::vector<FlareSplitNodeV2>& nodes, uint64_t& generation) {
  if (auto status = Ready(browser)) return status;
  if (nodes.empty() || nodes.size() > 7) return 12;
  uint64_t candidate = 0;
  auto status = API().apply(browser->GetIdentifier(), expected, nodes.data(), nodes.size(), &candidate);
  if (!status) generation = candidate;
  return status;
}
int32_t FlareNestedSplitClear(CefRefPtr<CefBrowser> browser, uint64_t expected, uint64_t& generation) {
  if (auto status = Ready(browser)) return status;
  uint64_t candidate = 0;
  auto status = API().clear(browser->GetIdentifier(), expected, &candidate);
  if (!status) generation = candidate;
  return status;
}

namespace {
// UI-thread confined. Empty callbacks retain failed cleanup ownership without
// retaining the shell or accepting late notifications. Capacity is fail-closed.
std::map<uint64_t, std::function<void()>> resizeObservers;
uint64_t nextResizeOwner = 1;
void ResizeCommitted(uint64_t owner) {
  if (!CefCurrentlyOn(TID_UI)) return;
  auto found = resizeObservers.find(owner);
  if (found == resizeObservers.end() || !found->second) return;
  auto callback = found->second;
  callback();
}
}
int32_t FlareNestedSplitObserve(CefRefPtr<CefBrowser> browser, std::function<void()> callback, uint64_t& owner) {
  if (auto status = Ready(browser)) return status;
  if (!API().observe) return 2;
  if (resizeObservers.size() >= 128 || nextResizeOwner == std::numeric_limits<uint64_t>::max()) return 10;
  uint64_t token = nextResizeOwner++;
  resizeObservers.emplace(token, std::move(callback));
  auto status = API().observe(browser->GetIdentifier(), token, ResizeCommitted);
  if (status) resizeObservers.erase(token);
  else owner = token;
  return status;
}
int32_t FlareNestedSplitUnobserve(CefRefPtr<CefBrowser> browser, uint64_t owner) {
  if (!CefCurrentlyOn(TID_UI)) return 1;
  auto found = resizeObservers.find(owner);
  if (found == resizeObservers.end()) return 0;
  found->second = {};
  if (auto status = Ready(browser)) return status;
  auto status = API().observe ? API().observe(browser->GetIdentifier(), owner, nullptr) : 2;
  if (!status) resizeObservers.erase(owner);
  return status;
}
