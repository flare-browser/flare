#import "PanelFind.h"
#import "PanelFindBridge.h"
#include "NativeShell.h"
#include "LayoutBridge.h"

static NSMapTable<NSWindow*, FlarePanelFinder*>* Registry() {
  static NSMapTable* table;
  if (!table) table = [NSMapTable weakToWeakObjectsMapTable];
  return table;
}
void FlarePanelFinderRegister(NSWindow* window, FlarePanelFinder* finder) {
  if (!window) return;
  if (finder) [Registry() setObject:finder forKey:window]; else [Registry() removeObjectForKey:window];
}
FlarePanelFinder* FlarePanelFinderForWindow(NSWindow* window) { return window ? [Registry() objectForKey:window] : nil; }
BOOL FlarePanelFinderPerform(NSWindow* window, const char* action) {
  FlarePanelFinder* finder = FlarePanelFinderForWindow(window);
  return finder && action && [finder perform:action];
}
void FlarePanelFinderResult(NSWindow* window, int count, int ordinal, bool final_update) {
  [FlarePanelFinderForWindow(window) result:count ordinal:ordinal final:final_update];
}
const char* FlarePanelFindActionForCommand(NSString* command) {
  if ([command isEqual:@"IDC_FIND"]) return "show";
  if ([command isEqual:@"IDC_FIND_NEXT"]) return "next";
  if ([command isEqual:@"IDC_FIND_PREVIOUS"]) return "previous";
  return nullptr;
}

// A borderless window takes the keyboard only if it says so; the bar's text field needs it.
@interface FlareFindPanel : NSPanel
@end
@implementation FlareFindPanel
- (BOOL)canBecomeKeyWindow { return YES; }
@end

static void FinderSend(void* context, const char* kind, const char* text, bool backwards, bool restart);
static bool FinderHasPage(void* context);
static void FinderChanged(void* context);

@interface FlarePanelFinder ()
- (void)request:(const char*)kindName text:(const char*)text backwards:(BOOL)backwards restart:(BOOL)restart;
- (BOOL)hasPage;
- (void)layoutChanged;
@end

