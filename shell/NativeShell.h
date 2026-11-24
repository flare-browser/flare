#pragma once
#include <functional>
#include <string>
#include <vector>
#include "include/cef_browser.h"
#include "include/cef_download_handler.h"
#include "include/cef_download_item.h"

// Called only on CEF's browser/UI thread. Chrome retains browser/window
// ownership. The shell owns native controls and references live browsers only.
void FlareNativeConfigureWorkspaces(void* connection, bool enabled, bool restoreInitial);
void FlareNativeBrowserCreated(CefRefPtr<CefBrowser> browser);
void FlareNativeNavigationFinished(CefRefPtr<CefBrowser> browser);
// A subframe finished loading or a frame navigated within its document: Site Style styles are applied for that frame.
// The icon addresses Chromium reports for a page (`OnFaviconURLChange`).
void FlareNativeFaviconURLs(CefRefPtr<CefBrowser> browser, const std::vector<std::string>& urls);
void FlareNativeFrameFinished(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame);
void FlareNativePrepareForQuit();
void FlareNativeQuitCanceled();
void FlareNativeBeforeUnloadDecision(CefRefPtr<CefBrowser> browser, bool proceed);
bool FlareNativeHandleNewTabCommand(CefRefPtr<CefBrowser> browser);
// Replaces a navigation to Chromium's new tab page with Flare's start page; true when it did (the caller cancels the original).
bool FlareNativeRedirectNewTab(CefRefPtr<CefBrowser> browser, const std::string& url);
void FlareNativeWillCloseTab(CefRefPtr<CefBrowser> browser);
bool FlareNativeCloseSelectedPage(CefRefPtr<CefBrowser> browser);
bool FlareNativeCanReopen(CefRefPtr<CefBrowser> browser);
// True means Flare owns the command, including an empty archive or a failed save.
bool FlareNativeReopenClosed(CefRefPtr<CefBrowser> browser);
void FlareNativeShowArchive(CefRefPtr<CefBrowser> browser);
void FlareNativeShowBoosts();
// Spaces menu: step is +1 or -1 (wrapping), or 0 with a one-based index. How many Spaces the window can switch between.
void FlareNativeSwitchSpace(CefRefPtr<CefBrowser> browser, int step, int index);
int FlareNativeSpaceCount(CefRefPtr<CefBrowser> browser);
// "cookies" or "cache": clears that data for the page's own origin only, then reloads from the server. False when it cannot start.
bool FlareNativeClearSiteData(CefRefPtr<CefBrowser> browser, const char* kind);
#ifdef __OBJC__
@class NSString, NSDictionary;
// Where a download goes, as the layout plans it for the browser's profile ({path, ask, ...}); nil when no Flare setting applies
// and Chrome should keep its own destination. Planned records the file Flare chose for an item, for the list.
bool FlareNativeOpenPrivateWindow(CefRefPtr<CefBrowser> browser);
NSDictionary* FlareNativeDownloadPlan(CefRefPtr<CefBrowser> browser, const std::string& suggested, const std::string& url);
void FlareNativeNoteTabOpen(CefRefPtr<CefBrowser> opener, const std::string& url, bool newTab);
bool FlareNativeDownloadHandoff(CefRefPtr<CefBrowser> browser, CefRefPtr<CefDownloadItem> item);
void FlareNativeDownloadPlanned(CefRefPtr<CefBrowser> browser, uint32_t item, NSString* path);
// Chromium's report of a download item and the handle it offers to pause, resume or cancel it.
NSDictionary* FlareNativeDownloadAction(NSString* action, NSString* record, bool isPrivate);
#endif
void FlareNativeDownloadUpdated(CefRefPtr<CefBrowser> browser, CefRefPtr<CefDownloadItem> item, CefRefPtr<CefDownloadItemCallback> callback);
void FlareNativeShowDownloads(CefRefPtr<CefBrowser> browser);
// Flare's own download folder (a path; nullptr chooses the default) and "ask where to save each file".
void FlareNativeSetDownloadFolder(const char* path);
bool FlareNativeAskWhereToSave();
void FlareNativeSetAskWhereToSave(bool ask);
// Chrome's own password and autofill managers, for the profile of `browser`. `id` is "passwords", "addresses" or "payments".
// The state is {private, editable, switches:[{id, pref, has, can, on}]} read from the profile's preferences.
NSDictionary* FlareNativeAutofillState(CefRefPtr<CefBrowser> browser);
bool FlareNativeSetAutofillSwitch(CefRefPtr<CefBrowser> browser, NSString* id, bool on);
bool FlareNativeShowAutofillManager(CefRefPtr<CefBrowser> browser, NSString* id);
// Profile Settings: each profile's own download, search and document choices.
void FlareNativeShowProfileSettings();
// Settings: Site Search, the keyword searches the command bar uses.
void FlareNativeShowSiteSearch();
// The Library over the browser's window, on `section` (a
// LibrarySection raw value; nullptr is "spaces"). The Settings window on `pane` (nullptr keeps the last pane).
void FlareNativeShowLibrary(CefRefPtr<CefBrowser> browser, const char* section);
void FlareNativeShowSettings(const char* pane);
// Whether Flare is the default handler for http and https; SetDefaultBrowser asks macOS (which shows its own confirmation).
bool FlareNativeIsDefaultBrowser();
void FlareNativeSetDefaultBrowser();
// Site permissions: `kinds` are "camera", "microphone", "notifications" or "geolocation". `resolve(true)` only when Flare's
// per-site choice (or the person's answer to Flare's prompt) allows every kind; it runs exactly once, and false on anything else.
void FlareNativeRequestSitePermission(CefRefPtr<CefBrowser> browser, const std::string& origin, const std::vector<std::string>& kinds,
                                    std::function<void(bool)> resolve);
