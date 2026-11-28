#pragma once
#include "include/cef_browser.h"
#include "include/cef_jsdialog_handler.h"

// Browser/UI-thread owner of native beforeunload sheets and their continuations.
bool FlareBeforeUnloadShow(CefRefPtr<CefBrowser> browser, bool reload,
                         CefRefPtr<CefJSDialogCallback> callback);
void FlareBeforeUnloadReset(int identifier);
void FlareBeforeUnloadShutdown();
// Invoked only through the opt-in runtime fixture pipe. Uses the real sheet's
// completion path; never exposed to pages or enabled by normal app launches.
bool FlareBeforeUnloadRespondForTest(int identifier, bool proceed);
