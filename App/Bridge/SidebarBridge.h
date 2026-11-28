// The same SwiftUI chrome used by Flare.app, with native Chromium actions.
#pragma once
#include <stdint.h>
#include <stdbool.h>
#ifdef __cplusplus
extern "C" {
#endif
typedef void (*FlareSidebarAction)(const char* request, void* context);
// Main thread only. Context is an NSObject box with a weak controller target.
// The returned NSView carries one retained reference for the AppKit caller.
void* FlareSidebarCreate(void* context, FlareSidebarAction action);
bool FlareSidebarUpdate(void* view, const uint8_t* snapshot, intptr_t count);
// Main-thread transient, noninteractive confirmation; UTF-8, at most 512 bytes.
bool FlareSidebarShowFeedback(void* view, const uint8_t* message, intptr_t count, bool failed);
// Flare's own window: the view covers the window and draws Flare's frame with a sidebar of `width` points (0 hides
// it). A negative width returns to the attached side-panel layout.
bool FlareSidebarSetWindowFrame(void* view, double width);
// One frame of a sidebar slide: drawn `width` wide, its contents kept laid out at `layoutWidth` and moved, so a slide
// frame does not lay the rows out again. A negative `layoutWidth` ends the slide.
bool FlareSidebarSetSlideFrame(void* view, double width, double layoutWidth);
// Flare's own window entered or left macOS full screen; with the sidebar hidden the page then fills the screen.
bool FlareSidebarSetFullScreen(void* view, bool on);
// Opens the Create a Space panel in the sidebar (called for `beginNewSpace`).
// False when the view cannot show it (private or blank window, or no layout yet).
bool FlareSidebarBeginNewSpace(void* view);
// The other direction, through FlareSidebarAction: {"operation":"newSpaceChanged","open":true|false} when the Create a Space
// panel opens or closes. While open (Flare's own window, sidebar shown) the view covers the page card with the draft theme and
// keeps the page's clicks; native takes keyboard focus off the hidden page, and gives it back to the selected page on close.
// Menu commands that act on the sidebar's own UI: "renameSpace" (Spaces > Rename Space), "deleteSpace" (Spaces > Delete Space…, confirmed with Cancel as default) and "revealPage" (Tabs > Reveal Tab
// in Sidebar). False when the window cannot do it (private or blank window, no layout, unknown command).
bool FlareSidebarMenuCommand(void* view, const char* name);
// The Delete Profile confirmation (Cancel default, Escape cancels, only a click deletes) as a +1 NSAlert; nil off the main thread.
void* FlareMakeProfileDeleteAlert(const char* name);
// Opens Flare's command bar (Flare's own window only) with `text` selected; `newTab` is ⌘T's new-tab mode.
bool FlareSidebarOpenCommandBar(void* view, const char* text, bool newTab);
// Whether closing `closing` would leave a saved window with no page (native then keeps a placeholder tab so the window stays
// open on the empty-state cover). EmptyWindow.swift owns the rule.
bool FlareWindowNeedsPlaceholder(const int32_t* live, int32_t liveCount, const int32_t* closing, int32_t closingCount,
                                 bool saved, bool windowClosing, bool quitting);
bool FlareEmptyWindowShows(int32_t placeholders, int32_t recordedPages);
bool FlareEmptyWindowRetires(int32_t placeholders, int32_t recordedPages);
// Flare's find bar (Flare's own window only; false leaves the command to Chrome). action: "show", "next", "previous" or
// "selection" (Use Selection for Find); fixtures also send "query" with `text` (typing) and "close" (Escape).
bool FlareSidebarFind(void* view, const char* action, const char* text);
// CefFindHandler::OnFindResult for the page the window's find bar is searching.
bool FlareSidebarFindResult(void* view, int32_t count, int32_t ordinal, bool final_update);
// The page's selected text, answering the bar's {"operation":"find","kind":"selection"} action; empty when none.
bool FlareSidebarFindSelection(void* view, const char* text);
// Fixture-only: the find bar as JSON (visible, query, status, label, count, index, frame, page). Free with free().
char* FlareSidebarFindState(void* view);
// Results for Flare's command bar: a JSON array from the layout's `palette` operation.
bool FlareSidebarSetPalette(void* view, const uint8_t* items, intptr_t count);
// Where the layout allows search suggestions for the command bar's text: JSON {"query":…,"url":…}.
bool FlareSidebarSetSuggestionSource(void* view, const uint8_t* source, intptr_t count);
// Fixture-only entry point to the view's typed action dispatcher.
bool FlareSidebarPerformAction(void* view, const uint8_t* request, intptr_t count);
// Fixture-only: opens the command bar with a query; `submit` chooses the highlighted result.
bool FlareSidebarPeekForTest(void* view, double x, double y);
bool FlareSidebarPeekState(void* view);
bool FlareSidebarCommandBarForTest(void* view, const char* query, bool submit);
bool FlareSidebarPressExtensionForTest(void* view, const char* identifier);
// Fixture-only gesture-owner driver: begin/change/end/cancel = 0/1/2/3.
bool FlareSidebarPerformSwipe(void* view, int32_t phase, double dx, double dy);
#ifdef __cplusplus
}
#endif
