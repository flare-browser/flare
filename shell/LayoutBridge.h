// Flare-owned C boundary. No CEF or Swift types cross this interface.
#pragma once
#include <stdint.h>
#include <stdbool.h>
#ifdef __cplusplus
extern "C" {
#endif
// Create and Execute require the macOS main thread. Paths are absolute UTF-8
// byte ranges without a NUL. Connections for one canonical directory share an
// owner; the enclosing Chromium process must own its profile lock.
void* FlareLayoutCreate(const uint8_t* path, intptr_t count);
// Requests are UTF-8 JSON byte ranges (at most 1 MiB). Each request names its
// operation and window UUID. The returned NUL-terminated JSON is caller-owned.
// A failure is {"ok":false,"error":{"code":...,"message":...}}.
char* FlareLayoutExecute(void* connection, const uint8_t* request, intptr_t count);
// The Quick Window global shortcut: registered only when Flare's saved setting names a key; Stop releases it at quit.
bool FlareLayoutQuickWindowHotKeyStart(void* connection, bool simulated, void (*fire)(void));
void FlareLayoutQuickWindowHotKeyStop(void* connection);
void FlareLayoutFreeString(char* response);
// Runtime checks only: main-thread work counters (layout requests, sidebar and top strip updates) as JSON; free with
// FlareLayoutFreeString. `native` adds the shell's own counts to the report.
char* FlareLayoutPerfCounters(const char* native);
void FlarePerfCount(int32_t counter, uint64_t nanoseconds);
// Changes with every layout change except a page's new title or address; starts counting on first call.
uint64_t FlareLayoutGenerationValue(void);
// The address a new window's first tab loads: Chromium's new tab page, or Flare's Incognito page for a private window (the
// off-the-record profile refuses chrome://new-tab-page/). Free with FlareLayoutFreeString.
char* FlareLayoutNewTabAddress(bool is_private);
// A regular window's blank tab: Flare's self-contained start page data: address, or NULL when there is no window. Free with
// FlareLayoutFreeString.
char* FlareLayoutStartPageAddress(void* connection);
// Whether an address is a Chromium new-tab landing page (chrome://newtab, chrome://new-tab-page, chrome-search://local-ntp, ...).
bool FlareLayoutIsChromiumNewTabAddress(const char* address);
// Whether a page address is that start page (the shell treats it as a blank new tab).
bool FlareLayoutIsStartPageAddress(const char* address);
// File ▸ New Blank Window: a numbered claim for the window being made (0 when refused), cancelled if no window is made, and
// claimed by the window that carries the number. A window without one claims nothing unless the engine cannot tag windows.
uint64_t FlareLayoutBlankRequest(void);
// Flare ▸ Check for Updates… (shell/SoftwareUpdater.swift).
void FlareLayoutCheckForUpdates(void);
void FlareLayoutBlankCancel(uint64_t token);
bool FlareLayoutBlankClaim(uint64_t tag, bool untagged_fallback);
// Web notifications (ChromiumNotifications.swift), main thread. Inspect: 0 invalid, 1 request, 2 show, 3 close; `id` gets the page's
// request number. Show: 0 shown, 1 limited, 2 refused. Strings returned are freed with FlareLayoutFreeString.
int32_t FlareNotificationInspect(const char* payload, int64_t* id);
int32_t FlareNotificationShow(const char* payload, const char* origin, int32_t browser);
void FlareNotificationClose(const char* payload, const char* origin, int32_t browser);
char* FlareNotificationShimSource(void);
char* FlareNotificationPermissionScript(const char* origin, const char* decision);
void FlareNotificationConfigure(bool recording, void (*click)(int32_t browser, const char* id));
char* FlareNotificationRecorded(void);
// Call once per successful Create, after the last Execute.
void FlareLayoutDestroy(void* connection);
// Main-thread native presentation. parent is a borrowed NSWindow object;
// window is its registered Flare UUID as a 36-byte UTF-8 range.
bool FlareLayoutShowImport(void* connection, void* parent, const uint8_t* window, intptr_t count);
bool FlareLayoutShowExport(void* connection, void* parent, const uint8_t* window, intptr_t count);
bool FlareLayoutShowExportData(void* connection, void* parent, const uint8_t* window, intptr_t count);
void FlareLayoutCloseTransfers(void);
bool FlareLayoutShowTheme(void* connection, void* parent, const uint8_t* window, intptr_t count, const uint8_t* workspace, intptr_t workspace_count);
void FlareLayoutCloseThemePanels(void);
// The Library over a browser window: `section` is a LibrarySection
// raw value ("spaces", "media", "site styles", ...; NULL or unknown is "spaces"). `action(request, context)` receives sidebar action
// JSON (the same shape and callback type as FlareSidebarAction) for the window that opened it; context is passed back unchanged.
bool FlareLayoutShowLibrary(void* connection, void* parent, const uint8_t* window, intptr_t count, const char* section,
                          void (*action)(const char* request, void* context), void* context);
void FlareLayoutCloseLibraryPanels(void);
// The Settings window (the layout owner implements it and the panes fill it). `pane` is a pane id ("account", "general", "profiles",
// "powerups", "links", "shortcuts", "icon", "advanced"); NULL or unknown keeps the last pane. open(name) asks native code for an
// existing panel or action: "profiles", "shortcuts", "siteSearch", "import", "downloads", "defaultBrowser".
bool FlareLayoutShowSettings(void* connection, const char* pane, void (*open)(const char* name));
void FlareLayoutCloseSettings(void);
// Shows the shared archive for a window. callback(record, context) restores one record through the native binding
// path and returns whether it succeeded; context is passed back unchanged.
bool FlareLayoutShowArchive(void* connection, void* parent, const uint8_t* window, intptr_t count,
                          bool (*callback)(const char* record, void* context), void* context);
void FlareLayoutCloseArchivePanels(void);
// Shows the Downloads window of a browser window (parent is a borrowed NSWindow; window is its 36-byte layout id, whose Space
// themes the panel, or NULL/0 when it has none). step(json, is_private, context) runs one
// Chromium step of an action (pause, resume, cancel, retry) and returns whether Chromium could; everything else is done in
// the layout. CloseDownloadsPanels closes them at quit. FilesSimulated (runtime checks) stops Open and Reveal acting on files.
typedef bool (*FlareDownloadStepCallback)(const char* step_json, bool is_private, void* context);
bool FlareLayoutShowDownloads(void* connection, void* parent, const uint8_t* window, intptr_t count, bool is_private, FlareDownloadStepCallback step, void* context);
void FlareLayoutCloseDownloadsPanels(void);
void FlareLayoutDownloadFilesSimulated(bool simulated);
// Profile Settings (Tools menu): each profile's own download, search and document choices. State is JSON for runtime checks.
bool FlareLayoutShowProfileSettings(void* connection);
char* FlareLayoutProfileSettingsState(void);
void FlareLayoutCloseProfileSettings(void);
// Settings ▸ Site Search (Flare menu): keyword searches for the command bar.
// Delete Profile: the sentence for a finished removal. outcome: 0 data removed, 1 no folder, 2 deferred to the next start, 3 failed
// (reason says why). Free the result with FlareLayoutFreeString.
char* FlareProfileRemovalReport(const char* name, int32_t outcome, const char* reason);
bool FlareLayoutShowSiteSearch(void* connection);
void FlareLayoutCloseSiteSearch(void);
// Site Settings for a page (page menu): url, the profile's UUID string (NULL or empty for Default) and whether the window is
// private. State is JSON for runtime checks.
// sync(origin, "allow"|"block"|"ask", profile or NULL, is_private) runs when Flare's notification answer for an origin changes.
void FlareLayoutSetSiteSync(void* connection, void (*sync)(const char* origin, const char* value, const char* profile, bool is_private));
// Registers the native "clear this site's cache" action behind Site Settings (NULL removes it); it returns false when it cannot start.
void FlareLayoutSetSiteCacheClear(bool (*clear)(void));
bool FlareLayoutShowSiteSettings(void* connection, const char* url, const char* profile, bool is_private);
char* FlareLayoutSiteSettingsState(void);
void FlareLayoutCloseSiteSettings(void);
// Shows the Site Styles window for this data root. changed() runs after each saved edit.
bool FlareLayoutShowBoosts(void* connection, void (*changed)(void));
// Opens the visual editor for a captured HTTP(S) page origin, UTF-8 URL bytes (1...8192).
// The draft retains that origin if the page later navigates. False leaves an existing draft intact.
// pick_start() begins picking an element on that page (false when it cannot); pick_cancel() ends a pick in progress.
bool FlareLayoutShowBoostEditor(void* connection, const uint8_t* url, intptr_t count, void (*changed)(void),
                              bool (*pick_start)(void), void (*pick_cancel)(void));
// The answer of a pick: a validated selector, a failure message, or both NULL when cancelled. Main thread.
void FlareLayoutBoostPicked(const char* selector, const char* problem);
// Runtime checks: "toggle" presses the editor's Pick button; the reply is the editor state as JSON (free with FlareLayoutFreeString).
char* FlareLayoutBoostEditorForTest(const char* action);
void FlareLayoutCloseBoostPanels(void);
// Main thread. Icon addresses a page reported (a JSON array of strings, possibly empty, which still tries /favicon.ico).
// Private pages never write to disk. Closed drops a browser's pending load.
void FlareLayoutFaviconDeclared(int32_t browser, const char* page, const char* icons_json, bool is_private);
void FlareLayoutFaviconClosed(int32_t browser);
// The data root and theme provider the browser windows draw the Media Library from.
void FlareLayoutSetMediaDirectory(void* connection);
// Space files opened from Finder or the Dock: whether `path` names one (.flarespace), and the
// normal Import Space card for it. Main thread only; false when `path` is not a Space file.
bool FlareLayoutIsSpaceFile(const char* path);
bool FlareLayoutImportSpaceFile(const char* path);
// Page capture. CapturePlan: JSON in ("kind", "region", "width", "zoom", "deviceScale", "layout"), JSON out with the
// Page.captureScreenshot "params" string and the expected picture size. CaptureDeliver sends a Page.captureScreenshot
// result to the named destinations (comma separated "clipboard", "media", "card", "file") and answers with JSON.
// Free every returned string with FlareLayoutFreeString. Main thread.
char* FlareLayoutCapturePlan(const char* request);
char* FlareLayoutCaptureDeliver(void* connection, void* parent, const uint8_t* result, intptr_t count, const char* title,
                              const char* url, const char* destinations, const char* path);
// Portrait capture panel: capture(token) asks native code for a picture; FlareLayoutPortraitDeliver answers it.
bool FlareLayoutShowPortrait(void* connection, void* parent, const char* title, const char* url, void (*capture)(uint64_t token));
void FlareLayoutPortraitDeliver(uint64_t token, const uint8_t* result, intptr_t count, const char* error);
void FlareLayoutCloseCapturePanels(void);
// Emulation parameters (JSON strings) for a device preset name; {"ok":false} for "off" or an unknown name.
char* FlareLayoutDevicePlan(const char* name);
// Runtime checks: a private pasteboard for captures, state as JSON ("clipboard", "portrait", "card"), portrait controls.
void FlareLayoutCaptureTestPasteboard(const char* name);
void FlareLayoutClipboardTestPasteboard(const char* name);
char* FlareLayoutCaptureTestState(const char* what);
bool FlareLayoutCaptureTestPortrait(const char* action, double value);
// Ask on Page and link summaries. False when the Powerup is off (or, for a link, when it is not a public web page).
bool FlareLayoutShowAssistant(void* connection, void (*capture)(uint64_t token));
void FlareLayoutAssistantDeliver(uint64_t token, const char* title, const char* url, const char* text);
// The find bar's text as the question being typed in the open Ask on Page window; nothing is asked.
void FlareLayoutAssistantDraft(const char* question);
void FlareLayoutAssistantAskForTest(const char* question);
bool FlareLayoutSummarizeLink(void* connection, const char* url, void* parent_window, bool automatic);
void FlareLayoutCloseAssistantPanels(void);
// Main thread. Records the menu bar's commands (call after NSApp.mainMenu is installed) and applies the user's saved
// shortcut changes to them; ShowShortcuts opens the editor, CloseShortcuts closes it.
bool FlareLayoutInstallShortcuts(void* connection);
// `extensions` (may be NULL) lists and rebinds the extension commands of one browser window's profile: operation "list"
// or "set" with an extension ID, command name and keystroke (empty clears); the malloc'd reply is the caller's to free.
typedef char* (*FlareExtensionCommandCallback)(const char* operation, const char* id, const char* command, const char* keystroke);
bool FlareLayoutShowShortcuts(void* connection, FlareExtensionCommandCallback extensions);
void FlareLayoutCloseShortcuts(void);
// Runtime checks only: the open shortcuts window's extension rows (see LayoutBridge.swift). Free the result with free().
char* FlareLayoutShortcutsForTest(const char* operation, const char* argument);
// Main thread. Sets the Dock icon to a style name ("sunrise", "ocean", "monochrome") from the appIcon operations.
bool FlareLayoutApplyAppIcon(const char* style);
// Translate Page and Translate Selection. `evaluate(expression, done, done_context, context)` runs a script in the page
// (DevTools Runtime.evaluate) and calls done(success, reply_json, done_context) once on the main thread; `ready(context)` says
// whether the page is still the loaded web page the window was opened for. Both stay valid until CloseTranslation.
typedef void (*FlareEvaluateDone)(bool success, const char* reply_json, void* done_context);
typedef void (*FlareEvaluateCallback)(const char* expression, FlareEvaluateDone done, void* done_context, void* context);
typedef bool (*FlarePageReadyCallback)(void* context);
typedef void (*FlareTranslationReport)(const char* json);
bool FlareLayoutShowTranslation(void* connection, const char* url, const char* title, const char* profile, bool is_private,
                              FlareEvaluateCallback evaluate, FlarePageReadyCallback ready, void* context);
void FlareLayoutCloseTranslation(void);
char* FlareLayoutTranslationState(void);
// Runtime checks: "translate" (prefixes each text segment with "[fr] ") or "restore" through the production host and model.
bool FlareLayoutTranslationTest(const char* action, FlareEvaluateCallback evaluate, FlarePageReadyCallback ready, void* context, FlareTranslationReport report);
// Opens the system translation popover for the text over a borrowed NSWindow (may be NULL).
bool FlareLayoutTranslateSelection(const char* text, void* parent);
#ifdef __cplusplus
}
#endif