@implementation FlarePanelFinder {
  std::function<CefRefPtr<CefBrowser>()> _browser;
  void* _handle;
  CefRefPtr<CefBrowser> _searched;
  NSString* _text;
  NSArray<NSNumber*>* _answer;
  __weak NSView* _parent;
  CGFloat _inset;
  __weak NSWindow* _host;
  id _hostObserver;
}
- (instancetype)initWithBrowser:(std::function<CefRefPtr<CefBrowser>()>)browser {
  if ((self = [super init])) {
    _browser = std::move(browser);
    _handle = FlarePanelFindCreate((__bridge void*)self, FinderSend, FinderHasPage, FinderChanged);
  }
  return self;
}
- (void)dealloc { [self invalidate]; }
- (BOOL)visible { return _handle && FlarePanelFindVisible(_handle); }
- (NSView*)barView { return _handle ? (__bridge NSView*)FlarePanelFindView(_handle) : nil; }
- (void)embedIn:(NSView*)parent topInset:(CGFloat)inset {
  NSView* bar = [self barView];
  if (!bar) return;
  _parent = parent; _inset = inset;
  [parent addSubview:bar positioned:NSWindowAbove relativeTo:nil];
  [self place];
}
- (void)floatOver:(NSWindow*)host topInset:(CGFloat)inset {
  NSView* bar = [self barView];
  if (!bar || !host) return;
  _host = host; _inset = inset;
  FlareFindPanel* panel = [[FlareFindPanel alloc] initWithContentRect:NSMakeRect(0, 0, 10, 10) styleMask:NSWindowStyleMaskBorderless
                                                          backing:NSBackingStoreBuffered defer:NO];
  panel.releasedWhenClosed = NO;
  panel.opaque = NO;
  panel.backgroundColor = NSColor.clearColor;
  panel.hasShadow = NO;
  panel.hidesOnDeactivate = NO;
  panel.contentView = bar;
  bar.autoresizingMask = NSViewNotSizable;
  _panel = panel;
  FlarePanelFinderRegister(panel, self);
  __weak FlarePanelFinder* weakSelf = self;
  _hostObserver = [NSNotificationCenter.defaultCenter addObserverForName:NSWindowDidResizeNotification object:host queue:nil
                                                              usingBlock:^(NSNotification*) { [weakSelf place]; }];
}
// The bar sits at the top trailing corner of its parent (a view) or of the host window.
- (void)place {
  NSView* bar = [self barView];
  if (!bar) return;
  const NSSize size = bar.frame.size;
  if (_panel) {
    NSWindow* host = _host;
    if (!host || !self.visible) { if (_panel.parentWindow) [_panel.parentWindow removeChildWindow:_panel]; [_panel orderOut:nil]; return; }
    NSRect frame = host.frame;
    NSRect target = NSMakeRect(NSMaxX(frame) - size.width, NSMaxY(frame) - _inset - size.height, size.width, size.height);
    [_panel setFrame:target display:YES];
    if (_panel.parentWindow != host) [host addChildWindow:_panel ordered:NSWindowAbove];
    return;
  }
  NSView* parent = _parent;
  if (!parent) return;
  [bar setFrameOrigin:NSMakePoint(parent.bounds.size.width - size.width, parent.bounds.size.height - _inset - size.height)];
}
- (void)layoutChanged {
  [self place];
  // The attached bar is its own window: it must be key for its text field to take typing.
  if (_panel && self.visible && !_panel.isKeyWindow) [_panel makeKeyWindow];
}
- (BOOL)hasPage {
  auto browser = _browser ? _browser() : nullptr;
  return browser && browser->IsValid();
}
- (BOOL)perform:(const char*)action {
  return _handle && FlarePanelFindAction(_handle, action);
}
- (void)result:(int)count ordinal:(int)ordinal final:(BOOL)final {
  if (!_handle) return;
  if (final) _answer = @[@(count), @(ordinal)];
  FlarePanelFindResult(_handle, count, ordinal, final);
}
- (void)invalidate {
  if (_hostObserver) { [NSNotificationCenter.defaultCenter removeObserver:_hostObserver]; _hostObserver = nil; }
  if (_searched && _searched->IsValid()) _searched->GetHost()->StopFinding(true);
  _searched = nullptr;
  if (_panel) {
    FlarePanelFinderRegister(_panel, nil);
    [_panel.parentWindow removeChildWindow:_panel];
    _panel.contentView = [NSView new];
    [_panel close];
    _panel = nil;
  }
  if (_handle) { void* handle = _handle; _handle = nullptr; FlarePanelFindDestroy(handle); }
}
// What the bar asks for (ChromiumFindRequest). Chromium does the matching and answers through `result:`.
- (void)request:(const char*)kindName text:(const char*)text backwards:(BOOL)backwards restart:(BOOL)restart {
  NSString* kind = @(kindName);
  CefRefPtr<CefBrowser> browser = _browser ? _browser() : nullptr;
  if ([kind isEqual:@"stop"]) {
    if (_searched && _searched->IsValid()) _searched->GetHost()->StopFinding(true);
    _searched = nullptr; _text = nil; _answer = nil;
    return;
  }
  if (!browser || !browser->IsValid()) { if ([kind isEqual:@"selection"] && _handle) FlarePanelFindSelection(_handle, ""); return; }
  if ([kind isEqual:@"focusPage"]) { browser->GetHost()->SetFocus(true); return; }
  if ([kind isEqual:@"selection"]) {
    __weak FlarePanelFinder* weakSelf = self;
    const bool started = FlareNativeTranslateSelection(browser, ^(NSString* selected) {
      FlarePanelFinder* finder = weakSelf;
      if (finder && finder->_handle) FlarePanelFindSelection(finder->_handle, selected.UTF8String ?: "");
    });
    if (!started && _handle) FlarePanelFindSelection(_handle, "");
    return;
  }
  if (![kind isEqual:@"find"] || !text) return;
  NSString* typed = @(text);
  if (!typed.length || typed.length > 4096) return;
  const bool samePage = _searched && _searched->IsSame(browser);
  if (_searched && !samePage && _searched->IsValid()) _searched->GetHost()->StopFinding(true);
  else if (restart && samePage && [_text isEqualToString:typed] && _answer) {
    // ⌘F again on the text already searched: Chromium would read it as "find next", so the bar is told the current match again.
    NSArray<NSNumber*>* answer = _answer;
    __weak FlarePanelFinder* weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
      FlarePanelFinder* finder = weakSelf;
      if (finder && finder->_handle && finder->_answer == answer) FlarePanelFindResult(finder->_handle, answer[0].intValue, answer[1].intValue, true);
    });
    return;
  }
  if (!samePage || ![_text isEqualToString:typed]) _answer = nil;
  _searched = browser; _text = typed;
  browser->GetHost()->Find(typed.UTF8String, !backwards, false, true);
}
@end

static void FinderSend(void* context, const char* kind, const char* text, bool backwards, bool restart) {
  [(__bridge FlarePanelFinder*)context request:kind text:text backwards:backwards restart:restart];
}
static bool FinderHasPage(void* context) {
  return [(__bridge FlarePanelFinder*)context hasPage];
}
static void FinderChanged(void* context) { [(__bridge FlarePanelFinder*)context layoutChanged]; }