// Translate Page (Apple Translation window over the page's text) and Translate Selection (system popover). False when the page
// has no web address or the feature cannot start. With `report`, Translate Selection reports the selected text instead of
// showing the popover (runtime checks). FlareNativeTranslationTest runs "translate" or "restore" with a stand-in translator.
bool FlareNativeShowTranslation(CefRefPtr<CefBrowser> browser);
#ifdef __OBJC__
bool FlareNativeTranslateSelection(CefRefPtr<CefBrowser> browser, void (^report)(NSString* text));
#endif
// Media row controls: "toggle" (play or pause, keeping the row while paused), "close" (pause and let the row go), "mute"
// (Chromium's tab mute) and "pip" (Chrome's Picture in Picture window). `done(problem)` runs once with a message or nil.
#ifdef __OBJC__
void FlareNativeMediaAction(CefRefPtr<CefBrowser> browser, const char* action, void (^done)(NSString* problem));
// Runtime checks: every window's media row as a JSON array (null for a window with none).
NSString* FlareNativeMediaStateJSON();
NSString* FlareNativeMuteRowsJSON();
#endif
bool FlareNativeTranslationTest(CefRefPtr<CefBrowser> browser, const char* action, void (*report)(const char* json));
// Runtime checks only: "allow" or "deny" answers Flare's permission prompt without showing it (default deny).
void FlareNativeSetTestPermissionAnswer(const char* answer);
// Opens Site Settings for the page's web origin; false when the page has none.
bool FlareNativeShowSiteSettings(CefRefPtr<CefBrowser> browser);
// Page capture through DevTools. mode: "overlay" (select a region), "visible", "fullPage" or "portrait". False when the page
// cannot be captured (none, blank or a private window's page is refused by the caller).
bool FlareNativeCapture(CefRefPtr<CefBrowser> browser, const char* mode);
// Runtime checks: kind "visible", "fullPage" or "region" (`region` is four doubles, page view points); destinations as in
// the layout bridge; `path` an absolute file for "file".
bool FlareNativeCaptureForTest(CefRefPtr<CefBrowser> browser, const char* kind, const double* region, const char* destinations, const char* path);
// Device emulation for the page: a preset name ("phone", "largePhone", "tablet", "laptop") or "off". Emulation ends when the
// page closes. FlareNativeEmulationName is empty when the page is not emulated.
bool FlareNativeEmulateDevice(CefRefPtr<CefBrowser> browser, const char* name);
std::string FlareNativeEmulationName(CefRefPtr<CefBrowser> browser);
// True when Flare took the link into Peek and the navigation must be cancelled. `shift` is a Shift-click; otherwise a
// plain link click in the page itself.
// Ask on Page reads the page with CEF's text reader; no script runs in the page.
void FlareNativeShowAssistant(CefRefPtr<CefBrowser> browser);
void FlareNativeSummarizeLink(CefRefPtr<CefBrowser> browser, const std::string& url);
// A request from the link preview script in a page: JSON with `url` and `mode` ("shift" or "auto").
void FlareNativeLinkSummaryQuery(CefRefPtr<CefBrowser> browser, const std::string& request);
// Every main-frame request from a page script: a Site Style element pick's answer (carries its token) or a link summary request.
void FlareNativePageQuery(CefRefPtr<CefBrowser> browser, const std::string& request);
// Powerups: "askPage", "linkSummaries", "shiftClickPeek", "peekOutgoingLinks".
bool FlareNativePowerup(const char* name);
void FlareNativeSetPowerup(const char* name, bool enabled);
bool FlareNativePeekLink(CefRefPtr<CefBrowser> browser, const std::string& url, bool shift);
// True when Flare took an Option-Command-click on a link into Quick Window and Chrome's own handling (a split-view tab) must be skipped.
bool FlareNativeQuickWindowLink(CefRefPtr<CefBrowser> browser, const std::string& url);
// Starts the Quick Window global shortcut owner. Nothing is registered unless Flare's saved setting names a key; `simulated`
// (runtime checks) logs instead of touching the system. The shortcut is released by FlareNativeShutdown.
void FlareNativeStartQuickWindow(bool simulated);
// File ▸ New Blank Window: a temporary Default-profile window. It and its tabs are never saved; closing it discards them.
bool FlareNativeNewBlankWindow(CefRefPtr<CefBrowser> source);
// File ▸ New Window (and the extra windows reopened at launch, which use the same command): in Flare's own window mode a new
// Flare window in the source page's profile (Default for a private page). False leaves the command to Chrome, which would
// open its own stock window.
bool FlareNativeNewWindow(CefRefPtr<CefBrowser> source);
// File ▸ Move Tab to Saved Window: whether the window is a blank one, and moving its shown tab into the saved window.
bool FlareNativeIsBlankWindow(CefRefPtr<CefBrowser> browser);
bool FlareNativeMoveBlankTab(CefRefPtr<CefBrowser> browser);
// File ▸ New Quick Window: an empty window with an address field.
void FlareNativeNewQuickWindow();
// Quick Window's saved choices: "archive" (a QuickWindowArchiveInterval raw value) and "shortcut" (a preset name).
std::string FlareNativeQuickWindowSetting(const char* name);
void FlareNativeSetQuickWindowSetting(const char* name, const char* value);
// Runtime checks: brings a normal window forward, then closes the Quick Windows that are due as if `seconds` had passed.
size_t FlareNativeSweepQuickWindow(double seconds);
// Tab unloading and Auto-Archive, every minute (not under test controls, where runtime checks run the sweep).
void FlareNativeStartMaintenance(bool testControls);
// One sweep. `unloadAfter` is the idle time in seconds that unloads a page (negative: Flare's rule); `advance` moves the
// Auto-Archive clock forward by that many seconds and `only` limits the sweep to those records (both for runtime checks;
// nil is every page). Ends with "idle sweep unloaded <n> archived <n>" on stderr.
#ifdef __OBJC__
void FlareNativeSweepIdlePages(double unloadAfter, double advance, NSSet<NSString*>* only);
#endif
void FlareNativeWorkspaceAction(CefRefPtr<CefBrowser> browser, const char* operation);
bool FlareNativeToolbarVisible(CefRefPtr<CefBrowser> browser);
// New Document's app (Flare's Document App setting): a DocumentApp raw value such as "googleDocs".
bool FlareNativeDocumentAppIs(const char* name);
void FlareNativeSetDocumentApp(const char* name);
void FlareNativeShowShortcuts();
// Runtime checks of the engine's extension command exports on the browser's profile; "list", "set" or "run" (see NativeShell.mm).
bool FlareNativeExtensionCommandsTest(CefRefPtr<CefBrowser> browser, const char* operation, const char* identifier, const char* command, const char* keystroke, std::string* json);
bool FlareNativeTidyDownloads();
void FlareNativeSetTidyDownloads(bool enabled);
bool FlareNativeBoostsAvailable();
// The main frame of a page could not load: Flare's failure toast in the page's window.
void FlareNativeLoadFailed(CefRefPtr<CefBrowser> browser, const char* reason, const char* url);
// Site Styles were saved, switched, imported, deleted or turned off globally: open pages restyle and re-register their JavaScript.
// A Peek or live-capture page finished loading a frame: its site's Site Style CSS is applied to that frame and, on the main frame,
// the Site Style JavaScript is registered for the page and run now. Both come from the layout owner like any page's.
void FlareNativeApplyBoostsToAuxiliaryPage(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame);
// Registers the Site Style JavaScript for a page of Peek or a live capture as soon as the page exists, so it runs at the start of
// the documents it loads. `done` (optional) runs on the main queue when the registration has finished.
void FlareNativeRegisterBoostScripts(CefRefPtr<CefBrowser> browser, void (^done)());
void FlareNativeBoostsChanged();
// Dock icon: "sunrise", "ocean" or "monochrome". Apply reads the saved choice; Set saves and applies one.
void FlareNativeApplyAppIcon();
// Runs a bound extension command when its keystroke is pressed in a Flare window (Chrome's own registry is not there).
void FlareNativeInstallExtensionKeys();
void FlareNativeSetAppIcon(const char* style);
bool FlareNativeAppIconIs(const char* style);
bool FlareNativeRestoreArchivedForTest(CefRefPtr<CefBrowser> browser, const char* record);
void FlareNativeBrowserChanged(CefRefPtr<CefBrowser> browser, bool enabled);
void FlareNativeBrowserClosed(int identifier);
void FlareNativeFocusChanged(CefRefPtr<CefBrowser> browser);
void FlareNativeTitleChanged(CefRefPtr<CefBrowser> browser, const std::string& title);
void FlareNativeRunTestCommand(const char* command);
void FlareNativeShutdown();
bool FlareNativeHasSidebar(CefRefPtr<CefBrowser> browser);
void FlareNativeToggleSidebar(CefRefPtr<CefBrowser> browser);
// Flare's command bar for the browser's window; false when the window has none (not Flare's own window).
bool FlareNativeShowCommandBar(CefRefPtr<CefBrowser> browser);
// Flare's find bar for the browser's window: "show" (⌘F), "next" (⌘G), "previous" (⇧⌘G) or "selection" (Use Selection for
// Find). False when the window has none (not Flare's own window), so Chrome's find bar keeps the command. Runtime checks also
// pass "query" with `text` (typing in the bar) and "close" (Escape).
bool FlareNativeFind(CefRefPtr<CefBrowser> browser, const char* action, const char* text = nullptr);
// CefFindHandler::OnFindResult: the engine's count and highlighted match for a search the find bar started.
void FlareNativeFindResult(CefRefPtr<CefBrowser> browser, int count, int ordinal, bool final_update);
// Runtime checks: the window's find bar as JSON; empty when the window has none.
std::string FlareNativeFindStateJSON(CefRefPtr<CefBrowser> browser);
bool FlareNativeCanTransfer(CefRefPtr<CefBrowser> browser);
void FlareNativeShowImport(CefRefPtr<CefBrowser> browser);
void FlareNativeShowExport(CefRefPtr<CefBrowser> browser);
void FlareNativeShowExportData(CefRefPtr<CefBrowser> browser);
#ifdef __OBJC__
@class NSWindow;
NSWindow* FlareNativeWindowForBrowser(CefRefPtr<CefBrowser> browser);
NSWindow* FlareNativeBrowserWindowForUIWindow(NSWindow* window);
CefRefPtr<CefBrowser> FlareNativeSelectedBrowserInWindow(NSWindow* window);
#endif
