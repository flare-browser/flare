#pragma once
#import <AppKit/AppKit.h>
#include "include/cef_browser.h"
#include "include/cef_values.h"

// Page capture and device emulation through DevTools. CEF's UI thread only. Everything decided about a picture or a
// device is answered by the layout owner (FlareLayoutCapturePlan, FlareLayoutDevicePlan); this file runs the protocol calls
// and owns the observers, the selection overlay and the per-page emulation state.
typedef void (^FlareDevToolsFeedback)(NSString* message, bool failed);

// One DevTools protocol call. `done` runs once on the main queue with the result JSON (empty data when there is none), after
// the call's observer and registration have been released, so the browser can close safely from inside it. `params` may be null.
typedef void (^FlareDevToolsDone)(bool success, NSData* result);
void FlareDevToolsCall(CefRefPtr<CefBrowser> browser, const char* method, CefRefPtr<CefDictionaryValue> params, FlareDevToolsDone done);

// Captures the page. `kind` is "visible", "fullPage" or "region" (`region` is x, y, width, height in the page view's
// points, top-left origin). `destinations`: comma separated "clipboard", "media", "card", "file" (`path` is absolute).
// False when the capture cannot start: no page, or one already running for this page.
// `profile` is the page's Flare profile (nil: Default).
bool FlareDevToolsCapture(CefRefPtr<CefBrowser> browser, NSString* kind, NSArray<NSNumber*>* region, NSString* destinations, NSString* path,
                        NSString* profile, void* connection, FlareDevToolsFeedback feedback);
// Shows the selection overlay over the page; a drag captures that region to the clipboard, Media Library and card.
bool FlareDevToolsStartOverlay(CefRefPtr<CefBrowser> browser, NSString* profile, void* connection, FlareDevToolsFeedback feedback);
// Runtime checks: finishes a drag from one point to another (page view points) on the open overlay.
bool FlareDevToolsOverlayDragForTest(double x1, double y1, double x2, double y2);
bool FlareDevToolsOverlayOpen();
void FlareDevToolsCloseOverlay();
// The portrait capture panel for this page.
bool FlareDevToolsShowPortrait(CefRefPtr<CefBrowser> browser, void* connection, FlareDevToolsFeedback feedback);

// Device emulation: a preset name ("phone", "largePhone", "tablet", "laptop") or "off". False when nothing could start.
bool FlareDevToolsEmulate(CefRefPtr<CefBrowser> browser, NSString* name, FlareDevToolsFeedback feedback);
// The preset emulated in this page, or empty when it is not emulated.
std::string FlareDevToolsEmulation(int browser);
// Site Style JavaScript for this page: `entries` are the layout owner's {id, source} scripts (empty removes them all). They are
// registered with the engine (cef-patches 0020: document start in every frame, cross-site included) and, when the engine lacks it,
// through Page.addScriptToEvaluateOnNewDocument; both use the isolated world "flare-boost", so they run at document
// start of every later navigation, outside the page's Content-Security-Policy. Replaces what an earlier
// call registered. `runNow` also runs them in the current documents (a page that was already loading when it was created).
// `done` (optional) runs once on the main queue when the registration that covers `entries` has finished, so a caller can
// start a page's first navigation only after its scripts are registered (they then run at that document's start).
// It also runs when there is nothing to register. It never runs if the browser closes first.
void FlareBoostScriptsSync(CefRefPtr<CefBrowser> browser, NSArray<NSDictionary*>* entries, bool runNow, void (^done)() = nil);
// Applies a changed script list to every page that already has Site Style scripts registered (popups included).
void FlareBoostScriptsRefresh(NSArray<NSDictionary*>* entries, bool runNow = false);
// The Site Style element picker, run in its own isolated world ("flare-pick") of the page's main frame, so the page cannot replace the
// natives it calls or read what it holds. The script reports through a DevTools binding named FLARE_PICK_BINDING, which exists
// only in that world; `message` gets each report's text (on the main queue). `failed` runs once with a reason when the world
// could not be set up. A new start replaces an earlier pick on the same page.
#define FLARE_PICK_BINDING "flarePickBinding"
typedef void (^FlarePickMessage)(NSString* json);
void FlareBoostPickStart(CefRefPtr<CefBrowser> browser, NSString* script, FlarePickMessage message, void (^failed)(NSString* why));
// Stops the pick on this page (the script removes its overlay) and releases its DevTools session. Safe when none runs.
void FlareBoostPickStop(int browser);
// A script in the page's own world at document start (main frame and later navigations), with a Runtime binding named `binding`
// it can call with one string. `message` runs on the main queue with each call's text. One bridge per page; later calls do nothing.
void FlarePageBridgeInstall(CefRefPtr<CefBrowser> browser, NSString* binding, NSString* source, void (^message)(NSString* payload));
// Evaluates a script in the page's main frame; the result is ignored.
void FlarePageEvaluate(CefRefPtr<CefBrowser> browser, NSString* expression);
// The page is gone (or its view is being dropped): its emulation ends with it.
void FlareDevToolsBrowserClosed(int browser);
// The page's view in points and the display scale, for tests.
NSString* FlareDevToolsPageGeometry(CefRefPtr<CefBrowser> browser);
// Releases every browser this file holds (before CefShutdown).
void FlareDevToolsShutdown();
