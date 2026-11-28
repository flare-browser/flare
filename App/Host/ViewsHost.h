#pragma once
#include <string>
#include "include/cef_client.h"
#include "include/cef_request_context.h"

// Flare's own window for Chrome-style pages, used with --flare-tabbed-views: a CEF Views window holding a
// sidebar-width panel and one Chrome-style CefBrowserView without Chrome's toolbar. Flare's SwiftUI sidebar is
// placed over the panel. Keeping new tabs in this window needs Flare's CEF patch (cef-patches/0001); on stock CEF
// the page shows here but Chrome opens further tabs in its own windows. Called on CEF's UI thread only.
bool FlareViewsHostRequested();
// False when CEF refused the window; the caller reports the failure.
// `tag` is carried by the window made (0 for none); FlareViewsHostWindowTag reads it back, so the window a request made is
// identified by what it carries, not by the order windows appear in.
bool FlareViewsHostCreateWindow(CefRefPtr<CefClient> client, const std::string& url,
                              CefRefPtr<CefRequestContext> context, uint64_t tag = 0);
#ifdef __OBJC__
@class NSWindow;
// True for a window created by FlareViewsHostCreateWindow that is still open.
bool FlareViewsHostOwnsWindow(NSWindow* window);
uint64_t FlareViewsHostWindowTag(NSWindow* window);
// Reserves `width` points on the window's leading edge for Flare's sidebar (0 gives the page the whole width).
void FlareViewsHostSetSidebarWidth(NSWindow* window, int width);
// Shows or hides Flare's page bar above the page; hidden, the page takes the whole card.
void FlareViewsHostSetPageBar(NSWindow* window, bool shown);
// Full screen with the sidebar hidden: the page fills the window, with no bar, inset or border.
void FlareViewsHostSetImmersive(NSWindow* window, bool immersive);
// While the sidebar is hidden: the band the strip keeps above the page and the inset on its left, right and bottom (0, 0: the
// page fills the window). Ignored while the sidebar shows.
void FlareViewsHostSetHiddenSidebarChrome(NSWindow* window, int top, int side);
// The Developer Mode bar's height while it shows across the top of the page (0 hidden): the page starts below it.
void FlareViewsHostSetDeveloperBar(NSWindow* window, int height);
// The page's size in points, for runtime checks. False when the window is not a Views window.
bool FlareViewsHostPageSize(NSWindow* window, double* width, double* height);
#endif
