#import <Cocoa/Cocoa.h>
#include <map>
#include <memory>
#include "BeforeUnload.h"
#include "NativeShell.h"
#include "include/wrapper/cef_helpers.h"

namespace {
struct Prompt {
  CefRefPtr<CefBrowser> browser;
  CefRefPtr<CefJSDialogCallback> callback;
  __strong NSAlert* alert;
  __weak NSWindow* parent;
};
std::map<int, std::shared_ptr<Prompt>> prompts;

void Resolve(const std::shared_ptr<Prompt>& prompt, bool proceed) {
  const int identifier = prompt->browser->GetIdentifier();
  auto found = prompts.find(identifier);
  if (found == prompts.end() || found->second != prompt) return;
  // Retire this exact prompt before ending its sheet or invoking CEF. Both
  // operations can synchronously reset dialogs or create another request.
  auto callback = prompt->callback;
  prompt->callback = nullptr;
  prompts.erase(found);
  NSWindow* sheet = prompt->alert.window;
  if (sheet.sheetParent) [sheet.sheetParent endSheet:sheet returnCode:NSModalResponseCancel];
  [sheet orderOut:nil];
  FlareNativeBeforeUnloadDecision(prompt->browser, proceed);
  if (callback) callback->Continue(proceed, CefString());
}
}

bool FlareBeforeUnloadShow(CefRefPtr<CefBrowser> browser, bool reload,
                         CefRefPtr<CefJSDialogCallback> callback) {
  CEF_REQUIRE_UI_THREAD();
  const int identifier = browser->GetIdentifier();
  // Preserve the first outstanding continuation. A second request cannot
  // replace it or leave an orphaned sheet behind.
  if (prompts.contains(identifier)) { callback->Continue(false, CefString()); return true; }
  NSWindow* parent = FlareNativeWindowForBrowser(browser);
  if (!parent || !browser->IsValid()) {
    FlareNativeBeforeUnloadDecision(browser, false);
    callback->Continue(false, CefString());
    return true;
  }
  auto prompt = std::make_shared<Prompt>();
  prompt->browser = browser;
  prompt->callback = callback;
  prompt->parent = parent;
  prompt->alert = [[NSAlert alloc] init];
  prompt->alert.alertStyle = NSAlertStyleWarning;
  prompt->alert.messageText = reload ? @"Reload this page?" : @"Leave this page?";
  prompt->alert.informativeText = @"Changes you made may not be saved.";
  [prompt->alert addButtonWithTitle:@"Stay on Page"];
  [prompt->alert addButtonWithTitle:reload ? @"Reload Page" : @"Leave Page"];
  prompt->alert.buttons[0].keyEquivalent = @"\r";
  prompt->alert.buttons[1].keyEquivalent = @"";
  prompts[identifier] = prompt;
  [prompt->alert beginSheetModalForWindow:parent completionHandler:^(NSModalResponse response) {
    Resolve(prompt, response == NSAlertSecondButtonReturn);
  }];
  return true;
}

void FlareBeforeUnloadReset(int identifier) {
  CEF_REQUIRE_UI_THREAD();
  auto found = prompts.find(identifier);
  if (found != prompts.end()) {
    auto prompt = found->second;
    Resolve(prompt, false);
  }
}

void FlareBeforeUnloadShutdown() {
  CEF_REQUIRE_UI_THREAD();
  while (!prompts.empty()) FlareBeforeUnloadReset(prompts.begin()->first);
}

bool FlareBeforeUnloadRespondForTest(int identifier, bool proceed) {
  CEF_REQUIRE_UI_THREAD();
  auto found = prompts.find(identifier);
  if (found == prompts.end()) return false;
  auto prompt = found->second;
  NSWindow* parent = prompt->parent;
  if (!parent || prompt->alert.window.sheetParent != parent) return false;
  [parent endSheet:prompt->alert.window returnCode:proceed ? NSAlertSecondButtonReturn : NSAlertFirstButtonReturn];
  return true;
}
