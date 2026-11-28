// Flare's find bar over Peek, Quick Windows and the attached-panel layout. The bar is `ChromiumPanelFind` (Swift);
// this object runs its searches against one CEF page with `CefBrowserHost::Find` and places its view.
#pragma once
#import <Cocoa/Cocoa.h>
#include <functional>
#include "include/cef_browser.h"

@interface FlarePanelFinder : NSObject
// `browser` names the page to search when asked (nil while there is none).
- (instancetype)initWithBrowser:(std::function<CefRefPtr<CefBrowser>()>)browser;
@property(nonatomic, readonly) BOOL visible;
@property(nonatomic, readonly) NSPanel* panel;
// The bar becomes a subview of `parent`, at its top trailing corner `inset` points down from the top.
- (void)embedIn:(NSView*)parent topInset:(CGFloat)inset;
// The bar floats in its own borderless child window of `host`, at the top trailing corner `inset` points down.
- (void)floatOver:(NSWindow*)host topInset:(CGFloat)inset;
- (BOOL)perform:(const char*)action;
- (void)result:(int)count ordinal:(int)ordinal final:(BOOL)final;
// Ends the search and releases the bar; the page may already be gone.
- (void)invalidate;
@end

// Finders by the window that shows them (the panel for Peek and Quick Window, the host window for the attached layout).
void FlarePanelFinderRegister(NSWindow* window, FlarePanelFinder* finder);
FlarePanelFinder* FlarePanelFinderForWindow(NSWindow* window);
// ⌘F, ⌘G, ⇧⌘G and ⌘E in a window that has its own finder. False when `window` has none.
BOOL FlarePanelFinderPerform(NSWindow* window, const char* action);
// CefFindHandler::OnFindResult for a page a finder searches.
void FlarePanelFinderResult(NSWindow* window, int count, int ordinal, bool final_update);
// Menu item action names ("IDC_FIND", "IDC_FIND_NEXT"...) as finder actions; null for any other command.
const char* FlarePanelFindActionForCommand(NSString* command);
