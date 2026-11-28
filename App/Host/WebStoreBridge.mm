#import <Cocoa/Cocoa.h>
#include "EngineABI.h"
#include <dlfcn.h>
#include <limits>
#include <map>
#include "WebStoreBridge.h"
#include "include/cef_task.h"

namespace {
using Completion = std::function<void(bool, std::string)>;
using Install = int (*)(int, uint64_t, void (*)(uint64_t, int, const char*));
std::map<uint64_t, Completion> pending;
uint64_t generation = 0;
void Completed(uint64_t token, int success, const char* error) {
  if (!CefCurrentlyOn(TID_UI)) return;
  auto found = pending.find(token);
  if (found == pending.end()) return;
  auto callback = std::move(found->second);
  pending.erase(found);
  callback(success != 0, error ? std::string(error) : std::string());
}
Install Function() {
  static Install function = [] {
    NSString* path = [NSBundle.mainBundle.privateFrameworksPath stringByAppendingPathComponent:@"Chromium Embedded Framework.framework/Chromium Embedded Framework"];
    void* framework = dlopen(path.fileSystemRepresentation, RTLD_LAZY | RTLD_NOLOAD);
    if (!framework) return static_cast<Install>(nullptr);
    // engine ABI name, kept (dlsym targets exported by Chromium/cef-patches).
    auto result = reinterpret_cast<Install>(dlsym(framework, FLARE_ENGINE_SYMBOL("webstore_install")));
    dlclose(framework);
    return result;
  }();
  return function;
}
}

uint64_t FlareWebStoreInstall(CefRefPtr<CefBrowser> browser, Completion completion) {
  if (!CefCurrentlyOn(TID_UI) || !browser || !browser->IsValid() || !completion ||
      generation == std::numeric_limits<uint64_t>::max()) return 0;
  auto install = Function();
  if (!install) return 0;
  const auto token = ++generation;
  pending.emplace(token, std::move(completion));
  if (!install(browser->GetIdentifier(), token, Completed)) {
    pending.erase(token);
    return 0;
  }
  return token;
}
void FlareWebStoreCancelCallback(uint64_t request) {
  if (CefCurrentlyOn(TID_UI)) pending.erase(request);
}
