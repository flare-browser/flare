#import <Cocoa/Cocoa.h>
#include "EngineABI.h"
#include <dlfcn.h>

#include "NativeSplitBridge.h"
#include "include/cef_task.h"

namespace {
struct SplitFunctions {
  int (*version)() = nullptr;
  int (*join)(int, int, int) = nullptr;
};

const SplitFunctions& Functions() {
  static const SplitFunctions functions = [] {
    SplitFunctions found;
    NSString* path = [NSBundle.mainBundle.privateFrameworksPath
      stringByAppendingPathComponent:@"Chromium Embedded Framework.framework/Chromium Embedded Framework"];
    void* framework = dlopen(path.fileSystemRepresentation, RTLD_LAZY | RTLD_NOLOAD);
    if (!framework) return found;
    // engine ABI name, kept (dlsym targets exported by Chromium/cef-patches).
    found.version = reinterpret_cast<int (*)()>(dlsym(framework, FLARE_ENGINE_SYMBOL("split_api_version")));
    found.join = reinterpret_cast<int (*)(int, int, int)>(dlsym(framework, FLARE_ENGINE_SYMBOL("split_join_v1")));
    if (!found.version || !found.join) found = SplitFunctions();
    // CEF's app loader owns the framework for the process lifetime. Release only
    // the extra reference acquired here, as symbol resolution does not own it.
    dlclose(framework);
    return found;
  }();
  return functions;
}
}  // namespace

bool FlareNativeSplitAvailable() {
  if (!CefCurrentlyOn(TID_UI)) return false;
  const auto& functions = Functions();
  return functions.version && functions.version() == 1;
}

FlareNativeSplitResult FlareNativeJoinSplit(CefRefPtr<CefBrowser> target,
                                         CefRefPtr<CefBrowser> source,
                                         FlareNativeSplitDirection direction) {
  if (!CefCurrentlyOn(TID_UI)) return FlareNativeSplitResult::kWrongThread;
  if (!FlareNativeSplitAvailable()) return FlareNativeSplitResult::kUnsupported;
  const int raw_direction = static_cast<int>(direction);
  if (raw_direction < 0 || raw_direction > 3) return FlareNativeSplitResult::kInvalidArgument;
  if (!target || !source || !target->IsValid() || !source->IsValid())
    return FlareNativeSplitResult::kUnavailable;
  const int status = Functions().join(target->GetIdentifier(), source->GetIdentifier(), raw_direction);
  switch (status) {
    case 0: return FlareNativeSplitResult::kOk;
    case 1: return FlareNativeSplitResult::kWrongThread;
    case 2: return FlareNativeSplitResult::kUnsupported;
    case 3: return FlareNativeSplitResult::kInvalidArgument;
    case 4: return FlareNativeSplitResult::kUnavailable;
    case 5: return FlareNativeSplitResult::kProfileMismatch;
    case 6: return FlareNativeSplitResult::kWindowMismatch;
    case 7: return FlareNativeSplitResult::kAlreadySplit;
    case 8: return FlareNativeSplitResult::kPropertyMismatch;
    case 9: return FlareNativeSplitResult::kBusy;
    case 10: return FlareNativeSplitResult::kPostconditionFailed;
    default: return FlareNativeSplitResult::kPostconditionFailed;
  }
}

const char* FlareNativeSplitResultMessage(FlareNativeSplitResult result) {
  switch (result) {
    case FlareNativeSplitResult::kOk: return "";
    case FlareNativeSplitResult::kWrongThread: return "Split View could not run on the browser thread.";
    case FlareNativeSplitResult::kUnsupported: return "This Chromium build does not support joining pages in Split View.";
    case FlareNativeSplitResult::kInvalidArgument: return "Choose two different pages and a split direction.";
    case FlareNativeSplitResult::kUnavailable: return "Both pages must be open and available to split.";
    case FlareNativeSplitResult::kProfileMismatch: return "Pages in different Profiles cannot share a split.";
    case FlareNativeSplitResult::kWindowMismatch: return "Open both pages in this window before splitting them.";
    case FlareNativeSplitResult::kAlreadySplit: return "Separate the existing split before joining these pages.";
    case FlareNativeSplitResult::kPropertyMismatch: return "These pages have different Chromium pin or tab-group settings.";
    case FlareNativeSplitResult::kBusy: return "Another split change is in progress. Try again after it finishes.";
    case FlareNativeSplitResult::kPostconditionFailed: return "The pages changed during the split. Refresh their state before trying again.";
  }
  return "The engine returned an unknown split result.";
}
