#pragma once
#include <string>
#include "include/cef_browser.h"

// Peek: a floating preview of a link over its window. One Peek at a time; a second link replaces the page in it.
// The preview is not a Flare page: it is never saved, and Open as Tab hands its current address to `openAsTab`.
// Called only on CEF's browser/UI thread.
#ifdef __OBJC__
@class NSWindow;
typedef void (*FlarePeekOpenAsTab)(NSWindow* window, const std::string& url);
void FlarePeekOpen(CefRefPtr<CefBrowser> source, NSWindow* window, const std::string& url, FlarePeekOpenAsTab openAsTab);
#endif
bool FlarePeekIsOpen();
void FlarePeekClose();
// Moves the Peek page into a tab, as its button does. False when no Peek page is open.
bool FlarePeekOpenAsTabNow();
// Closes Peek before shutdown. Returns false when nothing was open; otherwise `done` runs once its page has closed.
bool FlarePeekCloseThen(void (*done)());
// "peek none" or "peek open <url>" on stderr, for runtime checks.
void FlarePeekReportStatus();
