#import <Cocoa/Cocoa.h>
#include "EngineABI.h"
#include <dlfcn.h>
#include <algorithm>
#include <map>
#include <memory>
#include <vector>
#include "NativeShell.h"
#include "NativeSplitBridge.h"
#include "NestedSplitBridge.h"
#include <cmath>
#include <functional>
#include <limits>
#include "WebStoreBridge.h"
#include "Peek.h"
#include "QuickWindow.h"
#include "SidebarBridge.h"
#include "LayoutBridge.h"
#include "ViewsHost.h"
#include "TopStripBridge.h"
#include <set>
#include "include/cef_id_mappers.h"
#include "include/cef_client.h"
#include "include/cef_command_line.h"
#include "include/cef_request_context.h"
#include "include/cef_request_context_handler.h"
#import "PageDevTools.h"
#import "EngineExports.h"
#import "PanelFind.h"
#include <time.h>
// Runtime checks: times a block of main-thread work into the layout's perf counters (FlareLayoutPerfCounters).
struct FlarePerfScope {
  int32_t kind; uint64_t start;
  explicit FlarePerfScope(int32_t k) : kind(k), start(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) {}
  ~FlarePerfScope() { FlarePerfCount(kind, clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - start); }
};
template <class T> static T FlareCountedScript(T script) { FlarePerfCount(5, 0); return script; }
NSWindow* FlareNativeWindowForBrowser(CefRefPtr<CefBrowser> browser) {
  id handle = (__bridge id)browser->GetHost()->GetWindowHandle();
  if ([handle isKindOfClass:NSView.class]) return [(NSView*)handle window];
  if ([handle isKindOfClass:NSWindow.class]) return handle;
  return nil;
}

@class FlareNativeShell;
namespace {
// Extension actions for Flare's own page bar, from functions Flare's patched CEF exports (cef-patches/0004). They are
// absent from stock CEF, which leaves the buttons out.
struct FlareExtensionFunctions {
  char* (*list)(int browser) = nullptr;
  void (*release)(char* text) = nullptr;
  int (*run)(int browser, const char* identifier, int x, int y, int width, int height) = nullptr;
  // Extension commands (cef-patches/0010): all three are needed, or the feature reports itself unavailable.
  char* (*commands)(int browser) = nullptr;
  int (*commandSet)(int browser, const char* identifier, const char* command, const char* keystroke) = nullptr;
  int (*commandRun)(int browser, const char* identifier, const char* command) = nullptr;
};
const FlareExtensionFunctions& ExtensionFunctions() {
  static const FlareExtensionFunctions functions = [] {
    FlareExtensionFunctions found;
    NSString* path = [NSBundle.mainBundle.privateFrameworksPath
      stringByAppendingPathComponent:@"Chromium Embedded Framework.framework/Chromium Embedded Framework"];
    void* framework = dlopen(path.fileSystemRepresentation, RTLD_LAZY | RTLD_NOLOAD);
    if (!framework) return found;
    // engine ABI name, kept (dlsym targets exported by Chromium/cef-patches).
    found.list = reinterpret_cast<char* (*)(int)>(dlsym(framework, FLARE_ENGINE_SYMBOL("extension_actions")));
    found.release = reinterpret_cast<void (*)(char*)>(dlsym(framework, FLARE_ENGINE_SYMBOL("extension_free")));
    found.run = reinterpret_cast<int (*)(int, const char*, int, int, int, int)>(dlsym(framework, FLARE_ENGINE_SYMBOL("extension_action_run")));
    found.commands = reinterpret_cast<char* (*)(int)>(dlsym(framework, FLARE_ENGINE_SYMBOL("extension_commands")));
    found.commandSet = reinterpret_cast<int (*)(int, const char*, const char*, const char*)>(dlsym(framework, FLARE_ENGINE_SYMBOL("extension_command_set")));
    found.commandRun = reinterpret_cast<int (*)(int, const char*, const char*)>(dlsym(framework, FLARE_ENGINE_SYMBOL("extension_command_run")));
    // Each feature is kept or dropped on its own: an older engine has actions but no commands.
    if (!found.release || !found.commands || !found.commandSet || !found.commandRun) {
      found.commands = nullptr; found.commandSet = nullptr; found.commandRun = nullptr;
    }
    if (!found.list || !found.release || !found.run) { found.list = nullptr; found.run = nullptr; }
    if (!found.release) found = FlareExtensionFunctions();
    return found;
  }();
  return functions;
}
NSArray* ExtensionActions(CefRefPtr<CefBrowser> browser) {
  const auto& functions = ExtensionFunctions();
  if (!functions.list || !browser || !browser->IsValid()) return nil;
  char* text = functions.list(browser->GetIdentifier());
  if (!text) return nil;
  NSData* data = [NSData dataWithBytes:text length:strlen(text)];
  functions.release(text);
  NSArray* actions = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
  return [actions isKindOfClass:NSArray.class] ? actions : nil;
}
// Every command of the enabled extensions in the browser's profile, as the engine lists them; nil when the engine lacks the
// command exports (an older CEF), so callers can tell "unavailable" from "no commands". Elements of the wrong shape are dropped.
NSArray* ExtensionCommands(CefRefPtr<CefBrowser> browser) {
  const auto& functions = ExtensionFunctions();
  if (!functions.commands || !browser || !browser->IsValid()) return nil;
  char* text = functions.commands(browser->GetIdentifier());
  if (!text) return nil;
  NSData* data = [NSData dataWithBytes:text length:strlen(text)];
  functions.release(text);
  NSArray* all = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
  if (![all isKindOfClass:NSArray.class]) return nil;
  NSMutableArray* kept = [NSMutableArray array];
  for (id item in all) {
    if ([item isKindOfClass:NSDictionary.class] && [item[@"id"] isKindOfClass:NSString.class] && [item[@"extName"] isKindOfClass:NSString.class] &&
        [item[@"command"] isKindOfClass:NSString.class]) [kept addObject:item];
  }
  return kept;
}
NSMutableDictionary<NSNumber*, NSString*>* pageTitles;
void* layoutConnection = nullptr;
bool primaryWindowClaimed = false;
bool restoreInitialPage = false;
std::set<int> startupPlaceholders;
// Record-less tabs kept alive so a window whose last page closed stays open on the empty-state cover (EmptyWindow.swift).
std::set<int> emptyPlaceholders;
NSMutableDictionary<NSNumber*, NSString*>* pageRecords;
NSMutableDictionary<NSNumber*, NSDictionary*>* lastMetadata;
std::set<int> explicitCloses;
std::set<int> initialLoads;
std::set<int> peerCloses;
std::set<int> canceledPeerCloses;
// When each page was last on screen (CFAbsoluteTime), for the idle sweep.
std::map<int, double> lastShown;
std::vector<CefRefPtr<CefBrowser>>* creationCollector = nullptr;
// metadataOnly: only saved page titles or addresses changed (every navigation); the windows redraw their sidebars but skip
// the per-page and split reconciliation a structural change needs.
void ScheduleWorkspaceRefresh(bool metadataOnly = false, NSString* origin = nil);
// Flare's blank-page loads use chrome://new-tab-page/ (chrome://newtab/ is refused for non-regular profile types and logs an
// error). Both spellings, and the untrusted frame's, still mean a blank tab when a page reports its address.
static BOOL IsNewTabAddress(NSString* url) {
  return url.length && (FlareLayoutIsChromiumNewTabAddress(url.UTF8String) || FlareLayoutIsStartPageAddress(url.UTF8String));
}
// Profiles: a Space whose profile differs from its window's opens in a window of that profile.
void HandOffSpace(NSString* space, CefRefPtr<CefBrowser> source);
// Opens a Chrome window in a profile's request context; it registers with Flare like any other window.
bool OpenProfileWindow(NSString* profile, CefRefPtr<CefBrowser> source, uint64_t blankToken = 0);
// A blank window's tab opens in the saved Default window and closes in the blank one.
bool MoveBlankTabToSavedWindow(FlareNativeShell* source, int identifier);
// Removes data folders of profiles deleted earlier. Runs before any profile context exists this launch.
void CleanUpDeletedProfiles();
// Removes one deleted profile's data folder now when no context of it was created this session, and returns the sentence to show.
NSString* RemoveDeletedProfileData(NSString* profile, NSString* name);
// Space (and nothing else yet) a window being opened for a profile should start on, keyed by profile ("" is Default).
NSMutableDictionary<NSString*, NSString*>* pendingHandoffs;
// Address a window opened by Open in New Window shows once it registers, keyed like pendingHandoffs.
NSMutableDictionary<NSString*, NSString*>* pendingOpenAddresses;
// A tab Flare made for an address (command bar, Duplicate, links): the address it must show. Without this, the redirect of
// the tab's blank landing page and its registration replaced the typed search with the blank page ("nothing happened").
NSMutableDictionary<NSNumber*, NSString*>* intendedAddresses;
// File ▸ New Blank Window: the window made for the request carries its claim number (FlareLayoutBlankRequest, ViewsHost tag), and
// only that window becomes the blank one. A Default window opened meanwhile is never taken for it.
// Chrome-style CEF loads a profile only from a folder directly under the data root (any other cache path silently
// becomes an off-the-record profile), so a Flare profile's data lives in <data root>/FlareProfile-<id>.
NSString* const ProfileFolderPrefix = @"FlareProfile-";
NSString* ProfileFolder(NSString* root, NSString* profile) {
  return [root stringByAppendingPathComponent:[ProfileFolderPrefix stringByAppendingString:profile]];
}
NSString* ProfileFromCachePath(const std::string& path) {
  NSString* name = [NSString stringWithUTF8String:path.c_str()].lastPathComponent;
  if (![name hasPrefix:ProfileFolderPrefix]) return nil;
  NSString* value = [name substringFromIndex:ProfileFolderPrefix.length];
  return [[NSUUID alloc] initWithUUIDString:value] ? value : nil;
}
// Chrome accepts New Window only after the first window has finished attaching. Retry briefly, then give up;
// unclaimed identities stay offered to the next normal window this launch.
void RestoreAdditionalWindows(CefRefPtr<CefBrowser> browser, int command, int remaining, int attempts) {
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 150 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
    if (!browser->IsValid()) return;
    if (!browser->GetHost()->CanExecuteChromeCommand(command)) {
      if (attempts > 0) RestoreAdditionalWindows(browser, command, remaining, attempts - 1);
      else fprintf(stderr, "Flare: additional windows could not be reopened\n");
      return;
    }
    browser->GetHost()->ExecuteChromeCommand(command, CEF_WOD_NEW_WINDOW);
    if (remaining > 1) RestoreAdditionalWindows(browser, command, remaining - 1, attempts);
  });
}
NSString* PageAddress(CefRefPtr<CefBrowser> browser) {
  auto frame = browser->GetMainFrame();
  return frame ? ([NSString stringWithUTF8String:frame->GetURL().ToString().c_str()] ?: @"") : @"";
}
bool IsWebAddress(NSString* value) {
  // nil or a non-string (an absent JSON field, a page with no record yet) is not an address; NSURLComponents throws on nil.
  if (![value isKindOfClass:NSString.class] || !value.length) return false;
  NSString* scheme = [NSURLComponents componentsWithString:value].scheme.lowercaseString;
  return [scheme isEqualToString:@"http"] || [scheme isEqualToString:@"https"];
}
// Applies Site Style CSS to one finished frame. The script checks the frame's own origin and only replaces the style
// nodes it created, so a table for another origin removes styles and applies nothing. It runs in the page's main
// world, after load. Site Style JavaScript is not applied here: it is registered at document start (SyncBoostScripts).
void ApplyBoostsToFrame(CefRefPtr<CefFrame> frame) {
  if (!layoutConnection || !frame || !frame->IsValid()) return;
  NSString* url = [NSString stringWithUTF8String:frame->GetURL().ToString().c_str()] ?: @"";
  if (!IsWebAddress(url)) return;
  NSData* data = [NSJSONSerialization dataWithJSONObject:@{@"operation":@"boostStyle",@"window":NSUUID.UUID.UUIDString,@"url":url} options:0 error:nil];
  char* text = FlareLayoutExecute(layoutConnection,static_cast<const uint8_t*>(data.bytes),data.length);
  if (!text) return;
  NSDictionary* reply = [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:text length:strlen(text)] options:0 error:nil];
  FlareLayoutFreeString(text);
  NSString* script = reply[@"script"];
  if ([script isKindOfClass:NSString.class]) frame->ExecuteJavaScript(FlareCountedScript(script.UTF8String), frame->GetURL(), 0);
}
// Every frame of the page, the main frame and (up to this many) subframes, each matched on its own address.
constexpr size_t kMaxBoostFrames = 128;
void ApplyBoosts(CefRefPtr<CefBrowser> browser) {
  if (!layoutConnection || !browser || !browser->IsValid()) return;
  std::vector<CefString> identifiers;
  browser->GetFrameIdentifiers(identifiers);
  if (identifiers.size() > kMaxBoostFrames) identifiers.resize(kMaxBoostFrames);
  for (const auto& identifier : identifiers) ApplyBoostsToFrame(browser->GetFrameByIdentifier(identifier));
}
}
@interface FlarePendingPage : NSObject {
@public CefRefPtr<CefBrowser> browser;
CefRefPtr<CefRequestContext> context;
}
@property(nonatomic, weak) NSWindow* window;
@property(nonatomic, weak) FlareNativeShell* requestOwner;
@property(nonatomic, copy) NSString* record;
@property(nonatomic, copy) NSString* workspace;
// Nonzero means this page was requested for a split. Bind it in its original
// Space without changing selection if that split is canceled or superseded.
@property(nonatomic) NSUInteger splitGeneration;
@end
@implementation FlarePendingPage
@end
@interface FlarePendingSplit : NSObject {
@public CefRefPtr<CefRequestContext> context;
}
@property(nonatomic) NSUInteger generation;
@property(nonatomic, weak) NSWindow* window;
@property(nonatomic, copy) NSString* source;
@property(nonatomic, copy) NSString* target;
@property(nonatomic, copy) NSArray<NSString*>* records;
@property(nonatomic, copy) NSString* workspace;
@property(nonatomic) FlareNativeSplitDirection direction;
@property(nonatomic) BOOL restoring;
// Split with a page from another Space: the page moved into this Space for the split, and this is the Space it came from.
// A split that ends without the page in a saved split group puts it back there.
@property(nonatomic, copy) NSString* adoptedRecord;
@property(nonatomic, copy) NSString* adoptedHome;
// Once an identifier is accepted, its disappearance cancels the split. Never
// replace a closed/retargeted page with another page that happens to share a URL.
@property(nonatomic, strong) NSMutableDictionary<NSString*, NSNumber*>* bindings;
@end
@implementation FlarePendingSplit
@end
namespace {
NSMutableDictionary<NSNumber*, FlarePendingPage*>* pendingPages;
}

// Interim native panel. Chromium keeps its original content root so its
// compositor receives the true client size. A final one-window layout still
// requires integration with Chromium's own window/view hierarchy.
@interface FlareSidebarGeometry : NSObject
@property(nonatomic, weak) NSWindow* host;
@property(nonatomic, weak) NSView* chrome;
@property(nonatomic, strong) NSView* sidebar;
@property(nonatomic, strong) NSPanel* panel;
@property(nonatomic) CGFloat sidebarWidth;
// In Flare's own Views window (--flare-tabbed-views) the sidebar sits inside the window over a reserved panel, so
// there is no separate panel and the window keeps its frame.
@property(nonatomic) BOOL embedded;
// Flare's toolbar visibility setting, applied to the reserved page bar (embedded windows only).
@property(nonatomic) BOOL pageBarHidden;
// Strips that move the window (embedded windows only): the top edge above the page card and the top of the sidebar.
@property(nonatomic, strong) NSView* topStrip;
@property(nonatomic, strong) NSView* sidebarStrip;
- (void)layoutDragStrips;
- (void)arrange;
// The width the sidebar is drawn at while it slides (embedded windows); `sidebarWidth` is always the target.
@property(nonatomic) CGFloat shownWidth;
// The sidebar width the page was last laid out beside (-1 before the first layout).
@property(nonatomic) CGFloat pageWidth;
@property(nonatomic, strong) NSTimer* slideTimer;
@property(nonatomic) BOOL slidePrimed;
// During a slide, the width the sidebar's contents stay laid out at (the wider end); -1 otherwise.
@property(nonatomic) CGFloat slideLayoutWidth;
// Full screen with the sidebar hidden fills the window with the page (embedded windows only).
@property(nonatomic) BOOL immersive;
@property(nonatomic, strong) NSMutableArray* fullScreenObservers;
- (void)applyImmersive;
// The slim top strip (TopStripView.swift) above the sidebar's view: revealed at the top edge in full screen with
// the sidebar hidden, and over the page bar with one address per pane while a split shows (embedded windows only).
@property(nonatomic, strong) NSView* stripView;
// The Create a Space panel covers the page: the strip stays away meanwhile.
@property(nonatomic) BOOL stripCovered;
- (void)syncStrip;
// The standard window buttons, centred on the strip's mid line while it carries them (CEF reads the title bar height once).
@property(nonatomic, strong) NSArray<NSValue*>* lightOrigins;
- (void)syncTrafficLights;
@end
@implementation FlareSidebarGeometry
// collapse and expand slide over 5 frames (62%, 86%, 95%, 99%, 100% of the distance at 16.7 ms steps, about
// 0.1 s, measured from a screen recording). Named so the curve is easy to tune.
static const CGFloat kSidebarSlideProgress[] = {0.62, 0.86, 0.95, 0.99, 1.0};
static const NSTimeInterval kSidebarSlideFrame = 1.0 / 60.0;
- (instancetype)init {
  if ((self = [super init])) { _pageWidth = -1; _slideLayoutWidth = -1; }
  return self;
}
- (void)showWidth:(CGFloat)width { [self showWidth:width pageWidth:width]; }
// Flare's frame (the sidebar's view) is drawn above the page, which shows through it, so while the sidebar slides it can
// pass over a page that keeps its wider size: the page and its renderer are resized when `pageWidth` changes, not on
// every frame of the slide (each resize is a relayout and repaint of the whole page).
- (void)showWidth:(CGFloat)width pageWidth:(CGFloat)pageWidth {
  _shownWidth = width;
  if (pageWidth != _pageWidth) {
    FlarePerfScope perf(6);  // runtime checks: each call resizes the page and its renderer
    _pageWidth = pageWidth;
    // The page's insets for the width it is laid out for go in first, so it moves once, straight to its final frame.
    [self applyPageChrome];
    FlareViewsHostSetSidebarWidth(_host, (int)pageWidth);
  }
  if (_sidebar) FlareSidebarSetSlideFrame((__bridge void*)_sidebar, width, _slideLayoutWidth);
  [self syncStrip];
  [self arrange];
}
// With the sidebar hidden the strip owns the chrome around the page: the page keeps clear of it (ViewsHost.mm) instead of
// running edge to edge under the traffic lights. The insets follow the width the page is laid out for, which differs from
// the drawn sidebar while it slides over the page.
- (void)applyPageChrome {
  if (!_embedded || !_stripView || !_host) return;
  const CGFloat page = _pageWidth >= 0 ? _pageWidth : _shownWidth;
  FlareTopStripSetWindow((__bridge void*)_stripView, MAX(0, page), (_host.styleMask & NSWindowStyleMaskFullScreen) != 0, _stripCovered);
  double top = 0, side = 0;
  if (!FlareTopStripPageInsets((__bridge void*)_stripView, &top, &side)) top = side = 0;
  FlareViewsHostSetHiddenSidebarChrome(_host, (int)ceil(top), (int)ceil(side));
  FlareViewsHostSetDeveloperBar(_host, (int)ceil(FlareTopStripDeveloperBar((__bridge void*)_stripView)));
}
- (void)syncStrip {
  if (!_embedded || !_stripView || !_host) return;
  [self applyPageChrome];
  // The strip itself is drawn for the sidebar as shown.
  const CGFloat page = _pageWidth >= 0 ? _pageWidth : _shownWidth;
  if (page != _shownWidth)
    FlareTopStripSetWindow((__bridge void*)_stripView, MAX(0, _shownWidth), (_host.styleMask & NSWindowStyleMaskFullScreen) != 0, _stripCovered);
  [self syncTrafficLights];
  __weak FlareSidebarGeometry* weakSelf = self;
  dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf syncTrafficLights]; });
}
- (void)syncTrafficLights {
  if (!_embedded || !_stripView || !_host) return;
  const BOOL fullScreen = (_host.styleMask & NSWindowStyleMaskFullScreen) != 0;
  double center = 0, originX = -1, pitch = 0;
  if (!FlareTopStripTrafficLights((__bridge void*)_stripView, fullScreen, &center, &originX, &pitch)) return;
  const NSWindowButton kinds[] = {NSWindowCloseButton, NSWindowMiniaturizeButton, NSWindowZoomButton};
  NSMutableArray<NSView*>* buttons = [NSMutableArray array];
  for (NSWindowButton kind : kinds) { NSView* button = [_host standardWindowButton:kind]; if (!button || !button.superview) return; [buttons addObject:button]; }
  // Remember where CEF put them first: the sidebar's placement keeps their x.
  if (!_lightOrigins) {
    NSMutableArray* saved = [NSMutableArray array];
    for (NSView* button in buttons) [saved addObject:[NSValue valueWithPoint:button.frame.origin]];
    _lightOrigins = saved;
  }
  for (NSUInteger i = 0; i < buttons.count; i++) {
    NSView* button = buttons[i];
    NSView* parent = button.superview;
    const CGFloat x = originX >= 0 ? originX + i * pitch : _lightOrigins[i].pointValue.x;
    // Window top-left y of the centre line to the parent's own coordinates (flipped or not).
    const NSPoint top = [parent convertPoint:NSMakePoint(0, _host.frame.size.height - center) fromView:nil];
    const CGFloat y = round(top.y - button.frame.size.height / 2);
    if (button.frame.origin.x != x || button.frame.origin.y != y) [button setFrameOrigin:NSMakePoint(x, y)];
  }
}
- (void)setStripCovered:(BOOL)covered { _stripCovered = covered; [self syncStrip]; }
- (void)slideFrom:(CGFloat)from to:(CGFloat)target step:(int)step {
  const int steps = (int)(sizeof(kSidebarSlideProgress) / sizeof(kSidebarSlideProgress[0]));
  const CGFloat width = step >= steps - 1 ? target : round(from + (target - from) * kSidebarSlideProgress[step]);
  _slideLayoutWidth = step >= steps - 1 ? -1 : MAX(from, target);
  // The page takes the larger of its two sizes for the whole slide (the narrower sidebar): a collapse gives the page its
  // final size on the first frame and the sidebar slides away over it; an expansion slides the sidebar in over the page,
  // which takes its final size on the last frame. One page resize per toggle, and the page's edge is never exposed.
  [self showWidth:width pageWidth:step >= steps - 1 ? target : MIN(from, target)];
  if (step >= steps - 1) { _slideTimer = nil; return; }
  __weak FlareSidebarGeometry* weakSelf = self;
  _slideTimer = [NSTimer scheduledTimerWithTimeInterval:kSidebarSlideFrame repeats:NO block:^(NSTimer*) {
    FlareSidebarGeometry* strongSelf = weakSelf;
    if (strongSelf && strongSelf.embedded) [strongSelf slideFrom:from to:target step:step + 1];
  }];
  [[NSRunLoop currentRunLoop] addTimer:_slideTimer forMode:NSRunLoopCommonModes];
}
- (void)setSidebarWidth:(CGFloat)width {
  if (!_host || width == _sidebarWidth) return;
  if (_embedded) {
    const CGFloat from = _shownWidth;
    [_slideTimer invalidate]; _slideTimer = nil; _slideLayoutWidth = -1;
    _sidebarWidth = width;
    // The first width set while the window is built is not a toggle; later ones on a visible window slide.
    const BOOL animate = _slidePrimed && _host.visible && !NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion
                         && ((_host.styleMask & NSWindowStyleMaskFullScreen) == 0) && from != width;
    _slidePrimed = YES;
    if (animate) {
      [self applyImmersive];
      [self slideFrom:from to:width step:0];
    } else {
      [self showWidth:width];
      [self applyImmersive];
    }
    return;
  }
  NSRect frame = _host.frame;
  CGFloat change = width - _sidebarWidth;
  if (frame.size.width - change < _host.minSize.width) return;
  frame.origin.x += change;
  frame.size.width -= change;
  _sidebarWidth = width;
  [_host setFrame:frame display:YES];
  if (width) {
    if (_panel.parentWindow != _host) [_host addChildWindow:_panel ordered:NSWindowAbove];
    [_panel orderWindow:NSWindowAbove relativeTo:_host.windowNumber];
  } else {
    [_host removeChildWindow:_panel];
    [_panel orderOut:nil];
  }
  [self arrange];
}
// Immersive is full screen with the sidebar hidden, as in the WebKit app; leaving either restores Flare's frame.
- (void)applyImmersive {
  if (!_embedded || !_host) return;
  const BOOL fullScreen = (_host.styleMask & NSWindowStyleMaskFullScreen) != 0;
  _immersive = fullScreen && _sidebarWidth == 0;
  FlareViewsHostSetImmersive(_host, _immersive);
  [self layoutDragStrips];
  if (_sidebar) FlareSidebarSetFullScreen((__bridge void*)_sidebar, fullScreen);
  [self syncStrip];
}
// The strips are siblings of the SwiftUI view in the window's frame view, above it: that view hands every point of the page
// area to Chromium and a subview of it is never hit. Frame view coordinates have a bottom-left origin.
- (void)layoutDragStrips {
  NSView* frameView = _sidebar.superview;
  if (!frameView || !_topStrip) return;
  const CGFloat height = frameView.bounds.size.height, width = frameView.bounds.size.width;
  const CGFloat left = _sidebarWidth > 0 ? _sidebarWidth : 0;
  // In immersive full screen the page meets the window edges, so nothing above it may take clicks.
  _topStrip.hidden = _immersive;
  // The strip fills the 5 pt gap above the page card (ChromiumWindowMetrics.inset) and never reaches the page bar's buttons.
  // With the sidebar hidden the page meets the window edge, so the strip over it is kept thin (the window can still be moved).
  const CGFloat stripHeight = _sidebarWidth > 0 ? 5 : 6;
  _topStrip.frame = NSMakeRect(left, height - stripHeight, MAX(0, width - left), stripHeight);
  _sidebarStrip.hidden = _sidebarWidth <= 0;
  _sidebarStrip.frame = NSMakeRect(80, height - 38, MAX(0, _sidebarWidth - 80 - 44), 38);
}
- (void)setPageBarHidden:(BOOL)hidden {
  // Always handed to the views host (which ignores an unchanged value): a saved "hidden" read before the host had registered
  // this window was recorded here but never applied, and the equality check then skipped every later refresh.
  _pageBarHidden = hidden;
  if (_embedded && _host) FlareViewsHostSetPageBar(_host, !hidden);
}
- (void)arrange {
  if (self.embedded) {
    // Flare's frame covers the whole window; the page shows through it (see FlareSidebarSetWindowFrame).
    NSView* frameView = self.sidebar.superview;
    if (frameView && !NSEqualRects(frameView.bounds, self.sidebar.frame)) self.sidebar.frame = frameView.bounds;
    return;
  }
  if (!self.host || !self.sidebarWidth) return;
  NSRect frame = self.host.frame;
  frame.origin.x -= self.sidebarWidth;
  frame.size.width = self.sidebarWidth;
  if (!NSEqualRects(frame, self.panel.frame)) [self.panel setFrame:frame display:YES];
}
- (void)dealloc {
  [_slideTimer invalidate];
  for (id token in _fullScreenObservers) [NSNotificationCenter.defaultCenter removeObserver:token];
  if (_embedded) { [_sidebar removeFromSuperview]; [_stripView removeFromSuperview]; [_topStrip removeFromSuperview]; [_sidebarStrip removeFromSuperview]; return; }
  [_host removeChildWindow:_panel];
  [_panel close];
}
@end

@class FlareNativeShell;
@interface FlareSidebarActions : NSObject
@property(nonatomic, weak) FlareNativeShell* shell;
// True for the Library's own box: its rows hand off to the standalone panels the Library cannot host, so they must not route back.
@property(nonatomic) BOOL fromLibrary;
@end
@implementation FlareSidebarActions
@end
static void HandleSwiftSidebarAction(const char* request, void* context);
// Menu, palette and sidebar entries open the single Library on a section; the standalone windows remain for what it cannot host.
static void ShowArchiveWindow(CefRefPtr<CefBrowser> browser);
static void ShowDownloadsWindow(CefRefPtr<CefBrowser> browser);
static void ShowBoostsWindow();
static bool ShowLibraryFor(CefRefPtr<CefBrowser> browser, const char* section);
// ⌘S (Toggle Sidebar's binding) and ⌃S toggle the sidebar before the page sees them (see InstallSidebarKeys).
static void InstallSidebarKeys();
// Runtime checks: the top strip's state, or null in a window without one.
static id TopStripState(NSView* strip) {
  if (!strip) return NSNull.null;
  char* text = FlareTopStripDescribe((__bridge void*)strip);
  if (!text) return NSNull.null;
  id state = [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:text length:strlen(text)] options:0 error:nil];
  free(text);
  return state ?: NSNull.null;
}
// The Library's action boxes, one per layout window. Kept for the app's life (a closed window only clears `shell`), so a
// Library that outlives its window never calls through a freed context.
static NSMutableDictionary<NSString*, FlareSidebarActions*>* libraryActionBoxes;

// Borderless windows refuse key status by default, which left the sidebar's text fields (Space, folder and profile
// names) unable to receive typing. With becomesKeyOnlyIfNeeded the panel still takes the keyboard only for those.
@interface FlareSidebarPanel : NSPanel
@end
@implementation FlareSidebarPanel
- (BOOL)canBecomeKeyWindow { return YES; }
@end

// Moves the window from parts of Flare's frame that have no controls (Flare's own window has no title bar).
@interface FlareWindowDragStrip : NSView
@end
@implementation FlareWindowDragStrip
- (BOOL)mouseDownCanMoveWindow { return YES; }
- (void)mouseDown:(NSEvent*)event {
  if (event.clickCount == 2) [self.window performZoom:nil];
  else {
    // Tracked here rather than handed to the system, so a frameless window moves for any event source.
    NSWindow* window = self.window; const NSPoint start = NSEvent.mouseLocation, origin = window.frame.origin;
    while (NSEvent* next = [window nextEventMatchingMask:NSEventMaskLeftMouseDragged | NSEventMaskLeftMouseUp untilDate:NSDate.distantFuture inMode:NSEventTrackingRunLoopMode dequeue:YES]) {
      if (next.type == NSEventTypeLeftMouseUp) break;
      const NSPoint now = NSEvent.mouseLocation;
      [window setFrameOrigin:NSMakePoint(origin.x + now.x - start.x, origin.y + now.y - start.y)];
    }
  }
}
@end

// Set once a quit has started closing pages: pages closing one after another move the browser focus, and that must not
// be saved as the window's selection (the next launch would select another pane of a split).
static BOOL quitInProgress = NO;
// A selected page being closed hands the selection to its neighbour first (closeIdentifier). If its "Leave site?" dialog is
// answered Stay, the page it was is selected again: otherwise the kept page sits behind another tab's selection, and the next
// ⌘W closes that other tab. Browser identifier → the kept page's record.
static NSMutableDictionary<NSNumber*, NSString*>* closeReturns;
@interface FlareNativeShell : NSObject {
  std::vector<CefRefPtr<CefBrowser>> browsers_;
  // The page the last Flare-created tab opened in (createNativePageForRecord), for openInNewTab.
  CefRefPtr<CefBrowser> lastCreated_;
  // Saved UUIDs own identity. These small opaque wire keys live only in this window.
  std::map<std::string, uint64_t> nestedKeys_;
  uint64_t nextNestedKey_;
  uint64_t resizeObserver_;
}
@property(nonatomic, weak) NSWindow* window;
@property(nonatomic, strong) FlareSidebarGeometry* container;
@property(nonatomic) int focused;
@property(nonatomic, strong) NSView* swiftSidebar;
// Flare's find bar in the attached-panel layout (a small window over the page); Flare's own window draws it in its SwiftUI frame.
@property(nonatomic, strong) FlarePanelFinder* attachedFinder;
@property(nonatomic, copy) NSString* layoutWindow;
@property(nonatomic, strong) NSDictionary* workspaceReply;
// The Create a Space panel covers the page card (SidebarBridge.h, newSpaceChanged): the page keeps no keyboard focus meanwhile.
@property(nonatomic) BOOL pageCovered;
- (void)newSpaceChanged:(BOOL)open;
@property(nonatomic, copy) NSString* workspaceProblem;
@property(nonatomic) BOOL layoutAttempted;
@property(nonatomic) BOOL closingWindow;
// A blank window (File ▸ New Blank Window): a Default-profile window that never registers with the layout owner, so
// neither it nor its tabs are saved. Its pages are ordinary Default pages (history, cookies, downloads).
@property(nonatomic) BOOL blank;
@property(nonatomic) NSUInteger splitGeneration;
@property(nonatomic, strong) FlarePendingSplit* pendingSplit;
// Open N Tabs in Split View: the records still to add after the pair being opened, the page each joins, and the first
// page, which is shown at the end as in the WebKit app. Ends with the first failure or cancellation.
@property(nonatomic, strong) NSMutableArray<NSString*>* splitChain;
@property(nonatomic, copy) NSString* splitChainLast;
@property(nonatomic, copy) NSString* splitChainFirst;
@property(nonatomic, copy) NSString* restoreSplitRecord;
@property(nonatomic, strong) NSMutableDictionary<NSString*, NSDictionary*>* appliedSplitGroups;
@property(nonatomic, strong) NSMutableDictionary<NSString*, NSArray<NSNumber*>*>* appliedSplitMembers;
// The extension actions last shown in Flare's page bar, and the timer that notices badge and icon changes.
@property(nonatomic, copy) NSArray* extensionActions;
@property(nonatomic) uint64_t storeRequest;
@property(nonatomic) NSUInteger storeGeneration;
@property(nonatomic, strong) NSTimer* extensionTimer;
/// Pause the extension poll while Flare is not the active app, and resume it on return.
@property(nonatomic, strong) NSArray* extensionTimerObservers;
// The last snapshot handed to the sidebar and strip: an identical one is not decoded again by either.
@property(nonatomic, strong) NSData* lastSentSnapshot;
@property(nonatomic) BOOL refreshQueued;
// The extension popup anchor last registered with the engine (cef-patches 0015) as "browser x,y,w,h" so an unchanged one is not
// sent again, and the last real button rectangle (window coordinates, top-left origin) with the window width it was seen at.
@property(nonatomic, copy) NSString* sentPopupAnchor;
@property(nonatomic) NSRect popupButtonRect;
@property(nonatomic) CGFloat popupButtonWindowWidth;
// The media row last published to this window's sidebar (page, title, playing, muted, hasVideo), or nil.
@property(nonatomic, strong) NSDictionary* mediaRow;
// The pages whose sidebar rows offer a mute button, as last published (runtime checks).
@property(nonatomic, strong) NSArray* muteRows;
// The page Flare's find bar last searched (0 when none) and the text, so the search can be ended on that page and a
// repeated ⌘F restarts at the current match instead of moving on.
@property(nonatomic) int findBrowser;
@property(nonatomic, copy) NSString* findText;
// Chromium's last complete answer for that search: {count, ordinal}, or nil before one arrives.
@property(nonatomic, copy) NSArray<NSNumber*>* findAnswer;
- (instancetype)initWithWindow:(NSWindow*)window;
- (void)changed:(CefRefPtr<CefBrowser>)browser;
- (void)removed:(int)identifier;
- (void)focus:(int)identifier;
- (BOOL)empty;
- (NSInteger)rowCount;
- (BOOL)isPrivateWindow;
// Private and blank windows keep no layout: nothing of theirs reaches the owner.
- (BOOL)savesNothing;
// The Flare profile of this window's pages; nil is Default.
- (NSString*)profileID;
- (NSArray<NSNumber*>*)identifiers;
- (NSArray<NSDictionary*>*)nativeOwners;
- (void)selectIdentifier:(int)identifier;
- (void)closeIdentifier:(int)identifier;
- (void)performChromeCommand:(const char*)name;
- (void)findRequest:(NSDictionary*)action;
- (void)navigateTo:(NSString*)typed;
- (void)paletteQuery:(NSString*)query suggestions:(NSArray*)suggestions;
- (void)openInNewTab:(NSString*)typed;
- (void)runExtension:(NSString*)identifier rect:(NSRect)rect;
- (void)runExtensionCommand:(NSString*)identifier command:(NSString*)command;
- (void)newTab:(id)sender;
// Before a page closes: keeps a placeholder tab in a saved window that would otherwise lose its last page. NO when the
// close is the placeholder itself, which has nothing to close.
- (BOOL)keepWindowOpenBeforeClosing:(int)identifier;
- (BOOL)showsEmptyWindow;
- (void)retireEmptyPlaceholders;
- (void)createNativePageForRecord:(NSString*)record workspace:(NSString*)workspace;
- (CefRefPtr<CefBrowser>)createNativePageForRecord:(NSString*)record workspace:(NSString*)workspace splitGeneration:(NSUInteger)generation;
- (void)beginSplitSource:(NSString*)source target:(NSString*)target direction:(FlareNativeSplitDirection)direction;
- (void)reconcilePendingSplit;
- (BOOL)applyNestedSplit:(FlarePendingSplit*)intent target:(CefRefPtr<CefBrowser>)target;
- (void)cancelPendingSplit:(NSString*)message;
- (void)cancelPendingSplitForIdentifier:(int)identifier;
- (void)cancelPendingSplitForRecord:(NSString*)record;
- (NSDictionary*)pendingSplitSnapshot;
- (NSDictionary*)nestedSplitSnapshot;
- (void)reconcileNativeSplits;
- (void)observeNestedResize;
- (void)stopObservingNestedResize;
- (void)persistNestedResize;
- (void)restoreRequestedSplit;
- (void)separateSplitForRecord:(NSString*)record;
- (CefRefPtr<CefBrowser>)selectedBrowser;
- (void)openAddressInNewTab:(NSString*)address;
- (CefRefPtr<CefBrowser>)browserWithIdentifier:(int)identifier;
- (void)syncPopupAnchor;
- (void)clearPopupAnchor;
- (NSDictionary*)layout:(NSString*)operation fields:(NSDictionary*)fields;
- (void)syncWorkspace:(CefRefPtr<CefBrowser>)browser;
- (void)refreshWorkspace;
- (void)refreshNow;
- (void)selectRecord:(NSString*)record;
- (void)openRecords:(NSArray*)records;
- (void)selectSpace:(NSString*)workspace;
- (void)workspaceAction:(NSDictionary*)action;
- (NSString*)deleteProfileNow:(NSString*)profile name:(NSString*)name;
- (void)showLibrarySection:(NSString*)section;
- (void)beginNewSpace;
- (NSDictionary*)liveAddresses:(NSArray*)records;
- (void)confirmedClose:(int)identifier;
- (void)navigationFinished:(int)identifier;
- (void)reconcileMissingPages;
- (void)unloadIdentifier:(int)identifier;
- (void)collectLivePages:(NSMutableArray*)found now:(double)now;
- (BOOL)selectedBrowserBoundTo:(NSString*)record;
- (NSArray*)recordBindings;
@end

static NSDictionary* WindowlessLayout(NSDictionary* fields);
namespace { NSDictionary* SiteScopeFields(CefRefPtr<CefBrowser> browser); }
static bool RestoreArchivedFromPanel(const char* record, void* context);
static void SyncSiteNotifications(const char* origin, const char* value, const char* profile, bool isPrivate);
static void NotificationClicked(int32_t browser, const char* id);
static void InstallNotifications(CefRefPtr<CefBrowser> browser);
static void RefreshNotificationPermission(CefRefPtr<CefBrowser> browser);
static void ReleaseDownloadCallbacks();
static NSString* NotificationOrigin(CefRefPtr<CefBrowser> browser);
static void ReleaseTranslation();
static void ApplyMedia(CefRefPtr<CefBrowser> browser);
static void ForgetMedia(int identifier);
// Pages that carry the web notification bridge.
static std::set<int> notificationPages;
// Pages that have reported media since launch; the sidebar asks the layout for a media row only while this is not empty.
static std::set<int> mediaPages;
// Pages Flare put into Picture in Picture when they were left; each leaves it when selected again.
static std::set<int> autoPipPages;
static void AutoPictureInPicture(CefRefPtr<CefBrowser> leaving, CefRefPtr<CefBrowser> arriving);
// Layout requests that depend on the window's own settings: its profile's choices apply (private windows use Flare's).
static NSMutableDictionary* RequestFor(FlareNativeShell* shell, NSDictionary* fields) {
  NSMutableDictionary* request = [fields mutableCopy];
  if (!shell) return request;
  if (shell.isPrivateWindow) request[@"isPrivate"] = @YES;
  else if (NSString* profile = [shell profileID]) request[@"profile"] = profile;
  return request;
}
// The sidebar's saved width (Flare's setting, 220-380); the WebKit app's default when the layout cannot say.
static CGFloat SavedSidebarWidth() {
  NSNumber* width = WindowlessLayout(@{@"operation":@"sidebarWidth"})[@"sidebarWidth"];
  return [width isKindOfClass:NSNumber.class] && width.doubleValue >= 220 && width.doubleValue <= 380 ? width.doubleValue : 240;
}
static void BoostsChanged();
static void SyncBoostScripts(CefRefPtr<CefBrowser> browser, bool runNow);
static void ApplyThemeVariables(CefRefPtr<CefBrowser> browser, bool clear);
static void ApplyThemeVariablesToAll(bool clear);
static bool ShowBoostEditorFor(CefRefPtr<CefBrowser> browser);
static bool ShowBoostEditorForRecord(NSString* record, CefRefPtr<CefBrowser> selected);
// The page address each browser last reported site icons for.
static std::map<int, std::string> faviconPages;
// Icons Chromium reported while the main frame's address was not yet a web address; replayed once it is (finished navigation).
static std::map<int, NSArray<NSString*>*> faviconPending;
static void BoostPickPageChanged(CefRefPtr<CefBrowser> browser);
static void BoostPickBrowserClosed(int identifier);
@implementation FlareNativeShell
- (instancetype)initWithWindow:(NSWindow*)window {
  if ((self = [super init])) {
    nextNestedKey_ = 1;
    self.appliedSplitGroups = [NSMutableDictionary dictionary];
    self.appliedSplitMembers = [NSMutableDictionary dictionary];
    self.window = window;
    NSView* original = window.contentView;
    if (!original) return nil;
    FlareSidebarGeometry* container = [[FlareSidebarGeometry alloc] init];
    container.host = window;
    container.chrome = original;
    // The page card never draws a system focus ring around Chromium's content view.
    original.focusRingType = NSFocusRingTypeNone;
    container.embedded = FlareViewsHostOwnsWindow(window);
    FlareSidebarActions* actions = [[FlareSidebarActions alloc] init];
    actions.shell = self;
    void* view = FlareSidebarCreate((__bridge void*)actions, HandleSwiftSidebarAction);
    if (!view) return nil;
    self.swiftSidebar = (__bridge_transfer NSView*)view;
    NSPanel* panel = nil;
    if (container.embedded) {
      // Flare's own window: the SwiftUI view covers the whole window in its frame view, above Chromium's content
      // view (whose page layer covered views placed inside it) and below the window buttons.
      NSView* frameView = original.superview;
      NSView* buttons = [window standardWindowButton:NSWindowCloseButton];
      while (buttons && buttons.superview != frameView) buttons = buttons.superview;
      self.swiftSidebar.frame = frameView.bounds;
      self.swiftSidebar.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
      if (buttons) [frameView addSubview:self.swiftSidebar positioned:NSWindowBelow relativeTo:buttons];
      else [frameView addSubview:self.swiftSidebar positioned:NSWindowAbove relativeTo:original];
      container.sidebar = self.swiftSidebar;
      FlareSidebarSetWindowFrame(view, SavedSidebarWidth());
      // Entering or leaving full screen changes whether the page fills the window.
      container.fullScreenObservers = [NSMutableArray array];
      __weak FlareSidebarGeometry* weakContainer = container;
      for (NSNotificationName name in @[NSWindowDidEnterFullScreenNotification, NSWindowDidExitFullScreenNotification])
        [container.fullScreenObservers addObject:[NSNotificationCenter.defaultCenter addObserverForName:name object:window queue:nil
          usingBlock:^(NSNotification*) { [weakContainer applyImmersive]; }]];
      // CEF's layout puts the buttons back on a resize or a full screen change: place them again now and once its pass is done.
      for (NSNotificationName name in @[NSWindowDidResizeNotification, NSWindowDidEnterFullScreenNotification, NSWindowDidExitFullScreenNotification])
        [container.fullScreenObservers addObject:[NSNotificationCenter.defaultCenter addObserverForName:name object:window queue:nil
          usingBlock:^(NSNotification*) {
            [weakContainer syncTrafficLights];
            dispatch_async(dispatch_get_main_queue(), ^{ [weakContainer syncTrafficLights]; });
          }]];
      // The top of the sidebar beside the window buttons, and the strip above the page card, move the window.
      FlareWindowDragStrip* sidebarTop = [[FlareWindowDragStrip alloc] initWithFrame:NSZeroRect];
      sidebarTop.autoresizingMask = NSViewMinYMargin;
      sidebarTop.identifier = @"flare-drag-sidebar";
      FlareWindowDragStrip* top = [[FlareWindowDragStrip alloc] initWithFrame:NSZeroRect];
      top.autoresizingMask = NSViewMinYMargin | NSViewWidthSizable;
      top.identifier = @"flare-drag-top";
      for (NSView* strip in @[sidebarTop, top]) {
        if (buttons) [frameView addSubview:strip positioned:NSWindowBelow relativeTo:buttons];
        else [frameView addSubview:strip positioned:NSWindowAbove relativeTo:self.swiftSidebar];
      }
      container.sidebarStrip = sidebarTop;
      container.topStrip = top;
      // The top strip sits just above the sidebar's view and below the drag strips and window buttons; it shares the
      // sidebar's action box, so its actions arrive in HandleSwiftSidebarAction.
      if (void* strip = FlareTopStripCreate((__bridge void*)actions, HandleSwiftSidebarAction)) {
        NSView* stripView = (__bridge_transfer NSView*)strip;
        stripView.frame = frameView.bounds;
        stripView.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
        [frameView addSubview:stripView positioned:NSWindowAbove relativeTo:self.swiftSidebar];
        container.stripView = stripView;
        // The page is laid out for the saved sidebar width from the start: syncing the strip at width 0 laid it out once with
        // the hidden-sidebar insets, and again a moment later when the width was set.
        container.shownWidth = SavedSidebarWidth();
        [container syncStrip];
      }
      InstallSidebarKeys();
      // Badges and icons change without a navigation (an ad blocker's count, an extension enabled elsewhere).
      if (ExtensionFunctions().list) {
        __weak FlareNativeShell* weakSelf = self;
        self.extensionTimer = [NSTimer scheduledTimerWithTimeInterval:2 repeats:YES block:^(NSTimer*) {
          FlareNativeShell* shell = weakSelf;
          // Only the window in front polls; background windows catch up on their next refresh.
          if (!shell || !shell.window.isVisible || !shell.window.isKeyWindow) return;
          NSArray* actions = ExtensionActions([shell selectedBrowser]);
          if (![actions ?: @[] isEqual:shell.extensionActions ?: @[]]) [shell refresh];
          [shell reconcileNativeSplits];
        }];
        // Lets macOS batch the wake-ups with other timers; a badge a fraction of a second late is fine.
        self.extensionTimer.tolerance = 0.5;
        // No key window while another app is active, so the poll would only wake up to return: park it until Flare is back.
        NSTimer* poll = self.extensionTimer;
        __weak NSTimer* weakPoll = poll;
        NSNotificationCenter* center = NSNotificationCenter.defaultCenter;
        self.extensionTimerObservers = @[
          [center addObserverForName:NSApplicationDidResignActiveNotification object:nil queue:NSOperationQueue.mainQueue
                          usingBlock:^(NSNotification*) { weakPoll.fireDate = NSDate.distantFuture; }],
          [center addObserverForName:NSApplicationDidBecomeActiveNotification object:nil queue:NSOperationQueue.mainQueue
                          usingBlock:^(NSNotification*) { weakPoll.fireDate = [NSDate dateWithTimeIntervalSinceNow:0.1]; }],
        ];
        if (!NSApp.isActive) poll.fireDate = NSDate.distantFuture;
      }
    } else {
      NSVisualEffectView* sidebar = [[NSVisualEffectView alloc] initWithFrame:NSMakeRect(0,0,240,window.frame.size.height)];
      sidebar.material = NSVisualEffectMaterialSidebar;
      sidebar.identifier = @"flare-chromium-sidebar";
      panel = [[FlareSidebarPanel alloc] initWithContentRect:NSMakeRect(0,0,240,window.frame.size.height)
        styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel
        backing:NSBackingStoreBuffered defer:NO];
      panel.releasedWhenClosed = NO;
      panel.becomesKeyOnlyIfNeeded = YES;
      panel.hidesOnDeactivate = NO;
      panel.hasShadow = YES;
      panel.collectionBehavior = NSWindowCollectionBehaviorFullScreenAuxiliary;
      sidebar.blendingMode = NSVisualEffectBlendingModeBehindWindow;
      sidebar.frame = panel.contentView.bounds;
      sidebar.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
      panel.contentView = sidebar;
      self.swiftSidebar.frame = sidebar.bounds;
      self.swiftSidebar.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
      [sidebar addSubview:self.swiftSidebar];
      container.sidebar = sidebar;
    }
    container.panel = panel;
    self.container = container;
    container.sidebarWidth = SavedSidebarWidth();
    [container arrange];
    [container layoutDragStrips];
    fprintf(stderr, container.embedded ? "Flare: native sidebar embedded in the views window\n"
                                       : "Flare: native sidebar panel attached\n");
  }
  return self;
}
- (void)dealloc {
  [self stopObservingNestedResize];
  FlareWebStoreCancelCallback(_storeRequest);
  [_extensionTimer invalidate];
  for (id observer in _extensionTimerObservers) [NSNotificationCenter.defaultCenter removeObserver:observer];
  if (layoutConnection && self.layoutWindow) [self layout:@"closeWindow" fields:@{}];
}
- (NSInteger)rowCount { return browsers_.size(); }
- (void)changed:(CefRefPtr<CefBrowser>)browser {
  for (auto& existing : browsers_) {
    if (existing->IsSame(browser)) { [self syncWorkspace:browser]; [self refresh]; return; }
  }
  // A page moved here from a saved window leaves its record behind, unloaded; this window saves nothing.
  if (self.blank) { [pageRecords removeObjectForKey:@(browser->GetIdentifier())]; [lastMetadata removeObjectForKey:@(browser->GetIdentifier())]; }
  browsers_.push_back(browser);
  lastShown.try_emplace(browser->GetIdentifier(), CFAbsoluteTimeGetCurrent());
  [self observeNestedResize];
  [self syncWorkspace:browser];
  [self refresh];
}
- (void)removed:(int)identifier {
  [self cancelPendingSplitForIdentifier:identifier];
  if (lastCreated_ && lastCreated_->GetIdentifier() == identifier) lastCreated_ = nullptr;
  const auto before = browsers_.size();
  browsers_.erase(std::remove_if(browsers_.begin(), browsers_.end(), [identifier](const auto& b) {
    return b->GetIdentifier() == identifier;
  }), browsers_.end());
  // Every page event asks each other window to drop the page (it may have moved here); only a window that held it redraws.
  if (browsers_.size() != before) [self refresh];
}
- (BOOL)empty { return browsers_.empty(); }
- (BOOL)isPrivateWindow {
  return !browsers_.empty() && browsers_.front()->GetHost()->GetRequestContext()->GetCachePath().empty();
}
- (BOOL)savesNothing { return self.blank || self.isPrivateWindow; }
- (NSString*)profileID {
  if (browsers_.empty()) return nil;
  return ProfileFromCachePath(browsers_.front()->GetHost()->GetRequestContext()->GetCachePath().ToString());
}
- (NSArray<NSNumber*>*)identifiers {
  NSMutableArray* identifiers = [NSMutableArray array];
  for (const auto& browser : browsers_) [identifiers addObject:@(browser->GetIdentifier())];
  return identifiers;
}
- (NSArray<NSDictionary*>*)nativeOwners {
  NSMutableArray* owners = [NSMutableArray array];
  for (const auto& browser : browsers_) {
    NSWindow* owner = FlareNativeWindowForBrowser(browser);
    [owners addObject:@{@"id":@(browser->GetIdentifier()),@"window":owner ? @(owner.windowNumber) : NSNull.null}];
  }
  return owners;
}
// Page events arrive in bursts (loading, address, title, load end, focus), often several per run-loop turn: the sidebar is
// rebuilt once, after the burst, rather than once per event.
- (void)refresh {
  if (self.refreshQueued) return;
  self.refreshQueued = YES;
  __weak FlareNativeShell* weakSelf = self;
  dispatch_async(dispatch_get_main_queue(), ^{
    FlareNativeShell* shell = weakSelf;
    if (!shell) return;
    shell.refreshQueued = NO;
    [shell refreshNow];
  });
}
- (void)refreshNow {
  FlarePerfScope perf(3);
  NSDictionary<NSString*, NSString*>* pageWorkspaces = nil;
  if (self.layoutWindow) {
    NSMutableArray<NSString*>* records = [NSMutableArray array];
    for (const auto& browser : browsers_) {
      if (NSString* record = pageRecords[@(browser->GetIdentifier())]) [records addObject:record];
    }
    if (records.count) {
      // Which Space each page is in changes only with a structural layout change, never with a title or address (every
      // refresh of a page event): answers are kept until the layout's generation moves.
      static NSMutableDictionary<NSString*, NSDictionary*>* cache;
      static uint64_t cacheGeneration = UINT64_MAX;
      const uint64_t generation = FlareLayoutGenerationValue();
      if (!cache || generation != cacheGeneration || cache.count > 64) { cache = [NSMutableDictionary dictionary]; cacheGeneration = generation; }
      NSString* key = [records componentsJoinedByString:@","];
      pageWorkspaces = cache[key];
      if (!pageWorkspaces) {
        pageWorkspaces = [self layout:@"pageWorkspaces" fields:@{@"ids":records}][@"pageWorkspaces"];
        if ([pageWorkspaces isKindOfClass:NSDictionary.class]) cache[key] = pageWorkspaces;
      }
    }
  }
  NSString* currentWorkspace = self.workspaceReply[@"workspace"];
  NSMutableArray* rows = [NSMutableArray array];
  [self retireEmptyPlaceholders];
  const BOOL emptyWindow = [self showsEmptyWindow];
  for (const auto& browser : browsers_) {
    NSString* record = pageRecords[@(browser->GetIdentifier())];
    NSString* workspace = record ? pageWorkspaces[record] : nil;
    if (workspace && ![workspace isEqual:currentWorkspace]) continue;
    if (emptyPlaceholders.contains(browser->GetIdentifier()) && !record) continue;  // the empty window's placeholder has no row
    NSString* url = PageAddress(browser);
    NSMutableDictionary* row = [@{@"id":@(browser->GetIdentifier()),@"title":pageTitles[@(browser->GetIdentifier())] ?: @"New Tab",
      @"displayHost":[NSURLComponents componentsWithString:url].host ?: @"",@"url":url ?: @"",@"loading":@(browser->IsLoading()),@"canSave":@(IsWebAddress(url)),
      @"canGoBack":@(browser->CanGoBack()),@"canGoForward":@(browser->CanGoForward())} mutableCopy];
    if (workspace) { row[@"record"] = record; row[@"workspace"] = workspace; }
    [rows addObject:row];
  }
  NSMutableDictionary* state = [@{@"pages":rows,@"selected":@(self.focused),@"isPrivate":@(self.isPrivateWindow),@"isBlank":@(self.blank)} mutableCopy];
  // The empty state also covers a Space with no open page (a new Space, or one whose tabs were all closed) while the
  // window still holds pages of other Spaces: their page, or a blank one, would otherwise show behind this Space's sidebar.
  if (emptyWindow || (rows.count == 0 && self.layoutWindow && !self.isPrivateWindow && !self.blank)) state[@"emptyWindow"] = @YES;
  // Media in a page that is not on screen: the layout owner picks the page; Chromium's own tab mute and the title come from here.
  self.mediaRow = nil; self.muteRows = @[];
  if (!mediaPages.empty()) {
    NSMutableArray* all = [NSMutableArray array];
    for (const auto& browser : browsers_) [all addObject:@(browser->GetIdentifier())];
    // One request answers both: the player to show (the visible page excluded) and every page playing audio.
    NSDictionary* mediaReply = WindowlessLayout(@{@"operation":@"mediaPlayer",@"browsers":all,@"visibleBrowsers":@[@(self.focused)]});
    NSDictionary* player = mediaReply[@"media"];
    NSNumber* chosen = [player isKindOfClass:NSDictionary.class] ? player[@"browser"] : nil;
    // Rows of pages playing audio (or muted by the person) carry a mute button, as WebKit's tab rows do.
    NSArray* playing = mediaReply[@"playingBrowsers"];
    for (NSMutableDictionary* row in rows) {
      row[@"playing"] = @([playing isKindOfClass:NSArray.class] && [playing containsObject:row[@"id"]]);
      auto muted = [self browserWithIdentifier:[row[@"id"] intValue]];
      row[@"muted"] = @(muted && muted->GetHost()->IsAudioMuted());
    }
    NSMutableArray* offered = [NSMutableArray array];
    for (NSDictionary* row in rows) if ([row[@"playing"] boolValue] || [row[@"muted"] boolValue]) [offered addObject:@{@"id":row[@"id"],@"playing":row[@"playing"],@"muted":row[@"muted"]}];
    self.muteRows = offered;
    for (const auto& browser : browsers_) {
      if (!chosen || browser->GetIdentifier() != chosen.intValue) continue;
      self.mediaRow = @{@"browser":chosen,@"title":pageTitles[chosen] ?: @"",@"playing":player[@"playing"] ?: @NO,
                        @"muted":@(browser->GetHost()->IsAudioMuted()),@"hasVideo":player[@"hasVideo"] ?: @NO};
    }
    if (self.mediaRow) state[@"media"] = self.mediaRow;
  }
  if (self.workspaceReply[@"sidebar"]) state[@"workspaceLayout"] = self.workspaceReply[@"sidebar"];
  if (self.workspaceProblem) state[@"problem"] = self.workspaceProblem;
  id toolbarVisible = self.workspaceReply[@"sidebar"][@"toolbarVisible"];
  if (self.container.embedded && [toolbarVisible isKindOfClass:NSNumber.class]) self.container.pageBarHidden = ![toolbarVisible boolValue];
  if (self.container.embedded) {
    NSArray* actions = ExtensionActions([self selectedBrowser]);
    self.extensionActions = actions;
    if (actions) state[@"extensions"] = actions;
  }
  // Page Tools' Settings rows: the selected web page's saved permissions from the layout owner's store (the same answers
  // Site Settings shows), and whether its Developer Tools are open.
  if (auto selected = [self selectedBrowser]; selected && selected->IsValid()) {
    NSString* address = PageAddress(selected);
    if (layoutConnection && IsWebAddress(address)) {
      NSMutableDictionary* request = [@{@"operation":@"sitePermissions",@"url":address} mutableCopy];
      [request addEntriesFromDictionary:SiteScopeFields(selected)];
      NSDictionary* site = WindowlessLayout(request)[@"sitePermissions"];
      if ([site isKindOfClass:NSDictionary.class]) {
        NSMutableDictionary* kept = [NSMutableDictionary dictionary];
        for (NSString* key in @[@"origin", @"camera", @"microphone", @"notifications", @"geolocation"])
          if ([site[key] isKindOfClass:NSString.class]) kept[key] = site[key];
        state[@"sitePermissions"] = kept;
      }
    }
    state[@"developerToolsOpen"] = @(selected->GetHost()->HasDevTools());
  }
  // The top strip places one address per split pane from the engine's split tree (asked only while the Space has a split).
  NSArray* splitGroups = self.workspaceReply[@"sidebar"][@"splitGroups"];
  if (self.container.stripView && [splitGroups isKindOfClass:NSArray.class] && splitGroups.count) {
    NSDictionary* nested = [self nestedSplitSnapshot];
    if ([nested[@"status"] intValue] == 0 && [nested[@"nodes"] isKindOfClass:NSArray.class]) state[@"splitPanes"] = nested[@"nodes"];
  }
  NSData* snapshot = [NSJSONSerialization dataWithJSONObject:state options:0 error:nil];
  // Most refreshes (a title or loading flip elsewhere, a timer) produce the same bytes: skip the two full Swift decodes.
  if (snapshot && [snapshot isEqualToData:self.lastSentSnapshot]) { [self.container syncStrip]; [self syncPopupAnchor]; return; }
  self.lastSentSnapshot = snapshot;
  if (self.container.stripView && !FlareTopStripUpdate((__bridge void*)self.container.stripView,static_cast<const uint8_t*>(snapshot.bytes),snapshot.length))
    fprintf(stderr,"Flare: top strip snapshot was refused\n");
  [self.container syncStrip];  // the full-screen strip setting arrives with the snapshot
  if (!FlareSidebarUpdate((__bridge void*)self.swiftSidebar,static_cast<const uint8_t*>(snapshot.bytes),snapshot.length))
    fprintf(stderr,"Flare: SwiftUI sidebar snapshot was refused\n");
  [self syncPopupAnchor];
}
- (void)focus:(int)identifier {
  // Picture in Picture follows the selection: a playing video goes to it when its tab is left, and comes back when selected.
  if (self.focused && self.focused != identifier && !self.closingWindow && ![self paneOfSplitWith:self.focused and:identifier])
    AutoPictureInPicture([self browserWithIdentifier:self.focused], [self browserWithIdentifier:identifier]);
  // The page leaving the screen starts its idle clock; the one arriving restarts its own.
  const double shown = CFAbsoluteTimeGetCurrent();
  if (self.focused && lastShown.contains(self.focused)) lastShown[self.focused] = shown;
  lastShown[identifier] = shown;
  self.focused = identifier;
  NSString* record = pageRecords[@(identifier)];
  if (self.layoutWindow && record && !creationCollector && !quitInProgress && !initialLoads.contains(identifier)) {
    NSDictionary* info = [self layout:@"pageInfo" fields:@{@"id":record}][@"page"];
    if (info) {
      NSString* workspace = info[@"workspace"];
      if (![self.workspaceReply[@"workspace"] isEqual:workspace]) [self layout:@"selectWorkspace" fields:@{@"id":workspace}];
      if (![self.workspaceReply[@"selectedPage"] isEqual:record]) [self layout:@"selectTab" fields:@{@"id":record}];
    }
  }
  [self refresh];
}
- (CefRefPtr<CefBrowser>)browserWithIdentifier:(int)identifier {
  for (auto& browser : browsers_) if (browser->GetIdentifier() == identifier) return browser;
  return nullptr;
}
// Two pages of one applied split are both on screen: neither is "left" when focus moves between them.
- (BOOL)paneOfSplitWith:(int)first and:(int)second {
  for (NSString* group in self.appliedSplitMembers.allKeys) {
    NSArray<NSNumber*>* members = self.appliedSplitMembers[group];
    if ([members containsObject:@(first)] && [members containsObject:@(second)]) return YES;
  }
  return NO;
}
- (CefRefPtr<CefBrowser>)selectedBrowser {
  for (auto& browser : browsers_) if (browser->GetIdentifier() == self.focused) return browser;
  return browsers_.empty() ? nullptr : browsers_.front();
}
- (BOOL)keepWindowOpenBeforeClosing:(int)identifier {
  if (emptyPlaceholders.contains(identifier) && browsers_.size() == 1) return NO;
  if (!self.layoutWindow || creationCollector || !self.window) return YES;
  std::vector<int32_t> live, closing;
  for (const auto& browser : browsers_) {
    const int id = browser->GetIdentifier();
    if (!browser->IsValid() || browser->IsPopup()) continue;
    live.push_back(id);
    if (id == identifier || explicitCloses.contains(id) || peerCloses.contains(id)) closing.push_back(id);
  }
  if (!FlareWindowNeedsPlaceholder(live.data(), (int32_t)live.size(), closing.data(), (int32_t)closing.size(),
                                   !self.savesNothing, self.closingWindow, quitInProgress)) return YES;
  std::vector<CefRefPtr<CefBrowser>> created;
  creationCollector = &created;
  [self performChromeCommand:"IDC_NEW_TAB"];
  creationCollector = nullptr;
  if (created.size() == 1 && created.front()->IsValid()) {
    startupPlaceholders.insert(created.front()->GetIdentifier());
    emptyPlaceholders.insert(created.front()->GetIdentifier());
  }
  return YES;
}
- (BOOL)showsEmptyWindow {
  int placeholders = 0, recorded = 0;
  for (const auto& browser : browsers_) {
    const int id = browser->GetIdentifier();
    if (emptyPlaceholders.contains(id) && !pageRecords[@(id)]) placeholders++;
    else if (pageRecords[@(id)] && !explicitCloses.contains(id) && !peerCloses.contains(id)) recorded++;
  }
  return FlareEmptyWindowShows(placeholders, recorded);
}
// A placeholder is retired once the window has a real page again, or when it became one itself (it has a record).
- (void)retireEmptyPlaceholders {
  std::vector<int> retire;
  int recorded = 0, placeholders = 0;
  for (const auto& browser : browsers_) {
    const int id = browser->GetIdentifier();
    const bool leaving = explicitCloses.contains(id) || peerCloses.contains(id);
    if (!emptyPlaceholders.contains(id)) { if (pageRecords[@(id)] && !leaving) recorded++; continue; }
    if (pageRecords[@(id)]) { emptyPlaceholders.erase(id); recorded++; } else placeholders++;
  }
  if (!FlareEmptyWindowRetires(placeholders, recorded)) return;
  for (const auto& browser : browsers_) {
    const int id = browser->GetIdentifier();
    if (emptyPlaceholders.contains(id) && !pageRecords[@(id)]) retire.push_back(id);
  }
  for (int id : retire) { emptyPlaceholders.erase(id); [self unloadIdentifier:id]; }
}
- (void)newTab:(id)sender {
  if (!self.layoutWindow || creationCollector) { [self performChromeCommand:"IDC_NEW_TAB"]; return; }
  [self createNativePageForRecord:nil workspace:self.workspaceReply[@"workspace"]];
}
- (void)createNativePageForRecord:(NSString*)record workspace:(NSString*)workspace {
  [self createNativePageForRecord:record workspace:workspace splitGeneration:0];
}
- (CefRefPtr<CefBrowser>)createNativePageForRecord:(NSString*)record workspace:(NSString*)workspace splitGeneration:(NSUInteger)generation {
  if (creationCollector || !workspace || self.closingWindow || !self.window) {
    self.workspaceProblem = @"Wait for the current page to open, then try again."; [self refresh]; return nullptr;
  }
  auto source = [self selectedBrowser];
  if (!source || !source->IsValid()) { self.workspaceProblem = @"This window has no page available to open another tab."; return nullptr; }
  auto context = source->GetHost()->GetRequestContext();
  // Page creation owns deduplication. Repeated selection and split requests
  // share the same exact pending CEF page, even before it acquires a window.
  if (record) for (FlarePendingPage* pending in pendingPages.allValues) {
    if (pending.window == self.window && [pending.record isEqual:record]) {
      if (pending->browser->IsValid() && pending->context->IsSame(context)) return pending->browser;
      self.workspaceProblem = @"The page that was opening is no longer available."; return nullptr;
    }
  }
  std::vector<CefRefPtr<CefBrowser>> created;
  creationCollector = &created;
  [self performChromeCommand:"IDC_NEW_TAB"];
  creationCollector = nullptr;
  if (created.size() != 1) { self.workspaceProblem = @"The new page could not be identified. Its saved address was not loaded."; [self refresh]; return nullptr; }
  auto browser = created.front();
  if (!browser->IsValid() || browser->IsPopup() || !browser->GetHost()->GetRequestContext()->IsSame(context)) {
    self.workspaceProblem = @"The new page did not use this window's browsing context."; [self refresh]; return nullptr;
  }
  lastCreated_ = browser;
  // The new tab goes to the saved page's address, never Flare's start page: Chromium's new-tab navigation is redirected
  // asynchronously and would otherwise land after (and replace) the saved address (Peek's Open as Tab, Quick Window, a
  // saved tab opened for the first time since launch).
  if (record) {
    NSString* address = [self layout:@"pageInfo" fields:@{@"id":record}][@"page"][@"url"];
    if ([address isKindOfClass:NSString.class] && IsWebAddress(address)) {
      if (!intendedAddresses) intendedAddresses = [NSMutableDictionary dictionary];
      intendedAddresses[@(browser->GetIdentifier())] = address;
    }
  }
  FlarePendingPage* pending = [[FlarePendingPage alloc] init];
  pending->browser = browser; pending->context = context;
  pending.window = self.window; pending.requestOwner = self; pending.record = record; pending.workspace = workspace; pending.splitGeneration = generation;
  pendingPages[@(browser->GetIdentifier())] = pending;
  if (FlareNativeWindowForBrowser(browser) == self.window) [self changed:browser];
  else self.workspaceProblem = @"Opening page…";
  [self refresh];
  return browser;
}
// Whether a saved split group of the layout snapshot `splits` has `record` as one of its panes.
static bool SplitsContainRecord(NSDictionary* splits, NSString* record) {
  std::function<bool(NSDictionary*)> contains = [&](NSDictionary* node) {
    if ([node[@"tab"] isEqual:record]) return true;
    for (NSDictionary* child in node[@"branch"][@"children"]) if (contains(child)) return true;
    return false;
  };
  for (NSDictionary* group in splits[@"groups"]) if (contains(group[@"root"])) return true;
  return false;
}
// A page that moved into this Space for a split that did not happen goes back to the Space it came from. The layout is
// asked first: a page that ended up in a saved split stays where the split put it.
- (void)returnAdoptedRecord:(NSString*)record home:(NSString*)home {
  if (!record || !home) return;
  NSDictionary* now = [self layout:@"snapshot" fields:nil];
  if (![now[@"ok"] boolValue] || SplitsContainRecord(now[@"splits"], record)) return;
  NSDictionary* moved = [self layout:@"move" fields:@{@"id":record,@"target":home}];
  if (![moved[@"ok"] boolValue]) return;
  ScheduleWorkspaceRefresh();
}
- (void)cancelPendingSplit:(NSString*)message {
  if (!self.pendingSplit) return;
  FlarePendingSplit* ended = self.pendingSplit;
  NSString* adopted = ended.adoptedRecord, *home = ended.adoptedHome;
  ended.adoptedRecord = nil;
  self.pendingSplit = nil;
  self.splitChain = nil; self.splitChainLast = nil; self.splitChainFirst = nil;
  self.splitGeneration++;
  if (message) self.workspaceProblem = message;
  [self returnAdoptedRecord:adopted home:home];
}
- (void)cancelPendingSplitForRecord:(NSString*)record {
  FlarePendingSplit* intent = self.pendingSplit;
  if (record && [intent.records containsObject:record])
    [self cancelPendingSplit:@"Split canceled because one of its pages closed or moved. Pages already opened remain available."];
}
- (void)cancelPendingSplitForIdentifier:(int)identifier {
  FlarePendingSplit* intent = self.pendingSplit;
  if (!intent) return;
  NSNumber* key = @(identifier);
  if ([intent.bindings.allValues containsObject:key]) {
    [self cancelPendingSplit:@"Split canceled because one of its pages closed or moved. Pages already opened remain available."];
    return;
  }
  bool ownsIdentifier = pendingPages[key].window == self.window;
  for (const auto& browser : browsers_) if (browser->GetIdentifier() == identifier) ownsIdentifier = true;
  if (ownsIdentifier) [self cancelPendingSplitForRecord:pageRecords[key] ?: pendingPages[key].record];
}
- (NSDictionary*)pendingSplitSnapshot {
  FlarePendingSplit* intent = self.pendingSplit;
  if (!intent) return nil;
  return @{@"generation":@(intent.generation),@"source":intent.source,@"target":intent.target,
           @"workspace":intent.workspace,@"direction":@(static_cast<int>(intent.direction)),@"bindings":intent.bindings};
}
// Observe only groups this window successfully applied. An ordinary selected
// tab is not evidence that another group's saved tree should be discarded.
- (void)observeNestedResize {
  if (resizeObserver_ || self.closingWindow) return;
  for (const auto& browser : browsers_) {
    if (!browser->IsValid() || FlareNativeWindowForBrowser(browser) != self.window) continue;
    __weak FlareNativeShell* weakSelf = self;
    FlareNestedSplitObserve(browser, [weakSelf] {
      FlareNativeShell* shell = weakSelf;
      if (shell && !shell.closingWindow) [shell persistNestedResize];
    }, resizeObserver_);
    break;
  }
}
- (void)stopObservingNestedResize {
  if (!resizeObserver_) return;
  CefRefPtr<CefBrowser> live;
  for (const auto& browser : browsers_)
    if (browser->IsValid() && FlareNativeWindowForBrowser(browser) == self.window) { live = browser; break; }
  // The registry disables callbacks before calling the engine, including when
  // no browser can resolve the closing window. Keep the token for cleanup retry.
  if (!FlareNestedSplitUnobserve(live, resizeObserver_)) resizeObserver_ = 0;
}
- (void)persistNestedResize {
  if (self.closingWindow || self.pendingSplit) return;
  NSDictionary* fresh = [self layout:@"snapshot" fields:nil];
  if (![fresh[@"ok"] boolValue]) return;
  for (NSString* groupID in self.appliedSplitGroups.allKeys) {
    NSDictionary* baseline = self.appliedSplitGroups[groupID];
    if (![baseline[@"workspaceID"] isEqual:fresh[@"workspace"]]) continue;
    NSDictionary* current = nil;
    for (NSDictionary* candidate in fresh[@"splits"][@"groups"])
      if ([candidate[@"id"] isEqual:groupID]) { current = candidate; break; }
    if (![current isEqual:baseline]) continue;
    CefRefPtr<CefBrowser> member;
    for (const auto& browser : browsers_)
      if ([self.appliedSplitMembers[groupID] containsObject:@(browser->GetIdentifier())] &&
          browser->IsValid() && FlareNativeWindowForBrowser(browser) == self.window) { member = browser; break; }
    if (!member) continue;
    FlareNestedSnapshot observed;
    if (FlareNestedSplitInspect(member, observed) || !observed.count) continue;
    std::vector<FlareSplitNodeV2> rollback(observed.nodes.begin(), observed.nodes.begin() + observed.count);
    NSMutableArray<NSDictionary*>* changes = [NSMutableArray array];
    std::set<uint32_t> visited;
    std::set<int> leaves;
    std::function<bool(NSDictionary*, uint32_t)> match = [&](NSDictionary* node, uint32_t index) {
      if (index >= observed.count || !visited.insert(index).second) return false;
      const auto& native = observed.nodes[index];
      NSString* identity = node[@"tab"] ?: node[@"branch"][@"id"];
      if (![identity isKindOfClass:NSString.class]) return false;
      auto key = nestedKeys_.find(identity.UTF8String);
      if (key == nestedKeys_.end() || native.key != key->second) return false;
      if (node[@"tab"]) {
        if (native.child_count || native.browser_id <= 0 || !leaves.insert(native.browser_id).second) return false;
        CefRefPtr<CefBrowser> live;
        for (const auto& browser : browsers_)
          if ([pageRecords[@(browser->GetIdentifier())] isEqual:identity]) {
            if (live) return false;
            live = browser;
          }
        return live && live->IsValid() && live->GetIdentifier() == native.browser_id &&
          FlareNativeWindowForBrowser(live) == self.window &&
          !explicitCloses.contains(native.browser_id) && !peerCloses.contains(native.browser_id);
      }
      NSDictionary* branch = node[@"branch"];
      NSArray* children = branch[@"children"]; NSArray* prior = branch[@"weights"];
      if (native.browser_id || native.child_count != children.count || children.count < 2 ||
          children.count > 4 || prior.count != children.count ||
          native.axis != ([branch[@"axis"] isEqual:@"vertical"] ? 1u : 0u)) return false;
      NSMutableArray* weights = [NSMutableArray array];
      bool changed = false;
      for (NSUInteger child = 0; child < children.count; ++child) {
        double weight = native.weights[child]; double old = [prior[child] doubleValue];
        if (!std::isfinite(weight) || weight <= 0 || !std::isfinite(old) || old <= 0 ||
            !match(children[child], native.children[child])) return false;
        [weights addObject:@(weight)]; changed |= weight != old;
        rollback[index].weights[child] = old;
      }
      if (changed) [changes addObject:@{@"id":branch[@"id"], @"weights":weights}];
      return true;
    };
    if (!match(baseline[@"root"], 0) || visited.size() != observed.count || !changes.count) continue;
    NSDictionary* expected = baseline;
    for (NSDictionary* change in changes) {
      NSDictionary* result = [self layout:@"setSplitWeights" fields:@{
        @"id":change[@"id"], @"weights":change[@"weights"], @"expectedGroup":expected}];
      if (![result[@"ok"] boolValue]) {
        uint64_t generation = 0;
        int32_t status = FlareNestedSplitApply(member, observed.generation, rollback, generation);
        FlareNestedSnapshot confirmed;
        bool restored = !status && !FlareNestedSplitInspect(member, confirmed) && confirmed.generation == generation && confirmed.count == rollback.size();
        if (restored) for (uint32_t i = 0; i < confirmed.count; ++i) {
          const auto& actual = confirmed.nodes[i]; const auto& wanted = rollback[i];
          restored &= actual.key == wanted.key && actual.browser_id == wanted.browser_id &&
            actual.axis == wanted.axis && actual.child_count == wanted.child_count;
          for (uint32_t c = 0; c < wanted.child_count; ++c)
            restored &= actual.children[c] == wanted.children[c] && actual.weights[c] == wanted.weights[c];
        }
        self.workspaceProblem = restored ? @"The divider position could not be saved. Its previous position was restored."
          : @"The divider position could not be saved, and the native layout could not be confirmed restored.";
        ScheduleWorkspaceRefresh();
        return;
      }
      NSDictionary* saved = nil;
      for (NSDictionary* candidate in result[@"splits"][@"groups"])
        if ([candidate[@"id"] isEqual:groupID]) { saved = candidate; break; }
      if (!saved) { self.workspaceProblem = @"The saved divider position could not be confirmed."; ScheduleWorkspaceRefresh(); return; }
      self.appliedSplitGroups[groupID] = saved;
      expected = saved;
      // Subsequent branch failures restore the already committed baseline.
      std::function<void(NSDictionary*, uint32_t)> update = [&](NSDictionary* node, uint32_t index) {
        NSArray* children = node[@"branch"][@"children"];
        NSArray* weights = node[@"branch"][@"weights"];
        for (NSUInteger c = 0; c < children.count; ++c) {
          rollback[index].weights[c] = [weights[c] doubleValue];
          update(children[c], rollback[index].children[c]);
        }
      };
      update(saved[@"root"], 0);
    }
    ScheduleWorkspaceRefresh();
  }
}
- (void)reconcileNativeSplits {
  [self observeNestedResize];
  if (!FlareNestedSplitAvailable() || self.closingWindow || self.pendingSplit) return;
  for (NSString* groupID in self.appliedSplitMembers.allKeys) {
    NSDictionary* saved = nil;
    for (NSDictionary* group in self.workspaceReply[@"splits"][@"groups"])
      if ([group[@"id"] isEqual:groupID]) { saved = group; break; }
    if (!saved) { [self.appliedSplitGroups removeObjectForKey:groupID]; [self.appliedSplitMembers removeObjectForKey:groupID]; continue; }
    if (![saved[@"workspaceID"] isEqual:self.workspaceReply[@"workspace"]] ||
        ![saved isEqual:self.appliedSplitGroups[groupID]]) continue;
    CefRefPtr<CefBrowser> member;
    for (const auto& browser : browsers_) if ([self.appliedSplitMembers[groupID] containsObject:@(browser->GetIdentifier())]) { member = browser; break; }
    if (!member) continue; // Closing callbacks own saved-page removal.
    FlareNestedSnapshot snapshot;
    if (FlareNestedSplitInspect(member, snapshot) || snapshot.count) continue;
    NSDictionary* result = [self layout:@"clearSplit" fields:@{@"id":groupID, @"expectedSplits":self.workspaceReply[@"splits"]}];
    if ([result[@"ok"] boolValue]) { [self.appliedSplitGroups removeObjectForKey:groupID]; [self.appliedSplitMembers removeObjectForKey:groupID]; ScheduleWorkspaceRefresh(); }
  }
}
- (void)restoreRequestedSplit {
  NSString* record = self.restoreSplitRecord;
  if (!record || self.pendingSplit || !FlareNestedSplitAvailable() || self.closingWindow) return;
  self.restoreSplitRecord = nil;
  NSDictionary* group = nil;
  NSMutableArray* records = [NSMutableArray array];
  std::function<void(NSDictionary*)> leaves = [&](NSDictionary* node) {
    if (node[@"tab"]) [records addObject:node[@"tab"]];
    for (NSDictionary* child in node[@"branch"][@"children"]) leaves(child);
  };
  for (NSDictionary* candidate in self.workspaceReply[@"splits"][@"groups"]) {
    [records removeAllObjects]; leaves(candidate[@"root"]);
    if ([records containsObject:record]) { group = candidate; break; }
  }
  if (!group || ![group[@"workspaceID"] isEqual:self.workspaceReply[@"workspace"]] || records.count < 2) return;
  if ([self.appliedSplitGroups[group[@"id"]] isEqual:group]) return;
  auto browser = [self selectedBrowser];
  if (!browser || !browser->IsValid()) return;
  FlarePendingSplit* intent = [[FlarePendingSplit alloc] init];
  intent.generation = ++self.splitGeneration; intent.window = self.window; intent.restoring = YES;
  intent.target = record; intent.source = [records[0] isEqual:record] ? records[1] : records[0];
  intent.records = [records copy]; intent.workspace = group[@"workspaceID"];
  intent->context = browser->GetHost()->GetRequestContext(); intent.bindings = [NSMutableDictionary dictionary];
  for (const auto& live : browsers_) {
    NSString* id = pageRecords[@(live->GetIdentifier())];
    if ([records containsObject:id]) {
      if (intent.bindings[id]) { self.workspaceProblem = @"More than one live page has this saved identity."; return; }
      intent.bindings[id] = @(live->GetIdentifier());
    }
  }
  self.pendingSplit = intent;
  __weak FlareNativeShell* weakSelf = self;
  NSUInteger generation = intent.generation;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 30 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
    FlareNativeShell* shell = weakSelf;
    if (shell.pendingSplit.generation != generation) return;
    [shell cancelPendingSplit:@"The saved split could not finish opening. Its pages remain available."]; [shell refresh];
  });
  ScheduleWorkspaceRefresh();
}
// Splits belong to Spaces, but the native split belongs to the window. After a Space is selected or created the window must
// show that Space's own page: with a saved split group of this Space around that page, its layout is restored (selecting the
// page does it); otherwise any native split the page is still in is cleared, so none of the previous Space's panes remain.
// The saved layouts are never touched here: the previous Space's group stays in the document and returns when its page is
// selected again. Safe to repeat; a new Space's first page may not exist yet, so callers run it again after a delay.
- (void)alignNativeSplitWithSpace {
  if (self.closingWindow || self.pendingSplit || !self.layoutWindow) return;
  NSString* workspace = self.workspaceReply[@"workspace"];
  NSString* wanted = self.workspaceReply[@"selectedPage"];
  if (![workspace isKindOfClass:NSString.class] || ![wanted isKindOfClass:NSString.class]) return;
  CefRefPtr<CefBrowser> shown;
  for (const auto& browser : browsers_)
    if (browser->IsValid() && [pageRecords[@(browser->GetIdentifier())] isEqual:wanted]) { shown = browser; break; }
  if (!shown) return;
  auto current = [self selectedBrowser];
  if (!current || current->GetIdentifier() != shown->GetIdentifier()) { [self selectIdentifier:shown->GetIdentifier()]; }
  if (!FlareNestedSplitAvailable()) return;
  FlareNestedSnapshot snapshot;
  if (FlareNestedSplitInspect(shown, snapshot) || !snapshot.count) return;  // not in a native split
  std::function<bool(NSDictionary*)> contains = [&](NSDictionary* node) {
    if ([node[@"tab"] isEqual:wanted]) return true;
    for (NSDictionary* child in node[@"branch"][@"children"]) if (contains(child)) return true;
    return false;
  };
  for (NSDictionary* group in self.workspaceReply[@"splits"][@"groups"])
    if ([group[@"workspaceID"] isEqual:workspace] && contains(group[@"root"])) {
      self.restoreSplitRecord = wanted; ScheduleWorkspaceRefresh();
      return;
    }
  // The page is in no split of this Space: forget that this window applied the old group, then clear it natively.
  NSMutableArray<NSString*>* stale = [NSMutableArray array];
  for (NSString* groupID in self.appliedSplitMembers.allKeys)
    if ([self.appliedSplitMembers[groupID] containsObject:@(shown->GetIdentifier())]) [stale addObject:groupID];
  for (NSString* groupID in stale) { [self.appliedSplitGroups removeObjectForKey:groupID]; [self.appliedSplitMembers removeObjectForKey:groupID]; }
  uint64_t generation = 0;
  if (FlareNestedSplitClear(shown, snapshot.generation, generation)) fprintf(stderr, "Flare: the previous Space's split could not be cleared\n");
  else fprintf(stderr, "Flare: the previous Space's split cleared for this Space\n");
}
- (void)alignNativeSplitWithSpaceSoon {
  __weak FlareNativeShell* weakSelf = self;
  for (NSNumber* delay in @[@0.25, @1.0, @2.5])
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay.doubleValue * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ [weakSelf alignNativeSplitWithSpace]; });
}
- (void)separateSplitForRecord:(NSString*)record {
  if (!FlareNestedSplitAvailable()) { self.workspaceProblem = @"This engine cannot separate a saved split yet."; [self refresh]; return; }
  [self cancelPendingSplit:nil];
  [self layout:@"snapshot" fields:nil];
  NSDictionary* saved = nil;
  std::function<bool(NSDictionary*)> contains = [&](NSDictionary* node) {
    if ([node[@"tab"] isEqual:record]) return true;
    for (NSDictionary* child in node[@"branch"][@"children"]) if (contains(child)) return true;
    return false;
  };
  for (NSDictionary* group in self.workspaceReply[@"splits"][@"groups"])
    if (contains(group[@"root"])) { saved = group; break; }
  CefRefPtr<CefBrowser> browser;
  for (const auto& live : browsers_) if ([pageRecords[@(live->GetIdentifier())] isEqual:record]) { browser = live; break; }
  FlareNestedSnapshot before;
  int32_t status = FlareNestedSplitInspect(browser, before);
  uint64_t generation = 0;
  if (!status && before.count) status = FlareNestedSplitClear(browser, before.generation, generation);
  if (status) { self.workspaceProblem = @"The native split could not be separated. Its saved layout was not changed."; [self refresh]; return; }
  if (saved) {
    NSDictionary* result = [self layout:@"clearSplit" fields:@{@"id":saved[@"id"], @"expectedSplits":self.workspaceReply[@"splits"]}];
    if (![result[@"ok"] boolValue]) {
      uint64_t restored = 0;
      int32_t rollback = before.count ? FlareNestedSplitApply(browser, generation, std::vector<FlareSplitNodeV2>(before.nodes.begin(), before.nodes.begin() + before.count), restored) : 0;
      if (rollback) self.workspaceProblem = [self.workspaceProblem stringByAppendingString:@" The native layout could not be restored."];
      [self refresh]; return;
    }
    [self.appliedSplitGroups removeObjectForKey:saved[@"id"]]; [self.appliedSplitMembers removeObjectForKey:saved[@"id"]];
  }
  self.workspaceProblem = nil;
  ScheduleWorkspaceRefresh(); [self refresh];
}
- (NSDictionary*)nestedSplitSnapshot {
  BOOL available = FlareNestedSplitAvailable();
  FlareNestedSnapshot snapshot;
  auto browser = [self selectedBrowser];
  int32_t status = available ? FlareNestedSplitInspect(browser, snapshot) : 2;
  NSMutableArray* nodes = [NSMutableArray array];
  if (!status) for (uint32_t i = 0; i < snapshot.count; i++) {
    const auto& node = snapshot.nodes[i];
    NSMutableArray* children = [NSMutableArray array]; NSMutableArray* weights = [NSMutableArray array];
    for (uint32_t j = 0; j < node.child_count; j++) { [children addObject:@(node.children[j])]; [weights addObject:@(node.weights[j])]; }
    [nodes addObject:@{@"key":[NSString stringWithFormat:@"%llu", (unsigned long long)node.key],
      @"browser":@(node.browser_id), @"axis":@(node.axis), @"children":children, @"weights":weights}];
  }
  return @{@"available":@(available), @"status":@(status), @"generation":[NSString stringWithFormat:@"%llu", (unsigned long long)snapshot.generation],
    @"count":@(snapshot.count), @"active":@(snapshot.active), @"nodes":nodes,
    @"saved":self.workspaceReply[@"splits"] ?: NSNull.null};
}
- (void)beginSplitSource:(NSString*)source target:(NSString*)target direction:(FlareNativeSplitDirection)direction {
  [self cancelPendingSplit:nil];
  if (FlareNestedSplitAvailable()) { [self layout:@"snapshot" fields:nil]; [self reconcileNativeSplits]; }
  if (!FlareNativeSplitAvailable()) {
    self.workspaceProblem = [NSString stringWithUTF8String:FlareNativeSplitResultMessage(FlareNativeSplitResult::kUnsupported)];
    [self refresh]; return;
  }
  auto browser = [self selectedBrowser];
  if (!browser || !browser->IsValid() || !self.window || self.closingWindow) {
    self.workspaceProblem = @"The window is no longer available for a split."; [self refresh]; return;
  }
  FlarePendingSplit* intent = [[FlarePendingSplit alloc] init];
  intent.generation = ++self.splitGeneration;
  intent.window = self.window; intent.source = source; intent.target = target;
  intent.workspace = self.workspaceReply[@"workspace"]; intent.direction = direction;
  intent.records = @[source, target];
  intent->context = browser->GetHost()->GetRequestContext();
  intent.bindings = [NSMutableDictionary dictionary];
  self.pendingSplit = intent;
  // Capture already-open identities now, before the queued reconciliation. A
  // close between this action and that task must cancel rather than reopen.
  for (const auto& live : browsers_) {
    NSString* record = pageRecords[@(live->GetIdentifier())];
    if ([record isEqual:source] || [record isEqual:target]) {
      if (intent.bindings[record]) { [self cancelPendingSplit:@"More than one live page has this saved identity. Choose a single page before splitting."]; [self refresh]; return; }
      intent.bindings[record] = @(live->GetIdentifier());
    }
  }
  self.workspaceProblem = @"Opening pages for Split View…";
  ScheduleWorkspaceRefresh();
  // Attachment has no completion deadline in CEF. Bound the user's request,
  // without destroying any page if CEF attaches it after this deadline.
  __weak FlareNativeShell* weakSelf = self;
  NSUInteger generation = intent.generation;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 30 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
    FlareNativeShell* shell = weakSelf;
    if (shell.pendingSplit.generation != generation) return;
    [shell cancelPendingSplit:@"Split canceled because a page did not become ready. Pages already opened remain available."];
    [shell refresh];
  });
  [self refresh];
}
// Continues Open N Tabs in Split View after one pair joined (`ok`) or the split ended without joining.
- (void)advanceSplitChain:(BOOL)ok {
  NSString* next = self.splitChain.firstObject;
  NSString* first = self.splitChainFirst, *previous = self.splitChainLast;
  if (!ok || !next) {
    self.splitChain = nil; self.splitChainLast = nil; self.splitChainFirst = nil;
    if (ok && first) [self selectRecord:first];
    return;
  }
  [self.splitChain removeObjectAtIndex:0];
  NSMutableArray* rest = self.splitChain; NSString* chainFirst = first;
  [self beginSplitSource:next target:previous direction:FlareNativeSplitDirection::kRight];
  if (self.pendingSplit) { self.splitChain = rest; self.splitChainFirst = chainFirst; self.splitChainLast = next; }
  else { self.splitChain = nil; self.splitChainFirst = nil; self.splitChainLast = nil; }
}
- (void)reconcilePendingSplit {
  FlarePendingSplit* intent = self.pendingSplit;
  if (!intent) return;
  if (intent.generation != self.splitGeneration || !self.window || self.closingWindow || intent.window != self.window) {
    [self cancelPendingSplit:@"Split canceled because its window closed."]; return;
  }
  if (![intent.workspace isEqual:self.workspaceReply[@"workspace"]]) {
    [self cancelPendingSplit:@"Split canceled because you changed Spaces. Pages already opened remain available."]; [self refresh]; return;
  }
  // A Space can be reassigned to another Profile by another window. The fresh
  // snapshot is the assignment authority, not a cache-path guess for the Space.
  NSDictionary* origin = nil;
  for (NSDictionary* space in self.workspaceReply[@"sidebar"][@"spaces"])
    if ([space[@"id"] isEqual:intent.workspace]) { origin = space; break; }
  id assigned = origin[@"profile"];
  NSString* profile = [self profileID];
  if (!origin || (profile ? ![assigned isEqual:profile] : [assigned isKindOfClass:NSString.class])) {
    [self cancelPendingSplit:@"Split canceled because this Space's Profile changed."]; [self refresh]; return;
  }
  CefRefPtr<CefBrowser> source, target;
  for (NSString* record in intent.records) {
    NSDictionary* info = [self layout:@"pageInfo" fields:@{@"id":record}][@"page"];
    if (!info || ![info[@"workspace"] isEqual:intent.workspace]) {
      [self cancelPendingSplit:@"Split canceled because one of its saved pages closed or moved."]; [self refresh]; return;
    }
    NSNumber* expected = intent.bindings[record];
    CefRefPtr<CefBrowser> live;
    if (expected) {
      for (const auto& candidate : browsers_) if (candidate->GetIdentifier() == expected.intValue) { live = candidate; break; }
      FlarePendingPage* pending = pendingPages[expected];
      if (!live && pending && pending.window == self.window && [pending.record isEqual:record]) live = pending->browser;
      if (!live || !live->IsValid() || explicitCloses.contains(expected.intValue) || peerCloses.contains(expected.intValue)) {
        [self cancelPendingSplit:@"Split canceled because one of its pages is closing or no longer available."]; [self refresh]; return;
      }
    } else {
      // Other selection actions can have started this same saved page since the
      // split request. Adopt only its exact record/window/context binding.
      for (const auto& candidate : browsers_) if ([pageRecords[@(candidate->GetIdentifier())] isEqual:record]) {
        if (live) { [self cancelPendingSplit:@"More than one live page has this saved identity."]; [self refresh]; return; }
        live = candidate;
      }
      for (FlarePendingPage* pending in pendingPages.allValues) if (pending.window == self.window && [pending.record isEqual:record]) {
        if (live && !live->IsSame(pending->browser)) { [self cancelPendingSplit:@"More than one page is opening for this saved identity."]; [self refresh]; return; }
        live = pending->browser;
      }
      if (!live) {
        if (![info[@"canLoad"] boolValue]) { [self cancelPendingSplit:@"This saved page cannot open in Chromium yet."]; [self refresh]; return; }
        live = [self createNativePageForRecord:record workspace:intent.workspace splitGeneration:intent.generation];
        if (self.pendingSplit != intent || self.splitGeneration != intent.generation) return;
        if (!live) { [self cancelPendingSplit:self.workspaceProblem ?: @"A page could not be opened for the split."]; [self refresh]; return; }
        intent.bindings[record] = @(live->GetIdentifier());
        // Continue in the shared reconciliation task, never from a creation or
        // focus callback. This also creates at most one missing page per task.
        ScheduleWorkspaceRefresh(); return;
      }
      intent.bindings[record] = @(live->GetIdentifier());
      expected = intent.bindings[record];
    }
    if (!live->IsValid() || !live->GetHost()->GetRequestContext()->IsSame(intent->context)) {
      [self cancelPendingSplit:@"Split canceled because a page belongs to another browsing context."]; [self refresh]; return;
    }
    FlarePendingPage* pending = pendingPages[expected];
    NSWindow* owner = FlareNativeWindowForBrowser(live);
    if (pending && pending.window == self.window && [pending.record isEqual:record]) {
      // The existing page-binding owner handles attachment, URL loading, and
      // errors. Reconciliation only waits for that owner's acknowledged binding.
      if (owner && owner != self.window) { [self cancelPendingSplit:@"Split canceled because a page opened in another window."]; [self refresh]; }
      return;
    }
    if (owner != self.window || ![pageRecords[expected] isEqual:record] || !live->GetMainFrame()) {
      [self cancelPendingSplit:@"Split canceled because a page could not be attached to this window."]; [self refresh]; return;
    }
    if ([record isEqual:intent.source]) source = live;
    else if ([record isEqual:intent.target]) target = live;
  }
  if (self.pendingSplit != intent || intent.generation != self.splitGeneration) return;
  // Clear intent before the native operation: its focus notifications cannot
  // dispatch this request again. The captured identities stay alive locally.
  self.pendingSplit = nil;
  if (FlareNestedSplitAvailable()) {
    BOOL applied = [self applyNestedSplit:intent target:target];
    // NO with a pending split again means the remaining panes are still opening.
    if (applied || !self.pendingSplit) [self advanceSplitChain:applied];
    [self refresh]; return;
  }
  auto result = FlareNativeJoinSplit(target, source, intent.direction);
  if (result != FlareNativeSplitResult::kOk) self.workspaceProblem = [NSString stringWithUTF8String:FlareNativeSplitResultMessage(result)];
  else { self.workspaceProblem = nil; [self selectRecord:intent.target]; }
  [self advanceSplitChain:result == FlareNativeSplitResult::kOk];
  [self refresh];
}
// The Swift owner prepares the tree once. Native apply and persistence share its
// UUIDs, so neither layer independently guesses branch identity or placement.
- (BOOL)applyNestedSplit:(FlarePendingSplit*)intent target:(CefRefPtr<CefBrowser>)target {
  NSDictionary* fresh = [self layout:@"snapshot" fields:nil];
  NSDictionary* expected = fresh[@"splits"];
  if (![fresh[@"ok"] boolValue] || !expected || ![fresh[@"workspace"] isEqual:intent.workspace]) return NO;
  NSString* direction = @[@"right", @"left", @"top", @"bottom"][(int)intent.direction];
  NSMutableDictionary* fields = [@{@"id":intent.source, @"target":intent.target,
    @"name":direction, @"expectedSplits":expected} mutableCopy];
  NSDictionary* prepared = intent.restoring ? @{@"ok":@YES, @"splits":expected} : [self layout:@"prepareSplit" fields:fields];
  if (![prepared[@"ok"] boolValue]) return NO;
  NSDictionary* group = nil;
  std::function<bool(NSDictionary*)> contains = [&](NSDictionary* node) {
    if ([node[@"tab"] isEqual:intent.target]) return true;
    for (NSDictionary* child in node[@"branch"][@"children"]) if (contains(child)) return true;
    return false;
  };
  for (NSDictionary* candidate in prepared[@"splits"][@"groups"])
    if (contains(candidate[@"root"])) { group = candidate; break; }
  if (!group || (!intent.restoring && !prepared[@"splitToken"])) { self.workspaceProblem = @"The split owner returned no prepared layout."; return NO; }
  NSMutableArray<NSString*>* records = [NSMutableArray array];
  std::set<std::string> ownedKeys;
  std::function<void(NSDictionary*, bool)> collect = [&](NSDictionary* node, bool pane) {
    NSString* identity = node[@"tab"] ?: node[@"branch"][@"id"];
    if ([identity isKindOfClass:NSString.class]) ownedKeys.insert(identity.UTF8String);
    if (node[@"tab"] && pane) [records addObject:node[@"tab"]];
    for (NSDictionary* child in node[@"branch"][@"children"]) collect(child, pane);
  };
  for (NSDictionary* candidate in prepared[@"splits"][@"groups"]) collect(candidate[@"root"], candidate == group);
  for (NSDictionary* current in expected[@"groups"]) collect(current[@"root"], false);
  // Forget removed branches and pages. At most the current saved tree plus this
  // prepared candidate retains keys, even after many canceled attempts.
  for (auto it = nestedKeys_.begin(); it != nestedKeys_.end(); )
    if (!ownedKeys.contains(it->first)) it = nestedKeys_.erase(it); else ++it;
  if (![[NSSet setWithArray:intent.records] isEqual:[NSSet setWithArray:records]]) {
    intent.records = records;
    self.pendingSplit = intent;
    self.workspaceProblem = @"Opening the remaining panes for Split View…";
    ScheduleWorkspaceRefresh();
    return NO;
  }
  std::vector<FlareSplitNodeV2> wire;
  std::set<std::string> keys;
  std::set<int> pages;
  bool valid = true;
  std::function<uint32_t(NSDictionary*)> encode = [&](NSDictionary* node) -> uint32_t {
    if (!valid || wire.size() >= 7) { valid = false; return 0; }
    NSString* identity = node[@"tab"] ?: node[@"branch"][@"id"];
    if (![identity isKindOfClass:NSString.class] || ![[NSUUID alloc] initWithUUIDString:identity]) { valid = false; return 0; }
    std::string uuid(identity.UTF8String);
    if (!keys.insert(uuid).second) { valid = false; return 0; }
    auto found = nestedKeys_.find(uuid);
    if (found == nestedKeys_.end()) {
      if (!nextNestedKey_ || nextNestedKey_ == std::numeric_limits<uint64_t>::max()) { valid = false; return 0; }
      found = nestedKeys_.emplace(uuid, nextNestedKey_++).first;
    }
    uint32_t index = static_cast<uint32_t>(wire.size());
    wire.emplace_back();
    wire[index].size = sizeof(FlareSplitNodeV2); wire[index].version = 2; wire[index].key = found->second;
    if (node[@"tab"]) {
      CefRefPtr<CefBrowser> live;
      for (const auto& browser : browsers_) if ([pageRecords[@(browser->GetIdentifier())] isEqual:identity]) {
        if (live) { valid = false; return index; }
        live = browser;
      }
      if (!live || !live->IsValid() || explicitCloses.contains(live->GetIdentifier()) || peerCloses.contains(live->GetIdentifier()) ||
          FlareNativeWindowForBrowser(live) != self.window || !live->GetHost()->GetRequestContext()->IsSame(intent->context) ||
          !pages.insert(live->GetIdentifier()).second) { valid = false; return index; }
      wire[index].browser_id = live->GetIdentifier();
    } else {
      NSDictionary* branch = node[@"branch"];
      NSArray* children = branch[@"children"]; NSArray* weights = branch[@"weights"];
      if (children.count < 2 || children.count > 4 || weights.count != children.count ||
          (![(NSString*)branch[@"axis"] isEqual:@"horizontal"] && ![(NSString*)branch[@"axis"] isEqual:@"vertical"])) { valid = false; return index; }
      wire[index].axis = [branch[@"axis"] isEqual:@"vertical"] ? 1 : 0;
      wire[index].child_count = static_cast<uint32_t>(children.count);
      for (NSUInteger child = 0; child < children.count; child++) {
        double weight = [weights[child] doubleValue];
        if (!std::isfinite(weight) || weight <= 0) { valid = false; return index; }
        uint32_t childIndex = encode(children[child]);
        wire[index].children[child] = childIndex; wire[index].weights[child] = weight;
      }
    }
    return index;
  };
  encode(group[@"root"]);
  if (!valid || pages.size() < 2 || pages.size() > 4) {
    self.workspaceProblem = @"Every pane must be open in this window before restoring or extending this split."; return NO;
  }
  FlareNestedSnapshot before;
  int32_t status = FlareNestedSplitInspect(target, before);
  uint64_t appliedGeneration = 0;
  if (!status) status = FlareNestedSplitApply(target, before.generation, wire, appliedGeneration);
  if (status) {
    if (status == 10) {
      FlareNestedSnapshot observed;
      FlareNestedSplitInspect(target, observed);
      self.workspaceProblem = @"The native split changed but could not be confirmed. Its saved layout was not changed. Refresh before retrying.";
    } else if (status == 11) self.workspaceProblem = @"The native split changed. Try the split again.";
    else if (status == 12) self.workspaceProblem = @"The native engine refused the prepared split layout.";
    else self.workspaceProblem = [NSString stringWithUTF8String:FlareNativeSplitResultMessage(static_cast<FlareNativeSplitResult>(status))];
    return NO;
  }
  NSDictionary* committed;
  if (intent.restoring) {
    NSDictionary* latest = [self layout:@"snapshot" fields:nil];
    committed = [latest[@"splits"] isEqual:expected] ? latest : nil;
    if (!committed) self.workspaceProblem = @"The saved split changed while its views were restoring. Try selecting it again.";
  } else {
    fields[@"token"] = prepared[@"splitToken"];
    committed = [self layout:@"placeSplit" fields:fields];
  }
  if (![committed[@"ok"] boolValue]) {
    NSString* failure = self.workspaceProblem ?: @"The split could not be saved.";
    uint64_t restoredGeneration = 0;
    int32_t rollback = before.count ? FlareNestedSplitApply(target, appliedGeneration,
      std::vector<FlareSplitNodeV2>(before.nodes.begin(), before.nodes.begin() + before.count), restoredGeneration)
      : FlareNestedSplitClear(target, appliedGeneration, restoredGeneration);
    self.workspaceProblem = rollback ? [failure stringByAppendingString:@" The native layout could not be restored; the saved layout remains unchanged."] : failure;
    return NO;
  }
  [self observeNestedResize];
  self.appliedSplitGroups[group[@"id"]] = group;
  NSMutableArray* members = [NSMutableArray array];
  for (int id : pages) [members addObject:@(id)];
  self.appliedSplitMembers[group[@"id"]] = members;
  self.workspaceProblem = nil;
  if (!intent.restoring) [self selectRecord:intent.target];
  else [self selectIdentifier:target->GetIdentifier()];
  return YES;
}
- (void)performChromeCommand:(const char*)name {
  [NSApp activateIgnoringOtherApps:YES];
  [self.window makeKeyAndOrderFront:nil];
  auto browser = [self selectedBrowser];
  const int command = cef_id_for_command_id_name(name);
  if (command == cef_id_for_command_id_name("IDC_RESTORE_TAB") && FlareNativeReopenClosed(browser)) return;
  if (command == cef_id_for_command_id_name("IDC_FIND") && FlareNativeFind(browser, "show")) return;
  if (command == cef_id_for_command_id_name("IDC_FOCUS_LOCATION") && FlareNativeShowCommandBar(browser)) return;
  if (browser && command >= 0 && browser->GetHost()->CanExecuteChromeCommand(command))
    browser->GetHost()->ExecuteChromeCommand(command, CEF_WOD_CURRENT_TAB);
}
// What Flare's find bar asks for (ChromiumFindRequest): CEF does the matching and reports through FlareNativeFindResult.
- (void)findRequest:(NSDictionary*)action {
  NSString* kind = action[@"kind"];
  void* view = (__bridge void*)self.swiftSidebar;
  if (![kind isKindOfClass:NSString.class] || !view) return;
  if ([kind isEqual:@"stop"]) {
    auto searched = [self browserWithIdentifier:self.findBrowser];
    if (self.findBrowser && searched && searched->IsValid()) searched->GetHost()->StopFinding(true);
    self.findBrowser = 0; self.findText = nil; self.findAnswer = nil;
    return;
  }
  auto browser = [self selectedBrowser];
  if (!browser || !browser->IsValid()) { if ([kind isEqual:@"selection"]) FlareSidebarFindSelection(view, ""); return; }
  if ([kind isEqual:@"focusPage"]) browser->GetHost()->SetFocus(true);
  else if ([kind isEqual:@"selection"]) {
    __weak FlareNativeShell* weakSelf = self;
    const bool started = FlareNativeTranslateSelection(browser, ^(NSString* text) {
      FlareNativeShell* shell = weakSelf;
      if (shell.swiftSidebar) FlareSidebarFindSelection((__bridge void*)shell.swiftSidebar, text.UTF8String ?: "");
    });
    if (!started) FlareSidebarFindSelection(view, "");
  }
  else if ([kind isEqual:@"askPage"]) {
    NSString* draft = action[@"name"];
    FlareNativeShowAssistant(browser);
    if ([draft isKindOfClass:NSString.class]) FlareLayoutAssistantDraft(draft.UTF8String);
  }
  else if ([kind isEqual:@"find"]) {
    NSString* text = action[@"name"];
    if (![text isKindOfClass:NSString.class] || !text.length || text.length > 4096) return;
    const int identifier = browser->GetIdentifier();
    if (self.findBrowser && self.findBrowser != identifier) {
      auto searched = [self browserWithIdentifier:self.findBrowser];
      if (searched && searched->IsValid()) searched->GetHost()->StopFinding(true);
    }
    // ⌘F again on the text already being searched: Chromium would read a repeated search as "find next" and move on (and a
    // search restarted from the kept selection moves on too, as observed). The match it has highlighted is the answer, so
    // the bar is told that again and the page is left alone (the WebKit app's restart also stays on the current match).
    else if ([action[@"restart"] boolValue] && self.findBrowser == identifier && [self.findText isEqualToString:text] && self.findAnswer) {
      NSArray<NSNumber*>* answer = self.findAnswer;
      __weak FlareNativeShell* weakSelf = self;
      dispatch_async(dispatch_get_main_queue(), ^{
        FlareNativeShell* shell = weakSelf;
        if (shell.swiftSidebar && shell.findBrowser == identifier && shell.findAnswer == answer)
          FlareSidebarFindResult((__bridge void*)shell.swiftSidebar, answer[0].intValue, answer[1].intValue, true);
      });
      return;
    }
    if (self.findBrowser != identifier || ![self.findText isEqualToString:text]) self.findAnswer = nil;
    self.findBrowser = identifier; self.findText = text;
    // The last argument asks Chromium to highlight a match; a changed text starts a new search from the selection.
    browser->GetHost()->Find(text.UTF8String, ![action[@"backwards"] boolValue], false, true);
  }
}
// The page bar's address field: resolved by the layout with the user's search engine and site searches.
- (void)navigateTo:(NSString*)typed {
  if (typed.length > 4096) return;
  NSString* address = WindowlessLayout(RequestFor(self, @{@"operation":@"resolveAddress",@"name":typed}))[@"address"];
  auto browser = [self selectedBrowser];
  if (![address isKindOfClass:NSString.class] || !browser || !browser->IsValid()) return;
  browser->GetMainFrame()->LoadURL(address.UTF8String);
  browser->GetHost()->SetFocus(true);
}
// A click on an extension's button in Flare's page bar. `rect` is the button in window coordinates (top-left origin);
// Chromium places the popup in screen coordinates with a top-left origin.
- (void)runExtension:(NSString*)identifier rect:(NSRect)rect {
  const auto& functions = ExtensionFunctions();
  auto browser = [self selectedBrowser];
  if (!functions.run || !browser || identifier.length > 256) return;
  const NSRect screen = [self screenRectForWindowRect:rect];
  // A real click shows where the button is: later popup anchors follow it, keeping its distance from the window's right edge.
  self.popupButtonRect = rect;
  self.popupButtonWindowWidth = self.window.frame.size.width;
  if (!functions.run(browser->GetIdentifier(), identifier.UTF8String, (int)screen.origin.x, (int)screen.origin.y,
                     (int)rect.size.width, (int)rect.size.height))
    fprintf(stderr, "Flare: extension action was refused\n");
  else fprintf(stderr, "Flare: extension action ran %s anchored at %d,%d %dx%d\n", identifier.UTF8String,
               (int)screen.origin.x, (int)screen.origin.y, (int)rect.size.width, (int)rect.size.height);
  [self syncPopupAnchor];
}
// A rectangle in window coordinates (top-left origin) as screen coordinates with a top-left origin, the form Chromium takes.
- (NSRect)screenRectForWindowRect:(NSRect)rect {
  const NSRect frame = self.window.frame;
  const CGFloat primary = NSScreen.screens.firstObject.frame.size.height;
  return NSMakeRect(frame.origin.x + rect.origin.x, primary - (NSMaxY(frame) - rect.origin.y), rect.size.width, rect.size.height);
}
// Registers the screen rectangle of Flare's extension button for this window so chrome.action.openPopup works from extension code
// (cef-patches 0015). Flare's page bar is SwiftUI, so the exact button is only known after a click: until then the default is a
// guess at the bar's right end (the same one the `_execute_` commands use). Re-sent when the window moves, resizes or the
// selected page changes; an unchanged rectangle is not sent again.
- (void)syncPopupAnchor {
  if (!self.container.embedded || self.closingWindow || !self.window) return;
  auto browser = [self selectedBrowser];
  if (!browser || !browser->IsValid()) return;
  NSRect button = NSMakeRect(self.window.frame.size.width - 60, 44, 28, 28);
  if (self.popupButtonWindowWidth > 0) {
    button = self.popupButtonRect;
    button.origin.x += self.window.frame.size.width - self.popupButtonWindowWidth;
  }
  const NSRect screen = [self screenRectForWindowRect:button];
  NSString* key = [NSString stringWithFormat:@"%d %d,%d,%d,%d", browser->GetIdentifier(), (int)screen.origin.x, (int)screen.origin.y,
                   (int)screen.size.width, (int)screen.size.height];
  if ([key isEqualToString:self.sentPopupAnchor]) return;
  if (FlareEnginePopupAnchorSet(browser->GetIdentifier(), (int)screen.origin.x, (int)screen.origin.y, (int)screen.size.width, (int)screen.size.height)) {
    self.sentPopupAnchor = key;
    if (CefCommandLine::GetGlobalCommandLine()->HasSwitch("flare-test-controls")) fprintf(stderr, "Flare: extension popup anchor %s\n", key.UTF8String);
  }
}
// Removes the registration (the engine keys it by window address, so a closed window must not leave one behind).
- (void)clearPopupAnchor {
  auto browser = [self selectedBrowser];
  if (self.sentPopupAnchor && browser && browser->IsValid()) FlareEnginePopupAnchorSet(browser->GetIdentifier(), 0, 0, 0, 0);
  self.sentPopupAnchor = nil;
}
// A manifest command chosen in the command bar: the engine dispatches chrome.commands.onCommand to the extension for this
// window's page. The action commands (_execute_*) are the button's click, so they take the action's path.
- (void)runExtensionCommand:(NSString*)identifier command:(NSString*)command {
  if (identifier.length > 256 || command.length > 256) return;
  if ([command hasPrefix:@"_execute_"]) { [self runExtension:identifier rect:NSMakeRect(self.window.frame.size.width - 60, 44, 28, 28)]; return; }
  const auto& functions = ExtensionFunctions();
  auto browser = [self selectedBrowser];
  if (!functions.commandRun || !browser) { fprintf(stderr, "Flare: extension commands are unavailable\n"); return; }
  if (!functions.commandRun(browser->GetIdentifier(), identifier.UTF8String, command.UTF8String))
    fprintf(stderr, "Flare: extension command was refused\n");
  else fprintf(stderr, "Flare: extension command ran %s %s\n", identifier.UTF8String, command.UTF8String);
}
// The command bar in new-tab mode: a new tab of this window, loading what was typed or chosen.
- (void)openInNewTab:(NSString*)typed {
  if (typed.length > 4096) return;
  [self openAddressInNewTab:WindowlessLayout(RequestFor(self, @{@"operation":@"resolveAddress",@"name":typed}))[@"address"]];
}
// New Document (Flare's Document App setting): a new tab loading the chosen app's own "new" address. The layout names it
// for this window's Space; private windows use Flare's setting.
- (void)newDocument {
  const BOOL usesLayout = self.layoutWindow && !self.isPrivateWindow;
  NSDictionary* reply = usesLayout ? [self layout:@"newDocument" fields:@{}]
                                   : WindowlessLayout(@{@"operation":@"newDocument",@"isPrivate":@(self.isPrivateWindow)});
  [self openAddressInNewTab:reply[@"address"]];
}
// Shift-Return in the command bar: one search opens its top result in a new tab or this tab; several searches or a
// "folder of …" request make a folder in the layout, whose first page is shown. The layout decides and validates.
- (void)instantLink:(NSString*)typed newTab:(BOOL)newTab {
  if (![typed isKindOfClass:NSString.class] || typed.length > 4096 || !self.layoutWindow || self.isPrivateWindow) return;
  NSDictionary* reply = [self layout:@"instantLinks" fields:@{@"name":typed}];
  if (![reply[@"ok"] boolValue]) {
    self.workspaceProblem = reply[@"error"][@"message"] ?: @"Instant Links could not run.";
    [self showFeedback:self.workspaceProblem failed:YES];
    [self refresh];
    return;
  }
  self.workspaceProblem = nil;
  NSString* address = reply[@"address"];
  if ([address isKindOfClass:NSString.class]) {
    auto browser = [self selectedBrowser];
    if (newTab || !browser || !browser->IsValid()) [self openAddressInNewTab:address];
    else { browser->GetMainFrame()->LoadURL(address.UTF8String); browser->GetHost()->SetFocus(true); }
  }
  NSString* opened = reply[@"opened"];
  ScheduleWorkspaceRefresh();
  if ([reply[@"openedAll"] isKindOfClass:NSArray.class]) [self openRecords:reply[@"openedAll"]];
  else if ([opened isKindOfClass:NSString.class]) [self selectRecord:opened];
  [self showFeedback:reply[@"feedback"] failed:NO];
  [self refresh];
}
// A short confirmation over the sidebar.
- (void)showFeedback:(NSString*)message failed:(BOOL)failed {
  if (![message isKindOfClass:NSString.class] || !message.length || !self.swiftSidebar) return;
  NSData* text = [message dataUsingEncoding:NSUTF8StringEncoding];
  FlareSidebarShowFeedback((__bridge void*)self.swiftSidebar, static_cast<const uint8_t*>(text.bytes), text.length, failed);
}
// A new tab of this window loading an address the layout already resolved.
- (void)openAddressInNewTab:(NSString*)address {
  if (![address isKindOfClass:NSString.class]) return;
  lastCreated_ = nullptr;
  [self newTab:nil];
  auto browser = lastCreated_;
  lastCreated_ = nullptr;
  if (!browser || !browser->IsValid()) return;
  if (!intendedAddresses) intendedAddresses = [NSMutableDictionary dictionary];
  intendedAddresses[@(browser->GetIdentifier())] = address;
  browser->GetMainFrame()->LoadURL(address.UTF8String);
  browser->GetHost()->SetFocus(true);
}
// Ranks the command bar's results for this window and hands them to the SwiftUI view.
// `suggestions` are search suggestions already fetched for `query`; without them the layout may name an address to ask.
- (void)paletteQuery:(NSString*)query suggestions:(NSArray*)suggestions {
  auto browser = [self selectedBrowser];
  NSString* address = browser ? PageAddress(browser) : nil;
  NSMutableDictionary* fields = [@{@"name":query,@"isPrivate":@(self.isPrivateWindow)} mutableCopy];
  if (address.length && IsWebAddress(address)) fields[@"url"] = address;
  if (suggestions) fields[@"suggestions"] = suggestions;
  // The actions of the extensions the engine lists for this page: the layout ranks them with the other commands.
  NSMutableArray* extensions = [NSMutableArray array];
  for (NSDictionary* action in ExtensionActions(browser) ?: @[]) {
    if (![action isKindOfClass:NSDictionary.class] || ![action[@"id"] isKindOfClass:NSString.class] || ![action[@"name"] isKindOfClass:NSString.class]) continue;
    [extensions addObject:@{@"id":action[@"id"],@"name":action[@"name"],@"title":[action[@"title"] isKindOfClass:NSString.class] ? action[@"title"] : @"",
                            @"enabled":[action[@"enabled"] isKindOfClass:NSNumber.class] ? action[@"enabled"] : @NO}];
  }
  if (extensions.count) fields[@"extensions"] = extensions;
  // Every command of this window's profile's extensions, when the engine lists them (absent on an older engine).
  if (NSArray* commands = ExtensionCommands(browser)) fields[@"extensionCommands"] = commands;
  NSDictionary* reply = [self layout:@"palette" fields:fields];
  NSArray* items = reply[@"palette"];
  NSString* suggestionURL = reply[@"suggestionURL"];
  if (!self.isPrivateWindow && !suggestions && [suggestionURL isKindOfClass:NSString.class] && self.swiftSidebar) {
    NSData* source = [NSJSONSerialization dataWithJSONObject:@{@"query":query,@"url":suggestionURL} options:0 error:nil];
    if (source.length) FlareSidebarSetSuggestionSource((__bridge void*)self.swiftSidebar, static_cast<const uint8_t*>(source.bytes), source.length);
  }
  if (![items isKindOfClass:NSArray.class]) items = @[];
  // The results carry the text they were ranked for, so the view can drop a reply that arrives after the text moved on.
  NSData* data = [NSJSONSerialization dataWithJSONObject:@{@"query":query,@"items":items} options:0 error:nil];
  if (data.length && self.swiftSidebar) FlareSidebarSetPalette((__bridge void*)self.swiftSidebar, static_cast<const uint8_t*>(data.bytes), data.length);
}
- (BOOL)selectedBrowserBoundTo:(NSString*)record {
  auto current = [self selectedBrowser];
  return current && [pageRecords[@(current->GetIdentifier())] isEqual:record];
}
- (void)unloadIdentifier:(int)identifier {
  [self cancelPendingSplitForIdentifier:identifier];
  explicitCloses.erase(identifier);
  canceledPeerCloses.erase(identifier);
  for (const auto& browser : browsers_) if (browser->GetIdentifier() == identifier) { browser->GetHost()->CloseBrowser(false); return; }
}
// Every page of this window that has a record, as the idle sweep's `ChromiumLivePage`. A page on screen, in a native
// split, emulating a device, or being opened, closed or joined to a split is reported as visible, which protects it.
- (void)collectLivePages:(NSMutableArray*)found now:(double)now {
  if (!self.layoutWindow || self.isPrivateWindow || self.closingWindow || !self.window) return;
  auto selected = [self selectedBrowser];
  NSMutableSet<NSNumber*>* held = [NSMutableSet setWithArray:self.pendingSplit.bindings.allValues ?: @[]];
  for (NSArray<NSNumber*>* members in self.appliedSplitMembers.allValues) [held addObjectsFromArray:members];
  for (const auto& browser : browsers_) {
    const int identifier = browser->GetIdentifier();
    NSString* record = pageRecords[@(identifier)];
    if (!record || !browser->IsValid()) continue;
    const bool visible = (selected && selected->GetIdentifier() == identifier) || [held containsObject:@(identifier)] || pendingPages[@(identifier)] ||
      initialLoads.contains(identifier) || explicitCloses.contains(identifier) || peerCloses.contains(identifier) || !FlareDevToolsEmulation(identifier).empty();
    auto shown = lastShown.find(identifier);
    NSMutableDictionary* page = [@{@"browser":@(identifier),@"record":record,@"visible":@(visible),@"loading":@(browser->IsLoading()),
                                   @"idle":@(shown == lastShown.end() ? 0 : std::max(0.0, now - shown->second))} mutableCopy];
    NSString* url = PageAddress(browser);
    if (IsWebAddress(url)) page[@"url"] = url;
    [found addObject:page];
  }
}
- (void)closeIdentifier:(int)identifier {
  // Hold a reference outside the loop: FlareNativeWillCloseTab can open the empty-window placeholder, which appends to
  // browsers_ while we would still be iterating (that invalidated the element and crashed closing the last tab).
  CefRefPtr<CefBrowser> target;
  for (const auto& browser : browsers_) if (browser->GetIdentifier() == identifier) { target = browser; break; }
  if (!target) return;
  if (emptyPlaceholders.contains(identifier) && browsers_.size() == 1) return;  // the empty window's only tab: nothing to close
  // The engine picks the next page from its own strip, which spans every Space of this window. The layout's choice (the
  // neighbour in the same Space) is selected first, so closing the selected page never lands in another Space.
  if (self.layoutWindow && !self.savesNothing && self.focused == identifier && pageRecords[@(identifier)]) {
    NSString* next = [self layout:@"pageInfo" fields:@{@"id":pageRecords[@(identifier)]}][@"page"][@"closeSuccessor"];
    if ([next isKindOfClass:NSString.class]) {
      if (!closeReturns) closeReturns = [NSMutableDictionary dictionary];
      closeReturns[@(identifier)] = pageRecords[@(identifier)];
      [self selectRecord:next];
    }
  }
  FlareNativeWillCloseTab(target);
  target->GetHost()->CloseBrowser(false);
}
- (void)selectIdentifier:(int)identifier {
  for (const auto& browser : browsers_) if (browser->GetIdentifier() == identifier) {
    [NSApp activateIgnoringOtherApps:YES];
    [self.window makeKeyAndOrderFront:nil];
    browser->GetHost()->SetFocus(true);
    // CEF can select a tab without emitting OnGotFocus when its contents view
    // already has focus. Explicit selection and focus callbacks share one owner.
    [self focus:identifier];
    return;
  }
}
- (NSDictionary*)layout:(NSString*)operation fields:(NSDictionary*)fields {
  if (!layoutConnection || self.savesNothing) return nil;
  NSMutableDictionary* request = [@{@"operation":operation,@"window":self.layoutWindow ?: NSUUID.UUID.UUIDString,@"sidebar":@YES} mutableCopy];
  [request addEntriesFromDictionary:fields ?: @{}];
  NSData* data = [NSJSONSerialization dataWithJSONObject:request options:0 error:nil];
  char* text = FlareLayoutExecute(layoutConnection,static_cast<const uint8_t*>(data.bytes),data.length);
  if (!text) { self.workspaceProblem = @"The layout could not return a result."; return nil; }
  NSData* replyData = [[NSString stringWithUTF8String:text] dataUsingEncoding:NSUTF8StringEncoding];
  FlareLayoutFreeString(text);
  NSDictionary* reply = [NSJSONSerialization JSONObjectWithData:replyData options:0 error:nil];
  if (![reply[@"ok"] boolValue]) {
    if (![reply[@"error"][@"code"] isEqual:@"missingPage"]) self.workspaceProblem = reply[@"error"][@"message"] ?: @"The layout could not be saved.";
  } else {
    if (reply[@"sidebar"]) self.workspaceReply = reply;
    NSArray* warnings = reply[@"warnings"];
    if (warnings.count) self.workspaceProblem = [warnings componentsJoinedByString:@"\n"];
  }
  return reply;
}
// Applies the frame the layout owner placed on a connected screen. Chromium sizes its Views window to the default
// bounds when it shows it, after this registration, so the frame is re-applied after each such change for a short
// settling period (never while a mouse button is down: that is the user moving or resizing it).
- (void)restoreFrame:(NSArray*)values {
  if (![values isKindOfClass:NSArray.class] || values.count != 4 || !self.window) return;
  const NSRect wanted = NSMakeRect([values[0] doubleValue], [values[1] doubleValue], [values[2] doubleValue], [values[3] doubleValue]);
  NSWindow* window = self.window;
  [window setFrame:wanted display:YES];
  NSMutableArray* tokens = [NSMutableArray array];
  __block int attempts = 0;
  void (^reassert)(NSNotification*) = ^(NSNotification*) {
    if (NSEvent.pressedMouseButtons != 0 || window.inLiveResize || attempts >= 20) return;
    if (fabs(window.frame.origin.x - wanted.origin.x) > 0.5 || fabs(window.frame.origin.y - wanted.origin.y) > 0.5 ||
        fabs(window.frame.size.width - wanted.size.width) > 0.5 || fabs(window.frame.size.height - wanted.size.height) > 0.5) {
      attempts++;
      [window setFrame:wanted display:YES];
    }
  };
  for (NSNotificationName name in @[NSWindowDidMoveNotification, NSWindowDidResizeNotification])
    [tokens addObject:[NSNotificationCenter.defaultCenter addObserverForName:name object:window queue:NSOperationQueue.mainQueue usingBlock:reassert]];
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
    for (id token in tokens) [NSNotificationCenter.defaultCenter removeObserver:token];
    fprintf(stderr, "Flare: window frame restored to %s\n", NSStringFromRect(window.frame).UTF8String);
  });
}
- (void)refreshWorkspace {
  FlarePerfScope perf(4);
  if (self.layoutWindow) [self layout:@"snapshot" fields:@{}];
  [self refresh];
}
- (void)syncWorkspace:(CefRefPtr<CefBrowser>)browser {
  if (!layoutConnection || self.savesNothing || !browser->IsValid() || browser->IsPopup()) return;
  if (!self.layoutWindow && !self.layoutAttempted) {
    self.layoutAttempted = YES;
    BOOL first = !primaryWindowClaimed;
    NSMutableDictionary* registration = [@{@"primary":@(first),@"restore":@(first && restoreInitialPage)} mutableCopy];
    NSMutableArray* screens = [NSMutableArray array];
    for (NSScreen* screen in NSScreen.screens) {
      const NSRect v = screen.visibleFrame;
      [screens addObject:@[@(v.origin.x), @(v.origin.y), @(v.size.width), @(v.size.height)]];
    }
    registration[@"screens"] = screens;
    NSString* profile = [self profileID];
    if (profile) registration[@"profile"] = profile;
    NSString* handoff = pendingHandoffs[profile ?: @""];
    if (handoff && !first) { registration[@"target"] = handoff; [pendingHandoffs removeObjectForKey:profile ?: @""]; }
    NSString* openAddress = handoff && !first ? pendingOpenAddresses[profile ?: @""] : nil;
    if (openAddress) [pendingOpenAddresses removeObjectForKey:profile ?: @""];
    NSDictionary* opened = [self layout:@"nativeWindow" fields:registration];
    if ([opened[@"ok"] boolValue]) {
      self.layoutWindow = opened[@"id"]; primaryWindowClaimed = true;
      [self restoreFrame:opened[@"frame"]];
      // Each new normal window claims one saved identity when it registers, then loads its own selection.
      const int restoring = std::min([opened[@"restoreWindows"] intValue], 8);
      const int newWindow = cef_id_for_command_id_name("IDC_NEW_WINDOW");
      if (restoring > 0) fprintf(stderr, "Flare: restoring %d additional windows\n", restoring);
      if (restoring > 0 && newWindow >= 0) RestoreAdditionalWindows(browser, newWindow, restoring, 20);
      if (first) CleanUpDeletedProfiles();
      NSArray* profileWindows = opened[@"restoreProfiles"];
      if ([profileWindows isKindOfClass:NSArray.class] && profileWindows.count) {
        fprintf(stderr, "Flare: restoring %lu profile windows\n", (unsigned long)profileWindows.count);
        // Like New Window, wait until the first window has attached.
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 400 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
          for (id profile in [profileWindows subarrayWithRange:NSMakeRange(0, MIN(profileWindows.count, (NSUInteger)8))])
            if ([profile isKindOfClass:NSString.class] && browser->IsValid()) OpenProfileWindow(profile, browser);
        });
      }
      NSString* initialURL = PageAddress(browser);
      NSString* selected = opened[@"selectedPage"];
      if (browsers_.size() == 1 && !pageRecords[@(browser->GetIdentifier())] && selected &&
          (!first || restoreInitialPage) && (initialURL.length == 0 || IsNewTabAddress(initialURL) || [initialURL isEqual:@"about:blank"])) {
        NSDictionary* info = [self layout:@"pageInfo" fields:@{@"id":selected}][@"page"];
        if ([info[@"canLoad"] boolValue]) {
          pageRecords[@(browser->GetIdentifier())] = selected;
          self.restoreSplitRecord = selected;
          ScheduleWorkspaceRefresh();
          NSString* url = info[@"url"];
          // A saved blank page has no address: show a blank page, never Chromium's own landing page.
          initialLoads.insert(browser->GetIdentifier());
          browser->GetMainFrame()->LoadURL(url.length ? url.UTF8String : "about:blank");
        } else {
          startupPlaceholders.insert(browser->GetIdentifier());
          // The saved page cannot be loaded (a saved blank or start page has no web address): keep the page area blank
          // rather than leaving Chromium's own landing page showing.
          browser->GetMainFrame()->LoadURL("about:blank");
          self.workspaceProblem = @"This saved page is not available in the Chromium preview yet.";
        }
      } else if (first && restoreInitialPage && !selected && browsers_.size() == 1 && !pageRecords[@(browser->GetIdentifier())] &&
                 !openAddress.length && (initialURL.length == 0 || IsNewTabAddress(initialURL) || [initialURL isEqual:@"about:blank"])) {
        // Nothing saved to show (a first launch, or a Space with no tabs): open on the empty window, as after closing the last
        // tab, rather than an "about:blank" tab. The first page becomes the placeholder behind the "No tabs open" cover.
        emptyPlaceholders.insert(browser->GetIdentifier());
        browser->GetMainFrame()->LoadURL("about:blank");
        ScheduleWorkspaceRefresh();
      }
      // Open in New Window: the page's address is shown in this window's own first tab.
      if (openAddress.length && IsWebAddress(openAddress)) browser->GetMainFrame()->LoadURL(openAddress.UTF8String);
    }
  }
  if (!self.layoutWindow) return;
  int identifier = browser->GetIdentifier();
  NSNumber* key = @(identifier);
  if (creationCollector) {
    if (!pageRecords[key]) return;
    for (const auto& pending : *creationCollector) if (pending->IsSame(browser)) return;
  }
  FlarePendingPage* pending = pendingPages[key];
  if (pending) {
    NSWindow* owner = FlareNativeWindowForBrowser(browser);
    if (!owner) return;
    NSString* record = pending.record;
    NSWindow* expected = pending.window;
    if (!browser->GetMainFrame()) return;
    [pendingPages removeObjectForKey:key];
    if (owner != expected || !expected || pending.requestOwner.closingWindow ||
        !browser->GetHost()->GetRequestContext()->IsSame(pending->context)) {
      startupPlaceholders.insert(identifier);
      [pending.requestOwner cancelPendingSplitForIdentifier:identifier];
      self.workspaceProblem = @"The page opened outside its requested window. Its saved address was not loaded.";
      ScheduleWorkspaceRefresh(); return;
    } else {
      NSString* url = nil;
      if (record) {
        NSDictionary* info = [self layout:@"pageInfo" fields:@{@"id":record}][@"page"];
        if (!info || ![info[@"canLoad"] boolValue] ||
            (pending.splitGeneration && ![info[@"workspace"] isEqual:pending.workspace])) {
          startupPlaceholders.insert(identifier);
          [self cancelPendingSplitForRecord:record];
          self.workspaceProblem = @"That saved page is no longer available in its original Space.";
          ScheduleWorkspaceRefresh(); return;
        }
        if (pending.splitGeneration) {
          NSDictionary* profiles = WindowlessLayout(@{@"operation":@"profiles"});
          id assigned = profiles[@"profiles"][@"assignments"][pending.workspace];
          NSString* expectedProfile = ProfileFromCachePath(pending->context->GetCachePath().ToString());
          if (![profiles[@"ok"] boolValue] ||
              (expectedProfile ? ![assigned isEqual:expectedProfile] : [assigned isKindOfClass:NSString.class])) {
            startupPlaceholders.insert(identifier);
            [pending.requestOwner cancelPendingSplit:@"Split canceled because this Space's Profile changed."];
            self.workspaceProblem = @"The page's Space changed Profile. Its saved address was not loaded.";
            ScheduleWorkspaceRefresh(); return;
          }
        }
        url = info[@"url"];
        if (!pending.splitGeneration) {
          if (![self.workspaceReply[@"workspace"] isEqual:info[@"workspace"]] &&
              ![[self layout:@"selectWorkspace" fields:@{@"id":info[@"workspace"]}][@"ok"] boolValue]) return;
          if (![[self layout:@"selectTab" fields:@{@"id":record}][@"ok"] boolValue]) return;
        }
      } else {
        // A Chrome tab may acquire its native window after the command returns.
        // Keep the requested Space as part of the creation intent rather than
        // borrowing whichever Space a delayed focus callback last selected.
        NSMutableDictionary* fields = [@{@"target":pending.workspace,@"select":@YES,@"title":@"New Tab"} mutableCopy];
        NSString* address = PageAddress(browser);
        NSString* intended = intendedAddresses[@(identifier)];
        if (IsWebAddress(intended)) address = intended;
        if (IsWebAddress(address)) fields[@"url"] = address;
        NSDictionary* added = [self layout:@"createTab" fields:fields];
        if (![added[@"ok"] boolValue]) { startupPlaceholders.insert(identifier); return; }
        record = added[@"id"];
        // A blank new tab loads the page the new-tab setting names: Flare's blank start page, or the chosen web page.
        if (!IsWebAddress(address) && IsNewTabAddress(address) && layoutConnection) {
          if (char* start = FlareLayoutStartPageAddress(layoutConnection)) { url = @(start); FlareLayoutFreeString(start); }
        }
      }
      pageRecords[key] = record;
      if ([self.workspaceProblem isEqual:@"Opening page…"]) self.workspaceProblem = nil;
      if (url.length) {
        initialLoads.insert(identifier);
        browser->GetMainFrame()->LoadURL(url.UTF8String);
      }
      if (!pending.splitGeneration) [self selectIdentifier:identifier];
      ScheduleWorkspaceRefresh();
      return;
    }
  }
  NSString* url = PageAddress(browser);
  NSString* title = pageTitles[key] ?: @"New Tab";
  if (!pageRecords[key]) {
    if (startupPlaceholders.contains(identifier) && !IsWebAddress(url)) return;
    startupPlaceholders.erase(identifier);
    // Chrome settings/extension pages stay transient. No fake web address is
    // written into Flare's portable page records.
    BOOL blank = url.length == 0 || [url isEqual:@"about:blank"] || IsNewTabAddress(url);
    // A blank page is never saved: no "New Tab" row. It is recorded when it loads a web address.
    if (blank || !IsWebAddress(url)) return;
    NSMutableDictionary* fields = [@{@"title":title,@"select":@(browsers_.size() == 1)} mutableCopy];
    if (IsWebAddress(url)) fields[@"url"] = url;
    NSDictionary* added = [self layout:@"createTab" fields:fields];
    if (![added[@"ok"] boolValue]) return;
    pageRecords[key] = added[@"id"];
    ScheduleWorkspaceRefresh();
  }
  if (initialLoads.contains(identifier)) return;
  NSString* record = pageRecords[key];
  // Every page event comes through here (loading, title, address): ask the layout about the page only when the window must
  // also select it. A title or address change is then one bridge call (updateTab, which refuses an unknown page), and an
  // event with nothing new is none.
  if (browsers_.size() == 1 && !quitInProgress && ![self.workspaceReply[@"selectedPage"] isEqual:record]) {
    NSDictionary* info = [self layout:@"pageInfo" fields:@{@"id":record}][@"page"];
    if (!info) return;
    if (![self.workspaceReply[@"workspace"] isEqual:info[@"workspace"]]) [self layout:@"selectWorkspace" fields:@{@"id":info[@"workspace"]}];
    [self layout:@"selectTab" fields:@{@"id":record}];
  }
  if (IsWebAddress(url)) {
    NSDictionary* metadata = @{@"url":url,@"title":title};
    if (![lastMetadata[key] isEqual:metadata]) {
      NSDictionary* updated = [self layout:@"updateTab" fields:@{@"id":record,@"url":url,@"title":title}];
      if ([updated[@"ok"] boolValue]) { lastMetadata[key] = metadata; ScheduleWorkspaceRefresh(true, self.layoutWindow); }
    }
  }
}
- (void)selectRecord:(NSString*)record {
  if (!self.layoutWindow || !record) return;
  if (self.pendingSplit.restoring && ![self.pendingSplit.target isEqual:record])
    [self cancelPendingSplit:@"Saved split restoration canceled because you selected another page."];
  NSDictionary* info = [self layout:@"pageInfo" fields:@{@"id":record}][@"page"];
  if (!info || ![info[@"canLoad"] boolValue]) { self.workspaceProblem = @"That page is not available in the Chromium preview yet."; [self refresh]; return; }
  if (![info[@"workspace"] isEqual:self.workspaceReply[@"workspace"]]) { self.workspaceProblem = @"Choose this page's Space before opening it."; [self refresh]; return; }
  if (![[self layout:@"selectTab" fields:@{@"id":record}][@"ok"] boolValue]) { [self refresh]; return; }
  self.restoreSplitRecord = record;
  ScheduleWorkspaceRefresh();
  auto current = [self selectedBrowser];
  if (current && [pageRecords[@(current->GetIdentifier())] isEqual:record]) { [self selectIdentifier:current->GetIdentifier()]; [self refresh]; return; }
  for (const auto& browser : browsers_) if ([pageRecords[@(browser->GetIdentifier())] isEqual:record]) {
    [self selectIdentifier:browser->GetIdentifier()]; [self refresh]; return;
  }
  [self createNativePageForRecord:record workspace:info[@"workspace"]];
}
// Instant Links folder: every page becomes a tab, as in the WebKit app, and the first is shown.
- (void)openRecords:(NSArray*)records {
  if (![records isKindOfClass:NSArray.class] || !records.count || !self.layoutWindow) return;
  NSString* workspace = self.workspaceReply[@"workspace"];
  for (NSUInteger index = records.count; index-- > 1;) {
    NSString* record = records[index];
    if (![record isKindOfClass:NSString.class] || !workspace) continue;
    NSDictionary* info = [self layout:@"pageInfo" fields:@{@"id":record}][@"page"];
    if ([info[@"canLoad"] boolValue] && [info[@"workspace"] isEqual:workspace]) [self createNativePageForRecord:record workspace:workspace];
  }
  [self selectRecord:records[0]];
}
- (void)selectSpace:(NSString*)workspace {
  if (!self.layoutWindow) return;
  if (self.pendingSplit && ![self.pendingSplit.workspace isEqual:workspace])
    [self cancelPendingSplit:@"Split canceled because you changed Spaces. Pages already opened remain available."];
  NSDictionary* reply = [self layout:@"selectWorkspace" fields:@{@"id":workspace}];
  if ([reply[@"error"][@"code"] isEqual:@"profile"]) {
    self.workspaceProblem = nil;
    HandOffSpace(workspace, [self selectedBrowser]);
    [self refresh];
    return;
  }
  if ([reply[@"ok"] boolValue]) {
    NSString* selected = reply[@"selectedPage"];
    if (selected) [self selectRecord:selected];
    else {
      // A Space with no tabs shows the empty state ("Drop a tab here or press ⌘T"), as a window with no tabs does, rather than
      // a New Tab on a blank page. The page of the Space left behind stays alive behind the cover, and loses the keys.
      NSResponder* responder = self.window.firstResponder;
      NSView* page = self.container.chrome;
      if (page && [responder isKindOfClass:NSView.class] && [(NSView*)responder isDescendantOf:page]) [self.window makeFirstResponder:nil];
      // As under Peek: the hidden page never sees the pointer leave, so a hovered link's address bubble would stay up over
      // the empty Space. Tell it the pointer left.
      auto hidden = [self selectedBrowser];
      if (hidden && hidden->IsValid()) { CefMouseEvent leave; leave.x = 0; leave.y = 0; leave.modifiers = 0; hidden->GetHost()->SendMouseMoveEvent(leave, true); }
    }
    [self alignNativeSplitWithSpaceSoon];
  }
  [self refresh];
}
// The Library over this window's page area. Its actions come back through this window's box, as the sidebar's do.
- (void)showLibrarySection:(NSString*)section {
  if (!layoutConnection || !self.layoutWindow || self.isPrivateWindow || !self.window || self.closingWindow) return;
  if (!libraryActionBoxes) libraryActionBoxes = [NSMutableDictionary dictionary];
  FlareSidebarActions* box = libraryActionBoxes[self.layoutWindow];
  if (!box) { box = [[FlareSidebarActions alloc] init]; libraryActionBoxes[self.layoutWindow] = box; }
  box.shell = self;
  box.fromLibrary = YES;
  NSData* windowID = [self.layoutWindow dataUsingEncoding:NSUTF8StringEncoding];
  if (!FlareLayoutShowLibrary(layoutConnection, (__bridge void*)self.window, static_cast<const uint8_t*>(windowID.bytes), windowID.length,
                            section.UTF8String, HandleSwiftSidebarAction, (__bridge void*)box)) {
    self.workspaceProblem = @"The Library could not be opened for this window.";
    [self refresh];
  }
}
// Create a Space from the Library or the Spaces menu: the Library closes, the sidebar shows, and it opens its panel.
- (void)beginNewSpace {
  FlareLayoutCloseLibraryPanels();
  if (!self.swiftSidebar) return;
  if (self.container && !self.container.sidebarWidth) { self.container.sidebarWidth = SavedSidebarWidth(); [self.container arrange]; }
  if (!FlareSidebarBeginNewSpace((__bridge void*)self.swiftSidebar)) {
    self.workspaceProblem = @"The Create a Space panel is not available in this build.";
    [self refresh];
  }
}
// The Create a Space panel opened or closed (SidebarBridge.h, newSpaceChanged). The SwiftUI frame draws the cover over the page
// card and keeps its clicks; here the hidden page loses keyboard focus, and the selected page gets it back afterwards.
- (void)newSpaceChanged:(BOOL)open {
  if (self.pageCovered == open) return;
  self.pageCovered = open;
  self.container.stripCovered = open;
  NSWindow* window = self.window;
  if (open) {
    // Keys typed before the name field takes focus must not reach the hidden page.
    NSResponder* responder = window.firstResponder;
    NSView* page = self.container.chrome;
    if (page && [responder isKindOfClass:NSView.class] && [(NSView*)responder isDescendantOf:page]) [window makeFirstResponder:nil];
    return;
  }
  // After Cancel, Escape or Create the panel's field is gone; the page (the new Space's, after Create) takes the keys again,
  // unless another text field is being edited.
  __weak FlareNativeShell* weakSelf = self;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.1 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
    FlareNativeShell* shell = weakSelf;
    if (!shell || shell.pageCovered || !shell.window.isKeyWindow) return;
    if ([shell.window.firstResponder isKindOfClass:NSText.class]) return;
    CefRefPtr<CefBrowser> browser = [shell selectedBrowser];
    if (browser && browser->IsValid()) browser->GetHost()->SetFocus(true);
  });
}
// Deletes a profile with no question: the layout removes it, then its data folder goes (now, or at the next start when a
// context of it ran this session). Returns the refusal, or nil once deleted; the banner shows either outcome.
- (NSString*)deleteProfileNow:(NSString*)profile name:(NSString*)name {
  NSDictionary* deleted = WindowlessLayout(@{@"operation":@"deleteProfile",@"id":profile ?: @""});
  NSString* refusal = nil;
  if (![deleted[@"ok"] boolValue]) {
    refusal = deleted[@"error"][@"message"] ?: @"The profile could not be deleted.";
    self.workspaceProblem = refusal;
    fprintf(stderr, "Flare: profile delete failed: %s\n", refusal.UTF8String);
  } else {
    NSString* message = RemoveDeletedProfileData(profile, name);
    self.workspaceProblem = message;
    fprintf(stderr, "Flare: profile deleted: %s\n", message.UTF8String);
  }
  ScheduleWorkspaceRefresh(); [self refresh];
  return refusal;
}
- (void)workspaceAction:(NSDictionary*)action {
  NSString* operation = action[@"operation"];
  if ([operation isEqual:@"dismissProblem"]) { self.workspaceProblem = nil; [self refresh]; return; }
  if ([operation isEqual:@"newDocument"]) { [self newDocument]; return; }
  if ([operation isEqual:@"instantLink"]) { [self instantLink:action[@"name"] newTab:[action[@"newTab"] boolValue]]; return; }
  // Settings belong to the app, so a private window can open them too.
  if ([operation isEqual:@"showSettings"]) {
    NSString* pane = [action[@"name"] isKindOfClass:NSString.class] ? action[@"name"] : nil;
    FlareNativeShowSettings(pane.UTF8String);
    return;
  }
  if (!self.layoutWindow || self.isPrivateWindow) return;
  NSString* record = action[@"record"];
  if ([operation isEqual:@"showLibrary"]) {
    [self showLibrarySection:[action[@"name"] isKindOfClass:NSString.class] ? action[@"name"] : nil];
    return;
  }
  if ([operation isEqual:@"beginNewSpace"]) { [self beginNewSpace]; return; }
  // Spaces and Tabs menu items about the shown Space or page: the same requests the sidebar's own controls send.
  if ([operation isEqual:@"editCurrentSpaceTheme"] || [operation isEqual:@"pinSelectedPage"]) {
    NSString* workspace = self.workspaceReply[@"workspace"], *page = self.workspaceReply[@"selectedPage"];
    if ([operation isEqual:@"editCurrentSpaceTheme"] && [workspace isKindOfClass:NSString.class])
      [self workspaceAction:@{@"operation":@"editWorkspaceTheme",@"workspace":workspace}];
    else if ([operation isEqual:@"pinSelectedPage"] && [page isKindOfClass:NSString.class])
      [self workspaceAction:@{@"operation":@"pinPage",@"record":page}];
    else NSBeep();
    return;
  }
  if ([operation isEqual:@"renameCurrentSpace"] || [operation isEqual:@"deleteCurrentSpace"] || [operation isEqual:@"revealSelectedPage"]) {
    if (!self.swiftSidebar) { NSBeep(); return; }
    // Both need the sidebar on screen.
    if (self.container && !self.container.sidebarWidth) { self.container.sidebarWidth = SavedSidebarWidth(); [self.container arrange]; }
    if (!FlareSidebarMenuCommand((__bridge void*)self.swiftSidebar, [operation isEqual:@"renameCurrentSpace"] ? "renameSpace" : [operation isEqual:@"deleteCurrentSpace"] ? "deleteSpace" : "revealPage")) NSBeep();
    return;
  }
  // Library rows: restore an archived tab (the Archive panel's path), open a download or show it in Finder (the Downloads panel's).
  if ([operation isEqual:@"restoreArchived"]) {
    if ([record isKindOfClass:NSString.class]) RestoreArchivedFromPanel(record.lowercaseString.UTF8String, (__bridge void*)self.window);
    return;
  }
  if ([operation isEqual:@"openDownload"] || [operation isEqual:@"revealDownload"]) {
    if ([record isKindOfClass:NSString.class]) {
      NSDictionary* reply = FlareNativeDownloadAction([operation isEqual:@"openDownload"] ? @"open" : @"reveal", record, false);
      if (![reply[@"ok"] boolValue]) { self.workspaceProblem = reply[@"error"][@"message"] ?: @"The file could not be shown."; [self refresh]; }
    }
    return;
  }
  // Library download rows: the same Downloads actions the Downloads panel runs (ChromiumLibraryProjection.downloadActions).
  static NSDictionary<NSString*, NSString*>* const downloadRowActions = @{
    @"pauseDownload":@"pause", @"resumeDownload":@"resume", @"retryDownload":@"retry", @"cancelDownload":@"cancel",
    @"removeDownload":@"remove", @"clearDownloads":@"clear"};
  NSString* downloadAction = downloadRowActions[operation];
  if (downloadAction) {
    const BOOL clear = [downloadAction isEqual:@"clear"];
    if (!clear && ![record isKindOfClass:NSString.class]) return;
    NSDictionary* reply = FlareNativeDownloadAction(downloadAction, clear ? nil : record, false);
    if (![reply[@"ok"] boolValue]) { self.workspaceProblem = reply[@"error"][@"message"] ?: @"The download could not be changed."; }
    ScheduleWorkspaceRefresh(); [self refresh];
    return;
  }
  // Library Site Style rows: the Site Style switch is the layout's setBoostEnabled; Edit opens that Site Style's editor window.
  if ([operation isEqual:@"setBoostEnabled"]) {
    if (![record isKindOfClass:NSString.class] || ![action[@"enabled"] isKindOfClass:NSNumber.class]) return;
    NSDictionary* reply = WindowlessLayout(@{@"operation":@"setBoostEnabled",@"id":record,@"select":action[@"enabled"]});
    if (![reply[@"ok"] boolValue]) { self.workspaceProblem = reply[@"error"][@"message"] ?: @"The Site Style could not be changed."; [self refresh]; }
    return;
  }
  if ([operation isEqual:@"editBoost"]) {
    if (![record isKindOfClass:NSString.class] || !ShowBoostEditorForRecord(record, [self selectedBrowser])) {
      self.workspaceProblem = @"That Site Style could not be opened.";
      [self refresh];
    }
    return;
  }
  if ([operation isEqual:@"newBoost"]) {
    auto browser = [self selectedBrowser];
    if (!layoutConnection || !browser || !browser->GetMainFrame() || !ShowBoostEditorFor(browser)) {
      self.workspaceProblem = @"Site Styles are available on web pages with an HTTP or HTTPS address.";
      [self refresh];
    }
    return;
  }
  // New Split: a new tab of this Space joins the selected page on the right, through the same path as Add Right Split.
  if ([operation isEqual:@"newSplit"]) {
    NSString* anchor = [self.workspaceReply[@"selectedPage"] isKindOfClass:NSString.class] ? self.workspaceReply[@"selectedPage"] : nil;
    if (!anchor) { [self newTab:nil]; return; }
    NSDictionary* created = [self layout:@"createTab" fields:@{@"title":@"New Tab",@"select":@NO}];
    NSString* blank = [created[@"id"] isKindOfClass:NSString.class] ? created[@"id"] : nil;
    if (![created[@"ok"] boolValue] || !blank) {
      self.workspaceProblem = created[@"error"][@"message"] ?: @"A new tab could not be added for the split.";
      [self refresh]; return;
    }
    self.workspaceProblem = nil;
    [self workspaceAction:@{@"operation":@"splitPage",@"record":blank,@"anchor":anchor,@"name":@"right"}];
    // Refused before anything opened: the empty tab made for it goes again (it has no address, so nothing is archived).
    if (!self.pendingSplit && !SplitsContainRecord([self layout:@"snapshot" fields:nil][@"splits"], blank)) {
      NSString* problem = self.workspaceProblem;
      [self layout:@"closeTab" fields:@{@"id":blank}];
      self.workspaceProblem = problem;
    }
    ScheduleWorkspaceRefresh(); [self refresh]; return;
  }
  // Clear: the layout archives the Space's ordinary tabs with their live addresses; their pages close here. A Space left
  // with nothing selected gets a new tab first, so the window never closes with its last page.
  if ([operation isEqual:@"clearToday"]) {
    NSMutableArray* records = [NSMutableArray array];
    for (const auto& browser : browsers_) if (NSString* bound = pageRecords[@(browser->GetIdentifier())]) [records addObject:bound];
    NSMutableDictionary* fields = [@{@"urls":[self liveAddresses:records]} mutableCopy];
    if ([action[@"workspace"] isKindOfClass:NSString.class]) fields[@"id"] = action[@"workspace"];
    NSDictionary* cleared = [self layout:@"clearToday" fields:fields];
    if (![cleared[@"ok"] boolValue]) {
      self.workspaceProblem = cleared[@"error"][@"message"] ?: @"The Space's tabs could not be cleared.";
      ScheduleWorkspaceRefresh(); [self refresh]; return;
    }
    self.workspaceProblem = nil;
    NSArray* closed = [cleared[@"closedPages"] isKindOfClass:NSArray.class] ? cleared[@"closedPages"] : @[];
    if (closed.count && ![cleared[@"selectedPage"] isKindOfClass:NSString.class]) [self newTab:nil];
    for (NSString* page in closed) {
      for (const auto& browser : browsers_) if ([pageRecords[@(browser->GetIdentifier())] isEqual:page]) { [self closeIdentifier:browser->GetIdentifier()]; break; }
    }
    ScheduleWorkspaceRefresh(); [self refresh]; return;
  }
  if ([operation isEqual:@"editWorkspaceTheme"]) {
    NSData* windowID = [self.layoutWindow dataUsingEncoding:NSUTF8StringEncoding];
    NSData* workspaceID = [action[@"workspace"] dataUsingEncoding:NSUTF8StringEncoding];
    FlareLayoutShowTheme(layoutConnection,(__bridge void*)self.window,static_cast<const uint8_t*>(windowID.bytes),windowID.length,static_cast<const uint8_t*>(workspaceID.bytes),workspaceID.length);
    return;
  }
  if ([operation isEqual:@"moveWorkspace"]) {
    [self layout:@"moveWorkspace" fields:@{@"id":action[@"workspace"],@"before":action[@"anchor"] ?: NSNull.null}];
    ScheduleWorkspaceRefresh(); [self refresh]; return;
  }
  // A Space's emoji: it replaces any glyph (the glyph would otherwise win); an empty name clears both.
  if ([operation isEqual:@"setWorkspaceIcon"]) {
    NSString* emoji = [action[@"name"] isKindOfClass:NSString.class] ? action[@"name"] : @"";
    [self layout:@"setWorkspaceGlyph" fields:@{@"id":action[@"workspace"],@"glyph":NSNull.null}];
    [self layout:@"setWorkspaceIcon" fields:@{@"id":action[@"workspace"],@"icon":emoji.length ? emoji : NSNull.null}];
    ScheduleWorkspaceRefresh(); [self refresh]; return;
  }
  if ([operation isEqual:@"setWorkspaceGlyph"]) {
    [self layout:@"setWorkspaceGlyph" fields:@{@"id":action[@"workspace"],@"glyph":action[@"glyph"] ?: NSNull.null}];
    ScheduleWorkspaceRefresh(); [self refresh]; return;
  }
  if ([operation isEqual:@"toggleFolder"]) {
    [self layout:@"toggleFolder" fields:@{@"id":action[@"folder"]}]; ScheduleWorkspaceRefresh(); [self refresh]; return;
  }
  if ([operation isEqual:@"selectPage"]) { [self selectRecord:record]; return; }
  // From the command bar: a page of any Space; its Space is selected first.
  if ([operation isEqual:@"openPage"]) {
    NSString* space = [self layout:@"pageInfo" fields:@{@"id":record ?: @""}][@"page"][@"workspace"];
    if ([space isKindOfClass:NSString.class] && ![space isEqual:self.workspaceReply[@"workspace"]]) [self selectSpace:space];
    [self selectRecord:record];
    return;
  }
  if ([operation isEqual:@"renamePage"]) {
    [self layout:@"renameTab" fields:@{@"id":record ?: @"",@"name":action[@"name"] ?: @""}]; ScheduleWorkspaceRefresh(); [self refresh]; return;
  }
  if ([operation isEqual:@"setPageIcon"]) {
    [self layout:@"setPageIcon" fields:@{@"id":record ?: @"",@"name":action[@"name"] ?: @""}]; ScheduleWorkspaceRefresh(); [self refresh]; return;
  }
  if ([operation isEqual:@"deleteFolder"]) {
    NSDictionary* reply = [self layout:@"deleteFolder" fields:@{@"id":action[@"folder"],@"name":action[@"name"] ?: @"keep"}];
    // Archived pages leave the layout; their live tabs go with them.
    for (NSString* closed in reply[@"closedPages"] ?: @[]) {
      for (const auto& browser : browsers_) if ([pageRecords[@(browser->GetIdentifier())] isEqual:closed]) { [self closeIdentifier:browser->GetIdentifier()]; break; }
    }
    ScheduleWorkspaceRefresh(); [self refresh]; return;
  }
  if ([operation isEqual:@"renameFolder"]) {
    [self layout:@"renameFolder" fields:@{@"id":action[@"folder"],@"name":action[@"name"] ?: @""}]; ScheduleWorkspaceRefresh(); [self refresh]; return;
  }
  if ([operation isEqual:@"toggleToolbar"]) {
    [self layout:@"toggleToolbar" fields:@{}]; ScheduleWorkspaceRefresh(); [self refresh]; return;
  }
  if ([operation isEqual:@"toggleSplitExpansion"]) {
    [self cancelPendingSplit:nil];
    NSDictionary* toggled = [self layout:@"toggleSplitExpansion" fields:@{}];
    if (![toggled[@"ok"] boolValue]) self.workspaceProblem = toggled[@"error"][@"message"] ?: @"The split could not be resized.";
    // The saved divider weights changed: re-apply them to the native split of the selected page.
    else { self.workspaceProblem = nil; self.restoreSplitRecord = toggled[@"selectedPage"] ?: self.workspaceReply[@"selectedPage"]; }
    ScheduleWorkspaceRefresh(); [self refresh]; return;
  }
  if ([operation isEqual:@"createFolder"]) {
    [self layout:@"createFolder" fields:@{@"name":@"New Folder"}]; ScheduleWorkspaceRefresh(); [self refresh]; return;
  }
  if ([operation isEqual:@"tidyTabs"] || [operation isEqual:@"undoTidy"] || [operation isEqual:@"tidyTitles"] || [operation isEqual:@"undoTidyTitles"]) {
    // `workspace` names the Space (the sidebar's header, a Library column); a menu sends none: this window's Space.
    id space = [action[@"workspace"] isKindOfClass:NSString.class] ? action[@"workspace"] : self.workspaceReply[@"workspace"];
    [self layout:operation fields:@{@"id":space ?: @""}]; ScheduleWorkspaceRefresh(); [self refresh]; return;
  }
  // Pinned tabs and Favorites go back to the saved addresses the layout names; only pages that are live are navigated.
  if ([operation isEqual:@"resetPinnedTab"] || [operation isEqual:@"resetSpacePinned"]) {
    BOOL single = [operation isEqual:@"resetPinnedTab"];
    NSDictionary* reply = [self layout:operation fields:@{@"id":(single ? record : action[@"workspace"]) ?: @""}];
    NSArray* resets = reply[@"resets"];
    if (![resets isKindOfClass:NSArray.class]) { [self refresh]; return; }
    if (single && resets.count == 1 && ![self selectedBrowserBoundTo:resets[0][@"id"]]) [self selectRecord:resets[0][@"id"]];
    for (NSDictionary* reset in resets) {
      for (const auto& live : browsers_) if ([pageRecords[@(live->GetIdentifier())] isEqual:reset[@"id"]]) {
        live->GetMainFrame()->LoadURL([reset[@"url"] UTF8String]);
      }
    }
    ScheduleWorkspaceRefresh(); [self refresh]; return;
  }
  // A drop on a sidebar row: the layout owner places every dragged page, or duplicates one when the copy modifier was
  // held. It needs each page's current address, which only live pages know.
  if ([operation isEqual:@"dropPages"]) {
    NSArray* records = action[@"records"];
    NSMutableDictionary* addresses = [[self liveAddresses:records] mutableCopy];
    NSString* title = [self layout:@"pageInfo" fields:@{@"id":records.firstObject ?: @""}][@"page"][@"title"];
    NSMutableDictionary* fields = [@{@"ids":records ?: @[],@"target":action[@"anchor"] ?: @"",@"name":action[@"name"] ?: @"",
      @"urls":addresses,@"copy":action[@"copy"] ?: @NO} mutableCopy];
    if ([title isKindOfClass:NSString.class]) fields[@"title"] = title;
    NSDictionary* dropped = [self layout:@"dropOn" fields:fields];
    self.workspaceProblem = [dropped[@"ok"] boolValue] ? nil : (dropped[@"error"][@"message"] ?: @"The drop could not be completed.");
    ScheduleWorkspaceRefresh(); [self refresh]; return;
  }
  // Multiple selection: one layout change for every chosen page. Closing goes page by page through `closePage`.
  if ([operation isEqual:@"pinPages"] || [operation isEqual:@"favoritePages"] || [operation isEqual:@"movePages"]) {
    NSArray* records = action[@"records"] ?: @[];
    NSMutableDictionary* fields = [@{@"ids":records,@"urls":[self liveAddresses:records]} mutableCopy];
    if (action[@"workspace"]) fields[@"target"] = action[@"workspace"];
    // A drag between Spaces (App/Spaces/SpaceDrag.swift) names the target area, a pinned folder and the item to go before.
    if ([operation isEqual:@"movePages"]) {
      if ([action[@"name"] isKindOfClass:NSString.class]) fields[@"name"] = action[@"name"];
      if ([action[@"folder"] isKindOfClass:NSString.class]) fields[@"folder"] = action[@"folder"];
      if ([action[@"anchor"] isKindOfClass:NSString.class]) fields[@"before"] = action[@"anchor"];
    }
    NSString* layoutOperation = [operation isEqual:@"pinPages"] ? @"pinTabs" : [operation isEqual:@"favoritePages"] ? @"favoriteTabs" : @"moveTabs";
    NSDictionary* changed = [self layout:layoutOperation fields:fields];
    self.workspaceProblem = [changed[@"ok"] boolValue] ? nil : (changed[@"error"][@"message"] ?: @"The tabs could not be changed.");
    ScheduleWorkspaceRefresh(); [self refresh]; return;
  }
  // Open N Tabs in Split View: two to four chosen tabs of this Space, each joining the one before it on the right, then
  // the first is shown. The layout owner checks every step; a refused step ends the chain.
  if ([operation isEqual:@"splitPages"]) {
    NSArray<NSString*>* records = action[@"records"];
    if (![records isKindOfClass:NSArray.class] || records.count < 2 || records.count > 4) return;
    [self beginSplitSource:records[1] target:records[0] direction:FlareNativeSplitDirection::kRight];
    if (self.pendingSplit) {
      self.splitChain = [[records subarrayWithRange:NSMakeRange(2, records.count - 2)] mutableCopy];
      self.splitChainLast = records[1]; self.splitChainFirst = records[0];
    }
    return;
  }
  if ([operation isEqual:@"separateSplit"]) { [self separateSplitForRecord:record]; return; }
  // A page of another Space of this profile: it moves into this Space (the layout owner checks profile, capacity and the
  // split), then splits like any page here. A page that is open in another window stays there.
  if ([operation isEqual:@"splitFromSpace"]) {
    NSString* target = [action[@"anchor"] isKindOfClass:NSString.class] ? action[@"anchor"] : self.workspaceReply[@"selectedPage"];
    NSString* problem = nil;
    NSDictionary* adopted = nil;
    for (NSNumber* live in pageRecords)
      if ([pageRecords[live] isEqual:record] && ![self browserWithIdentifier:live.intValue]) problem = @"That page is open in another window. Close it there before splitting it here.";
    if (!problem && (!record || !target)) problem = @"Select a page here to split with.";
    if (!problem) {
      adopted = [self layout:@"adoptForSplit" fields:@{@"id":record,@"target":target}];
      if (![adopted[@"ok"] boolValue]) problem = adopted[@"error"][@"message"] ?: @"That page could not join a split here.";
    }
    if (problem) { self.workspaceProblem = problem; [self showFeedback:problem failed:YES]; ScheduleWorkspaceRefresh(); [self refresh]; return; }
    NSString* home = [adopted[@"home"] isKindOfClass:NSString.class] ? adopted[@"home"] : nil;
    [self workspaceAction:@{@"operation":@"splitPage",@"record":record,@"anchor":target,@"name":action[@"name"] ?: @"right"}];
    // The split is still opening: it remembers where the page came from. Already finished or refused: the layout says which.
    if (self.pendingSplit) { self.pendingSplit.adoptedRecord = record; self.pendingSplit.adoptedHome = home; }
    else [self returnAdoptedRecord:record home:home];
    return;
  }
  if ([operation isEqual:@"splitPage"]) {
    [self cancelPendingSplit:nil];
    NSString* targetRecord = action[@"anchor"];
    NSString* directionName = action[@"name"];
    NSDictionary* sourceInfo = [self layout:@"pageInfo" fields:@{@"id":record ?: @""}][@"page"];
    NSDictionary* targetInfo = [self layout:@"pageInfo" fields:@{@"id":targetRecord ?: @""}][@"page"];
    if (!sourceInfo || !targetInfo || [record isEqual:targetRecord] ||
        ![sourceInfo[@"workspace"] isEqual:self.workspaceReply[@"workspace"]] ||
        ![targetInfo[@"workspace"] isEqual:self.workspaceReply[@"workspace"]]) {
      self.workspaceProblem = @"Choose two pages in this Space to split."; [self refresh]; return;
    }
    FlareNativeSplitDirection direction;
    if ([directionName isEqual:@"right"]) direction = FlareNativeSplitDirection::kRight;
    else if ([directionName isEqual:@"left"]) direction = FlareNativeSplitDirection::kLeft;
    else if ([directionName isEqual:@"top"]) direction = FlareNativeSplitDirection::kTop;
    else if ([directionName isEqual:@"bottom"]) direction = FlareNativeSplitDirection::kBottom;
    else return;
    [self beginSplitSource:record target:targetRecord direction:direction];
    return;
  }
  if ([operation isEqual:@"reorderPage"]) {
    NSMutableDictionary* fields = [@{@"id":record} mutableCopy];
    if (action[@"anchor"]) fields[@"target"] = action[@"anchor"];
    [self layout:@"reorderTab" fields:fields]; ScheduleWorkspaceRefresh(); [self refresh]; return;
  }
  if ([operation isEqual:@"selectWorkspace"]) { [self selectSpace:action[@"workspace"]]; return; }
  if ([operation isEqual:@"renameProfile"]) {
    NSDictionary* renamed = WindowlessLayout(@{@"operation":@"renameProfile",@"id":action[@"profile"] ?: @"",@"name":action[@"name"] ?: @""});
    if (![renamed[@"ok"] boolValue]) self.workspaceProblem = renamed[@"error"][@"message"] ?: @"The profile could not be renamed.";
    ScheduleWorkspaceRefresh(); [self refresh]; return;
  }
  if ([operation isEqual:@"deleteProfile"]) {
    NSString* profile = action[@"profile"];
    NSString* name = action[@"name"] ?: @"this profile";
    // Profile Settings has already asked; its request carries `confirmed` and the refusal goes back to that panel.
    if ([action[@"confirmed"] boolValue]) { [self deleteProfileNow:profile name:name]; return; }
    // The same alert Profile Settings shows (Swift owns it): Cancel is the default, Escape cancels, only a click deletes.
    NSAlert* alert = (__bridge_transfer NSAlert*)FlareMakeProfileDeleteAlert(name.UTF8String);
    if (!alert) return;
    alert.window.appearance = self.window.effectiveAppearance;
    // A sheet, not runModal: a nested modal loop would keep quit from finishing while the question is open.
    __weak FlareNativeShell* weakSelf = self;
    // The sheet belongs to this window; a window that is not key would only be focused by the first click on the sheet.
    [NSApp activateIgnoringOtherApps:YES];
    [self.window makeKeyAndOrderFront:nil];
    [alert beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse response) {
      FlareNativeShell* shell = weakSelf;
      if (response != NSAlertSecondButtonReturn) { fprintf(stderr, "Flare: profile delete cancelled\n"); return; }
      if (!shell) { fprintf(stderr, "Flare: profile delete not run: window closed\n"); return; }
      NSString* reason = [shell deleteProfileNow:profile name:name];
      if (reason) {
        // A banner can be missed; the refusal is also a sheet the person has to dismiss.
        NSAlert* refusal = [[NSAlert alloc] init];
        refusal.messageText = [NSString stringWithFormat:@"“%@” was not deleted", name];
        refusal.informativeText = reason;
        [refusal addButtonWithTitle:@"OK"];
        refusal.window.appearance = shell.window.effectiveAppearance;
        [refusal beginSheetModalForWindow:shell.window completionHandler:nil];
      }
    }];
    return;
  }
  if ([operation isEqual:@"assignProfile"] || [operation isEqual:@"createProfile"]) {
    NSString* space = action[@"workspace"];
    id profile = action[@"profile"];
    if ([operation isEqual:@"createProfile"]) {
      // New profiles are named "Profile 2", "Profile 3", …; Default is the first.
      NSArray* existing = WindowlessLayout(@{@"operation":@"profiles"})[@"profiles"][@"profiles"] ?: @[];
      NSDictionary* created = nil;
      for (NSUInteger n = existing.count + 2; n < existing.count + 12 && ![created[@"ok"] boolValue]; n++)
        created = WindowlessLayout(@{@"operation":@"createProfile",@"name":[NSString stringWithFormat:@"Profile %lu",(unsigned long)n]});
      if (![created[@"ok"] boolValue]) { self.workspaceProblem = created[@"error"][@"message"] ?: @"The profile could not be created."; [self refresh]; return; }
      profile = created[@"id"];
    }
    NSMutableDictionary* fields = [@{@"operation":@"assignProfile",@"id":space} mutableCopy];
    if ([profile isKindOfClass:NSString.class]) fields[@"profile"] = profile;
    NSDictionary* assigned = WindowlessLayout(fields);
    if (![assigned[@"ok"] boolValue]) { self.workspaceProblem = assigned[@"error"][@"message"] ?: @"The profile could not be set."; [self refresh]; return; }
    // The window's own Space now belongs elsewhere: show it in its profile's window, and keep this window on a Space
    // of its own profile when there is one.
    NSString* mine = [self profileID];
    BOOL moved = [profile isKindOfClass:NSString.class] ? ![profile isEqual:mine] : mine != nil;
    if (moved && [self.workspaceReply[@"workspace"] isEqual:space]) {
      HandOffSpace(space, [self selectedBrowser]);
      NSDictionary* assignments = assigned[@"profiles"][@"assignments"];
      for (NSDictionary* other in self.workspaceReply[@"sidebar"][@"spaces"]) {
        id owner = assignments[other[@"id"]];
        if ([other[@"id"] isEqual:space] || !(mine ? [owner isEqual:mine] : owner == nil)) continue;
        [self selectSpace:other[@"id"]];
        break;
      }
    }
    ScheduleWorkspaceRefresh(); [self refresh]; return;
  }
  if ([operation isEqual:@"openInNewWindow"]) {
    // CEF cannot re-parent a live browser: a new window opens on this Space and shows the page's address in its own first
    // tab. This tab stays; the page's live state does not travel. The sidebar applies the last-tab rule (WindowsPlan).
    NSString* space = self.workspaceReply[@"workspace"];
    if (![record isKindOfClass:NSString.class] || ![space isKindOfClass:NSString.class]) { NSBeep(); return; }
    if (!pendingHandoffs) pendingHandoffs = [NSMutableDictionary dictionary];
    NSString* profile = [self profileID];
    NSString* address = [self liveAddresses:@[record]][record];
    if (!address.length || !IsWebAddress(address)) { NSBeep(); return; }
    if (!pendingOpenAddresses) pendingOpenAddresses = [NSMutableDictionary dictionary];
    pendingHandoffs[profile ?: @""] = space;
    pendingOpenAddresses[profile ?: @""] = address;
    if (!OpenProfileWindow(profile, [self selectedBrowser])) {
      [pendingHandoffs removeObjectForKey:profile ?: @""]; [pendingOpenAddresses removeObjectForKey:profile ?: @""]; NSBeep(); return;
    }
    return;
  }
  if ([operation isEqual:@"closePage"]) {
    [self cancelPendingSplitForRecord:record];
    NSNumber* preferred = action[@"id"];
    if (preferred && [pageRecords[preferred] isEqual:record] && [self.identifiers containsObject:preferred]) { [self closeIdentifier:preferred.intValue]; return; }
    for (const auto& browser : browsers_) if ([pageRecords[@(browser->GetIdentifier())] isEqual:record]) { [self closeIdentifier:browser->GetIdentifier()]; return; }
    [self layout:@"closeTab" fields:@{@"id":record}];
    ScheduleWorkspaceRefresh(); [self refresh];
  } else if ([operation isEqual:@"createWorkspace"]) {
    // Create a Space: the layout owner resolves the profile (named, else Default when asked, else this window's), checks
    // every field and saves them as one change. A Space of another profile opens in that profile's window.
    NSMutableDictionary* fields = [@{@"name":action[@"name"] ?: @""} mutableCopy];
    for (NSString* key in @[@"icon", @"glyph", @"profile"]) if ([action[key] isKindOfClass:NSString.class]) fields[key] = action[key];
    if ([action[@"theme"] isKindOfClass:NSDictionary.class]) fields[@"theme"] = action[@"theme"];
    if ([action[@"defaultProfile"] isKindOfClass:NSNumber.class]) fields[@"defaultProfile"] = action[@"defaultProfile"];
    NSDictionary* created = [self layout:@"createWorkspace" fields:fields];
    NSString* space = [created[@"id"] isKindOfClass:NSString.class] ? created[@"id"] : nil;
    if (![created[@"ok"] boolValue] || !space) {
      self.workspaceProblem = created[@"error"][@"message"] ?: @"The Space could not be created.";
    } else if ([created[@"workspace"] isEqual:space]) {
      self.workspaceProblem = nil;
      [self newTab:nil]; [self alignNativeSplitWithSpaceSoon];
    } else {
      self.workspaceProblem = nil;
      HandOffSpace(space, [self selectedBrowser]);
    }
  } else if ([operation isEqual:@"renameWorkspace"]) {
    [self layout:@"renameWorkspace" fields:@{@"id":action[@"workspace"],@"name":action[@"name"] ?: @""}];
  } else if ([operation isEqual:@"deleteWorkspace"]) {
    // Delete Space: the layout archives its pages and picks the next Space; this window follows it and closes the live tabs.
    BOOL shown = [action[@"workspace"] isEqual:self.workspaceReply[@"workspace"]];
    NSDictionary* deleted = [self layout:@"deleteWorkspace" fields:@{@"id":action[@"workspace"] ?: @""}];
    if (![deleted[@"ok"] boolValue]) {
      self.workspaceProblem = deleted[@"error"][@"message"] ?: @"The Space could not be deleted.";
    } else {
      self.workspaceProblem = nil;
      if (shown) {
        if ([deleted[@"selectedPage"] isKindOfClass:NSString.class]) [self selectRecord:deleted[@"selectedPage"]]; else [self newTab:nil];
        [self alignNativeSplitWithSpaceSoon];
      }
      NSArray* closed = [deleted[@"closedPages"] isKindOfClass:NSArray.class] ? deleted[@"closedPages"] : @[];
      for (NSString* page in closed) {
        for (const auto& browser : browsers_) if ([pageRecords[@(browser->GetIdentifier())] isEqual:page]) { [self closeIdentifier:browser->GetIdentifier()]; break; }
      }
    }
    ScheduleWorkspaceRefresh(); [self refresh];
  } else {
    NSDictionary* info = [self layout:@"pageInfo" fields:@{@"id":record}][@"page"];
    // Pinned folders have no page info; they move only between pinned places and carry no address.
    if (!info && [operation isEqual:@"placePage"] && [action[@"name"] isEqual:@"pinned"]) {
      NSMutableDictionary* fields = [@{@"id":record,@"name":@"pinned"} mutableCopy];
      if (action[@"anchor"]) fields[@"target"] = action[@"anchor"];
      if (action[@"folder"]) fields[@"folder"] = action[@"folder"];
      self.workspaceProblem = nil;
      [self layout:@"place" fields:fields]; ScheduleWorkspaceRefresh(); [self refresh]; return;
    }
    if (!info) { self.workspaceProblem = @"That page is no longer available."; [self refresh]; return; }
    NSMutableDictionary* fields = [@{@"id":record} mutableCopy];
    NSString* current = info[@"url"];
    for (const auto& browser : browsers_) if ([pageRecords[@(browser->GetIdentifier())] isEqual:record]) {
      NSString* live = PageAddress(browser);
      if (IsWebAddress(live)) current = live;
    }
    if (current) fields[@"url"] = current;
    if ([operation isEqual:@"pinPage"]) [self layout:@"pin" fields:fields];
    else if ([operation isEqual:@"favoritePage"]) [self layout:@"favorite" fields:fields];
    else if ([operation isEqual:@"unpinPage"]) [self layout:@"unpin" fields:fields];
    else if ([operation isEqual:@"unfavoritePage"]) [self layout:@"unfavorite" fields:fields];
    else if ([operation isEqual:@"placePage"]) {
      fields[@"name"] = action[@"name"] ?: @"";
      if (action[@"anchor"]) fields[@"target"] = action[@"anchor"];
      if (action[@"folder"]) fields[@"folder"] = action[@"folder"];
      [self layout:@"place" fields:fields];
    }
    else if ([operation isEqual:@"movePage"]) {
      fields[@"target"] = action[@"workspace"];
      [self layout:@"move" fields:fields];
    }
  }
  ScheduleWorkspaceRefresh();
  [self refresh];
}
// The address each record's page shows now, falling back to its saved one. Pages with none are left out.
- (NSDictionary*)liveAddresses:(NSArray*)records {
  NSMutableDictionary* addresses = [NSMutableDictionary dictionary];
  for (NSString* record in records) {
    NSDictionary* info = [self layout:@"pageInfo" fields:@{@"id":record}][@"page"];
    if ([info[@"url"] isKindOfClass:NSString.class]) addresses[record] = info[@"url"];
    for (const auto& live : browsers_) if ([pageRecords[@(live->GetIdentifier())] isEqual:record]) {
      NSString* current = PageAddress(live);
      if (IsWebAddress(current)) addresses[record] = current;
    }
  }
  return addresses;
}
- (void)confirmedClose:(int)identifier {
  if (!self.layoutWindow || !explicitCloses.contains(identifier)) return;
  NSString* record = pageRecords[@(identifier)];
  if (record) [self layout:@"closeTab" fields:@{@"id":record}];
  ScheduleWorkspaceRefresh();
}
- (void)navigationFinished:(int)identifier {
  initialLoads.erase(identifier);
  for (const auto& browser : browsers_) if (browser->GetIdentifier() == identifier) {
    // The intended address is kept until a real web page has loaded (the blank landing page finishes first).
    if (IsWebAddress(PageAddress(browser))) [intendedAddresses removeObjectForKey:@(identifier)];
    [self syncWorkspace:browser]; break;
  }
}

- (void)reconcileMissingPages {
  if (!self.layoutWindow) return;
  auto copy = browsers_;
  // One question for the whole window (which of these records are still pages of a Space), not one per tab.
  NSMutableArray<NSString*>* records = [NSMutableArray array];
  for (const auto& browser : copy) {
    int id = browser->GetIdentifier();
    NSString* record = pageRecords[@(id)];
    if (record && !peerCloses.contains(id) && !canceledPeerCloses.contains(id)) [records addObject:record];
  }
  if (!records.count) return;
  NSDictionary* reply = [self layout:@"pageWorkspaces" fields:@{@"ids":records}];
  NSDictionary* present = reply[@"pageWorkspaces"];
  if (![reply[@"ok"] boolValue] || ![present isKindOfClass:NSDictionary.class]) return;
  for (const auto& browser : copy) {
    int id = browser->GetIdentifier();
    NSString* record = pageRecords[@(id)];
    if (!record || peerCloses.contains(id) || canceledPeerCloses.contains(id)) continue;
    if (!present[record]) {
      [self keepWindowOpenBeforeClosing:id];
      peerCloses.insert(id);
      explicitCloses.erase(id);
      browser->GetHost()->CloseBrowser(false);
    }
  }
}
- (NSArray*)recordBindings {
  NSMutableArray* result = [NSMutableArray array];
  for (const auto& browser : browsers_) {
    NSNumber* id = @(browser->GetIdentifier());
    if (pageRecords[id]) [result addObject:@{@"native":id,@"record":pageRecords[id]}];
  }
  return result;
}

@end

static void HandleSwiftSidebarAction(const char* request, void* context) {
  FlareNativeShell* shell = ((__bridge FlareSidebarActions*)context).shell;
  const BOOL fromLibrary = ((__bridge FlareSidebarActions*)context).fromLibrary;
  if (!shell || !request) return;
  NSString* text = [NSString stringWithUTF8String:request];
  NSDictionary* action = [NSJSONSerialization JSONObjectWithData:[text dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
  if (![action isKindOfClass:NSDictionary.class]) return;
  NSString* operation = action[@"operation"];
  if ([operation isEqual:@"select"]) [shell selectIdentifier:[action[@"id"] intValue]];
  else if ([operation isEqual:@"close"]) [shell closeIdentifier:[action[@"id"] intValue]];
  else if ([operation isEqual:@"unload"]) [shell unloadIdentifier:[action[@"id"] intValue]];
  else if ([operation isEqual:@"moveToSavedWindow"]) MoveBlankTabToSavedWindow(shell, [action[@"id"] intValue]);
  // The sidebar's New Tab (and its +) is ⌘T: the command bar in new-tab mode; a tab is made only when something is chosen.
  else if ([operation isEqual:@"new"]) {
    if (!(shell.container.embedded && shell.swiftSidebar && !shell.isPrivateWindow && FlareSidebarOpenCommandBar((__bridge void*)shell.swiftSidebar, "", true))) [shell newTab:nil];
  }
  else if ([operation isEqual:@"importData"]) FlareNativeShowImport([shell selectedBrowser]);
  else if ([operation isEqual:@"exportBookmarks"]) FlareNativeShowExport([shell selectedBrowser]);
  else if ([operation isEqual:@"showArchive"]) { if (fromLibrary) ShowArchiveWindow([shell selectedBrowser]); else FlareNativeShowArchive([shell selectedBrowser]); }
  else if ([operation isEqual:@"showDownloads"]) { if (fromLibrary) ShowDownloadsWindow([shell selectedBrowser]); else FlareNativeShowDownloads([shell selectedBrowser]); }
  else if ([operation isEqual:@"installStoreItem"]) {
    if (shell.isPrivateWindow || shell.storeRequest) return;
    const NSUInteger generation = ++shell.storeGeneration;
    __weak FlareNativeShell* weakShell = shell;
    auto completed = std::make_shared<bool>(false);
    shell.storeRequest = FlareWebStoreInstall([shell selectedBrowser], [weakShell, generation, completed](bool success, std::string error) {
      *completed = true;
      FlareNativeShell* owner = weakShell;
      if (!owner || owner.storeGeneration != generation || owner.closingWindow) return;
      owner.storeRequest = 0;
      owner.workspaceProblem = success ? @"Extension installed." : (error.empty() ? @"The extension was not installed." : [NSString stringWithUTF8String:error.c_str()]);
      [owner refresh];
    });
    if (*completed) shell.storeRequest = 0;
    if (!shell.storeRequest && !*completed) {
      shell.workspaceProblem = @"Open a Chrome Web Store extension detail page in a build with Store installation support.";
      [shell refresh];
    }
  }
  else if ([operation isEqual:@"mediaToggle"] || [operation isEqual:@"mediaMute"] || [operation isEqual:@"mediaPip"] || [operation isEqual:@"mediaClose"]) {
    const int identifier = [action[@"id"] intValue];
    auto target = [shell browserWithIdentifier:identifier];
    if (!target) return;
    __weak FlareNativeShell* weakShell = shell;
    FlareNativeMediaAction(target, [[operation substringFromIndex:5].lowercaseString UTF8String], ^(NSString* problem) {
      FlareNativeShell* owner = weakShell;
      if (problem) owner.workspaceProblem = problem;
      [owner refresh];
    });
  }
  else if ([operation isEqual:@"translatePage"]) {
    if (!FlareNativeShowTranslation([shell selectedBrowser])) {
      shell.workspaceProblem = @"Open a web page to translate it. Translate Page needs macOS 15 or later.";
      [shell refresh];
    }
  }
  else if ([operation isEqual:@"translateSelection"]) {
    if (!FlareNativeTranslateSelection([shell selectedBrowser], nil)) {
      shell.workspaceProblem = @"Open a web page and select some text to translate it.";
      [shell refresh];
    }
  }
  else if ([operation isEqual:@"showSiteSettings"]) {
    if (!FlareNativeShowSiteSettings([shell selectedBrowser])) {
      shell.workspaceProblem = @"Open a web page to choose its site settings.";
      [shell refresh];
    }
  }
  else if ([operation isEqual:@"showBoosts"]) { if (fromLibrary) ShowBoostsWindow(); else FlareNativeShowBoosts(); }
  else if ([operation isEqual:@"clearSiteData"]) {
    NSString* kind = action[@"name"];
    auto browser = [shell selectedBrowser];
    if (![kind isKindOfClass:NSString.class] || !FlareNativeClearSiteData(browser, kind.UTF8String)) {
      shell.workspaceProblem = @"Open a web page to clear its site data.";
      [shell refresh];
    }
  }
  else if ([operation isEqual:@"showBoostEditor"]) {
    auto browser = [shell selectedBrowser];
    if (!shell.isPrivateWindow && layoutConnection && browser && browser->GetMainFrame()) {
      if (!ShowBoostEditorFor(browser)) {
        shell.workspaceProblem = @"Site Styles are available on web pages with an HTTP or HTTPS address.";
        [shell refresh];
      }
    }
  }
  else if ([operation isEqual:@"find"]) [shell findRequest:action];
  else if ([operation isEqual:@"emulateDevice"]) {
    NSString* name = action[@"name"];
    if (![name isKindOfClass:NSString.class] || !FlareNativeEmulateDevice([shell selectedBrowser], name.UTF8String)) {
      shell.workspaceProblem = @"Open a page to emulate a device.";
      [shell refresh];
    }
  }
  else if ([operation isEqual:@"toggle"]) FlareNativeToggleSidebar([shell selectedBrowser]);
  // A drag of the sidebar's edge ended: the layout saves the clamped width or says the sidebar should hide.
  else if ([operation isEqual:@"setSidebarWidth"]) {
    NSDictionary* reply = WindowlessLayout(@{@"operation":@"setSidebarWidth",@"width":action[@"width"] ?: @0});
    if ([reply[@"ok"] boolValue]) { shell.container.sidebarWidth = [reply[@"collapse"] boolValue] ? 0 : [reply[@"sidebarWidth"] doubleValue]; [shell.container arrange]; }
    ScheduleWorkspaceRefresh(); [shell refresh]; return;
  }
  else if ([operation isEqual:@"command"]) {
    NSString* command = action[@"command"];
    if ([command isKindOfClass:NSString.class]) {
      [shell performChromeCommand:command.UTF8String];
      // Developer Tools open asynchronously; Page Tools reads their state from the next snapshot.
      if ([command isEqual:@"IDC_DEV_TOOLS"]) {
        __weak FlareNativeShell* weakShell = shell;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ [weakShell refresh]; });
      }
    }
  }
  else if ([operation isEqual:@"paletteQuery"]) {
    NSString* query = action[@"name"];
    NSArray* suggestions = [action[@"suggestions"] isKindOfClass:NSArray.class] ? action[@"suggestions"] : nil;
    if ([query isKindOfClass:NSString.class] && query.length <= 4096) [shell paletteQuery:query suggestions:suggestions];
  }
  else if ([operation isEqual:@"runExtension"]) {
    NSString* identifier = action[@"name"];
    NSArray* numbers = @[action[@"x"] ?: NSNull.null, action[@"y"] ?: NSNull.null, action[@"width"] ?: NSNull.null, action[@"height"] ?: NSNull.null];
    BOOL valid = [identifier isKindOfClass:NSString.class];
    BOOL anchored = YES;
    for (id value in numbers) anchored = anchored && [value isKindOfClass:NSNumber.class] && isfinite([value doubleValue]);
    // From the command bar there is no button to hang the popup from: it opens at the page bar's right end, where the buttons are.
    if (valid && anchored) [shell runExtension:identifier rect:NSMakeRect([numbers[0] doubleValue], [numbers[1] doubleValue], [numbers[2] doubleValue], [numbers[3] doubleValue])];
    else if (valid) [shell runExtension:identifier rect:NSMakeRect(shell.window.frame.size.width - 60, 44, 28, 28)];
  }
  else if ([operation isEqual:@"runExtensionCommand"]) {
    NSString* identifier = action[@"name"];
    NSString* command = action[@"command"];
    if ([identifier isKindOfClass:NSString.class] && [command isKindOfClass:NSString.class]) [shell runExtensionCommand:identifier command:command];
  }
  else if ([operation isEqual:@"openInNewTab"]) {
    NSString* typed = action[@"name"];
    if ([typed isKindOfClass:NSString.class]) [shell openInNewTab:typed];
  }
  else if ([operation isEqual:@"copyPageLink"] || [operation isEqual:@"pasteAndGo"]) {
    auto browser = [shell selectedBrowser];
    if (!browser || !browser->IsValid() || !browser->GetMainFrame()) {
      shell.workspaceProblem = @"Select a page first.";
    } else {
      bool paste = [operation isEqual:@"pasteAndGo"];
      NSMutableDictionary* fields = RequestFor(shell, @{@"operation":operation});
      if (!paste) {
        fields[@"name"] = action[@"name"] ?: @"address";
        fields[@"url"] = PageAddress(browser) ?: @"";
        fields[@"title"] = pageTitles[@(browser->GetIdentifier())] ?: @"";
      }
      __weak FlareNativeShell* weakShell = shell;
      CefRefPtr<CefBrowser> copyBrowser = browser;  // released when the call finishes or its browser closes (FlareDevToolsBrowserClosed)
      // Runs the layout's clipboard action and reports its outcome; `selection` is the page's selected text (quote only).
      void (^finish)(NSString*) = ^(NSString* selection) {
        FlareNativeShell* target = weakShell;
        if (!target || !copyBrowser || !copyBrowser->IsValid()) return;
        if (selection.length) fields[@"value"] = selection;
        NSDictionary* result = WindowlessLayout(fields);
        if (![result[@"ok"] boolValue]) target.workspaceProblem = result[@"error"][@"message"] ?: @"The clipboard action failed.";
        else if (paste) {
          NSString* url = result[@"address"];
          if ([url isKindOfClass:NSString.class]) { copyBrowser->GetMainFrame()->LoadURL(url.UTF8String); copyBrowser->GetHost()->SetFocus(true); target.workspaceProblem = nil; }
        } else {
          NSString* message = result[@"feedback"];
          if ([message isKindOfClass:NSString.class] && target.swiftSidebar) {
            NSData* text = [message dataUsingEncoding:NSUTF8StringEncoding];
            FlareSidebarShowFeedback((__bridge void*)target.swiftSidebar,
                static_cast<const uint8_t*>(text.bytes), text.length, false);
          }
        }
        [target refresh];
      };
      // Copy as Quote takes the page's selected text, read through DevTools; with none (or no way to ask) it copies the link.
      if (!paste && [fields[@"name"] isEqual:@"quote"] && FlareNativeTranslateSelection(browser, finish)) return;
      finish(nil);
      return;
    }
    [shell refresh];
  }
  else if ([operation isEqual:@"navigate"]) {
    NSString* typed = action[@"name"];
    if ([typed isKindOfClass:NSString.class]) [shell navigateTo:typed];
  }
  else if ([operation isEqual:@"newSpaceChanged"]) {
    id open = action[@"open"];
    if ([open isKindOfClass:NSNumber.class]) [shell newSpaceChanged:[open boolValue]];
  }
  // The top strip's address for a pane: that pane is selected, then Flare's command bar opens with its address.
  else if ([operation isEqual:@"stripAddress"]) {
    NSString* seed = [action[@"name"] isKindOfClass:NSString.class] ? action[@"name"] : @"";
    const int identifier = [action[@"id"] isKindOfClass:NSNumber.class] ? [action[@"id"] intValue] : 0;
    if (identifier && identifier != shell.focused && [shell browserWithIdentifier:identifier]) [shell selectIdentifier:identifier];
    if (shell.swiftSidebar && seed.length <= 8192) FlareSidebarOpenCommandBar((__bridge void*)shell.swiftSidebar, seed.UTF8String, false);
  } else [shell workspaceAction:action];
}

namespace {
NSMutableDictionary<NSValue*, FlareNativeShell*>* shells;
std::map<int, CefRefPtr<CefBrowser>> pages;
NSMapTable<NSNumber*, NSWindow*>* owners;
NSMutableArray* observations;
bool active = false;
bool reconciliationScheduled = false;
NSValue* Key(NSWindow* window) { return [NSValue valueWithNonretainedObject:window]; }
bool workspaceRefreshScheduled = false;
// A structural change is waiting: the scheduled refresh also reconciles pages and splits.
bool workspaceRefreshFull = false;
// The windows whose own page changed title or address since the last refresh (metadataUnknown: one change named none).
// A window whose open page changed already shows the live title; it needs no new snapshot for its own change.
NSMutableSet<NSString*>* metadataOrigins;
bool metadataUnknown = false;
// Windows whose layout snapshot was skipped while hidden or minimized; they refresh when shown, key or deminiaturized.
NSMutableSet<NSValue*>* staleWorkspaceWindows;
bool WorkspaceWindowVisible(FlareNativeShell* shell) {
  NSWindow* window = shell.window;
  return window && window.isVisible && !window.isMiniaturized;
}
void RefreshWorkspaceIfStale(NSWindow* window) {
  NSValue* key = Key(window);
  if (!window || ![staleWorkspaceWindows containsObject:key]) return;
  FlareNativeShell* shell = shells[key];
  if (!shell || !WorkspaceWindowVisible(shell)) return;
  [staleWorkspaceWindows removeObject:key];
  [shell refreshWorkspace];
}
void ScheduleWorkspaceRefresh(bool metadataOnly, NSString* origin) {
  if (!metadataOnly) workspaceRefreshFull = true;
  else if (origin) { if (!metadataOrigins) metadataOrigins = [NSMutableSet set]; [metadataOrigins addObject:origin]; }
  else metadataUnknown = true;
  if (!active || workspaceRefreshScheduled || !layoutConnection) return;
  workspaceRefreshScheduled = true;
  dispatch_async(dispatch_get_main_queue(), ^{
    workspaceRefreshScheduled = false;
    const bool full = workspaceRefreshFull;
    workspaceRefreshFull = false;
    NSSet<NSString*>* origins = [metadataOrigins copy];
    const bool unknown = metadataUnknown;
    [metadataOrigins removeAllObjects]; metadataUnknown = false;
    if (!active || !layoutConnection) return;
    if (!staleWorkspaceWindows) staleWorkspaceWindows = [NSMutableSet set];
    for (NSValue* key in shells.allKeys) {
      FlareNativeShell* shell = shells[key];
      if (!shell) continue;
      if (full) [shell reconcileMissingPages];
      // Only its own pages' titles or addresses changed: the page event already redrew it with the live values.
      const bool ownMetadataOnly = !full && !unknown && origins.count == 1 && shell.layoutWindow && [origins containsObject:shell.layoutWindow];
      if (ownMetadataOnly) continue;
      if (WorkspaceWindowVisible(shell)) { [staleWorkspaceWindows removeObject:key]; [shell refreshWorkspace]; }
      else [staleWorkspaceWindows addObject:key];
      if (full) { [shell reconcileNativeSplits]; [shell restoreRequestedSplit]; [shell reconcilePendingSplit]; }
    }
  });
}
void ObserveNativeTransfers() {
  if (observations) return;
  active = true;
  observations = [NSMutableArray array];
  owners = [NSMapTable strongToWeakObjectsMapTable];
  // Closing the Developer Mode bar: the page takes back the space it reserved (applyPageChrome reads the bar from the strip).
  [observations addObject:[NSNotificationCenter.defaultCenter addObserverForName:@"FlareDeveloperBarChanged" object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification*) {
    for (FlareNativeShell* shell in shells.allValues) [shell.container syncStrip];
  }]];
  [observations addObject:[NSNotificationCenter.defaultCenter addObserverForName:@"FlareLayoutDidChange" object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification* change) {
    // A page's new title or address (every navigation) changes no theme, Space or split.
    const bool metadata = [change.userInfo[@"metadata"] boolValue];
    NSString* origin = [change.userInfo[@"window"] isKindOfClass:NSString.class] ? change.userInfo[@"window"] : nil;
    ScheduleWorkspaceRefresh(metadata, origin);
    // A Space's theme or colour may have changed: pages that share it get the new palette.
    if (!metadata && FlareNativePowerup("shareTheme")) ApplyThemeVariablesToAll(false);
  }]];
  // A message (and maybe a page to show) from work the layout finished after its request returned.
  [observations addObject:[NSNotificationCenter.defaultCenter addObserverForName:@"FlareLayoutNotice" object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification* notice) {
    for (FlareNativeShell* shell in shells.allValues) {
      if (![shell.layoutWindow isEqual:notice.userInfo[@"window"]] || shell.closingWindow) continue;
      if ([notice.userInfo[@"failed"] boolValue]) { shell.workspaceProblem = notice.userInfo[@"text"]; [shell showFeedback:notice.userInfo[@"text"] failed:YES]; }
      else [shell showFeedback:notice.userInfo[@"text"] failed:NO];
      NSString* open = notice.userInfo[@"open"];
      if ([notice.userInfo[@"openAll"] isKindOfClass:NSArray.class]) [shell openRecords:notice.userInfo[@"openAll"]];
      else if ([open isKindOfClass:NSString.class]) [shell selectRecord:open];
      [shell refresh];
    }
  }]];
  // "Summarize Link with Flare" on a link Flare refuses: the reason is shown in the window it was chosen in.
  [observations addObject:[NSNotificationCenter.defaultCenter addObserverForName:@"FlareLinkSummaryRefused" object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification* notice) {
    FlareNativeShell* shell = [notice.object isKindOfClass:NSWindow.class] ? shells[Key(notice.object)] : nil;
    NSString* text = notice.userInfo[@"text"];
    if (shell && !shell.closingWindow && [text isKindOfClass:NSString.class]) [shell showFeedback:text failed:YES];
  }]];
  // Chrome can transfer WebContents without any CEF navigation/focus callback.
  // Native window updates are the commit boundary. Coalesce them, then inspect
  // the current CEF owner. Do not refresh rows when ownership did not change.
  for (NSNotificationName name in @[NSWindowDidBecomeKeyNotification, NSWindowDidBecomeMainNotification,
                                     NSWindowWillCloseNotification, NSWindowDidResizeNotification]) {
    id token = [NSNotificationCenter.defaultCenter addObserverForName:name object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification* notification) {
      if ([notification.name isEqual:NSWindowWillCloseNotification]) {
        FlareNativeShell* closing = shells[Key(notification.object)];
        [closing stopObservingNestedResize];
        [closing clearPopupAnchor];
        closing.closingWindow = YES;
        [closing cancelPendingSplit:@"Split canceled because its window closed."];
      }
      if ([notification.name isEqual:NSWindowDidResizeNotification]) [shells[Key(notification.object)] syncPopupAnchor];
      if (reconciliationScheduled || !active) return;
      reconciliationScheduled = true;
      dispatch_async(dispatch_get_main_queue(), ^{
        reconciliationScheduled = false;
        if (!active) return;
        for (FlareNativeShell* shell in shells.allValues) [shell.container arrange];
        auto snapshot = pages;
        for (const auto& [identifier, browser] : snapshot) {
          NSWindow* current = FlareNativeWindowForBrowser(browser);
          if (!current) continue;
          if ([owners objectForKey:@(identifier)] == current && shells[Key(current)].window == current) continue;
          FlareNativeBrowserChanged(browser, true);
        }
      });
    }];
    [observations addObject:token];
  }
  for (NSNotificationName name in @[NSWindowDidBecomeKeyNotification, NSWindowDidDeminiaturizeNotification]) {
    [observations addObject:[NSNotificationCenter.defaultCenter addObserverForName:name object:nil queue:NSOperationQueue.mainQueue
      usingBlock:^(NSNotification* notification) { if ([notification.object isKindOfClass:NSWindow.class]) RefreshWorkspaceIfStale(notification.object); }]];
  }
  // Moving a window changes the screen rectangle of the popup anchor but nothing else Flare reconciles.
  [observations addObject:[NSNotificationCenter.defaultCenter addObserverForName:NSWindowDidMoveNotification object:nil queue:NSOperationQueue.mainQueue
    usingBlock:^(NSNotification* notification) { [shells[Key(notification.object)] syncPopupAnchor]; }]];
}
}
static void StartResumableDownloadPolling(CefRefPtr<CefBrowser> browser);
void FlareNativeBrowserChanged(CefRefPtr<CefBrowser> browser, bool enabled) {
  if (!enabled || browser->IsPopup()) return;
  ObserveNativeTransfers();
  pages[browser->GetIdentifier()] = browser;
  NSWindow* window = FlareNativeWindowForBrowser(browser);
  if (!window) return;
  if (!shells) shells = [NSMutableDictionary dictionary];
  // A native Chrome tab can move to another window without being destroyed.
  // Reconcile against the current native owner only once it is known. A nil
  // handle during attachment is not proof that the previous owner disappeared.
  for (NSValue* key in shells.allKeys) {
    FlareNativeShell* previous = shells[key];
    if (previous.window == window) continue;
    [previous removed:browser->GetIdentifier()];
    if (previous.empty) [shells removeObjectForKey:key];
  }
  FlareNativeShell* shell = shells[Key(window)];
  if (shell && shell.window != window) { [shells removeObjectForKey:Key(window)]; shell = nil; }
  if (!shell) {
    shell = [[FlareNativeShell alloc] initWithWindow:window];
    if (shell) shells[Key(window)] = shell;
    const std::string cache = browser->GetHost()->GetRequestContext()->GetCachePath().ToString();
    // Views windows carry the number of the request that made them; only an engine that cannot tag windows falls back to the next one.
    const bool tagging = FlareViewsHostRequested();
    if (shell && !cache.empty() && !ProfileFromCachePath(cache) && FlareLayoutBlankClaim(tagging ? FlareViewsHostWindowTag(window) : 0, !tagging)) { shell.blank = YES;
      // As in the WebKit app, a blank window starts with its sidebar hidden (Toggle Sidebar and the edge reveal still show it).
      if (shell.container.sidebarWidth) { shell.container.sidebarWidth = 0; [shell.container arrange]; } }
  }
  if (shell) [owners setObject:window forKey:@(browser->GetIdentifier())];
  [shell changed:browser];
  StartResumableDownloadPolling(browser);
}
static void EndPrivateDownloadsIfNone();
static void ReleasePrivateContextsIfNone();
void FlareNativeBrowserClosed(int identifier) {
  FlareDevToolsBrowserClosed(identifier);
  notificationPages.erase(identifier);
  ForgetMedia(identifier);
  BoostPickBrowserClosed(identifier);
  faviconPages.erase(identifier);
  faviconPending.erase(identifier);
  FlareLayoutFaviconClosed(identifier);
  for (FlareNativeShell* shell in shells.allValues) [shell cancelPendingSplitForIdentifier:identifier];
  for (FlareNativeShell* shell in shells.allValues) if ([shell.identifiers containsObject:@(identifier)]) [shell confirmedClose:identifier];
  explicitCloses.erase(identifier);
  startupPlaceholders.erase(identifier);
  emptyPlaceholders.erase(identifier);
  initialLoads.erase(identifier);
  peerCloses.erase(identifier); canceledPeerCloses.erase(identifier);
  [pendingPages removeObjectForKey:@(identifier)];
  [pageRecords removeObjectForKey:@(identifier)];
  [closeReturns removeObjectForKey:@(identifier)];
  [lastMetadata removeObjectForKey:@(identifier)];
  pages.erase(identifier);
  [owners removeObjectForKey:@(identifier)];
  [pageTitles removeObjectForKey:@(identifier)];
  lastShown.erase(identifier);
  for (NSValue* key in shells.allKeys) {
    FlareNativeShell* shell = shells[key];
    [shell removed:identifier];
    if (shell.empty) [shells removeObjectForKey:key];
  }
  EndPrivateDownloadsIfNone();
  ReleasePrivateContextsIfNone();
}
void FlareNativeFocusChanged(CefRefPtr<CefBrowser> browser) {
  [shells[Key(FlareNativeWindowForBrowser(browser))] focus:browser->GetIdentifier()];
}
void FlareNativeTitleChanged(CefRefPtr<CefBrowser> browser, const std::string& title) {
  if (!active || browser->IsPopup()) return;
  if (!pageTitles) pageTitles = [NSMutableDictionary dictionary];
  pageTitles[@(browser->GetIdentifier())] = [NSString stringWithUTF8String:title.c_str()];
  // The engine reports the change (UpdateNative) right after this, with the new title already stored.
}
// The page's size in points in a Views window, for runtime checks; null elsewhere.
static id FlarePageSize(NSWindow* window) {
  double width = 0, height = 0;
  return FlareViewsHostPageSize(window, &width, &height) ? @[@(width), @(height)] : (id)NSNull.null;
}
void FlareNativeRunTestCommand(const char* command) {
  NSString* input = [NSString stringWithUTF8String:command];
  // perf-counters: the main-thread work counters since launch (Tools/perf.mjs reads them before and after a step).
  if ([input isEqualToString:@"perf-counters"]) {
    char* report = FlareLayoutPerfCounters(nullptr);
    fprintf(stdout, "FLARE_NATIVE %s\n", report ?: "{}");
    fflush(stdout);
    FlareLayoutFreeString(report);
    return;
  }
  FlareNativeShell* shell = nil;
  for (FlareNativeShell* candidate in shells.allValues) if (candidate.window.isKeyWindow || candidate.container.panel.isKeyWindow) { shell = candidate; break; }
  if (!shell) shell = shells.allValues.firstObject;
  // Multi-window fixtures name the actual layout owner instead of relying on
  // focus, which can belong to a separate theme designer window.
  // Runtime checks: close the window of a layout identity, as its close button would (a window showing an empty Space has
  // no page to close instead).
  if ([input hasPrefix:@"close-window-at "]) {
    NSString* target = [input substringFromIndex:@"close-window-at ".length];
    for (FlareNativeShell* candidate in shells.allValues)
      if ([candidate.layoutWindow isEqualToString:target]) { [candidate.window performClose:nil]; break; }
    return;
  }
  if ([input hasPrefix:@"ui-at "]) {
    NSData* data = [[input substringFromIndex:6] dataUsingEncoding:NSUTF8StringEncoding];
    id envelope = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if ([envelope isKindOfClass:NSDictionary.class] && [envelope[@"window"] isKindOfClass:NSString.class] &&
        [envelope[@"action"] isKindOfClass:NSDictionary.class]) {
      shell = nil;
      for (FlareNativeShell* candidate in shells.allValues)
        if ([candidate.layoutWindow isEqualToString:envelope[@"window"]]) { shell = candidate; break; }
      NSData* action = [NSJSONSerialization dataWithJSONObject:envelope[@"action"] options:0 error:nil];
      if (!shell.swiftSidebar || !FlareSidebarPerformAction((__bridge void*)shell.swiftSidebar,static_cast<const uint8_t*>(action.bytes),action.length))
        fprintf(stderr,"Flare: addressed sidebar action was refused\n");
    }
  }
  if ([input hasPrefix:@"ui-snapshot "] && shell.swiftSidebar) {
    NSString* path = [input substringFromIndex:12];
    NSView* view = shell.swiftSidebar;
    [view layoutSubtreeIfNeeded];
    NSBitmapImageRep* bitmap = [view bitmapImageRepForCachingDisplayInRect:view.bounds];
    if (bitmap && path.isAbsolutePath) {
      [view cacheDisplayInRect:view.bounds toBitmapImageRep:bitmap];
      NSData* png = [bitmap representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
      if (![png writeToFile:path atomically:YES]) fprintf(stderr,"Flare: sidebar snapshot failed\n");
    }
  }
  if ([input hasPrefix:@"ui-swipe "] && shell.swiftSidebar) {
    NSData* data = [[input substringFromIndex:9] dataUsingEncoding:NSUTF8StringEncoding];
    id request = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if ([request isKindOfClass:NSDictionary.class] && [request[@"phase"] isKindOfClass:NSNumber.class] &&
        [request[@"dx"] isKindOfClass:NSNumber.class] && [request[@"dy"] isKindOfClass:NSNumber.class]) {
      if (!FlareSidebarPerformSwipe((__bridge void*)shell.swiftSidebar,[request[@"phase"] intValue],[request[@"dx"] doubleValue],[request[@"dy"] doubleValue]))
        fprintf(stderr,"Flare: sidebar swipe was refused\n");
    }
  }
  // command-bar <0|1> <query>: open Flare's command bar with the query; 1 also chooses the highlighted result.
  if ([input hasPrefix:@"command-bar "] && input.length > 14 && shell.swiftSidebar) {
    const bool submit = [input characterAtIndex:12] == '1';
    if (!FlareSidebarCommandBarForTest((__bridge void*)shell.swiftSidebar, [input substringFromIndex:14].UTF8String, submit))
      fprintf(stderr, "Flare: command bar was refused\n");
  }
  // peek <x> <y>: the pointer at that point of the window (top-left origin), for the hover-edge sidebar reveal.
  if ([input hasPrefix:@"peek "] && shell.swiftSidebar) {
    double x = 0, y = 0;
    if (sscanf(input.UTF8String, "peek %lf %lf", &x, &y) != 2 || !FlareSidebarPeekForTest((__bridge void*)shell.swiftSidebar, x, y))
      fprintf(stderr, "Flare: peek was refused\n");
  }
  // extension <id>: press that extension's page bar button, as a click does.
  if ([input hasPrefix:@"extension "] && input.length > 10 && shell.swiftSidebar) {
    if (!FlareSidebarPressExtensionForTest((__bridge void*)shell.swiftSidebar, [input substringFromIndex:10].UTF8String))
      fprintf(stderr, "Flare: extension button is not in the page bar\n");
  }
  if ([input hasPrefix:@"ui "] && shell.swiftSidebar) {
    NSData* action = [[input substringFromIndex:3] dataUsingEncoding:NSUTF8StringEncoding];
    if (!FlareSidebarPerformAction((__bridge void*)shell.swiftSidebar,static_cast<const uint8_t*>(action.bytes),action.length))
      fprintf(stderr,"Flare: sidebar action was refused\n");
  }
  // fullscreen: the window's green button, for runtime checks of the full-screen layout.
  if ([input isEqualToString:@"fullscreen"]) [shell.window toggleFullScreen:nil];
  if ([input isEqualToString:@"toggle"]) {
    shell.container.sidebarWidth = shell.container.sidebarWidth ? 0 : SavedSidebarWidth();
    [shell.container arrange];
  }
  NSMutableArray* windows = [NSMutableArray array];
  for (FlareNativeShell* current in shells.allValues) {
    [windows addObject:@{@"rows":@(current.rowCount), @"ids":current.identifiers, @"owners":current.nativeOwners, @"number":@(current.window.windowNumber), @"selected":@(current.focused),
      @"sidebar":@(current.container.sidebarWidth), @"content":@(current.container.chrome.frame.size.width - (current.container.embedded ? current.container.sidebarWidth : 0)),
      @"window":@(current.container.chrome.frame.size.width + (current.container.embedded ? 0 : current.container.sidebarWidth)),@"embedded":@(current.container.embedded), @"peek":@(current.swiftSidebar ? FlareSidebarPeekState((__bridge void*)current.swiftSidebar) : false), @"fullScreen":@((current.window.styleMask & NSWindowStyleMaskFullScreen) != 0), @"immersive":@(current.container.immersive), @"topStrip":TopStripState(current.container.stripView), @"windowSize":@[@(current.window.frame.size.width),@(current.window.frame.size.height)], @"pageSize":FlarePageSize(current.window), @"mounted":@(current.container.chrome == current.window.contentView),@"swiftui":@(current.swiftSidebar != nil),@"newSpaceCover":@(current.pageCovered),@"private":@(current.isPrivateWindow),@"blank":@(current.blank),@"profile":[current profileID] ?: NSNull.null,@"bindings":current.recordBindings,@"pendingSplit":current.pendingSplitSnapshot ?: NSNull.null,@"nestedSplit":current.nestedSplitSnapshot,@"layoutWindow":current.layoutWindow ?: NSNull.null,@"workspace":current.workspaceReply[@"workspace"] ?: NSNull.null,@"selectedPage":current.workspaceReply[@"selectedPage"] ?: NSNull.null,@"problem":current.workspaceProblem ?: NSNull.null,@"spaces":current.workspaceReply[@"sidebar"][@"spaces"] ?: @[]}];
  }
  NSData* report = [NSJSONSerialization dataWithJSONObject:windows options:0 error:nil];
  fprintf(stdout, "FLARE_NATIVE %s\n", [[NSString alloc] initWithData:report encoding:NSUTF8StringEncoding].UTF8String);
  fflush(stdout);
}
namespace { void ReleaseProfileContexts(); }
static void StopMaintenance();
void FlareNativeShutdown() {
  StopMaintenance();
  if (layoutConnection) { FlareLayoutQuickWindowHotKeyStop(layoutConnection); }
  // CEF requires every request context reference to be gone before CefShutdown.
  ReleaseProfileContexts();
  FlareLayoutCloseThemePanels();
  FlareLayoutCloseArchivePanels();
  FlareLayoutCloseDownloadsPanels();
  FlareLayoutCloseProfileSettings();
  FlareLayoutCloseSiteSearch();
  FlareLayoutCloseSiteSettings();
  FlareLayoutCloseTranslation();
  ReleaseTranslation();
  ReleaseDownloadCallbacks();  // CEF callbacks must not outlive CefShutdown (they would be released by static destruction)
  if (layoutConnection) FlareLayoutSetSiteSync(layoutConnection, nullptr);
  FlareLayoutCloseBoostPanels();
  FlareDevToolsShutdown();
  FlareLayoutCloseShortcuts();
  FlareLayoutCloseTransfers();
  FlareLayoutCloseLibraryPanels();
  FlareLayoutCloseSettings();
  for (FlareNativeShell* shell in shells.allValues) [shell stopObservingNestedResize];
  active = false;
  layoutConnection = nullptr;
  creationCollector = nullptr;
  [pendingPages removeAllObjects]; pendingPages = nil;
  [pageRecords removeAllObjects]; pageRecords = nil;
  [lastMetadata removeAllObjects]; lastMetadata = nil;
  explicitCloses.clear(); initialLoads.clear(); startupPlaceholders.clear(); emptyPlaceholders.clear(); peerCloses.clear(); canceledPeerCloses.clear();
  for (id token in observations) [NSNotificationCenter.defaultCenter removeObserver:token];
  observations = nil;
  [owners removeAllObjects]; owners = nil;
  pages.clear();
  lastShown.clear();
  pageTitles = nil;
  [shells removeAllObjects]; shells = nil;
}

NSWindow* FlareNativeBrowserWindowForUIWindow(NSWindow* window) {
  for (FlareNativeShell* shell in shells.allValues) if (shell.container.panel == window || (shell.attachedFinder && shell.attachedFinder.panel == window)) return shell.window;
  return window;
}
// The page the window's sidebar has selected. A window can hold many page browsers; the menu commands act on this one.
CefRefPtr<CefBrowser> FlareNativeSelectedBrowserInWindow(NSWindow* window) {
  FlareNativeShell* shell = window ? shells[Key(window)] : nil;
  return shell ? [shell selectedBrowser] : nullptr;
}
bool FlareNativeHasSidebar(CefRefPtr<CefBrowser> browser) {
  NSWindow* window = FlareNativeWindowForBrowser(browser);
  return window && shells[Key(window)] != nil;
}
void FlareNativeToggleSidebar(CefRefPtr<CefBrowser> browser) {
  FlareNativeShell* shell = shells[Key(FlareNativeWindowForBrowser(browser))];
  shell.container.sidebarWidth = shell.container.sidebarWidth ? 0 : SavedSidebarWidth();
  [shell.container arrange];
}
// Why ⌘S used to fail with the page focused: Chromium hands ⌘ key equivalents to the focused page first
// (-[RenderWidgetHostViewCocoa performKeyEquivalent:] claims the key and sends it to the renderer). Chrome's dispatcher reserves
// a key before the page only when it maps to a Chrome command (a commandDispatch: menu item with an IDC tag);
// View ▸ Toggle Sidebar is Flare's own toggleSidebar: action, so the menu saw ⌘S only after the page declined it and CEF
// redispatched it to a still-key window. A page that handles ⌘S (most editors and web apps do, to stop Save Page) kept it.
// ⌃S had no menu item at all. This monitor runs before the window routes the key: in a Flare browser window, the Toggle
// Sidebar binding (default ⌘S) and ⌃S (unless another item claims it) toggle that window's sidebar and never reach the page.
// Save Page As is ⇧⌘S in this menu, so ⌘S never reaches IDC_SAVE_PAGE.
static NSMenuItem* FindMenuItem(NSMenu* menu, BOOL (^match)(NSMenuItem*)) {
  for (NSMenuItem* item in menu.itemArray) {
    if (match(item)) return item;
    if (item.submenu) if (NSMenuItem* found = FindMenuItem(item.submenu, match)) return found;
  }
  return nil;
}
static void InstallSidebarKeys() {
  static id monitor = nil;
  if (monitor) return;
  monitor = [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskKeyDown handler:^NSEvent*(NSEvent* event) {
    const NSEventModifierFlags relevant = NSEventModifierFlagControl | NSEventModifierFlagOption | NSEventModifierFlagCommand | NSEventModifierFlagShift;
    const NSEventModifierFlags flags = event.modifierFlags & relevant;
    if (!(flags & (NSEventModifierFlagCommand | NSEventModifierFlagControl)) || !event.window) return event;
    NSString* key = event.charactersIgnoringModifiers;
    if (key.length != 1) return event;
    FlareNativeShell* shell = shells[Key(event.window)];
    if (!shell) for (FlareNativeShell* candidate in shells.allValues) if (event.window == candidate.container.panel) { shell = candidate; break; }
    if (!shell) return event;
    NSMenuItem* toggle = FindMenuItem(NSApp.mainMenu, ^BOOL(NSMenuItem* item) { return item.action == @selector(toggleSidebar:); });
    NSMenuItem* claimant = FindMenuItem(NSApp.mainMenu, ^BOOL(NSMenuItem* item) {
      return item != toggle && [item.keyEquivalent isEqual:@"s"] && (item.keyEquivalentModifierMask & relevant) == NSEventModifierFlagControl;
    });
    if (!FlareSidebarShortcutToggles(key.UTF8String, flags, event.isARepeat, toggle ? toggle.keyEquivalent.UTF8String : "",
                                   toggle ? toggle.keyEquivalentModifierMask : 0, claimant != nil)) return event;
    shell.container.sidebarWidth = shell.container.sidebarWidth ? 0 : SavedSidebarWidth();
    [shell.container arrange];
    return nil;
  }];
}

void FlareNativeConfigureWorkspaces(void* connection, bool enabled, bool restoreInitial) {
  restoreInitialPage = restoreInitial;
  layoutConnection = enabled ? connection : nullptr;
  if (enabled && connection) FlareLayoutSetSiteSync(connection, SyncSiteNotifications);
  // --flare-test-notifications: notifications are recorded (log and FlareNotificationRecorded), never posted to the system.
  if (enabled && connection) FlareNotificationConfigure([NSProcessInfo.processInfo.arguments containsObject:@"--flare-test-notifications"], NotificationClicked);  // CEF's command line is not initialized yet here
  if (enabled && connection) FlareLayoutSetMediaDirectory(connection);
  primaryWindowClaimed = false;
  pageRecords = [NSMutableDictionary dictionary];
  lastMetadata = [NSMutableDictionary dictionary];
  pendingPages = [NSMutableDictionary dictionary];
}
void FlareNativeBrowserCreated(CefRefPtr<CefBrowser> browser) {
  // A page that is already loading when its registration lands still runs the scripts (late rather than never).
  SyncBoostScripts(browser, true);
  InstallNotifications(browser);
  if (creationCollector) creationCollector->push_back(browser);
}
// Installs the shared link preview script while link summaries are on. Requests are re-checked when they arrive.
static void ApplyLinkPreviews(CefRefPtr<CefBrowser> browser) {
  auto frame = browser->GetMainFrame();
  if (!frame || !IsWebAddress(PageAddress(browser))) return;
  NSString* script = WindowlessLayout(@{@"operation":@"linkPreviewScript"})[@"script"];
  if ([script isKindOfClass:NSString.class]) frame->ExecuteJavaScript(FlareCountedScript(script.UTF8String), frame->GetURL(), 0);
}
// A subframe finished loading, or a frame changed its address without a new document (same-document navigation):
// Site Style styles are applied again for that frame; applying is idempotent.
void FlareNativeFrameFinished(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame) {
  if (!browser || !browser->IsValid()) return;
  ApplyBoostsToFrame(frame);
  if (frame && frame->IsMain()) BoostPickPageChanged(browser);
}
// Site icons: Chromium reports a page's icon addresses; the shared rules, loader and disk store do the rest. Private
// windows keep their icons in memory only. A page that reports none still gets the same-origin /favicon.ico tried once.
static void DeclareFavicons(CefRefPtr<CefBrowser> browser, NSArray<NSString*>* icons) {
  if (!layoutConnection || !browser || browser->IsPopup() || !browser->GetMainFrame()) return;
  NSString* page = PageAddress(browser);
  if (!IsWebAddress(page)) { if (icons.count) faviconPending[browser->GetIdentifier()] = icons; return; }
  faviconPending.erase(browser->GetIdentifier());
  const bool isPrivate = browser->GetHost()->GetRequestContext()->GetCachePath().empty();
  NSData* json = [NSJSONSerialization dataWithJSONObject:icons options:0 error:nil];
  if (!json) return;
  faviconPages[browser->GetIdentifier()] = page.UTF8String;
  FlareLayoutFaviconDeclared(browser->GetIdentifier(), page.UTF8String, [[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding].UTF8String, isPrivate);
}
void FlareNativeFaviconURLs(CefRefPtr<CefBrowser> browser, const std::vector<std::string>& urls) {
  NSMutableArray<NSString*>* icons = [NSMutableArray array];
  for (const auto& url : urls) { NSString* text = [NSString stringWithUTF8String:url.c_str()]; if (text) [icons addObject:text]; }
  DeclareFavicons(browser, icons);
}
void FlareNativeNavigationFinished(CefRefPtr<CefBrowser> browser) {
  { auto seen = faviconPages.find(browser->GetIdentifier());
    NSString* page = PageAddress(browser);
    if (seen == faviconPages.end() || seen->second != page.UTF8String) {
      auto pending = faviconPending.find(browser->GetIdentifier());
      DeclareFavicons(browser, pending != faviconPending.end() ? pending->second : @[]);
    } }
  ApplyBoosts(browser);
  ApplyThemeVariables(browser, false);
  RefreshNotificationPermission(browser);
  if (!browser->IsPopup()) ApplyLinkPreviews(browser);
  ApplyMedia(browser);
  [shells[Key(FlareNativeWindowForBrowser(browser))] navigationFinished:browser->GetIdentifier()];
}
void FlareNativeQuitCanceled() { quitInProgress = NO; }
void FlareNativePrepareForQuit() {
  // A second quit while the first is still under way (⌘Q again during a "Leave this page?" sheet, or a SIGTERM) keeps the
  // session the first one saved: the windows that first quit already closed are gone from the layout by now, and saving
  // again would reopen fewer windows next launch. Declining a sheet clears `quitInProgress`, so a later quit saves anew.
  const BOOL alreadyQuitting = quitInProgress;
  quitInProgress = YES;
  for (FlareNativeShell* shell in shells.allValues) { [shell stopObservingNestedResize]; [shell cancelPendingSplit:nil]; }
  explicitCloses.clear();
  if (!layoutConnection || alreadyQuitting) return;
  // Before any window closes: record which normal windows the next launch should reopen.
  NSMutableDictionary* frames = [NSMutableDictionary dictionary];
  for (FlareNativeShell* shell in shells.allValues) {
    if (!shell.layoutWindow || shell.isPrivateWindow || !shell.window) continue;
    NSRect f = shell.window.frame;
    frames[shell.layoutWindow] = @[@(f.origin.x), @(f.origin.y), @(f.size.width), @(f.size.height)];
  }
  NSDictionary* request = @{@"operation":@"saveWindowSession",@"window":NSUUID.UUID.UUIDString,@"frames":frames};
  NSData* data = [NSJSONSerialization dataWithJSONObject:request options:0 error:nil];
  char* reply = FlareLayoutExecute(layoutConnection,static_cast<const uint8_t*>(data.bytes),data.length);
  if (reply && !strstr(reply, "\"ok\":true")) fprintf(stderr, "Flare: the window session was not saved: %s\n", reply);
  if (reply) FlareLayoutFreeString(reply);
}
void FlareNativeBeforeUnloadDecision(CefRefPtr<CefBrowser> browser, bool proceed) {
  NSString* kept = closeReturns[@(browser->GetIdentifier())];
  [closeReturns removeObjectForKey:@(browser->GetIdentifier())];
  if (!proceed) {
    quitInProgress = NO;
    int id = browser->GetIdentifier();
    if (kept) [shells[Key(FlareNativeWindowForBrowser(browser))] selectRecord:kept];
    explicitCloses.erase(id);
    if (peerCloses.erase(id)) {
      canceledPeerCloses.insert(id);
      FlareNativeShell* shell = shells[Key(FlareNativeWindowForBrowser(browser))];
      shell.workspaceProblem = @"This page stayed open because closing was canceled.";
      [shell refresh];
    }
  }
}

// Chromium's landing page is never shown: a main-frame navigation to any of its spellings (typed, redirected, or made by IDC_NEW_TAB)
// is replaced by Flare's start page (Incognito page in a private window). Returns true when the navigation was taken over.
bool FlareNativeRedirectNewTab(CefRefPtr<CefBrowser> browser, const std::string& url) {
  if (!browser || !browser->IsValid() || !FlareLayoutIsChromiumNewTabAddress(url.c_str())) return false;
  // The empty window's placeholder (made when the last tab closes) stays behind the "No tabs open" cover with no row: sending it
  // to the start page made it a recorded page, so a "New Tab" row appeared every time the last tab was closed.
  // Chromium's own landing page must not show either, so the placeholder is sent to a blank page instead.
  if (emptyPlaceholders.contains(browser->GetIdentifier()) || startupPlaceholders.contains(browser->GetIdentifier())) {
    dispatch_async(dispatch_get_main_queue(), ^{
      if (browser->IsValid() && browser->GetMainFrame()) browser->GetMainFrame()->LoadURL("about:blank");
    });
    return true;
  }
  if (NSString* intended = intendedAddresses[@(browser->GetIdentifier())]) {
    std::string wanted = intended.UTF8String;
    dispatch_async(dispatch_get_main_queue(), ^{
      if (browser->IsValid() && browser->GetMainFrame()) browser->GetMainFrame()->LoadURL(wanted);
    });
    return true;
  }
  const bool isPrivate = browser->GetHost()->GetRequestContext()->GetCachePath().empty();
  char* start = nullptr;
  if (isPrivate) start = FlareLayoutNewTabAddress(true);
  else if (layoutConnection) start = FlareLayoutStartPageAddress(layoutConnection);
  // At launch the layout window is not registered yet, so there is no start page to send the tab to; a blank page still keeps
  // Chromium's own landing page from showing.
  std::string address = start ? start : "about:blank";
  if (start) FlareLayoutFreeString(start);
  dispatch_async(dispatch_get_main_queue(), ^{
    if (!browser->IsValid() || !browser->GetMainFrame()) return;
    // The tab may have been given its address after this redirect was queued (the command bar's new tab): that address wins.
    NSString* intended = intendedAddresses[@(browser->GetIdentifier())];
    browser->GetMainFrame()->LoadURL(intended ? std::string(intended.UTF8String) : address);
  });
  return true;
}

bool FlareNativeHandleNewTabCommand(CefRefPtr<CefBrowser> browser) {
  if (!layoutConnection || creationCollector) return false;
  FlareNativeShell* shell = shells[Key(FlareNativeWindowForBrowser(browser))];
  if (!shell.layoutWindow || shell.isPrivateWindow) return false;
  // Flare's own window: ⌘T (and File ▸ New Tab) opens the command bar over the current page and makes no tab until one is
  // committed. The sidebar owns the rule (no page or a private window refuses), so the blank tab is the fallback.
  if (shell.container.embedded && shell.swiftSidebar && FlareSidebarOpenCommandBar((__bridge void*)shell.swiftSidebar, "", true)) return true;
  [shell newTab:nil];
  return true;
}

// Record intent at the Chrome command boundary, but commit only after CEF has
// confirmed the close. Window closure and application quit never enter here.
void FlareNativeWillCloseTab(CefRefPtr<CefBrowser> browser) {
  if (!layoutConnection || !browser || !browser->IsValid()) return;
  FlareNativeShell* shell = shells[Key(FlareNativeWindowForBrowser(browser))];
  int identifier = browser->GetIdentifier();
  [shell cancelPendingSplitForIdentifier:identifier];
  // Closing the window's last page must leave the window open on the empty-state cover, not close it.
  if (shell) [shell keepWindowOpenBeforeClosing:identifier];
  if (shell.layoutWindow && !shell.isPrivateWindow && pageRecords[@(identifier)]) {
    canceledPeerCloses.erase(identifier);
    explicitCloses.insert(identifier);
  }
}


bool FlareNativeShowCommandBar(CefRefPtr<CefBrowser> browser) {
  NSWindow* window = browser ? FlareNativeWindowForBrowser(browser) : nil;
  FlareNativeShell* shell = window ? shells[Key(window)] : nil;
  if (!shell.container.embedded || !shell.swiftSidebar) return false;
  NSString* address = PageAddress([shell selectedBrowser]);
  return FlareSidebarOpenCommandBar((__bridge void*)shell.swiftSidebar, IsWebAddress(address) ? address.UTF8String : "", false);
}
static FlareNativeShell* FindShell(CefRefPtr<CefBrowser> browser) {
  NSWindow* window = browser && browser->IsValid() ? FlareNativeWindowForBrowser(browser) : nil;
  FlareNativeShell* shell = window ? shells[Key(window)] : nil;
  return shell.container.embedded && shell.swiftSidebar ? shell : nil;
}
// The attached-panel layout (Chrome's window with Flare's sidebar beside it): the same bar, in its own window over the page.
static FlarePanelFinder* AttachedFinder(CefRefPtr<CefBrowser> browser, bool create) {
  NSWindow* window = browser && browser->IsValid() ? FlareNativeWindowForBrowser(browser) : nil;
  FlareNativeShell* shell = window ? shells[Key(window)] : nil;
  if (!shell || shell.container.embedded || !shell.swiftSidebar) return nil;
  if (!shell.attachedFinder && create) {
    __weak FlareNativeShell* weakShell = shell;
    shell.attachedFinder = [[FlarePanelFinder alloc] initWithBrowser:[weakShell]() -> CefRefPtr<CefBrowser> {
      FlareNativeShell* current = weakShell;
      return current ? [current selectedBrowser] : nullptr;
    }];
    // Chrome's toolbar and tab strip sit above the page in this layout; the bar hangs below them.
    [shell.attachedFinder floatOver:shell.window topInset:104];
  }
  return shell.attachedFinder;
}
bool FlareNativeFind(CefRefPtr<CefBrowser> browser, const char* action, const char* text) {
  FlareNativeShell* shell = FindShell(browser);
  // Peek and Quick Window pages: Chromium's own key handling (⌘F, ⌘G, ⇧⌘G) reports the command for the page, which is not in a
  // shell. The page's window is the panel that shows the bar; without this Chrome's own find bar opened there.
  if (!shell && action && browser && browser->IsValid()) {
    id handle = (__bridge id)browser->GetHost()->GetWindowHandle();
    NSWindow* hosting = [handle isKindOfClass:NSView.class] ? [(NSView*)handle window] : [handle isKindOfClass:NSWindow.class] ? handle : nil;
    if (FlarePanelFinderForWindow(hosting) && FlarePanelFinderPerform(hosting, action)) return true;
  }
  if (!shell && action) {
    FlarePanelFinder* finder = AttachedFinder(browser, true);
    return finder && [finder perform:action];
  }
  return shell && action && FlareSidebarFind((__bridge void*)shell.swiftSidebar, action, text);
}
void FlareNativeFindResult(CefRefPtr<CefBrowser> browser, int count, int ordinal, bool final_update) {
  if (FlarePanelFinder* finder = AttachedFinder(browser, false)) { [finder result:count ordinal:ordinal final:final_update]; return; }
  FlareNativeShell* shell = FindShell(browser);
  if (!shell || shell.findBrowser != browser->GetIdentifier()) return;
  if (final_update) shell.findAnswer = @[@(count), @(ordinal)];
  FlareSidebarFindResult((__bridge void*)shell.swiftSidebar, count, ordinal, final_update);
}
std::string FlareNativeFindStateJSON(CefRefPtr<CefBrowser> browser) {
  FlareNativeShell* shell = FindShell(browser);
  char* state = shell ? FlareSidebarFindState((__bridge void*)shell.swiftSidebar) : nullptr;
  std::string text = state ?: "";
  free(state);
  return text;
}
bool FlareNativeCanTransfer(CefRefPtr<CefBrowser> browser) {
  if (!layoutConnection || !browser || !browser->IsValid()) return false;
  FlareNativeShell* shell = shells[Key(FlareNativeWindowForBrowser(browser))];
  return shell.layoutWindow && !shell.isPrivateWindow;
}
bool FlareNativeCanReopen(CefRefPtr<CefBrowser> browser) {
  if (!FlareNativeCanTransfer(browser)) return false;
  FlareNativeShell* shell = shells[Key(FlareNativeWindowForBrowser(browser))];
  return [[shell layout:@"archiveStatus" fields:@{}][@"canReopen"] boolValue];
}
// An empty Space shows its empty state while the page of the Space left behind stays alive behind the cover: that page is
// not this Space's, so commands that act on "the page" (close, reload, print, find, zoom…) leave it alone.
bool FlareNativeShowsEmptySpace(CefRefPtr<CefBrowser> browser) {
  if (!browser) return false;
  FlareNativeShell* shell = shells[Key(FlareNativeWindowForBrowser(browser))];
  return shell.layoutWindow && !shell.isPrivateWindow && shell.workspaceReply && ![shell.workspaceReply[@"selectedPage"] isKindOfClass:NSString.class];
}
bool FlareNativeCloseSelectedPage(CefRefPtr<CefBrowser> browser) {
  if (!FlareNativeCanTransfer(browser)) return false;
  FlareNativeShell* shell = shells[Key(FlareNativeWindowForBrowser(browser))];
  if (FlareNativeShowsEmptySpace(browser)) return true;
  auto selected = [shell selectedBrowser];
  if (!selected || !selected->IsValid()) return true;
  [shell closeIdentifier:selected->GetIdentifier()];
  return true;
}
bool FlareNativeReopenClosed(CefRefPtr<CefBrowser> browser) {
  if (!FlareNativeCanTransfer(browser)) return false;
  FlareNativeShell* shell = shells[Key(FlareNativeWindowForBrowser(browser))];
  NSDictionary* reply = [shell layout:@"reopenClosed" fields:@{}];
  if ([reply[@"ok"] boolValue]) [shell selectRecord:reply[@"id"]];
  ScheduleWorkspaceRefresh(); [shell refresh];
  return true;
}
// The archive panel restores through the same path as Reopen Closed Tab. context is the browser window; a closed
// window no longer has a shell, so a late click does nothing.
static bool RestoreArchivedFromPanel(const char* record, void* context) {
  FlareNativeShell* shell = context ? shells[Key((__bridge NSWindow*)context)] : nil;
  if (!shell || !record || !shell.layoutWindow || shell.isPrivateWindow) return false;
  NSString* identifier = [NSString stringWithUTF8String:record];
  NSDictionary* reply = [shell layout:@"restoreArchived" fields:@{@"id":identifier}];
  if (![reply[@"ok"] boolValue]) { [shell refresh]; return false; }
  [shell selectRecord:reply[@"id"] ?: identifier];
  ScheduleWorkspaceRefresh(); [shell refresh];
  return true;
}
int FlareNativeSpaceCount(CefRefPtr<CefBrowser> browser) {
  NSWindow* window = FlareNativeWindowForBrowser(browser);
  FlareNativeShell* shell = window ? shells[Key(window)] : nil;
  return shell && shell.layoutWindow && !shell.isPrivateWindow ? (int)[shell.workspaceReply[@"sidebar"][@"spaces"] count] : 0;
}
void FlareNativeSwitchSpace(CefRefPtr<CefBrowser> browser, int step, int index) {
  NSWindow* window = FlareNativeWindowForBrowser(browser);
  FlareNativeShell* shell = window ? shells[Key(window)] : nil;
  if (!shell || !shell.layoutWindow || shell.isPrivateWindow) return;
  NSArray* spaces = shell.workspaceReply[@"sidebar"][@"spaces"];
  if (spaces.count < 2 && step) return;
  NSUInteger current = NSNotFound;
  for (NSUInteger i = 0; i < spaces.count; i++) if ([spaces[i][@"id"] isEqual:shell.workspaceReply[@"workspace"]]) current = i;
  NSInteger target = step ? (current == NSNotFound ? 0 : ((NSInteger)current + step + (NSInteger)spaces.count) % (NSInteger)spaces.count) : index - 1;
  if (target < 0 || target >= (NSInteger)spaces.count || (NSUInteger)target == current) return;
  fprintf(stderr, "Flare: Spaces menu switched to Space %ld\n", (long)target + 1);
  [shell selectSpace:spaces[target][@"id"]];
}
void FlareNativeShowArchive(CefRefPtr<CefBrowser> browser) {
  if (FlareNativeCanTransfer(browser) && ShowLibraryFor(browser, "archive")) return;
  ShowArchiveWindow(browser);
}
static void ShowArchiveWindow(CefRefPtr<CefBrowser> browser) {
  if (!FlareNativeCanTransfer(browser)) return;
  FlareNativeShell* shell = shells[Key(FlareNativeWindowForBrowser(browser))];
  NSData* id = [shell.layoutWindow dataUsingEncoding:NSUTF8StringEncoding];
  if (FlareLayoutShowArchive(layoutConnection,(__bridge void*)shell.window,static_cast<const uint8_t*>(id.bytes),id.length,
                           RestoreArchivedFromPanel,(__bridge void*)shell.window))
    fprintf(stderr,"Flare: archive window opened\n");
}
bool FlareNativeRestoreArchivedForTest(CefRefPtr<CefBrowser> browser, const char* record) {
  if (!FlareNativeCanTransfer(browser)) return false;
  return RestoreArchivedFromPanel(record,(__bridge void*)FlareNativeWindowForBrowser(browser));
}
static NSDictionary* WindowlessLayout(NSDictionary* fields) {
  if (!layoutConnection) return nil;
  NSMutableDictionary* request = [fields mutableCopy];
  request[@"window"] = NSUUID.UUID.UUIDString;
  NSData* data = [NSJSONSerialization dataWithJSONObject:request options:0 error:nil];
  char* text = FlareLayoutExecute(layoutConnection,static_cast<const uint8_t*>(data.bytes),data.length);
  if (!text) return nil;
  NSDictionary* reply = [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:text length:strlen(text)] options:0 error:nil];
  FlareLayoutFreeString(text);
  return reply;
}
// Dock icon (Flare's App Icon setting): the layout owns the choice; this only applies the style it reports.
static void ApplyAppIcon(NSDictionary* reply) {
  NSString* style = reply[@"appIcon"];
  if ([style isKindOfClass:NSString.class] && !FlareLayoutApplyAppIcon(style.UTF8String))
    fprintf(stderr, "Flare: the app icon could not be applied\n");
}
void FlareNativeApplyAppIcon() { ApplyAppIcon(WindowlessLayout(@{@"operation":@"appIcon"})); }
// Extension command shortcuts. Chrome's own key registry belongs to its browser window, which Flare's windows do not have, so a
// bound keystroke never reached the extension from the keyboard. This monitor runs before the page and the menu see the key: it
// asks the engine (so a changed shortcut is seen at once) for the key window's commands, and runs the one whose keystroke
// (Chrome's spelling: Ctrl, Alt, Command, Shift, then one key) is the pressed key. Only letters, digits, comma, period and
// space can be bound from Flare, which is all this reads. Nothing else is touched, so Flare's own shortcuts keep priority.
static NSString* ExtensionKeyToken(NSEvent* event) {
  // The key without Shift or Option, so Shift+8 is "8" and not "*".
  NSString* characters = [event charactersByApplyingModifiers:0].lowercaseString;
  if (characters.length != 1) return nil;
  return characters;
}
static bool ExtensionKeystrokeMatches(NSString* keystroke, NSEventModifierFlags flags, NSString* key) {
  NSArray<NSString*>* parts = [keystroke componentsSeparatedByString:@"+"];
  if (parts.count < 2) return false;
  NSEventModifierFlags wanted = 0;
  for (NSUInteger i = 0; i + 1 < parts.count; i++) {
    NSString* part = parts[i];
    if ([part isEqual:@"Ctrl"]) wanted |= NSEventModifierFlagControl;
    else if ([part isEqual:@"Alt"]) wanted |= NSEventModifierFlagOption;
    else if ([part isEqual:@"Command"]) wanted |= NSEventModifierFlagCommand;
    else if ([part isEqual:@"Shift"]) wanted |= NSEventModifierFlagShift;
    else return false;
  }
  NSString* token = parts.lastObject;
  NSString* expected = token.length == 1 ? token.lowercaseString : [token isEqual:@"Comma"] ? @"," : [token isEqual:@"Period"] ? @"." : [token isEqual:@"Space"] ? @" " : nil;
  return expected && wanted == flags && [expected isEqual:key];
}
void FlareNativeInstallExtensionKeys() {
  static id monitor = nil;
  if (monitor || !ExtensionFunctions().commands) return;
  monitor = [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskKeyDown handler:^NSEvent*(NSEvent* event) {
    const NSEventModifierFlags relevant = NSEventModifierFlagControl | NSEventModifierFlagOption | NSEventModifierFlagCommand | NSEventModifierFlagShift;
    NSEventModifierFlags flags = event.modifierFlags & relevant;
    // Chrome requires Ctrl, Alt or Command in a shortcut, and a held key repeats: neither is a command.
    if (event.isARepeat || !(flags & (NSEventModifierFlagControl | NSEventModifierFlagOption | NSEventModifierFlagCommand))) return event;
    NSString* key = ExtensionKeyToken(event);
    if (!key) return event;
    FlareNativeShell* shell = nil;
    for (FlareNativeShell* candidate in shells.allValues) if (event.window && (event.window == candidate.window || event.window == candidate.container.panel)) { shell = candidate; break; }
    if (!shell) return event;
    for (NSDictionary* command in ExtensionCommands([shell selectedBrowser]) ?: @[]) {
      NSString* keystroke = command[@"shortcut"];
      if (![keystroke isKindOfClass:NSString.class] || !keystroke.length || [command[@"global"] isEqual:@YES]) continue;
      if (!ExtensionKeystrokeMatches(keystroke, flags, key)) continue;
      fprintf(stderr, "Flare: extension shortcut %s runs %s\n", keystroke.UTF8String, [command[@"command"] UTF8String]);
      [shell runExtensionCommand:command[@"id"] command:command[@"command"]];
      return nil;
    }
    return event;
  }];
}
void FlareNativeSetAppIcon(const char* style) { ApplyAppIcon(WindowlessLayout(@{@"operation":@"setAppIcon",@"name":@(style)})); }
bool FlareNativeAppIconIs(const char* style) { return [WindowlessLayout(@{@"operation":@"appIcon"})[@"appIcon"] isEqual:@(style)]; }
// Menu items that act as the sidebar's own actions do: New Document and Hide/Show Toolbar.
void FlareNativeWorkspaceAction(CefRefPtr<CefBrowser> browser, const char* operation) {
  FlareNativeShell* shell = shells[Key(FlareNativeWindowForBrowser(browser))];
  if (shell && operation) [shell workspaceAction:@{@"operation":@(operation)}];
}
// Whether the browser's window shows the page bar, as the layout last reported; true until it has reported.
bool FlareNativeToolbarVisible(CefRefPtr<CefBrowser> browser) {
  FlareNativeShell* shell = shells[Key(FlareNativeWindowForBrowser(browser))];
  id visible = shell.workspaceReply[@"sidebar"][@"toolbarVisible"];
  return ![visible isKindOfClass:NSNumber.class] || [visible boolValue];
}
bool FlareNativeDocumentAppIs(const char* name) { return [WindowlessLayout(@{@"operation":@"documentApp"})[@"documentApp"] isEqual:@(name)]; }
void FlareNativeSetDocumentApp(const char* name) { WindowlessLayout(@{@"operation":@"setDocumentApp",@"name":@(name)}); }
namespace {
// The window whose profile's extension commands the shortcuts window lists and rebinds: the browser window it was opened from.
__weak FlareNativeShell* shortcutsSource;
char* ExtensionCommandHook(const char* operation, const char* identifier, const char* command, const char* keystroke) {
  FlareNativeShell* shell = shortcutsSource;
  auto browser = shell ? [shell selectedBrowser] : nullptr;
  const auto& functions = ExtensionFunctions();
  if (!operation || !browser || !browser->IsValid() || !functions.commands) return nullptr;
  if (!strcmp(operation, "list")) {
    NSData* json = [NSJSONSerialization dataWithJSONObject:ExtensionCommands(browser) ?: @[] options:0 error:nil];
    NSString* text = json ? [[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding] : nil;
    return text ? strdup(text.UTF8String) : nullptr;
  }
  if (!strcmp(operation, "set") && identifier && command && keystroke)
    return strdup(functions.commandSet(browser->GetIdentifier(), identifier, command, keystroke) ? "1" : "0");
  return nullptr;
}
FlareNativeShell* ShortcutsSourceShell() {
  FlareNativeShell* main = shells[Key(NSApp.mainWindow)];
  if (main.layoutWindow) return main;
  for (FlareNativeShell* candidate in shells.allValues) if (candidate.window.isKeyWindow && candidate.layoutWindow) return candidate;
  for (FlareNativeShell* candidate in shells.allValues) if (candidate.layoutWindow && candidate.window.isVisible) return candidate;
  return nil;
}
}
void FlareNativeShowShortcuts() {
  if (!layoutConnection) return;
  shortcutsSource = ShortcutsSourceShell();
  FlareLayoutShowShortcuts(layoutConnection, ExtensionFunctions().commands && shortcutsSource ? ExtensionCommandHook : nullptr);
}
// Engine access for runtime checks of the extension command exports, on this window's selected page. False when the
// engine lacks them; `json` is the list for "list", "1" or "0" for "set" and "run".
bool FlareNativeExtensionCommandsTest(CefRefPtr<CefBrowser> browser, const char* operation, const char* identifier, const char* command, const char* keystroke, std::string* json) {
  const auto& functions = ExtensionFunctions();
  // While the shortcuts window is key no browser is in front; the window it was opened from stands in.
  if (!browser) browser = [shortcutsSource selectedBrowser];
  if (!browser || !browser->IsValid() || !functions.commands || !operation) return false;
  if (!strcmp(operation, "list")) {
    NSArray* list = ExtensionCommands(browser);
    NSData* data = list ? [NSJSONSerialization dataWithJSONObject:list options:0 error:nil] : nil;
    if (!data) return false;
    *json = std::string(static_cast<const char*>(data.bytes), data.length);
    return true;
  }
  if (!identifier || !command) return false;
  if (!strcmp(operation, "set") && keystroke) { *json = functions.commandSet(browser->GetIdentifier(), identifier, command, keystroke) ? "1" : "0"; return true; }
  if (!strcmp(operation, "run")) { *json = functions.commandRun(browser->GetIdentifier(), identifier, command) ? "1" : "0"; return true; }
  return false;
}
bool FlareNativeTidyDownloads() { return [WindowlessLayout(@{@"operation":@"preferences"})[@"preferences"][@"tidyDownloads"] boolValue]; }
void FlareNativeSetTidyDownloads(bool enabled) { WindowlessLayout(@{@"operation":@"setTidyDownloads",@"select":@(enabled)}); }
// Downloads. The layout owner decides where a download goes (the folder and "ask" choice of its profile, with the shared
// fallback) and keeps the list; this reports what Chromium's handler sees and carries out the steps that need Chromium.
namespace {
NSString* const PrivateDownloadScope = @"private";
// "private" for a context that keeps nothing, the Flare profile's ID for a profile's context, otherwise "default".
NSString* DownloadScope(CefRefPtr<CefRequestContext> context) {
  if (!context) return @"default";
  std::string cache = context->GetCachePath().ToString();
  if (cache.empty()) return PrivateDownloadScope;
  return ProfileFromCachePath(cache) ?: @"default";
}
NSString* DownloadKey(NSString* scope, uint32_t item) { return [NSString stringWithFormat:@"%@/%u", scope, item]; }
// What Chromium still lets Flare do to a download that has not ended, and where Flare planned its file.
std::map<std::string, CefRefPtr<CefDownloadItemCallback>> downloadCallbacks;
std::map<std::string, std::string> downloadTargets;
// The last progress report forwarded for each item: percent and time, so a fast transfer does not flood the layout.
std::map<std::string, std::pair<int, double>> downloadForwarded;
bool privateDownloadsSeen = false;
// A link opened in a new tab (Command-click, middle-click, target=_blank) that turns out to be a download: Chrome closes the
// transient tab as soon as the download starts, and the download dies with it before Flare hears of it (the server sees the
// client close after the first chunk). Flare remembers which tab opened the link, so OnBeforeDownload can end the item that
// belongs to the doomed tab and start the same download from the opener, which stays open.
struct TabOpen { CefRefPtr<CefBrowser> opener; std::string url; double at; };
std::vector<TabOpen> recentTabOpens;
// Items given up in favour of a restart from the opener: their closing reports are not entries in the list.
std::set<std::string> handedOffDownloads;
constexpr double TabOpenLifetimeSeconds = 15;
NSString* NSStringOrEmpty(const std::string& text) { return [NSString stringWithUTF8String:text.c_str()] ?: @""; }
void RunDownloadStep(NSDictionary* step, bool isPrivate, NSString* record);
void ResumeEngineDownload(NSString* scope, NSString* guid);
}
NSDictionary* FlareNativeDownloadPlan(CefRefPtr<CefBrowser> browser, const std::string& suggested, const std::string& url) {
  if (!browser || !browser->IsValid()) return nil;
  auto context = browser->GetHost()->GetRequestContext();
  NSString* scope = DownloadScope(context);
  const bool isPrivate = [scope isEqual:PrivateDownloadScope];
  NSMutableDictionary* fields = [@{@"operation":@"downloadPlan",@"name":NSStringOrEmpty(suggested),
                                   @"title":pageTitles[@(browser->GetIdentifier())] ?: @"",@"url":NSStringOrEmpty(url),
                                   @"isPrivate":@(isPrivate)} mutableCopy];
  if (!isPrivate && ![scope isEqual:@"default"]) fields[@"profile"] = scope;
  // The folder used when none is chosen (or the chosen one is gone): the test folder in runtime checks, else Chrome's own.
  auto args = CefCommandLine::GetGlobalCommandLine();
  const bool testFolder = args->HasSwitch("flare-test-download-dir") && args->GetSwitchValue("flare-test-download-dir").length();
  if (testFolder) {
    fields[@"path"] = NSStringOrEmpty(args->GetSwitchValue("flare-test-download-dir").ToString());
  } else if (context) {
    auto saved = context->GetPreference("download.default_directory");
    if (saved && saved->GetType() == VTYPE_STRING && saved->GetString().length()) fields[@"path"] = NSStringOrEmpty(saved->GetString().ToString());
  }
  NSDictionary* reply = WindowlessLayout(fields);
  NSDictionary* plan = [reply[@"download"] isKindOfClass:NSDictionary.class] ? reply[@"download"] : nil;
  NSString* path = plan[@"path"];
  if (testFolder) {
    // The switch is authoritative for the whole process: whatever the settings or the profile chose, the file lands in the
    // test folder and nothing asks where to save. Only the file name is kept from the plan.
    NSString* folder = NSStringOrEmpty(args->GetSwitchValue("flare-test-download-dir").ToString());
    NSString* name = [path isKindOfClass:NSString.class] ? path.lastPathComponent : @"";
    if (!name.length) name = NSStringOrEmpty(suggested).lastPathComponent;
    if (!name.length) name = @"download";
    if (![folder hasPrefix:@"/"]) return nil;
    [NSFileManager.defaultManager createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:nil];
    // Never replace a file already in the test folder: take the next free "name (n).ext".
    NSString* stem = name.stringByDeletingPathExtension, *ext = name.pathExtension;
    for (int n = 1; [NSFileManager.defaultManager fileExistsAtPath:[folder stringByAppendingPathComponent:name]]; n++)
      name = ext.length ? [NSString stringWithFormat:@"%@ (%d).%@", stem, n, ext] : [NSString stringWithFormat:@"%@ (%d)", stem, n];
    NSMutableDictionary* forced = [plan mutableCopy] ?: [NSMutableDictionary dictionary];
    forced[@"path"] = [folder stringByAppendingPathComponent:name];
    forced[@"ask"] = @NO;
    forced[@"explicit"] = @YES;
    forced[@"intervene"] = @YES;
    forced[@"testFolder"] = @YES;
    return forced;
  }
  if (![reply[@"ok"] boolValue] || ![plan[@"intervene"] boolValue] || ![path isKindOfClass:NSString.class] || ![path hasPrefix:@"/"]) return nil;
  return plan;
}
void FlareNativeDownloadPlanned(CefRefPtr<CefBrowser> browser, uint32_t item, NSString* path) {
  if (!browser || !browser->IsValid() || !path.length) return;
  downloadTargets[DownloadKey(DownloadScope(browser->GetHost()->GetRequestContext()), item).UTF8String] = path.UTF8String;
}
static void ReleaseDownloadCallbacks() { downloadCallbacks.clear(); recentTabOpens.clear(); handedOffDownloads.clear(); }
void FlareNativeNoteTabOpen(CefRefPtr<CefBrowser> opener, const std::string& url, bool newTab) {
  const double now = CFAbsoluteTimeGetCurrent();
  std::erase_if(recentTabOpens, [&](const TabOpen& open) { return now - open.at > TabOpenLifetimeSeconds || !open.opener->IsValid(); });
  if (!newTab || !opener || !opener->IsValid() || url.empty()) return;
  recentTabOpens.push_back({opener, url, now});
  if (recentTabOpens.size() > 8) recentTabOpens.erase(recentTabOpens.begin());
}
bool FlareNativeDownloadHandoff(CefRefPtr<CefBrowser> browser, CefRefPtr<CefDownloadItem> item) {
  if (!browser || !browser->IsValid() || !item) return false;
  const double now = CFAbsoluteTimeGetCurrent();
  const std::string address = item->GetOriginalUrl().ToString(), final = item->GetURL().ToString();
  for (auto open = recentTabOpens.begin(); open != recentTabOpens.end(); ++open) {
    if (now - open->at > TabOpenLifetimeSeconds || (open->url != address && open->url != final)) continue;
    if (!open->opener->IsValid() || open->opener->IsSame(browser)) continue;
    CefRefPtr<CefBrowser> opener = open->opener;
    const std::string url = open->url;
    recentTabOpens.erase(open);
    handedOffDownloads.insert(DownloadKey(DownloadScope(browser->GetHost()->GetRequestContext()), item->GetId()).UTF8String);
    fprintf(stderr, "Flare: download from a new tab restarts in the page that opened it\n");
    dispatch_async(dispatch_get_main_queue(), ^{ if (opener->IsValid()) opener->GetHost()->StartDownload(url); });
    return true;
  }
  return false;
}
bool FlareNativeDownloadHandedOff(const std::string& key, bool ends) {
  if (!handedOffDownloads.count(key)) return false;
  if (ends) handedOffDownloads.erase(key);
  return true;
}
void FlareNativeDownloadUpdated(CefRefPtr<CefBrowser> browser, CefRefPtr<CefDownloadItem> item, CefRefPtr<CefDownloadItemCallback> callback) {
  if (!browser || !browser->IsValid() || !item || !item->IsValid()) {
    fprintf(stderr, "Flare: a download report arrived without a usable %s\n", !item || !item->IsValid() ? "item" : "browser");
    return;
  }
  NSString* scope = DownloadScope(browser->GetHost()->GetRequestContext());
  const uint32_t number = item->GetId();
  const std::string key = DownloadKey(scope, number).UTF8String;
  if (FlareNativeDownloadHandedOff(key, item->IsComplete() || item->IsCanceled() || item->IsInterrupted())) return;
  const int reason = (int)item->GetInterruptReason();
  const bool userStop = reason == CEF_DOWNLOAD_INTERRUPT_REASON_USER_CANCELED || reason == CEF_DOWNLOAD_INTERRUPT_REASON_USER_SHUTDOWN;
  NSString* state = item->IsComplete() ? @"complete" : item->IsCanceled() ? @"canceled" : item->IsInterrupted() ? @"interrupted"
                  : item->IsPaused() ? @"paused" : @"progress";
  const bool resumable = callback && ([state isEqual:@"paused"] || ([state isEqual:@"interrupted"] && !userStop));
  const bool ends = [state isEqual:@"complete"] || [state isEqual:@"canceled"] || ([state isEqual:@"interrupted"] && !resumable);
  const int percent = item->GetPercentComplete();
  const double now = CFAbsoluteTimeGetCurrent();
  if ([state isEqual:@"progress"]) {
    auto last = downloadForwarded.find(key);
    if (last != downloadForwarded.end() && last->second.first == percent && now - last->second.second < 0.25) return;
    downloadForwarded[key] = {percent, now};
  }
  NSMutableDictionary* event = [@{@"scope":scope,@"item":@(number),@"state":state,@"path":NSStringOrEmpty(item->GetFullPath().ToString()),
                                  @"url":NSStringOrEmpty(item->GetURL().ToString()),@"received":@(item->GetReceivedBytes()),
                                  @"total":@(item->GetTotalBytes()),@"resumable":@(resumable)} mutableCopy];
  if (auto target = downloadTargets.find(key); target != downloadTargets.end()) event[@"target"] = NSStringOrEmpty(target->second);
  if ([state isEqual:@"interrupted"]) event[@"reason"] = @(reason);
  const bool isPrivate = [scope isEqual:PrivateDownloadScope];
  if (isPrivate) privateDownloadsSeen = true;
  if (![state isEqual:@"progress"]) fprintf(stderr, "Flare: download %s item %u %s (interrupt reason %d)\n", isPrivate ? "private" : "saved", number, state.UTF8String, reason);
  NSDictionary* answer = WindowlessLayout(@{@"operation":@"downloadEvent",@"download":event});
  // The person cancelled this download's Retry before it started: it ends here instead of running unseen.
  if ([answer[@"downloadCancel"] boolValue] && callback && !ends) {
    callback->Cancel();
    downloadCallbacks.erase(key); downloadTargets.erase(key); downloadForwarded.erase(key);
    return;
  }
  if (callback && !ends) downloadCallbacks[key] = callback; else downloadCallbacks.erase(key);
  if (ends) { downloadTargets.erase(key); downloadForwarded.erase(key); }
  // A download interrupted by something other than the user is a failure toast, with Flare's failure cue. CEF hands a
  // resume callback to almost every interrupted item, so "failed for good" (callback absent) almost never held and the
  // toast never showed; the entry stays listed with Resume or Retry, and the toast shows once per interruption.
  static std::set<std::string> failureShown;
  if (![state isEqual:@"interrupted"]) failureShown.erase(key);
  else if (!userStop && !isPrivate && failureShown.insert(key).second) {
    NSWindow* window = FlareNativeWindowForBrowser(browser);
    FlareNativeShell* shell = window ? shells[Key(window)] : nil;
    NSString* name = NSStringOrEmpty(item->GetFullPath().ToString()).lastPathComponent;
    if (!name.length) name = [NSStringOrEmpty(item->GetURL().ToString()) lastPathComponent];
    [shell showFeedback:name.length ? [NSString stringWithFormat:@"Download failed: %@", name] : @"A download failed" failed:YES];
  }
}
namespace {
// A browser to start a download again in: a private window for a private list, otherwise the frontmost normal window.
CefRefPtr<CefBrowser> BrowserForRestart(bool isPrivate) {
  FlareNativeShell* target = nil;
  for (FlareNativeShell* shell in shells.allValues) {
    if (shell.empty || shell.isPrivateWindow != isPrivate || (!isPrivate && !shell.layoutWindow)) continue;
    if (!target || shell.window.isMainWindow) target = shell;
  }
  CefRefPtr<CefBrowser> browser;
  if (target) browser = [target selectedBrowser];
  if (browser && !browser->IsValid()) browser = nullptr;
  return browser;
}
// Downloads the engine kept across a restart (cef-patches 0018). Chrome restores interrupted downloads from the profile's history
// shortly after launch, asynchronously, so the first browser of each saved profile polls `flare_download_resumable` for a few
// seconds; the layout merges what comes back as "Interrupted — Resume" entries (once per guid). Resume calls `flare_download_resume`
// and follows the item with `flare_download_status` once a second, because the restored item has no browser and CEF's
// OnDownloadUpdated is never called for it. Both polls hold only the scope and guid, never a browser.
CefRefPtr<CefBrowser> BrowserForDownloadScope(NSString* scope) {
  for (const auto& entry : pages) {
    const auto& browser = entry.second;
    if (!browser || !browser->IsValid() || browser->IsPopup()) continue;
    if ([DownloadScope(browser->GetHost()->GetRequestContext()) isEqual:scope]) return browser;
  }
  return nullptr;
}
std::set<std::string> resumablePolledScopes;
constexpr int ResumablePollAttempts = 8;
// Resume is offered only when the engine says the item is a byte-range continuation (flare_download_resume_info_async, 0019) and its
// target lies inside the profile's configured download folder (the test folder under --flare-test-download-dir); the layout decides
// with ChromiumResumeOffer and everything else stays "Interrupted — Retry". Before 0019 a resumed item went to the default Downloads
// folder and restarted from byte 0, so the safety rule holds whatever the engine does. The engine stats the partial file on a worker
// thread (a stat on the UI thread aborts the process, seen in the docstart pass), so each guid is asked once and its answer arrives
// later; an item is sent to the layout when its answer is in, and without an answer (no export, no usable reply) it stays Retry.
constexpr bool kCallResumeInfo = true;
NSMutableDictionary<NSString*, id>* ResumeInfoByGuid() {  // guid -> the engine's answer, NSNull for no usable answer
  static NSMutableDictionary* answers = [NSMutableDictionary dictionary];
  return answers;
}
std::set<std::string> resumeInfoPending;
void SendResumableToLayout(NSString* scope, NSArray<NSDictionary*>* items) {
  auto browser = BrowserForDownloadScope(scope);
  if (!browser || !layoutConnection || !items.count) return;
  auto flags = CefCommandLine::GetGlobalCommandLine();
  NSMutableDictionary* fields = [@{@"operation":@"downloadResumable",@"downloadScope":scope,@"resumable":items} mutableCopy];
  if (![scope isEqual:@"default"]) fields[@"profile"] = scope;
  if (flags->HasSwitch("flare-test-download-dir") && flags->GetSwitchValue("flare-test-download-dir").length()) {
    fields[@"path"] = NSStringOrEmpty(flags->GetSwitchValue("flare-test-download-dir").ToString());
    fields[@"testFolder"] = @YES;
    if (flags->HasSwitch("flare-test-engine-resume-unchecked")) fields[@"resumeUnchecked"] = @YES;
  } else if (auto context = browser->GetHost()->GetRequestContext()) {
    auto saved = context->GetPreference("download.default_directory");
    if (saved && saved->GetType() == VTYPE_STRING && saved->GetString().length()) fields[@"path"] = NSStringOrEmpty(saved->GetString().ToString());
  }
  WindowlessLayout(fields);
}
void LogResumeInfo(NSDictionary* item, NSDictionary* info) {
  auto flags = CefCommandLine::GetGlobalCommandLine();
  static std::set<std::string> logged;
  if (!(flags->HasSwitch("flare-test-controls") || flags->HasSwitch("flare-test-download-dir")) || !logged.insert([item[@"guid"] UTF8String]).second) return;
  fprintf(stderr, "Flare: resume info %s can_resume=%s reason=%s file_bytes=%lld target=%s listing_can_resume=%s received=%lld\n", [item[@"guid"] UTF8String],
          info ? ([info[@"can_resume"] boolValue] ? "true" : "false") : "unknown",
          info ? ([[info[@"reason_if_not"] isKindOfClass:NSString.class] ? info[@"reason_if_not"] : @"" UTF8String]) : "no_resume_info",
          info ? [info[@"file_bytes"] longLongValue] : 0LL,
          [[item[@"targetPath"] isKindOfClass:NSString.class] ? item[@"targetPath"] : @"" UTF8String],
          [item[@"canResume"] boolValue] ? "true" : "false", [item[@"received"] longLongValue]);
}
void PollResumableDownloads(NSString* scope, int attempt) {
  auto browser = BrowserForDownloadScope(scope);
  if (browser && layoutConnection) {
    NSArray<NSDictionary*>* items = FlareEngineResumableDownloads(browser->GetIdentifier());
    NSMutableArray* ready = [NSMutableArray array];
    for (NSDictionary* item in items) {
      // Counts arrive as doubles; the layout takes whole numbers.
      NSMutableDictionary* copy = [item mutableCopy];
      for (NSString* key in @[@"received", @"total", @"id"]) if ([item[key] isKindOfClass:NSNumber.class]) copy[key] = @([item[key] longLongValue]);
      NSString* guid = copy[@"guid"];
      if (!kCallResumeInfo || !FlareEngineHasResumeInfo()) { [ready addObject:copy]; continue; }
      id answer = ResumeInfoByGuid()[guid];
      if (answer) {
        if ([answer isKindOfClass:NSDictionary.class]) copy[@"info"] = answer;
        [ready addObject:copy];
        continue;
      }
      if (!resumeInfoPending.insert(guid.UTF8String).second) continue;  // already asked; sent when it answers
      const bool asked = FlareEngineResumeInfo(browser->GetIdentifier(), guid, ^(NSDictionary* info) {
        resumeInfoPending.erase(guid.UTF8String);
        ResumeInfoByGuid()[guid] = info ?: (id)NSNull.null;
        if (info) copy[@"info"] = info;
        LogResumeInfo(copy, info);
        SendResumableToLayout(scope, @[copy]);
      });
      if (!asked) { resumeInfoPending.erase(guid.UTF8String); ResumeInfoByGuid()[guid] = NSNull.null; [ready addObject:copy]; }
    }
    if (ready.count) {
      fprintf(stderr, "Flare: engine returned %lu resumable download(s) for %s\n", (unsigned long)ready.count, scope.UTF8String);
      for (NSDictionary* item in ready) LogResumeInfo(item, item[@"info"]);
      SendResumableToLayout(scope, ready);
    }
  }
  if (attempt >= ResumablePollAttempts) return;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{ PollResumableDownloads(scope, attempt + 1); });
}
// One status report of a resumed download, as the layout's download event. Returns true while the download is still running.
bool ReportEngineDownloadStatus(NSString* scope, NSString* guid) {
  auto browser = BrowserForDownloadScope(scope);
  NSDictionary* status = browser ? FlareEngineDownloadStatus(browser->GetIdentifier(), guid) : nil;
  if (!status) return false;
  {
    static std::map<std::string, std::string> lastLogged;
    NSString* line = [NSString stringWithFormat:@"%@ received=%lld total=%lld", status[@"state"], [status[@"received"] longLongValue], [status[@"total"] longLongValue]];
    auto flags = CefCommandLine::GetGlobalCommandLine();
    std::string& previous = lastLogged[guid.UTF8String];
    const bool first = previous.empty(), stateChange = !first && ![[NSString stringWithUTF8String:previous.c_str()] hasPrefix:[NSString stringWithFormat:@"%@ ", status[@"state"]]];
    if ((flags->HasSwitch("flare-test-controls") || flags->HasSwitch("flare-test-download-dir")) && (first || stateChange))
      fprintf(stderr, "Flare: engine download %s status %s path=%s\n", guid.UTF8String, line.UTF8String, [status[@"path"] isKindOfClass:NSString.class] ? [status[@"path"] UTF8String] : "");
    previous = line.UTF8String;
  }
  NSString* raw = status[@"state"];
  const bool paused = [status[@"paused"] boolValue];
  NSString* state = ![raw isKindOfClass:NSString.class] ? nil : [raw isEqual:@"progress"] ? (paused ? @"paused" : @"progress")
                  : ([raw isEqual:@"complete"] || [raw isEqual:@"canceled"] || [raw isEqual:@"interrupted"]) ? raw : nil;
  if (!state) return false;
  NSString* reason = status[@"reason"];
  const bool userStop = [reason isKindOfClass:NSString.class] && ([reason isEqual:@"USER_CANCELED"] || [reason isEqual:@"USER_SHUTDOWN"]);
  const bool resumable = [status[@"canResume"] boolValue] && ([state isEqual:@"paused"] || ([state isEqual:@"interrupted"] && !userStop));
  NSMutableDictionary* event = [@{@"scope":scope,@"item":@([status[@"id"] longLongValue]),@"state":state,
                                  @"path":[status[@"path"] isKindOfClass:NSString.class] ? status[@"path"] : @"",
                                  @"url":[status[@"url"] isKindOfClass:NSString.class] ? status[@"url"] : @"",
                                  @"received":@([status[@"received"] longLongValue]),@"total":@([status[@"total"] longLongValue]),
                                  @"resumable":@(resumable)} mutableCopy];
  if ([status[@"targetPath"] isKindOfClass:NSString.class] && [status[@"targetPath"] length]) event[@"target"] = status[@"targetPath"];
  if ([state isEqual:@"interrupted"] && userStop) event[@"reason"] = @40;
  WindowlessLayout(@{@"operation":@"downloadEvent",@"download":event});
  return [state isEqual:@"progress"];
}
void PollEngineDownload(NSString* scope, NSString* guid, int attempt) {
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{
    const bool running = ReportEngineDownloadStatus(scope, guid);
    // Bounded: a download is followed for at most two hours; Resume starts a new poll.
    if (running && attempt < 7200) PollEngineDownload(scope, guid, attempt + 1);
    else if (!running) fprintf(stderr, "Flare: engine download %s no longer reports progress\n", guid.UTF8String);
  });
}
void ResumeEngineDownload(NSString* scope, NSString* guid) {
  auto browser = BrowserForDownloadScope(scope);
  if (!browser || !FlareEngineResumeDownload(browser->GetIdentifier(), guid)) {
    fprintf(stderr, "Flare: the engine refused to resume download %s\n", guid.UTF8String);
    FlareNativeShell* shell = browser ? shells[Key(FlareNativeWindowForBrowser(browser))] : nil;
    [shell showFeedback:@"The download could not be resumed." failed:YES];
    return;
  }
  NSDictionary* start = FlareEngineDownloadStatus(browser->GetIdentifier(), guid);
  fprintf(stderr, "Flare: resuming download %s through the engine, received bytes at start %lld of %lld\n", guid.UTF8String,
          [start[@"received"] longLongValue], [start[@"total"] longLongValue]);
  PollEngineDownload(scope, guid, 0);
}
void RunDownloadStep(NSDictionary* step, bool isPrivate, NSString* record) {
  NSString* action = step[@"action"];
  if (![action isKindOfClass:NSString.class]) return;
  if ([action isEqual:@"retry"]) {
    NSString* url = step[@"url"];
    CefRefPtr<CefBrowser> browser;
    if ([url isKindOfClass:NSString.class]) browser = BrowserForRestart(isPrivate);
    if (browser) browser->GetHost()->StartDownload(url.UTF8String);
    else if (record.length) FlareNativeDownloadAction(@"retryUnavailable", record, isPrivate);
    return;
  }
  NSString* scope = step[@"scope"];
  if (![scope isKindOfClass:NSString.class]) return;
  // A download the engine kept across a restart has no live callback: Resume goes through the engine export, by guid.
  NSString* guid = step[@"guid"];
  if ([guid isKindOfClass:NSString.class] && guid.length) {
    if ([action isEqual:@"resume"]) ResumeEngineDownload(scope, guid);
    else fprintf(stderr, "Flare: download %s is not available for a download the engine kept across a restart\n", action.UTF8String);
    return;
  }
  auto found = downloadCallbacks.find(DownloadKey(scope, [step[@"item"] unsignedIntValue]).UTF8String);
  if (found == downloadCallbacks.end() || !found->second) { fprintf(stderr, "Flare: download %s has no live item\n", action.UTF8String); return; }
  auto callback = found->second;
  if ([action isEqual:@"pause"]) callback->Pause();
  else if ([action isEqual:@"resume"]) callback->Resume();
  else if ([action isEqual:@"cancel"]) callback->Cancel();
}
bool PanelDownloadStep(const char* json, bool isPrivate, void*) {
  NSData* data = json ? [NSData dataWithBytes:json length:strlen(json)] : nil;
  NSDictionary* step = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
  if (![step isKindOfClass:NSDictionary.class]) return false;
  NSString* action = step[@"action"];
  if ([action isEqual:@"retry"]) {
    auto browser = BrowserForRestart(isPrivate);
    if (!browser || ![step[@"url"] isKindOfClass:NSString.class]) return false;
    browser->GetHost()->StartDownload([step[@"url"] UTF8String]);
    return true;
  }
  RunDownloadStep(step, isPrivate, nil);
  return true;
}
}
static void StartResumableDownloadPolling(CefRefPtr<CefBrowser> browser) {
  if (!browser || browser->IsPopup() || !browser->IsValid() || !FlareEngineHasResumableDownloads()) return;
  NSString* scope = DownloadScope(browser->GetHost()->GetRequestContext());
  // A private session has no history; each saved profile is polled once per launch, from its first browser.
  if ([scope isEqual:PrivateDownloadScope] || !resumablePolledScopes.insert(scope.UTF8String).second) return;
  PollResumableDownloads(scope, 0);
}
// A Downloads action on a record (or "clear"). Open, Reveal, Remove and Clear finish in the layout; Chromium's part runs here.
NSDictionary* FlareNativeDownloadAction(NSString* action, NSString* record, bool isPrivate) {
  NSMutableDictionary* fields = [@{@"operation":@"downloadAction",@"name":action ?: @"",@"isPrivate":@(isPrivate)} mutableCopy];
  if (record.length) fields[@"id"] = record;
  NSDictionary* reply = WindowlessLayout(fields);
  NSArray* steps = reply[@"downloadNatives"];
  if ([steps isKindOfClass:NSArray.class]) for (id step in steps) if ([step isKindOfClass:NSDictionary.class]) RunDownloadStep(step, isPrivate, record);
  return reply;
}
void FlareNativeShowDownloads(CefRefPtr<CefBrowser> browser) {
  if (ShowLibraryFor(browser, "downloads")) return;
  ShowDownloadsWindow(browser);
}
static void ShowDownloadsWindow(CefRefPtr<CefBrowser> browser) {
  FlareNativeShell* shell = browser ? shells[Key(FlareNativeWindowForBrowser(browser))] : nil;
  // The window that was key can be gone (a private window just closed): the list belongs to the app, so any open normal
  // window anchors it, the main one first.
  if (!shell || !shell.window) {
    shell = nil;
    for (FlareNativeShell* candidate in shells.allValues) {
      if (candidate.closingWindow || !candidate.window || candidate.isPrivateWindow || !candidate.layoutWindow) continue;
      if (!shell || candidate.window.isMainWindow || candidate.window.isKeyWindow) shell = candidate;
    }
  }
  if (!layoutConnection || !shell) return;
  NSData* opener = [shell.layoutWindow dataUsingEncoding:NSUTF8StringEncoding];
  FlareLayoutShowDownloads(layoutConnection, (__bridge void*)shell.window, static_cast<const uint8_t*>(opener.bytes), opener.length,
                         shell.isPrivateWindow, PanelDownloadStep, nullptr);
}
// Profile Settings asks for a deletion through this notification (LayoutBridge.swift, ChromiumProfileDeleteRequest): the panel has
// already confirmed, so the shell deletes without its own question, from any normal window, and reports a refusal back.
static void ObserveProfileDeleteRequests() {
  static id observer;
  if (observer) return;
  observer = [NSNotificationCenter.defaultCenter addObserverForName:@"FlareDeleteProfile" object:nil queue:nil usingBlock:^(NSNotification* note) {
    NSMutableDictionary* reply = note.userInfo[@"reply"];
    NSString* profile = note.userInfo[@"profile"];
    if (![reply isKindOfClass:NSMutableDictionary.class] || ![profile isKindOfClass:NSString.class]) return;
    FlareNativeShell* shell = nil;
    for (FlareNativeShell* candidate in shells.allValues) {
      if (candidate.closingWindow || !candidate.window || candidate.isPrivateWindow || !candidate.layoutWindow) continue;
      if (!shell || candidate.window.isMainWindow || candidate.window.isKeyWindow) shell = candidate;
    }
    if (!shell) return;
    NSString* name = [note.userInfo[@"name"] isKindOfClass:NSString.class] ? note.userInfo[@"name"] : @"this profile";
    NSString* refusal = [shell deleteProfileNow:profile name:name];
    reply[@"handled"] = @YES;
    if (refusal) reply[@"error"] = refusal;
  }];
}
void FlareNativeShowProfileSettings() {
  if (!layoutConnection) return;
  ObserveProfileDeleteRequests();
  FlareLayoutShowProfileSettings(layoutConnection);
}
void FlareNativeShowSiteSearch() { if (layoutConnection) FlareLayoutShowSiteSearch(layoutConnection); }

// Site permissions. Flare decides per site and per profile (SitePermissions.swift owns the rules); Chromium's own prompt is
// never shown for camera, microphone, notifications or location. Anything that is not an answer fails closed.
namespace {
NSDictionary* SiteScopeFields(CefRefPtr<CefBrowser> browser) {
  NSString* scope = DownloadScope(browser->GetHost()->GetRequestContext());
  if ([scope isEqual:PrivateDownloadScope]) return @{@"isPrivate":@YES};
  if ([scope isEqual:@"default"]) return @{@"isPrivate":@NO};
  return @{@"isPrivate":@NO,@"profile":scope};
}
// "use your camera and microphone", "send you notifications", or both joined: the verb phrase after "Allow “site” to".
NSString* SitePhrase(NSArray<NSString*>* kinds) {
  NSMutableArray* devices = [NSMutableArray array];
  if ([kinds containsObject:@"camera"]) [devices addObject:@"camera"];
  if ([kinds containsObject:@"microphone"]) [devices addObject:@"microphone"];
  NSMutableArray* phrases = [NSMutableArray array];
  if (devices.count) [phrases addObject:[@"use your " stringByAppendingString:[devices componentsJoinedByString:@" and "]]];
  if ([kinds containsObject:@"notifications"]) [phrases addObject:@"send you notifications"];
  return [phrases componentsJoinedByString:@" and "];
}
// The prompt's glyph: what is being asked for.
NSString* SiteSymbol(NSArray<NSString*>* kinds) {
  if ([kinds containsObject:@"camera"]) return @"video";
  if ([kinds containsObject:@"microphone"]) return @"mic";
  return @"bell";
}
}
// Chromium's copy of a notification answer follows Flare's: Allow and Block are written for the origin, Ask removes the copy so
// the next request reaches Flare again. Runs when Flare's answer changes, whoever changed it.
static void SyncSiteNotifications(const char* origin, const char* value, const char* profile, bool isPrivate) {
  if (!origin || !value) return;
  NSString* wanted = isPrivate ? PrivateDownloadScope : (profile && *profile ? @(profile) : @"default");
  const cef_content_setting_values_t setting = !strcmp(value, "allow") ? CEF_CONTENT_SETTING_VALUE_ALLOW
                                             : !strcmp(value, "block") ? CEF_CONTENT_SETTING_VALUE_BLOCK : CEF_CONTENT_SETTING_VALUE_DEFAULT;
  for (const auto& entry : pages) {
    if (!entry.second->IsValid()) continue;
    auto context = entry.second->GetHost()->GetRequestContext();
    if (!context || [DownloadScope(context) caseInsensitiveCompare:wanted] != NSOrderedSame) continue;
    context->SetContentSetting(origin, origin, CEF_CONTENT_SETTING_TYPE_NOTIFICATIONS, setting);
    // The page's own Notification.permission is Flare's shim, not Chromium's setting: tell the open pages of this origin the new answer
    // (after this call returns, as the answer may be changing inside a layout operation).
    const int identifier = entry.first;
    NSString* site = [NSString stringWithUTF8String:origin];
    dispatch_async(dispatch_get_main_queue(), ^{
      auto found = pages.find(identifier);
      if (found != pages.end() && found->second && found->second->IsValid() && [NotificationOrigin(found->second) isEqual:site]) RefreshNotificationPermission(found->second);
    });
  }
}
static std::string testPermissionAnswer = "deny";
void FlareNativeSetTestPermissionAnswer(const char* answer) { testPermissionAnswer = answer ? answer : "deny"; }
void FlareNativeRequestSitePermission(CefRefPtr<CefBrowser> browser, const std::string& origin, const std::vector<std::string>& kinds,
                                    std::function<void(bool)> resolve) {
  auto once = std::make_shared<bool>(false);
  auto finish = [resolve, once](bool allowed) { if (*once) return; *once = true; resolve(allowed); };
  if (!layoutConnection || !browser || !browser->IsValid() || kinds.empty()) return finish(false);
  NSMutableArray<NSString*>* names = [NSMutableArray array];
  for (const auto& kind : kinds) [names addObject:NSStringOrEmpty(kind)];
  NSMutableDictionary* fields = [@{@"url":NSStringOrEmpty(origin)} mutableCopy];
  [fields addEntriesFromDictionary:SiteScopeFields(browser)];
  NSMutableDictionary* decide = [fields mutableCopy];
  decide[@"operation"] = @"decideSitePermission"; decide[@"name"] = [names componentsJoinedByString:@","];
  NSDictionary* reply = WindowlessLayout(decide);
  NSString* decision = [reply[@"sitePermissions"] isKindOfClass:NSDictionary.class] ? reply[@"sitePermissions"][@"decision"] : nil;
  fprintf(stderr, "Flare: permission request %s from %s decided %s\n", [[names componentsJoinedByString:@","] UTF8String], origin.c_str(), [decision isKindOfClass:NSString.class] ? decision.UTF8String : "nothing");
  if (![reply[@"ok"] boolValue] || ![decision isKindOfClass:NSString.class]) return finish(false);
  if ([decision isEqual:@"allow"]) return finish(true);
  if (![decision isEqual:@"ask"]) return finish(false);
  // Unanswered so far. Only notifications keep the answer (as the WebKit app does); camera and microphone are asked each time.
  const bool notifications = names.count == 1 && [names[0] isEqual:@"notifications"];
  auto answered = ^(bool allowed) {
    if (notifications && layoutConnection) {
      NSMutableDictionary* save = [fields mutableCopy];
      save[@"operation"] = @"setSitePermission"; save[@"name"] = @"notifications"; save[@"value"] = allowed ? @"allow" : @"block";
      WindowlessLayout(save);
    }
    finish(allowed);
  };
  // Runtime checks (--flare-test-controls) never show a sheet: the injected answer decides, "deny" until a test sets it.
  if (CefCommandLine::GetGlobalCommandLine()->HasSwitch("flare-test-controls")) {
    const bool allowed = testPermissionAnswer == "allow";
    fprintf(stderr, "Flare: permission %s for %s answered %s by test control\n", decide[@"name"] ? [decide[@"name"] UTF8String] : "", origin.c_str(), allowed ? "allow" : "deny");
    return answered(allowed);
  }
  NSWindow* window = FlareNativeWindowForBrowser(browser);
  if (!window || !window.isVisible || window.attachedSheet) return finish(false);
  NSAlert* alert = [[NSAlert alloc] init];
  // The host a person recognises in the question; the full origin (scheme and port) in the detail.
  NSString* originText = NSStringOrEmpty(origin);
  NSString* host = [NSURL URLWithString:originText].host ?: originText;
  alert.messageText = [NSString stringWithFormat:@"Allow “%@” to %@?", host, SitePhrase(names)];
  alert.informativeText = [NSString stringWithFormat:@"%@\n\n%@", originText,
      notifications ? @"Flare remembers this answer for the site. You can change it in Site Settings."
                    : @"This answer covers this request only. Block the site in Site Settings to stop it asking."];
  if (NSImage* symbol = [NSImage imageWithSystemSymbolName:SiteSymbol(names) accessibilityDescription:nil]) {
    alert.icon = [symbol imageWithSymbolConfiguration:[NSImageSymbolConfiguration configurationWithPointSize:40 weight:NSFontWeightRegular]];
  }
  // A page can ask while the person is typing, so Return never grants: Allow takes a click, Escape declines.
  NSButton* allow = [alert addButtonWithTitle:@"Allow"];
  allow.keyEquivalent = @"";
  NSButton* deny = [alert addButtonWithTitle:@"Don't Allow"];
  deny.keyEquivalent = @"\033";
  // The sheet takes the browser window's (Space theme's) light or dark appearance, not the app's.
  alert.window.appearance = window.effectiveAppearance;
  [alert beginSheetModalForWindow:window completionHandler:^(NSModalResponse response) { answered(response == NSAlertFirstButtonReturn); }];
}

// Web notifications presented by Flare. The Notification API script runs in each normal page's main frame (not private windows or
// popups) and reaches Flare through a DevTools binding; every request is decided again here from the site's saved answer for the
// page's own origin, the page script being only the page's interface. ChromiumNotifications.swift limits, shows and records.
static NSString* NotificationOrigin(CefRefPtr<CefBrowser> browser) {
  NSString* address = PageAddress(browser);
  if (!IsWebAddress(address)) return nil;
  NSURLComponents* parts = [NSURLComponents componentsWithString:address];
  if (!parts.host.length) return nil;
  NSString* scheme = parts.scheme.lowercaseString;
  const bool defaultPort = !parts.port || ([scheme isEqual:@"https"] && parts.port.intValue == 443) || ([scheme isEqual:@"http"] && parts.port.intValue == 80);
  return defaultPort ? [NSString stringWithFormat:@"%@://%@", scheme, parts.host.lowercaseString]
                     : [NSString stringWithFormat:@"%@://%@:%@", scheme, parts.host.lowercaseString, parts.port];
}
// "allow", "deny" or "ask" for notifications from this page's origin; "deny" when it cannot be decided.
static NSString* NotificationDecision(CefRefPtr<CefBrowser> browser, NSString* origin) {
  if (!origin || !browser || !browser->IsValid()) return @"deny";
  NSMutableDictionary* decide = [@{@"operation":@"decideSitePermission",@"name":@"notifications",@"url":origin} mutableCopy];
  [decide addEntriesFromDictionary:SiteScopeFields(browser)];
  NSDictionary* reply = WindowlessLayout(decide);
  NSString* decision = [reply[@"sitePermissions"] isKindOfClass:NSDictionary.class] ? reply[@"sitePermissions"][@"decision"] : nil;
  return [reply[@"ok"] boolValue] && [decision isKindOfClass:NSString.class] ? decision : @"deny";
}
static CefRefPtr<CefBrowser> NotificationPage(int identifier) {
  auto found = pages.find(identifier);
  return found != pages.end() && found->second && found->second->IsValid() ? found->second : nullptr;
}
static void RefreshNotificationPermission(CefRefPtr<CefBrowser> browser) {
  if (!browser || !browser->IsValid() || !notificationPages.count(browser->GetIdentifier())) return;
  NSString* origin = NotificationOrigin(browser);
  if (!origin) return;
  char* script = FlareNotificationPermissionScript(origin.UTF8String, NotificationDecision(browser, origin).UTF8String);
  if (!script) return;
  FlarePageEvaluate(browser, [NSString stringWithUTF8String:script]);
  FlareLayoutFreeString(script);
}
static NSString* JavaScriptLiteral(NSString* text) {
  NSData* data = [NSJSONSerialization dataWithJSONObject:text ?: @"" options:NSJSONWritingFragmentsAllowed error:nil];
  return data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : @"\"\"";
}
static void HandleNotificationMessage(int identifier, NSString* payload) {
  CefRefPtr<CefBrowser> browser = NotificationPage(identifier);
  if (!browser) return;
  int64_t request = 0;
  const int kind = FlareNotificationInspect(payload.UTF8String, &request);
  if (!kind) return;
  auto reply = ^(bool ok, NSString* value) {
    CefRefPtr<CefBrowser> page = NotificationPage(identifier);
    if (page) FlarePageEvaluate(page, [NSString stringWithFormat:@"window.__flareNotifyReply && window.__flareNotifyReply(%lld, %s, %@)", request, ok ? "true" : "false", JavaScriptLiteral(value)]);
  };
  NSString* origin = NotificationOrigin(browser);
  NSString* decision = NotificationDecision(browser, origin);
  if (kind == 1) {
    // The answer is the saved one; an unanswered site is asked once (Flare's own sheet) and the answer saved.
    if ([decision isEqual:@"ask"]) {
      FlareNativeRequestSitePermission(browser, origin.UTF8String, {"notifications"}, [=](bool) {
        CefRefPtr<CefBrowser> page = NotificationPage(identifier);
        NSString* now = page ? NotificationDecision(page, origin) : @"deny";
        reply(true, [now isEqual:@"allow"] ? @"granted" : [now isEqual:@"deny"] ? @"denied" : @"default");
        RefreshNotificationPermission(page);
      });
      return;
    }
    reply(true, [decision isEqual:@"allow"] ? @"granted" : @"denied");
  } else if (kind == 2) {
    if (![decision isEqual:@"allow"]) { reply(false, @""); return; }
    const int outcome = FlareNotificationShow(payload.UTF8String, origin.UTF8String, identifier);
    fprintf(stderr, "Flare: web notification from %s %s\n", origin.UTF8String, outcome == 0 ? "shown" : outcome == 1 ? "limited" : "refused");
    reply(outcome == 0, @"");
  } else if ([decision isEqual:@"allow"]) {
    FlareNotificationClose(payload.UTF8String, origin.UTF8String, identifier);
    reply(true, @"");
  }
}
static void InstallNotifications(CefRefPtr<CefBrowser> browser) {
  if (!layoutConnection || !browser || !browser->IsValid() || browser->IsPopup()) return;
  auto context = browser->GetHost()->GetRequestContext();
  if (!context || [DownloadScope(context) isEqual:PrivateDownloadScope]) return;
  const int identifier = browser->GetIdentifier();
  if (!notificationPages.insert(identifier).second) return;
  char* source = FlareNotificationShimSource();
  if (!source) return;
  FlarePageBridgeInstall(browser, @"flareNotifyBinding", [NSString stringWithUTF8String:source], ^(NSString* payload) { HandleNotificationMessage(identifier, payload); });
  FlareLayoutFreeString(source);
}
// A click on a delivered notification selects the sending page and tells it, so its onclick runs.
static void NotificationClicked(int32_t identifier, const char* id) {
  CefRefPtr<CefBrowser> browser = NotificationPage(identifier);
  if (!browser || !id) return;
  FlareNativeShell* shell = shells[Key(FlareNativeWindowForBrowser(browser))];
  if (shell) { [shell.window makeKeyAndOrderFront:nil]; [shell selectIdentifier:identifier]; }
  FlarePageEvaluate(browser, [NSString stringWithFormat:@"window.__flareNotificationEvent && window.__flareNotificationEvent(%@, 'click')", JavaScriptLiteral(@(id))]);
}
// "Clear Cache for This Site" in the Site Settings panel acts on the page the panel was opened for; only its identifier is kept,
// so no browser reference outlives the page or CefShutdown.
static int siteSettingsBrowser = 0;
static bool SiteSettingsClearCache() {
  for (FlareNativeShell* shell in shells.allValues) {
    auto browser = [shell browserWithIdentifier:siteSettingsBrowser];
    if (browser && browser->IsValid()) return FlareNativeClearSiteData(browser, "cache");
  }
  return false;
}
bool FlareNativeShowSiteSettings(CefRefPtr<CefBrowser> browser) {
  if (!layoutConnection || !browser || !browser->IsValid()) return false;
  NSString* address = PageAddress(browser);
  if (!IsWebAddress(address)) return false;
  siteSettingsBrowser = browser->GetIdentifier();
  FlareLayoutSetSiteCacheClear(SiteSettingsClearCache);
  NSDictionary* scope = SiteScopeFields(browser);
  return FlareLayoutShowSiteSettings(layoutConnection, address.UTF8String, [scope[@"profile"] UTF8String], [scope[@"isPrivate"] boolValue]);
}

// Translation (Translate Page, Translate Selection). Page text is read and replaced by the layout's scripts through DevTools; the
// text is data to the translator and to the page edit, never a script. The target names the page by its identifier and address
// so the window never holds a browser reference.
namespace {
struct TranslationTarget { int browser = 0; std::string address; };
TranslationTarget* translationTarget = nullptr;
TranslationTarget* translationTestTarget = nullptr;
CefRefPtr<CefBrowser> TranslationBrowser(void* context) {
  auto* target = static_cast<TranslationTarget*>(context);
  auto it = target ? pages.find(target->browser) : pages.end();
  return it != pages.end() && it->second->IsValid() ? it->second : nullptr;
}
void TranslationEvaluate(const char* expression, FlareEvaluateDone done, void* doneContext, void* context) {
  if (!done) return;
  auto browser = TranslationBrowser(context);
  if (!expression || !browser || !browser->GetMainFrame()) { done(false, nullptr, doneContext); return; }
  auto params = CefDictionaryValue::Create();
  params->SetString("expression", expression);
  params->SetBool("returnByValue", true);
  params->SetBool("silent", true);
  FlareDevToolsCall(browser, "Runtime.evaluate", params, ^(bool success, NSData* result) {
    NSString* text = result.length ? [[NSString alloc] initWithData:result encoding:NSUTF8StringEncoding] : nil;
    done(success && text, text.UTF8String, doneContext);
  });
}
bool TranslationReady(void* context) {
  auto browser = TranslationBrowser(context);
  auto* target = static_cast<TranslationTarget*>(context);
  if (!browser || browser->IsLoading()) return false;
  NSString* address = PageAddress(browser);
  return IsWebAddress(address) && address.UTF8String == target->address;
}
TranslationTarget* NewTranslationTarget(CefRefPtr<CefBrowser> browser) {
  NSString* address = browser && browser->IsValid() ? PageAddress(browser) : nil;
  if (!IsWebAddress(address)) return nullptr;
  auto* target = new TranslationTarget();
  target->browser = browser->GetIdentifier(); target->address = address.UTF8String;
  return target;
}
}
static void ReleaseTranslation() {
  delete translationTarget; translationTarget = nullptr;
  delete translationTestTarget; translationTestTarget = nullptr;
}
bool FlareNativeShowTranslation(CefRefPtr<CefBrowser> browser) {
  if (!layoutConnection) return false;
  auto* target = NewTranslationTarget(browser);
  if (!target) return false;
  NSDictionary* scope = SiteScopeFields(browser);
  NSString* title = pageTitles[@(browser->GetIdentifier())] ?: @"";
  if (!FlareLayoutShowTranslation(layoutConnection, target->address.c_str(), title.UTF8String, [scope[@"profile"] UTF8String],
                                [scope[@"isPrivate"] boolValue], TranslationEvaluate, TranslationReady, target)) {
    delete target;
    return false;
  }
  delete translationTarget;
  translationTarget = target;
  return true;
}
// The page's selected text through DevTools (main frame; a selection inside a cross-origin frame is not visible to it). With
// `report`, the text goes there (runtime checks); otherwise the system translation popover opens over the page's window.
bool FlareNativeTranslateSelection(CefRefPtr<CefBrowser> browser, void (^report)(NSString* text)) {
  if (!browser || !browser->IsValid() || !browser->GetMainFrame()) return false;
  const int identifier = browser->GetIdentifier();
  auto params = CefDictionaryValue::Create();
  params->SetString("expression", "String(window.getSelection ? window.getSelection() : '')");
  params->SetBool("returnByValue", true);
  FlareDevToolsCall(browser, "Runtime.evaluate", params, ^(bool success, NSData* result) {
    id reply = success && result.length ? [NSJSONSerialization JSONObjectWithData:result options:0 error:nil] : nil;
    id value = [reply isKindOfClass:NSDictionary.class] ? reply[@"result"][@"value"] : nil;
    NSString* text = [value isKindOfClass:NSString.class] ? [(NSString*)value stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] : @"";
    if (report) { report(text); return; }
    auto it = pages.find(identifier);
    NSWindow* window = it != pages.end() && it->second->IsValid() ? FlareNativeWindowForBrowser(it->second) : nil;
    FlareNativeShell* shell = window ? shells[Key(window)] : nil;
    if (!text.length || !FlareLayoutTranslateSelection(text.UTF8String, (__bridge void*)window)) {
      shell.workspaceProblem = text.length ? @"Translation needs macOS 14.4 or later." : @"Select some text on the page to translate it.";
      [shell refresh];
    }
  });
  return true;
}
bool FlareNativeTranslationTest(CefRefPtr<CefBrowser> browser, const char* action, void (*report)(const char* json)) {
  if (!layoutConnection) return false;
  auto* target = NewTranslationTarget(browser);
  if (!target) return false;
  // The run keeps one target (and its host) for as long as it stays on the same page; another page starts a new run.
  if (translationTestTarget && translationTestTarget->browser == target->browser && translationTestTarget->address == target->address) {
    delete target;
    return FlareLayoutTranslationTest(action, TranslationEvaluate, TranslationReady, translationTestTarget, report);
  }
  FlareLayoutCloseTranslation();
  delete translationTestTarget;
  translationTestTarget = target;
  return FlareLayoutTranslationTest(action, TranslationEvaluate, TranslationReady, target, report);
}

// Media. A small script in the page reports whether media plays; the layout owner decides which page the sidebar's row
// offers. Chromium's own tab mute and Picture in Picture window do the work: Flare only drives them.
static void RefreshShellsHolding(int identifier) {
  for (FlareNativeShell* shell in shells.allValues) if ([shell.identifiers containsObject:@(identifier)]) [shell refresh];
}
static void ForgetMedia(int identifier) {
  autoPipPages.erase(identifier);
  if (!mediaPages.erase(identifier) || !layoutConnection) return;
  WindowlessLayout(@{@"operation":@"mediaForget",@"browser":@(identifier)});
}
// The script is installed in each main frame that is a web page, once per document; a new document starts with nothing reported.
static void ApplyMedia(CefRefPtr<CefBrowser> browser) {
  if (!layoutConnection || !browser->IsValid() || browser->IsPopup()) return;
  const int identifier = browser->GetIdentifier();
  bool hadMedia = mediaPages.count(identifier) > 0;
  ForgetMedia(identifier);
  if (hadMedia) RefreshShellsHolding(identifier);
  auto frame = browser->GetMainFrame();
  if (!frame || !IsWebAddress(PageAddress(browser))) return;
  static NSString* script = nil;
  if (!script) script = WindowlessLayout(@{@"operation":@"mediaScript"})[@"script"];
  if ([script isKindOfClass:NSString.class]) frame->ExecuteJavaScript(FlareCountedScript(script.UTF8String), frame->GetURL(), 0);
}
static void MediaReported(CefRefPtr<CefBrowser> browser, const std::string& request) {
  if (!layoutConnection || !browser->IsValid()) return;
  const int identifier = browser->GetIdentifier();
  NSDictionary* reply = WindowlessLayout(@{@"operation":@"mediaReport",@"browser":@(identifier),@"name":NSStringOrEmpty(request)});
  if (![reply[@"ok"] boolValue]) return;
  mediaPages.insert(identifier);
  RefreshShellsHolding(identifier);
}
void FlareNativeMediaAction(CefRefPtr<CefBrowser> browser, const char* action, void (^done)(NSString* problem)) {
  if (!layoutConnection || !browser || !browser->IsValid() || !browser->GetMainFrame()) { if (done) done(nil); return; }
  const int identifier = browser->GetIdentifier();
  const std::string name = action;
  auto command = [browser](const char* script) { browser->GetMainFrame()->ExecuteJavaScript(FlareCountedScript(script), browser->GetMainFrame()->GetURL(), 0); };
  if (name == "toggle" || name == "close") {
    WindowlessLayout(@{@"operation":@"mediaAction",@"browser":@(identifier),@"name":@(name.c_str())});
    command(name == "toggle" ? "window.__flareMedia && window.__flareMedia.toggle()" : "window.__flareMedia && window.__flareMedia.pause()");
    if (done) done(nil);
  } else if (name == "mute") {
    browser->GetHost()->SetAudioMuted(!browser->GetHost()->IsAudioMuted());
    if (done) done(nil);
  } else if (name == "pip") {
    // Chrome's player needs a user action: DevTools evaluates the script as one.
    fprintf(stderr, "Flare: picture in picture asked\n");
    auto params = CefDictionaryValue::Create();
    params->SetString("expression", "window.__flareMedia && window.__flareMedia.pip ? window.__flareMedia.pip() : 'none'");
    params->SetBool("awaitPromise", true);
    params->SetBool("returnByValue", true);
    params->SetBool("userGesture", true);
    FlareDevToolsCall(browser, "Runtime.evaluate", params, ^(bool success, NSData* result) {
      id reply = success && result.length ? [NSJSONSerialization JSONObjectWithData:result options:0 error:nil] : nil;
      id value = [reply isKindOfClass:NSDictionary.class] && !reply[@"exceptionDetails"] ? reply[@"result"][@"value"] : nil;
      fprintf(stderr, "Flare: picture in picture %s\n", [value isKindOfClass:NSString.class] ? [value UTF8String] : "refused");
      const bool worked = [value isEqual:@"opened"] || [value isEqual:@"closed"];
      if (done) done(worked ? nil : @"This page has no video that can use Picture in Picture.");
    });
  } else if (done) done(nil);
}
// Evaluates the media script's Picture in Picture entry or exit as a user action; `done` gets "opened", "closed", "none" or nil.
static void EvaluatePictureInPicture(CefRefPtr<CefBrowser> browser, bool enter, void (^done)(NSString* value)) {
  fprintf(stderr, "Flare: automatic picture in picture %s asked\n", enter ? "enter" : "leave");
  auto params = CefDictionaryValue::Create();
  params->SetString("expression", enter ? "window.__flareMedia && window.__flareMedia.pipTo ? window.__flareMedia.pipTo(true) : 'none'"
                                        : "window.__flareMedia && window.__flareMedia.pipTo ? window.__flareMedia.pipTo(false) : 'none'");
  params->SetBool("awaitPromise", true);
  params->SetBool("returnByValue", true);
  params->SetBool("userGesture", true);
  FlareDevToolsCall(browser, "Runtime.evaluate", params, ^(bool success, NSData* result) {
    id reply = success && result.length ? [NSJSONSerialization JSONObjectWithData:result options:0 error:nil] : nil;
    id value = [reply isKindOfClass:NSDictionary.class] && !reply[@"exceptionDetails"] ? reply[@"result"][@"value"] : nil;
    fprintf(stderr, "Flare: automatic picture in picture %s %s\n", enter ? "enter" : "leave", [value isKindOfClass:NSString.class] ? [value UTF8String] : "refused");
    if (done) done([value isKindOfClass:NSString.class] ? value : nil);
  });
}
// The selection moved from `leaving` to `arriving`. Only pages that reported media are asked; the layout answers whether the
// page's site (else Flare's setting, on by default) allows Picture in Picture.
static void AutoPictureInPicture(CefRefPtr<CefBrowser> leaving, CefRefPtr<CefBrowser> arriving) {
  if (!layoutConnection) return;
  fprintf(stderr, "Flare: automatic picture in picture considered (media %d)\n", leaving && mediaPages.count(leaving->GetIdentifier()) ? 1 : 0);
  // Leaving needs no user action, so it is a plain script call: no DevTools call object stays referencing the browser.
  if (arriving && arriving->IsValid() && autoPipPages.erase(arriving->GetIdentifier()) && arriving->GetMainFrame()) {
    arriving->GetMainFrame()->ExecuteJavaScript(FlareCountedScript("window.__flareMedia && window.__flareMedia.pipTo && window.__flareMedia.pipTo(false).catch(function(){})"), arriving->GetMainFrame()->GetURL(), 0);
    fprintf(stderr, "Flare: automatic picture in picture leave requested\n");
  }
  if (!leaving || !leaving->IsValid() || !mediaPages.count(leaving->GetIdentifier()) || !IsWebAddress(PageAddress(leaving))) return;
  NSMutableDictionary* request = [@{@"operation":@"sitePermissions",@"url":PageAddress(leaving)} mutableCopy];
  [request addEntriesFromDictionary:SiteScopeFields(leaving)];
  NSNumber* allowed = WindowlessLayout(request)[@"sitePermissions"][@"automaticPiP"];
  if (![allowed isKindOfClass:NSNumber.class] || !allowed.boolValue) return;
  const int identifier = leaving->GetIdentifier();
  // Only a page that is playing a video now is asked: the layout owner knows which pages play, so no call goes to the rest.
  NSDictionary* player = WindowlessLayout(@{@"operation":@"mediaPlayer",@"browsers":@[@(identifier)],@"visibleBrowsers":@[]})[@"media"];
  if (![player isKindOfClass:NSDictionary.class] || ![player[@"playing"] boolValue] || ![player[@"hasVideo"] boolValue]) return;
  EvaluatePictureInPicture(leaving, true, ^(NSString* value) { if ([value isEqual:@"opened"]) autoPipPages.insert(identifier); });
}
// Runtime checks: each window's media row, as JSON.
NSString* FlareNativeMediaStateJSON() {
  NSMutableArray* rows = [NSMutableArray array];
  for (FlareNativeShell* shell in shells.allValues) [rows addObject:shell.mediaRow ?: (id)NSNull.null];
  NSData* data = [NSJSONSerialization dataWithJSONObject:rows options:0 error:nil];
  return data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : @"[]";
}
NSString* FlareNativeMuteRowsJSON() {
  NSMutableArray* all = [NSMutableArray array];
  for (FlareNativeShell* shell in shells.allValues) [all addObject:shell.muteRows ?: @[]];
  NSData* data = [NSJSONSerialization dataWithJSONObject:all options:0 error:nil];
  return data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : @"[]";
}
void FlareNativeSetDownloadFolder(const char* path) {
  NSMutableDictionary* fields = [@{@"operation":@"setSetting",@"name":@"downloadFolder"} mutableCopy];
  if (path) fields[@"value"] = [NSString stringWithUTF8String:path] ?: @"";
  WindowlessLayout(fields);
}
bool FlareNativeAskWhereToSave() {
  return [WindowlessLayout(@{@"operation":@"profileSettings"})[@"settingsInfo"][@"flare"][@"askWhereToSave"] boolValue];
}
void FlareNativeSetAskWhereToSave(bool ask) {
  WindowlessLayout(@{@"operation":@"setSetting",@"name":@"askWhereToSave",@"value":ask ? @"true" : @"false"});
}
// Chrome's own password and autofill managers. The layout owns the manager addresses, the preferences behind the switches
// and the private-window rule (`ChromiumAutofill`); this reads and writes the profile's preferences through the request
// context of the window's browser, so a switch applies to that profile only.
static NSDictionary* AutofillInfo(CefRefPtr<CefBrowser> browser) {
  const bool isPrivate = browser->GetHost()->GetRequestContext()->GetCachePath().empty();
  NSDictionary* info = WindowlessLayout(@{@"operation":@"autofillInfo",@"isPrivate":@(isPrivate)})[@"autofill"];
  return [info isKindOfClass:NSDictionary.class] ? info : nil;
}
NSDictionary* FlareNativeAutofillState(CefRefPtr<CefBrowser> browser) {
  NSDictionary* info = browser ? AutofillInfo(browser) : nil;
  if (!info) return nil;
  auto context = browser->GetHost()->GetRequestContext();
  NSMutableArray* rows = [NSMutableArray array];
  for (NSDictionary* entry in info[@"switches"]) {
    const std::string pref = [entry[@"pref"] UTF8String];
    const bool has = context->HasPreference(pref);
    CefRefPtr<CefValue> value = has ? context->GetPreference(pref) : nullptr;
    [rows addObject:@{@"id":entry[@"id"],@"pref":entry[@"pref"],@"has":@(has),@"can":@(context->CanSetPreference(pref)),
                      @"on":value && value->GetType() == VTYPE_BOOL ? (id)@(value->GetBool()) : (id)NSNull.null}];
  }
  return @{@"private":info[@"isPrivate"],@"editable":info[@"editable"],@"switches":rows};
}
bool FlareNativeSetAutofillSwitch(CefRefPtr<CefBrowser> browser, NSString* id, bool on) {
  NSDictionary* info = browser ? AutofillInfo(browser) : nil;
  if (!info || ![info[@"editable"] boolValue]) return false;
  auto context = browser->GetHost()->GetRequestContext();
  for (NSDictionary* entry in info[@"switches"]) {
    if (![entry[@"id"] isEqual:id]) continue;
    const std::string pref = [entry[@"pref"] UTF8String];
    if (!context->CanSetPreference(pref)) return false;
    auto value = CefValue::Create();
    value->SetBool(on);
    CefString error;
    if (context->SetPreference(pref, value, error)) return true;
    fprintf(stderr, "Flare: preference %s refused: %s\n", pref.c_str(), error.ToString().c_str());
    return false;
  }
  return false;
}
// Chrome opens the tab in the window's own profile through the manager's command. The command opens `opens`; where that is
// not `url` (addresses have no command of their own) the tab it opened is navigated on to `url`, once it shows `opens`: a tab
// still showing an older page has not got the command's navigation yet, and navigating it now would be overridden by it.
static void LandOnManager(CefRefPtr<CefRequestContext> context, std::string url, std::string opens, int attempt) {
  for (auto& entry : pages) {
    CefRefPtr<CefBrowser> browser = entry.second;
    if (!browser->IsValid() || !browser->GetMainFrame() || !browser->GetHost()->GetRequestContext()->IsSame(context)) continue;
    const std::string current = browser->GetMainFrame()->GetURL().ToString();
    if (url == opens ? current.rfind(url, 0) == 0 : current.rfind(opens, 0) == 0) {
      if (url != opens) browser->GetMainFrame()->LoadURL(url);
      return;
    }
  }
  if (attempt >= 30) { fprintf(stderr, "Flare: the manager page did not open\n"); return; }
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 100 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{ LandOnManager(context, url, opens, attempt + 1); });
}
bool FlareNativeShowAutofillManager(CefRefPtr<CefBrowser> browser, NSString* id) {
  NSDictionary* info = browser ? AutofillInfo(browser) : nil;
  if (!info) return false;
  // A private session never hosts these pages (Chrome's commands do nothing there): they open in a normal Default window.
  if ([info[@"isPrivate"] boolValue]) {
    browser = nullptr;
    for (FlareNativeShell* shell in shells.allValues) {
      if (shell.isPrivateWindow || [shell profileID]) continue;
      CefRefPtr<CefBrowser> selected = [shell selectedBrowser];
      if (selected && selected->IsValid()) { browser = selected; [shell.window makeKeyAndOrderFront:nil]; break; }
    }
    if (!browser) return false;
  }
  for (NSDictionary* manager in info[@"managers"]) {
    if (![manager[@"id"] isEqual:id]) continue;
    const int identifier = cef_id_for_command_id_name([manager[@"command"] UTF8String]);
    if (identifier < 0 || !browser->GetHost()->CanExecuteChromeCommand(identifier)) return false;
    browser->GetHost()->ExecuteChromeCommand(identifier, CEF_WOD_CURRENT_TAB);
    LandOnManager(browser->GetHost()->GetRequestContext(), [manager[@"url"] UTF8String], [manager[@"opens"] UTF8String], 0);
    return true;
  }
  return false;
}
// The last private window closed: the private session's downloads list ends with it.
static void EndPrivateDownloadsIfNone() {
  if (!privateDownloadsSeen) return;
  for (FlareNativeShell* shell in shells.allValues) if (shell.isPrivateWindow) return;
  privateDownloadsSeen = false;
  WindowlessLayout(@{@"operation":@"privateDownloadsEnded"});
}
// The Site Styles whose JavaScript runs (the layout owner answers none while Site Styles are off), each {id, source}.
static NSArray<NSDictionary*>* BoostScriptEntries() {
  NSArray* scripts = WindowlessLayout(@{@"operation":@"boostScripts"})[@"scripts"];
  return [scripts isKindOfClass:NSArray.class] ? scripts : @[];
}
static void SyncBoostScripts(CefRefPtr<CefBrowser> browser, bool runNow) {
  if (!layoutConnection || !browser) return;
  FlareBoostScriptsSync(browser, BoostScriptEntries(), runNow);
}
static void BoostsChanged() {
  for (const auto& entry : pages) ApplyBoosts(entry.second);
  NSArray<NSDictionary*>* entries = BoostScriptEntries();
  // A saved script runs once in the open pages of its site now (scripts a page already ran are skipped), not only from the next navigation.
  for (const auto& entry : pages) FlareBoostScriptsSync(entry.second, entries, true);
  FlareBoostScriptsRefresh(entries, true);
}
void FlareNativeBoostsChanged() { BoostsChanged(); }
void FlareNativeRegisterBoostScripts(CefRefPtr<CefBrowser> browser, void (^done)()) {
  if (!layoutConnection || !browser || !browser->IsValid()) { if (done) dispatch_async(dispatch_get_main_queue(), done); return; }
  FlareBoostScriptsSync(browser, BoostScriptEntries(), false, done);
}
void FlareNativeApplyBoostsToAuxiliaryPage(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame) {
  if (!layoutConnection || !browser || !browser->IsValid() || !frame || !frame->IsValid()) return;
  ApplyBoostsToFrame(frame);
  if (frame->IsMain()) SyncBoostScripts(browser, true);
}
// "Let websites read your Space colors": the layout decides what the page may read (nothing when the setting is off,
// in private windows or outside a Space) and sends no script at all in that case. `clear` is for a setting or theme
// change on open pages, where the layout may answer with the removal script.
static void ApplyThemeVariables(CefRefPtr<CefBrowser> browser, bool clear) {
  if (!layoutConnection || !browser || !browser->IsValid() || browser->IsPopup()) return;
  auto frame = browser->GetMainFrame();
  NSString* record = pageRecords[@(browser->GetIdentifier())];
  if (!frame || !record || !IsWebAddress(PageAddress(browser))) return;
  NSWindow* window = FlareNativeWindowForBrowser(browser);
  FlareNativeShell* shell = window ? shells[Key(window)] : nil;
  NSString* script = WindowlessLayout(@{@"operation":@"themeStyle",@"id":record,@"isPrivate":@(shell ? shell.isPrivateWindow : YES),
                                        @"select":@(clear)})[@"script"];
  if ([script isKindOfClass:NSString.class]) frame->ExecuteJavaScript(FlareCountedScript(script.UTF8String), frame->GetURL(), 0);
}
static void ApplyThemeVariablesToAll(bool clear) {
  for (const auto& entry : pages) ApplyThemeVariables(entry.second, clear);
}
// Element picker for the Site Style editor. One pick at a time, on the page the editor was opened for. The page-side script
// answers through CEF's message router with a single-use token generated here; an answer is accepted once, from the main
// frame of that page, and its selector is validated by the layout owner before the editor sees it.
namespace {
struct BoostPick {
  int browser = 0;
  NSString* token = nil;      // nil when no pick is under way
  NSString* origin = nil;     // the editor's page origin; a pick runs only on that origin
  NSString* started = nil;    // the page address the pick began on; leaving it ends the pick
  bool acknowledged = false;
} boostPick;
int editorBrowser = 0;
NSString* editorOrigin = nil;
NSString* OriginOf(NSString* address) {
  NSString* origin = WindowlessLayout(@{@"operation":@"siteDataScope",@"url":address ?: @"",@"name":@"cookies"})[@"address"];
  return [origin isKindOfClass:NSString.class] ? origin : nil;
}
void EndBoostPick(const char* selector, const char* problem, bool stopPage) {
  if (!boostPick.token) return;
  // The picker lives in its own isolated world; stopping ends that world's session.
  (void)stopPage;
  FlareBoostPickStop(boostPick.browser);
  boostPick = BoostPick();
  FlareLayoutBoostPicked(selector, problem);
}
bool StartBoostPick() {
  auto it = pages.find(editorBrowser);
  if (!layoutConnection || it == pages.end() || !it->second->IsValid() || !it->second->GetMainFrame()) return false;
  auto browser = it->second;
  NSString* address = PageAddress(browser);
  if (!IsWebAddress(address) || ![OriginOf(address) isEqual:editorOrigin]) return false;
  EndBoostPick(nullptr, nullptr, true);
  NSString* token = NSUUID.UUID.UUIDString;
  NSString* script = WindowlessLayout(@{@"operation":@"boostPickScript",@"name":token})[@"script"];
  if (![script isKindOfClass:NSString.class]) return false;
  boostPick.browser = browser->GetIdentifier(); boostPick.token = token; boostPick.origin = editorOrigin; boostPick.started = address;
  const int pickBrowser = boostPick.browser;
  FlareBoostPickStart(browser, script, ^(NSString* json) {
    // Same checks as any report: only the pick under way, on its own page, with its token.
    auto page = pages.find(pickBrowser);
    if (page != pages.end() && boostPick.token && boostPick.browser == pickBrowser) FlareNativePageQuery(page->second, json.UTF8String);
  }, ^(NSString* why) {
    if ([boostPick.token isEqual:token]) EndBoostPick(nullptr, why.UTF8String, false);
  });
  // The script acknowledges that it started; a page that cannot be picked from says so instead of waiting forever.
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
    if ([boostPick.token isEqual:token] && !boostPick.acknowledged) EndBoostPick(nullptr, "This page has nothing to pick yet.", true);
  });
  return true;
}
void CancelBoostPick() { EndBoostPick(nullptr, nullptr, true); }
}
// A pick ends when its page leaves the editor's origin (a same-document address change keeps the document, so the
// page script keeps running) or closes.
static void BoostPickPageChanged(CefRefPtr<CefBrowser> browser) {
  if (!boostPick.token || browser->GetIdentifier() != boostPick.browser) return;
  if (![OriginOf(PageAddress(browser)) isEqual:boostPick.origin]) EndBoostPick(nullptr, nullptr, false);
}
static void BoostPickBrowserClosed(int identifier) {
  if (boostPick.token && boostPick.browser == identifier) EndBoostPick(nullptr, nullptr, false);
  if (editorBrowser == identifier) editorBrowser = 0;
}
static bool ShowBoostEditorFor(CefRefPtr<CefBrowser> browser) {
  const std::string url = browser->GetMainFrame()->GetURL().ToString();
  editorBrowser = browser->GetIdentifier();
  editorOrigin = OriginOf([NSString stringWithUTF8String:url.c_str()]);
  return FlareLayoutShowBoostEditor(layoutConnection, reinterpret_cast<const uint8_t*>(url.data()), url.size(), BoostsChanged,
                                  StartBoostPick, CancelBoostPick);
}
// Opens the Site Styles window on one Site Style (Library Edit): the owner lists it, and its origin names the editor's site. Picking an
// element needs a page of that origin, so the selected one is bound only when it matches.
static bool ShowBoostEditorForRecord(NSString* record, CefRefPtr<CefBrowser> selected) {
  if (!layoutConnection || ![record isKindOfClass:NSString.class]) return false;
  NSArray* styles = WindowlessLayout(@{@"operation":@"listBoosts"})[@"boosts"];
  if (![styles isKindOfClass:NSArray.class]) return false;
  NSString* origin = nil;
  for (NSDictionary* style in styles)
    if ([style isKindOfClass:NSDictionary.class] && [style[@"id"] isKindOfClass:NSString.class] && [style[@"id"] caseInsensitiveCompare:record] == NSOrderedSame
        && [style[@"origin"] isKindOfClass:NSString.class]) origin = style[@"origin"];
  if (!origin.length) return false;
  editorBrowser = selected && selected->IsValid() && [OriginOf(PageAddress(selected)) isEqual:origin] ? selected->GetIdentifier() : 0;
  editorOrigin = origin;
  const char* bytes = origin.UTF8String;
  return FlareLayoutShowBoostEditor(layoutConnection, reinterpret_cast<const uint8_t*>(bytes), strlen(bytes), BoostsChanged, StartBoostPick, CancelBoostPick);
}
// A request from the page. Pick answers carry the pick's token; everything else is a link summary request.
static void MediaReported(CefRefPtr<CefBrowser> browser, const std::string& request);
void FlareNativePageQuery(CefRefPtr<CefBrowser> browser, const std::string& request) {
  // The media script's report: a small object of booleans. The layout owner parses it and refuses anything else.
  if (request.size() <= 512 && request.find("\"flareMedia\"") != std::string::npos && request.find("\"token\"") == std::string::npos) {
    MediaReported(browser, request);
    return;
  }
  if (request.size() <= 8192 && request.find("\"token\"") != std::string::npos) {
    NSData* data = [NSData dataWithBytes:request.data() length:request.size()];
    NSDictionary* message = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    // Only the pick that is under way, on its own page, and only with its token. Anything else is ignored.
    if (![message isKindOfClass:NSDictionary.class] || !boostPick.token || browser->GetIdentifier() != boostPick.browser ||
        ![message[@"token"] isKindOfClass:NSString.class] || ![message[@"token"] isEqual:boostPick.token]) return;
    if ([message[@"started"] isEqual:@YES]) { boostPick.acknowledged = true; return; }
    if ([message[@"cancelled"] isEqual:@YES]) { EndBoostPick(nullptr, nullptr, false); return; }
    NSString* selector = [message[@"selector"] isKindOfClass:NSString.class] ? message[@"selector"] : nil;
    if (!selector.length || selector.length > 4096) { EndBoostPick(nullptr, "Flare couldn't describe that element with a selector. Type one instead.", false); return; }
    NSDictionary* verdict = WindowlessLayout(@{@"operation":@"boostSelector",@"name":selector});
    if ([verdict[@"ok"] boolValue] && [verdict[@"address"] isKindOfClass:NSString.class]) EndBoostPick([verdict[@"address"] UTF8String], nullptr, false);
    else {
      NSString* why = [verdict[@"error"] isKindOfClass:NSDictionary.class] ? verdict[@"error"][@"message"] : nil;
      EndBoostPick(nullptr, (why ?: @"That selector cannot be used.").UTF8String, false);
    }
    return;
  }
  FlareNativeLinkSummaryQuery(browser, request);
}
bool FlareNativeBoostsAvailable() { return layoutConnection != nullptr; }
void FlareNativeLoadFailed(CefRefPtr<CefBrowser> browser, const char* reason, const char* url) {
  NSWindow* window = browser && browser->IsValid() ? FlareNativeWindowForBrowser(browser) : nil;
  FlareNativeShell* shell = window ? shells[Key(window)] : nil;
  if (!shell) return;
  NSString* host = [NSURLComponents componentsWithString:NSStringOrEmpty(url ?: "")].host;
  NSString* why = NSStringOrEmpty(reason ?: "");
  [shell showFeedback:[NSString stringWithFormat:@"Couldn't open %@%@", host.length ? host : @"the page", why.length ? [@": " stringByAppendingString:why] : @""] failed:YES];
}
// Saves `url` as a new tab in the shell's current Space and selects it, which opens its page.
static void OpenURLInShell(FlareNativeShell* target, NSString* url) {
  if (!target || !url) return;
  NSDictionary* created = [target layout:@"createTab" fields:@{@"url":url,@"title":@""}];
  if ([created[@"ok"] boolValue] && created[@"id"]) [target selectRecord:created[@"id"]];
  ScheduleWorkspaceRefresh(); [target refresh];
}
// The frontmost normal window: the one that holds Flare's layout and is not private.
static FlareNativeShell* FrontNormalShell() {
  FlareNativeShell* target = nil;
  for (FlareNativeShell* shell in shells.allValues) {
    if (!shell.layoutWindow || shell.isPrivateWindow) continue;
    if (!target || shell.window.isMainWindow) target = shell;
  }
  return target;
}
// Quick Window: the layout resolves addresses, decides what the Archive keeps and when a window is due; the shell carries
// them out in the frontmost normal window.
static std::string LittleResolve(const std::string& typed) {
  NSString* text = [NSString stringWithUTF8String:typed.c_str()];
  NSString* address = text ? WindowlessLayout(RequestFor(FrontNormalShell(), @{@"operation":@"resolveAddress",@"name":text}))[@"address"] : nil;
  return [address isKindOfClass:NSString.class] ? address.UTF8String : "";
}
static void LittleOpenInFlare(const std::string& url) {
  FlareNativeShell* shell = FrontNormalShell();
  if (!shell) return;
  OpenURLInShell(shell, [NSString stringWithUTF8String:url.c_str()]);
  [shell.window makeKeyAndOrderFront:nil];
}
static void LittleArchive(const std::string& url, const std::string& title, double used) {
  FlareNativeShell* shell = FrontNormalShell();
  NSString* address = [NSString stringWithUTF8String:url.c_str()];
  if (!shell || !address) { fprintf(stderr, "Flare: quick window page was not archived: no normal window is open\n"); return; }
  NSDictionary* reply = [shell layout:@"archiveQuickWindow" fields:@{@"url":address,@"title":[NSString stringWithUTF8String:title.c_str()] ?: @"",@"used":@(used)}];
  if ([reply[@"ok"] boolValue]) fprintf(stderr, "Flare: quick window archived %s\n", url.c_str());
  else fprintf(stderr, "Flare: quick window page was not archived: %s\n", [reply[@"error"][@"message"] UTF8String] ?: "refused");
  ScheduleWorkspaceRefresh(); [shell refresh];
}
static bool LittleDue(double used, double now) {
  return [WindowlessLayout(@{@"operation":@"quickWindowDue",@"used":@(used),@"now":@(now)})[@"quickWindow"][@"due"] boolValue];
}
static const FlareQuickWindowHooks& LittleHooks() {
  static const FlareQuickWindowHooks hooks{LittleResolve, LittleOpenInFlare, LittleArchive, LittleDue};
  return hooks;
}
static CefRefPtr<CefRequestContext> LittleContext() {
  FlareNativeShell* shell = FrontNormalShell();
  if (!shell) return CefRequestContext::GetGlobalContext();
  CefRefPtr<CefBrowser> browser = [shell selectedBrowser];
  return browser && browser->IsValid() ? browser->GetHost()->GetRequestContext() : CefRequestContext::GetGlobalContext();
}
static void QuickWindowShortcutPressed() { FlareQuickWindowOpen(LittleContext(), "", LittleHooks(), true); }
bool FlareNativeQuickWindowLink(CefRefPtr<CefBrowser> browser, const std::string& url) {
  if (!browser || browser->IsPopup() || !layoutConnection) return false;
  NSWindow* window = FlareNativeWindowForBrowser(browser);
  FlareNativeShell* shell = window ? shells[Key(window)] : nil;
  // Private windows keep Chrome's own behaviour: a Quick Window page would share their off-the-record session.
  if (!shell.layoutWindow || shell.isPrivateWindow) return false;
  NSString* target = [NSString stringWithUTF8String:url.c_str()];
  if (!target) return false;
  NSDictionary* decision = WindowlessLayout(@{@"operation":@"quickWindowClick",@"name":@"option+command",@"url":target});
  if (![decision[@"quickWindow"][@"opens"] boolValue]) return false;
  std::string address = url;
  CefRefPtr<CefRequestContext> context = browser->GetHost()->GetRequestContext();
  // Open after CEF has handled this callback, as Peek does.
  dispatch_async(dispatch_get_main_queue(), ^{ FlareQuickWindowOpen(context, address, LittleHooks(), false); });
  return true;
}
void FlareNativeStartQuickWindow(bool simulated) {
  if (layoutConnection && !FlareLayoutQuickWindowHotKeyStart(layoutConnection, simulated, QuickWindowShortcutPressed))
    fprintf(stderr, "Flare: the Quick Window shortcut could not be started\n");
}
void FlareNativeNewQuickWindow() {
  if (layoutConnection && FrontNormalShell()) FlareQuickWindowOpen(LittleContext(), "", LittleHooks(), false);
}
std::string FlareNativeQuickWindowSetting(const char* name) {
  NSDictionary* info = WindowlessLayout(@{@"operation":@"quickWindow"})[@"quickWindow"];
  NSString* value = [info[@(name)] isKindOfClass:NSString.class] ? info[@(name)] : nil;
  return value ? value.UTF8String : "";
}
void FlareNativeSetQuickWindowSetting(const char* name, const char* value) {
  NSString* operation = !strcmp(name, "archive") ? @"setQuickWindowArchive" : !strcmp(name, "shortcut") ? @"setQuickWindowShortcut" : nil;
  if (!operation) return;
  NSDictionary* reply = WindowlessLayout(@{@"operation":operation,@"name":@(value)});
  if (![reply[@"ok"] boolValue]) fprintf(stderr, "Flare: quick window setting refused\n");
  else if (NSString* problem = reply[@"quickWindow"][@"problem"]) if ([problem isKindOfClass:NSString.class]) fprintf(stderr, "Flare: quick window shortcut problem: %s\n", problem.UTF8String);
}
size_t FlareNativeSweepQuickWindow(double seconds) {
  // A window in front is in use. Bring a normal window forward first, as another click would.
  for (NSWindow* window in NSApp.windows) if (window.isVisible && window.canBecomeKeyWindow && !FlareQuickWindowOwnsWindow(window)) { [window makeKeyAndOrderFront:nil]; break; }
  return FlareQuickWindowSweep(NSDate.date.timeIntervalSince1970 + seconds);
}
// Tab unloading and Auto-Archive. The layout owner decides (`ChromiumTabUnloading`); this reports the live pages, asks
// each candidate whether it holds edited fields (the WebKit sweep's question, with its two-second limit), closes the
// pages to unload and hands the tabs that may be archived back to the owner.
namespace {
bool idleSweepRunning = false;
NSTimer* idleTimer = nil;
NSArray* LivePages() {
  NSMutableArray* found = [NSMutableArray array];
  const double now = CFAbsoluteTimeGetCurrent();
  for (FlareNativeShell* shell in shells.allValues) [shell collectLivePages:found now:now];
  return found;
}
// `only` (runtime checks) narrows a sweep to the named records: every other page is reported as in use.
NSMutableDictionary* IdleRequest(NSString* operation, double advance, NSSet<NSString*>* only) {
  NSArray* live = LivePages();
  if (only) for (NSMutableDictionary* page in live) if (![only containsObject:page[@"record"]]) page[@"visible"] = @YES;
  NSMutableDictionary* request = [@{@"operation":operation,@"pages":live} mutableCopy];
  if (advance) request[@"now"] = @(NSDate.date.timeIntervalSince1970 + advance);
  return request;
}
NSMutableDictionary* IdlePlanRequest(double unloadAfter, double advance, NSSet<NSString*>* only) {
  NSMutableDictionary* request = IdleRequest(@"idlePlan", advance, only);
  if (unloadAfter >= 0) request[@"seconds"] = @(unloadAfter);
  return request;
}
}
static void StopMaintenance() { [idleTimer invalidate]; idleTimer = nil; }
void FlareNativeSweepIdlePages(double unloadAfter, double advance, NSSet<NSString*>* only) {
  if (!layoutConnection || idleSweepRunning) { fprintf(stderr, "Flare: idle sweep skipped\n"); return; }
  NSDictionary* request = IdlePlanRequest(unloadAfter, advance, only);
  NSDictionary* reply = WindowlessLayout(request);
  NSString* script = reply[@"script"];
  NSArray<NSNumber*>* unload = reply[@"idle"][@"unload"];
  NSArray<NSString*>* archive = reply[@"idle"][@"archive"];
  if (![reply[@"ok"] boolValue] || ![script isKindOfClass:NSString.class] || ![unload isKindOfClass:NSArray.class] || ![archive isKindOfClass:NSArray.class]) {
    fprintf(stderr, "Flare: idle sweep skipped\n"); return;
  }
  // A tab is archived only if every live page of it answers; one with no live page has nothing to ask.
  NSMutableSet<NSString*>* quiet = [NSMutableSet setWithArray:archive];
  if (only) [quiet intersectSet:only];
  NSMutableArray<NSNumber*>* asked = [unload mutableCopy];
  for (NSDictionary* page in request[@"pages"]) if ([quiet containsObject:page[@"record"]] && ![asked containsObject:page[@"browser"]]) [asked addObject:page[@"browser"]];
  __block NSUInteger remaining = asked.count;
  NSMutableSet<NSNumber*>* safeToUnload = [NSMutableSet set];
  void (^finish)() = ^{
    int unloaded = 0;
    if (safeToUnload.count && layoutConnection) {
      // Focus, splits, media and navigation can change while renderers answer.
      // Close only pages that passed the edit check and still qualify.
      NSArray<NSNumber*>* eligible = WindowlessLayout(IdlePlanRequest(unloadAfter, advance, only))[@"idle"][@"unload"];
      for (NSNumber* browser in eligible) {
        if (![safeToUnload containsObject:browser]) continue;
        NSWindow* window = [owners objectForKey:browser];
        FlareNativeShell* shell = window ? shells[Key(window)] : nil;
        if (!shell) continue;
        [shell unloadIdentifier:browser.intValue];
        unloaded++;
      }
    }
    NSUInteger archived = 0;
    if (quiet.count && layoutConnection) {
      NSMutableDictionary* commit = IdleRequest(@"archiveInactive", advance, only);
      commit[@"ids"] = quiet.allObjects;
      NSArray* done = WindowlessLayout(commit)[@"idle"][@"archive"];
      archived = [done isKindOfClass:NSArray.class] ? done.count : 0;
    }
    idleSweepRunning = false;
    // The pages of archived tabs close through the usual reconciliation of records that left the layout.
    if (unloaded || archived) ScheduleWorkspaceRefresh();
    fprintf(stderr, "Flare: idle sweep unloaded %d archived %lu\n", unloaded, (unsigned long)archived);
  };
  if (!remaining) { finish(); return; }
  idleSweepRunning = true;
  for (NSNumber* number in asked) {
    const int identifier = number.intValue;
    auto found = pages.find(identifier);
    __block BOOL answered = NO;
    void (^answer)(BOOL) = ^(BOOL edited) {
      if (answered) return;
      answered = YES;
      NSString* record = pageRecords[@(identifier)];
      auto live = pages.find(identifier);
      FlareNativeShell* owner = nil;
      for (FlareNativeShell* shell in shells.allValues) if ([shell.identifiers containsObject:@(identifier)]) owner = shell;
      auto shown = [owner selectedBrowser];
      const bool free = !edited && layoutConnection && owner && live != pages.end() && live->second->IsValid() && !live->second->IsLoading() &&
        !(shown && shown->GetIdentifier() == identifier);
      if (!free) { if (record) [quiet removeObject:record]; }
      else if ([unload containsObject:number]) { [safeToUnload addObject:number]; }
      if (--remaining == 0) finish();
    };
    if (found == pages.end() || !found->second->IsValid() || !found->second->GetMainFrame()) { answer(YES); continue; }
    auto params = CefDictionaryValue::Create();
    params->SetString("expression", script.UTF8String);
    params->SetBool("returnByValue", true);
    params->SetBool("silent", true);
    FlareDevToolsCall(found->second, "Runtime.evaluate", params, ^(bool success, NSData* result) {
      NSDictionary* body = success && result.length ? [NSJSONSerialization JSONObjectWithData:result options:0 error:nil] : nil;
      id value = [body isKindOfClass:NSDictionary.class] ? body[@"result"][@"value"] : nil;
      answer(![value isKindOfClass:NSNumber.class] || [value boolValue]);
    });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ answer(YES); });
  }
}
void FlareNativeStartMaintenance(bool testControls) {
  // Runtime checks run the sweep themselves, so nothing closes under them.
  if (testControls || idleTimer || !layoutConnection) return;
  idleTimer = [NSTimer scheduledTimerWithTimeInterval:60 repeats:YES block:^(NSTimer*) { FlareNativeSweepIdlePages(-1, 0, nil); }];
  idleTimer.tolerance = 10;
}
static void OpenPeekAsTab(NSWindow* window, const std::string& url) {
  FlareNativeShell* shell = shells[Key(window)];
  if (shell.layoutWindow && !shell.isPrivateWindow) OpenURLInShell(shell, [NSString stringWithUTF8String:url.c_str()]);
}
namespace {
std::map<std::string, CefRefPtr<CefRequestContext>> profileContexts;
// In-memory contexts of Flare's private windows; released once no private window is left (each one's cookies, cache and
// network state end with the private session), and at shutdown with the profile contexts.
std::vector<CefRefPtr<CefRequestContext>> privateContexts;
void ReleaseProfileContexts() { profileContexts.clear(); privateContexts.clear(); }
// Each Flare profile is its own Chrome profile: a request context whose cache lies in <data root>/FlareProfile-<id>.
CefRefPtr<CefRequestContext> ContextForProfile(NSString* profile) {
  auto global = CefRequestContext::GetGlobalContext();
  if (!profile) return global;
  std::string key = profile.UTF8String;
  if (auto found = profileContexts.find(key); found != profileContexts.end()) return found->second;
  NSString* root = [NSString stringWithUTF8String:global->GetCachePath().ToString().c_str()].stringByDeletingLastPathComponent;
  if (!root.length) return nullptr;
  CefRequestContextSettings settings;
  CefString(&settings.cache_path) = ProfileFolder(root, profile).UTF8String;
  auto context = CefRequestContext::CreateContext(settings, nullptr);
  if (context) profileContexts[key] = context;
  return context;
}
void HandOffSpace(NSString* space, CefRefPtr<CefBrowser> source) {
  id assigned = WindowlessLayout(@{@"operation":@"profiles"})[@"profiles"][@"assignments"][space];
  NSString* profile = [assigned isKindOfClass:NSString.class] ? assigned : nil;
  for (FlareNativeShell* shell in shells.allValues) {
    if (!shell.layoutWindow || shell.isPrivateWindow) continue;
    if (!(profile ? [[shell profileID] isEqual:profile] : [shell profileID] == nil)) continue;
    [shell selectSpace:space];
    [NSApp activateIgnoringOtherApps:YES];
    [shell.window makeKeyAndOrderFront:nil];
    fprintf(stderr, "Flare: Space shown in its profile's window\n");
    return;
  }
  if (!pendingHandoffs) pendingHandoffs = [NSMutableDictionary dictionary];
  pendingHandoffs[profile ?: @""] = space;
  if (!OpenProfileWindow(profile, source)) [pendingHandoffs removeObjectForKey:profile ?: @""];
}
bool MoveBlankTabToSavedWindow(FlareNativeShell* source, int identifier) {
  // The blank window keeps nothing, so its tab joins the saved window by address: a new tab of that window's Space loads it,
  // then the blank tab closes (the page reloads; its live state does not travel).
  auto refuse = [](const char* why) { fprintf(stderr, "Flare: blank tab move refused: %s\n", why); NSBeep(); return false; };
  if (!source || !source.blank) return refuse("not a blank window");
  CefRefPtr<CefBrowser> page = [source browserWithIdentifier:identifier];
  NSString* url = page && page->IsValid() ? PageAddress(page) : nil;
  if (!url.length || !IsWebAddress(url)) return refuse("the tab has no web address");
  FlareNativeShell* target = nil;
  for (FlareNativeShell* candidate in shells.allValues) {
    if (!candidate.layoutWindow || [candidate savesNothing] || [candidate profileID] || candidate == source) continue;
    if (!target || candidate.window.isMainWindow || candidate.window.isKeyWindow) target = candidate;
  }
  if (!target) return refuse("no saved window is open");
  [target openAddressInNewTab:url];
  [NSApp activateIgnoringOtherApps:YES];
  [target.window makeKeyAndOrderFront:nil];
  [source closeIdentifier:identifier];
  fprintf(stderr, "Flare: blank tab moved to the saved window\n");
  return true;
}
// 0 removed, 1 no folder, 2 deferred (a live context holds it), 3 failed. Only a FlareProfile-<UUID> folder under the data root is removed.
static int RemoveProfileFolder(NSString* value, NSString** reason) {
  NSString* root = [NSString stringWithUTF8String:CefRequestContext::GetGlobalContext()->GetCachePath().ToString().c_str()].stringByDeletingLastPathComponent;
  if (!root.length || ![value isKindOfClass:NSString.class] || ![[NSUUID alloc] initWithUUIDString:value]) { *reason = @"the data folder is unknown"; return 3; }
  if (profileContexts.count([value UTF8String])) return 2;
  NSString* folder = ProfileFolder(root, value);
  if (![NSFileManager.defaultManager fileExistsAtPath:folder]) return 1;
  NSError* error = nil;
  if (![NSFileManager.defaultManager removeItemAtPath:folder error:&error]) { *reason = error.localizedDescription; return 3; }
  return 0;
}
NSString* RemoveDeletedProfileData(NSString* profile, NSString* name) {
  NSString* reason = @"";
  int outcome = RemoveProfileFolder(profile, &reason);
  if (outcome == 0 || outcome == 1) WindowlessLayout(@{@"operation":@"finishProfileCleanup",@"id":profile});
  fprintf(stderr, "Flare: profile data of %s: %s\n", profile.UTF8String, outcome == 0 ? "removed" : outcome == 1 ? "no folder" : outcome == 2 ? "deferred to next start" : reason.UTF8String);
  char* text = FlareProfileRemovalReport(name.UTF8String, outcome, reason.UTF8String);
  NSString* sentence = text ? [NSString stringWithUTF8String:text] : @"Profile deleted.";
  if (text) FlareLayoutFreeString(text);
  return sentence;
}
void CleanUpDeletedProfiles() {
  NSArray* pending = WindowlessLayout(@{@"operation":@"profileCleanup"})[@"cleanup"];
  if (![pending isKindOfClass:NSArray.class] || !pending.count) return;
  for (id value in pending) {
    NSString* reason = @"";
    const int outcome = RemoveProfileFolder(value, &reason);
    if (outcome == 3) { fprintf(stderr, "Flare: profile data cleanup failed: %s\n", reason.UTF8String); continue; }
    if (outcome == 2) continue;
    WindowlessLayout(@{@"operation":@"finishProfileCleanup",@"id":value});
    fprintf(stderr, "Flare: removed data of deleted profile %s\n", [value UTF8String]);
  }
}
// New Private Window in Flare's own single window: Chrome's own command made a Chrome frame (tab strip and toolbar) beside Flare's
// sidebar, because only windows Flare asks the Views host for are Flare's. A context with no cache path is an in-memory profile.
bool OpenPrivateWindowImpl(CefRefPtr<CefBrowser> source) {
  if (!FlareViewsHostRequested() || !layoutConnection || !source || !source->IsValid()) return false;
  CefRequestContextSettings settings;
  auto context = CefRequestContext::CreateContext(settings, nullptr);
  if (!context) return false;
  privateContexts.push_back(context);
  class Initialized : public CefCompletionCallback {
   public:
    Initialized(CefRefPtr<CefClient> client, CefRefPtr<CefRequestContext> context) : client_(client), context_(context) {}
    void OnComplete() override {
      // The off-the-record profile refuses chrome://new-tab-page/ (ERR_INVALID_URL): Flare's Incognito page is its start surface.
      char* start = FlareLayoutNewTabAddress(true);
      const std::string address = start ? start : "about:blank";
      if (start) FlareLayoutFreeString(start);
      if (!FlareViewsHostCreateWindow(client_, address, context_)) fprintf(stderr, "Flare: private window could not be opened\n");
    }
   private:
    CefRefPtr<CefClient> client_;
    CefRefPtr<CefRequestContext> context_;
    IMPLEMENT_REFCOUNTING(Initialized);
  };
  context->GetCookieManager(new Initialized(source->GetHost()->GetClient(), context));
  return true;
}
bool OpenProfileWindow(NSString* profile, CefRefPtr<CefBrowser> source, uint64_t blankToken) {
  auto context = ContextForProfile(profile);
  CefWindowInfo window;
  window.runtime_style = CEF_RUNTIME_STYLE_CHROME;
  CefBrowserSettings settings;
  if (!context || !source) {
    fprintf(stderr, "Flare: profile window could not be opened\n");
    return false;
  }
  auto client = source->GetHost()->GetClient();
  if (FlareViewsHostRequested()) {
    // A Views window builds its page from the request context at once, and a context made by CreateContext has no Chrome
    // profile until CEF has created it ("Uninitialized context"). CreateBrowser waits for that itself; here the window is
    // made once the context reports it is initialized (its cookie manager's completion callback).
    class Initialized : public CefCompletionCallback {
     public:
      Initialized(CefRefPtr<CefClient> client, CefRefPtr<CefRequestContext> context, NSString* profile, uint64_t blankToken)
          : client_(client), context_(context), profile_(profile), blankToken_(blankToken) {}
      void OnComplete() override {
        if (!FlareViewsHostCreateWindow(client_, "chrome://new-tab-page/", context_, blankToken_)) {
          fprintf(stderr, "Flare: profile window could not be opened\n");
          [pendingHandoffs removeObjectForKey:profile_ ?: @""];
          if (blankToken_) FlareLayoutBlankCancel(blankToken_);
        }
      }
     private:
      CefRefPtr<CefClient> client_;
      CefRefPtr<CefRequestContext> context_;
      NSString* profile_;
      uint64_t blankToken_;
      IMPLEMENT_REFCOUNTING(Initialized);
    };
    context->GetCookieManager(new Initialized(client, context, profile, blankToken));
  } else if (!CefBrowserHost::CreateBrowser(window, client, "chrome://new-tab-page/", settings, nullptr, context)) {
    fprintf(stderr, "Flare: profile window could not be opened\n");
    return false;
  }
  fprintf(stderr, "Flare: opening a window for profile %s\n", profile ? profile.UTF8String : "Default");
  return true;
}
}
bool FlareNativeNewBlankWindow(CefRefPtr<CefBrowser> source) {
  if (!layoutConnection || !source || !source->IsValid()) return false;
  const uint64_t token = FlareLayoutBlankRequest();
  if (!token) return false;
  if (OpenProfileWindow(nil, source, token)) return true;
  FlareLayoutBlankCancel(token);
  return false;
}
bool FlareNativeNewWindow(CefRefPtr<CefBrowser> source) {
  if (!FlareViewsHostRequested() || !source || !source->IsValid()) return false;
  // A private page has no cache path, and ProfileFromCachePath gives nil (Default) for it as for the Default profile.
  const std::string cache = source->GetHost()->GetRequestContext()->GetCachePath().ToString();
  return OpenProfileWindow(ProfileFromCachePath(cache), source);
}
bool FlareNativeIsBlankWindow(CefRefPtr<CefBrowser> browser) {
  NSWindow* window = FlareNativeWindowForBrowser(browser);
  return window && shells[Key(window)].blank;
}
bool FlareNativeMoveBlankTab(CefRefPtr<CefBrowser> browser) {
  NSWindow* window = FlareNativeWindowForBrowser(browser);
  FlareNativeShell* shell = window ? shells[Key(window)] : nil;
  return shell && browser && MoveBlankTabToSavedWindow(shell, browser->GetIdentifier());
}
bool FlareNativePowerup(const char* name) {
  return [WindowlessLayout(@{@"operation":@"powerups"})[@"powerups"][[NSString stringWithUTF8String:name]] boolValue];
}
void FlareNativeSetPowerup(const char* name, bool enabled) {
  WindowlessLayout(@{@"operation":@"setPowerup",@"name":[NSString stringWithUTF8String:name],@"select":@(enabled)});
  // The two page-script switches take effect on open pages straight away.
  if (!strcmp(name, "boostsEnabled")) BoostsChanged();
  else if (!strcmp(name, "shareTheme")) ApplyThemeVariablesToAll(true);
}
namespace {
// The browser window Ask on Page was opened from; each question reads that window's selected page.
__weak NSWindow* assistantWindow;
class AssistantTextVisitor : public CefStringVisitor {
 public:
  AssistantTextVisitor(uint64_t token, std::string title, std::string url) : token_(token), title_(std::move(title)), url_(std::move(url)) {}
  void Visit(const CefString& text) override {
    FlareLayoutAssistantDeliver(token_, title_.c_str(), url_.c_str(), text.ToString().c_str());
  }
 private:
  uint64_t token_;
  std::string title_, url_;
  IMPLEMENT_REFCOUNTING(AssistantTextVisitor);
};
void CaptureForAssistant(uint64_t token) {
  FlareNativeShell* shell = assistantWindow ? shells[Key(assistantWindow)] : nil;
  auto browser = shell ? [shell selectedBrowser] : nullptr;
  if (!browser || !browser->IsValid()) { FlareLayoutAssistantDeliver(token, "", "", ""); return; }
  NSString* title = pageTitles[@(browser->GetIdentifier())] ?: @"";
  NSString* url = PageAddress(browser) ?: @"";
  browser->GetMainFrame()->GetText(new AssistantTextVisitor(token, title.UTF8String ?: "", url.UTF8String ?: ""));
}
}
void FlareNativeShowAssistant(CefRefPtr<CefBrowser> browser) {
  if (!layoutConnection || !browser) return;
  NSWindow* window = FlareNativeWindowForBrowser(browser);
  if (!window || !shells[Key(window)]) return;
  assistantWindow = window;
  if (!FlareLayoutShowAssistant(layoutConnection, CaptureForAssistant)) fprintf(stderr, "Flare: Ask on Page is off\n");
}
void FlareNativeSummarizeLink(CefRefPtr<CefBrowser> browser, const std::string& url) {
  if (!layoutConnection || url.empty()) return;
  NSWindow* window = browser ? FlareNativeWindowForBrowser(browser) : nil;
  FlareLayoutSummarizeLink(layoutConnection, url.c_str(), (__bridge void*)window, false);
}
void FlareNativeLinkSummaryQuery(CefRefPtr<CefBrowser> browser, const std::string& request) {
  if (!layoutConnection || !browser || request.size() > 8192) return;
  NSData* data = [NSData dataWithBytes:request.data() length:request.size()];
  NSDictionary* message = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
  if (![message isKindOfClass:NSDictionary.class] || ![message[@"url"] isKindOfClass:NSString.class] || ![message[@"mode"] isKindOfClass:NSString.class]) return;
  NSWindow* window = FlareNativeWindowForBrowser(browser);
  FlareNativeShell* shell = window ? shells[Key(window)] : nil;
  // Automatic previews never run in private windows, as in the WebKit app.
  if (!shell || ([message[@"mode"] isEqual:@"auto"] && shell.isPrivateWindow)) return;
  NSString* trigger = WindowlessLayout(@{@"operation":@"linkSummaryDecision",@"url":message[@"url"],@"name":message[@"mode"],
                                         @"source":PageAddress(browser) ?: @""})[@"trigger"];
  if (![trigger isKindOfClass:NSString.class]) return;
  FlareLayoutSummarizeLink(layoutConnection, [message[@"url"] UTF8String], (__bridge void*)window, [trigger isEqual:@"auto"]);
}
bool FlareNativePeekLink(CefRefPtr<CefBrowser> browser, const std::string& url, bool shift) {
  if (!browser || browser->IsPopup() || !layoutConnection) return false;
  NSWindow* window = FlareNativeWindowForBrowser(browser);
  FlareNativeShell* shell = window ? shells[Key(window)] : nil;
  // Private windows keep Chrome's own behaviour: Peek would share their off-the-record session.
  if (!shell.layoutWindow || shell.isPrivateWindow) return false;
  NSString* target = [NSString stringWithUTF8String:url.c_str()];
  if (!target) return false;
  NSMutableDictionary* fields = [@{@"operation":@"peekDecision",@"name":shift ? @"shift" : @"link",@"url":target,
                                   @"source":PageAddress(browser) ?: @""} mutableCopy];
  if (NSString* record = pageRecords[@(browser->GetIdentifier())]) fields[@"id"] = record;
  if (![WindowlessLayout(fields)[@"peek"] boolValue]) return false;
  // Open after CEF has cancelled this navigation, not inside its callback. Copy the address: `url` refers to the
  // caller's temporary, which is gone by the time the block runs.
  std::string address = url;
  dispatch_async(dispatch_get_main_queue(), ^{
    if (browser->IsValid() && FlareNativeWindowForBrowser(browser) == window) FlarePeekOpen(browser, window, address, OpenPeekAsTab);
  });
  return true;
}
// Targeted data refresh: clear the current page's stored data for exactly its own origin, then reload from the server.
// The layout owner names the origin and the DevTools storage types (`siteDataScope`); `Storage.clearDataForOrigin` is
// scoped to that one origin, so other sites keep their cookies and cache. The reload waits for the clear to finish and
// never happens after a failure.
namespace {
std::set<int> siteDataClears;  // browsers with a clear in flight
}
// kind is "cookies" or "cache". "cache" clears the origin's Cache Storage (scoped to that origin) and then the origin's HTTP cache
// entries with the engine's per-origin clear (cef-patches 0014, `flare_http_cache_clear_origin`), so other sites keep their cache.
// An engine without that export falls back to `Network.clearBrowserCache`, which empties the cache of every site of the page's
// profile; the toast then says so. The reload then goes to the server.
bool FlareNativeClearSiteData(CefRefPtr<CefBrowser> browser, const char* kind) {
  if (!layoutConnection || !browser || !browser->IsValid() || browser->IsPopup() || !browser->GetMainFrame() || siteDataClears.count(browser->GetIdentifier())) return false;
  NSString* address = PageAddress(browser);
  NSDictionary* scope = WindowlessLayout(@{@"operation":@"siteDataScope",@"url":address,@"name":[NSString stringWithUTF8String:kind]});
  NSString* origin = scope[@"address"], *types = scope[@"source"];
  if (![scope[@"ok"] boolValue] || ![origin isKindOfClass:NSString.class] || ![types isKindOfClass:NSString.class]) return false;
  NSString* host = [NSURLComponents componentsWithString:origin].host ?: origin;
  const bool cache = ![@"cookies" isEqual:[NSString stringWithUTF8String:kind]];
  const bool perOrigin = !cache || FlareEngineHasHttpCacheClear();
  NSString* summary = !cache ? [NSString stringWithFormat:@"Cleared cookies for %@", host]
                      : perOrigin ? [NSString stringWithFormat:@"Cleared cache for %@", host]
                                  : [NSString stringWithFormat:@"Cleared the cache for all sites (this engine cannot clear only %@)", host];
  const int identifier = browser->GetIdentifier();
  CefRefPtr<CefDictionaryValue> params = CefDictionaryValue::Create();
  params->SetString("origin", origin.UTF8String);
  params->SetString("storageTypes", types.UTF8String);
  siteDataClears.insert(identifier);
  auto finish = ^(bool success) {
    siteDataClears.erase(identifier);
    if (success && browser->IsValid()) browser->ReloadIgnoreCache();
    NSWindow* window = FlareNativeWindowForBrowser(browser);
    FlareNativeShell* shell = window ? shells[Key(window)] : nil;
    [shell showFeedback:success ? summary : (cache ? @"The cache could not be cleared." : @"The site's data could not be cleared.") failed:!success];
    fprintf(stderr, "Flare: site data %s\n", success ? "cleared" : "was not cleared");
  };
  FlareDevToolsCall(browser, "Storage.clearDataForOrigin", params, ^(bool success, NSData*) {
    if (!success || !cache || !browser->IsValid()) { finish(success); return; }
    if (FlareEngineHasHttpCacheClear()) {
      // Per origin only: the origin's own entries in every top-frame partition (whole_site 0).
      const bool sent = FlareEngineClearHttpCacheOrigin(identifier, origin, false, ^(bool emptied) {
        fprintf(stderr, "Flare: HTTP cache for %s %s\n", origin.UTF8String, emptied ? "cleared (per origin)" : "was not cleared");
        finish(emptied);
      });
      if (!sent) { fprintf(stderr, "Flare: per-origin HTTP cache clear was refused\n"); finish(false); }
      return;
    }
    FlareDevToolsCall(browser, "Network.clearBrowserCache", CefDictionaryValue::Create(), ^(bool emptied, NSData*) {
      fprintf(stderr, "Flare: HTTP cache %s (whole profile; no per-origin export)\n", emptied ? "emptied" : "was not emptied");
      finish(emptied);
    });
  });
  return true;
}
// Device emulation (DevTools). Messages and failures show in the page's own window.
namespace {
FlareDevToolsFeedback FeedbackFor(CefRefPtr<CefBrowser> browser) {
  return ^(NSString* message, bool failed) {
    NSWindow* window = browser->IsValid() ? FlareNativeWindowForBrowser(browser) : nil;
    FlareNativeShell* shell = window ? shells[Key(window)] : nil;
    [shell showFeedback:message failed:failed];
  };
}
bool CanDevTools(CefRefPtr<CefBrowser> browser) {
  return layoutConnection && browser && browser->IsValid() && !browser->IsPopup() && browser->GetMainFrame();
}
}
bool FlareNativeEmulateDevice(CefRefPtr<CefBrowser> browser, const char* name) {
  if (!CanDevTools(browser) || !name) return false;
  return FlareDevToolsEmulate(browser, @(name), FeedbackFor(browser));
}
std::string FlareNativeEmulationName(CefRefPtr<CefBrowser> browser) {
  return browser && browser->IsValid() ? FlareDevToolsEmulation(browser->GetIdentifier()) : std::string();
}
void FlareNativeShowBoosts() {
  if (ShowLibraryFor(nullptr, "boosts")) return;
  ShowBoostsWindow();
}
static void ShowBoostsWindow() {
  static int attempts = 0;
  if (layoutConnection && FlareLayoutShowBoosts(layoutConnection, BoostsChanged)) { attempts = 0; return; }
  // Right after launch the layout connection is not configured yet, so the first choice used to do nothing. Try again for a few seconds.
  if (attempts >= 20) { attempts = 0; return; }
  attempts++;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 250 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{ ShowBoostsWindow(); });
}
void FlareNativeShowImport(CefRefPtr<CefBrowser> browser) {
  if (!FlareNativeCanTransfer(browser)) return;
  FlareNativeShell* shell = shells[Key(FlareNativeWindowForBrowser(browser))];
  NSData* id = [shell.layoutWindow dataUsingEncoding:NSUTF8StringEncoding];
  if (FlareLayoutShowImport(layoutConnection,(__bridge void*)shell.window,static_cast<const uint8_t*>(id.bytes),id.length))
    fprintf(stderr,"Flare: import window opened\n");
}
void FlareNativeShowExport(CefRefPtr<CefBrowser> browser) {
  if (!FlareNativeCanTransfer(browser)) return;
  FlareNativeShell* shell = shells[Key(FlareNativeWindowForBrowser(browser))];
  NSData* id = [shell.layoutWindow dataUsingEncoding:NSUTF8StringEncoding];
  FlareLayoutShowExport(layoutConnection,(__bridge void*)shell.window,static_cast<const uint8_t*>(id.bytes),id.length);
}

void FlareNativeShowExportData(CefRefPtr<CefBrowser> browser) {
  if (!FlareNativeCanTransfer(browser)) return;
  FlareNativeShell* shell = shells[Key(FlareNativeWindowForBrowser(browser))];
  NSData* id = [shell.layoutWindow dataUsingEncoding:NSUTF8StringEncoding];
  FlareLayoutShowExportData(layoutConnection,(__bridge void*)shell.window,static_cast<const uint8_t*>(id.bytes),id.length);
}

bool FlareNativeOpenPrivateWindow(CefRefPtr<CefBrowser> browser) { return OpenPrivateWindowImpl(browser); }

// Panels: the Library, Settings and default browser.
// The Library on `section` for the window of `browser` (else the front normal window). False in a private window or before the
// layout is ready, so the caller opens the standalone panel instead.
static bool ShowLibraryFor(CefRefPtr<CefBrowser> browser, const char* section) {
  FlareNativeShell* shell = browser ? shells[Key(FlareNativeWindowForBrowser(browser))] : nil;
  if (shell.isPrivateWindow) return false;
  if (!shell.layoutWindow) shell = FrontNormalShell();
  if (!layoutConnection || !shell.layoutWindow || !shell.window || shell.closingWindow) return false;
  [shell showLibrarySection:[NSString stringWithUTF8String:section]];
  fprintf(stderr, "Flare: library opened on %s\n", section);
  return true;
}
void FlareNativeShowLibrary(CefRefPtr<CefBrowser> browser, const char* section) {
  FlareNativeShell* shell = browser ? shells[Key(FlareNativeWindowForBrowser(browser))] : nil;
  if (!shell.layoutWindow || shell.isPrivateWindow) shell = FrontNormalShell();
  [shell showLibrarySection:section ? [NSString stringWithUTF8String:section] : nil];
}
namespace {
// What the Settings window asks the shell to open; the names are ChromiumSettingsRules.openNames.
void SettingsOpen(const char* name) {
  if (!name) return;
  NSString* panel = [NSString stringWithUTF8String:name];
  FlareNativeShell* front = FrontNormalShell();
  CefRefPtr<CefBrowser> browser = front ? [front selectedBrowser] : nullptr;
  if ([panel isEqual:@"profiles"]) FlareNativeShowProfileSettings();
  else if ([panel isEqual:@"shortcuts"]) FlareNativeShowShortcuts();
  else if ([panel isEqual:@"siteSearch"]) FlareNativeShowSiteSearch();
  else if ([panel isEqual:@"import"]) { if (browser) FlareNativeShowImport(browser); }
  else if ([panel isEqual:@"downloads"]) FlareNativeShowDownloads(browser);
  else if ([panel isEqual:@"defaultBrowser"]) FlareNativeSetDefaultBrowser();
  // A Chrome page (ChromiumEnginePage): the layout names its chrome:// address; it opens in a new Flare tab of the front window.
  else if ([panel hasPrefix:@"chrome://"]) [front openAddressInNewTab:panel];
}
}
void FlareNativeShowSettings(const char* pane) {
  if (layoutConnection) FlareLayoutShowSettings(layoutConnection, pane, SettingsOpen);
}
// Flare is the default browser when macOS opens both http and https addresses with this app bundle.
bool FlareNativeIsDefaultBrowser() {
  NSURL* mine = NSBundle.mainBundle.bundleURL.URLByStandardizingPath;
  for (NSString* scheme in @[@"http", @"https"]) {
    NSURL* handler = [NSWorkspace.sharedWorkspace URLForApplicationToOpenURL:[NSURL URLWithString:[scheme stringByAppendingString:@"://example.com"]]];
    if (!handler || ![handler.URLByStandardizingPath isEqual:mine]) return false;
  }
  return true;
}
// Asks macOS to make Flare the handler for http and https; macOS shows its own confirmation and may decline.
void FlareNativeSetDefaultBrowser() {
  NSURL* mine = NSBundle.mainBundle.bundleURL;
  for (NSString* scheme in @[@"http", @"https"]) {
    [NSWorkspace.sharedWorkspace setDefaultApplicationAtURL:mine toOpenURLsWithScheme:scheme completionHandler:^(NSError* error) {
      if (error) fprintf(stderr, "Flare: default browser for %s not set: %s\n", scheme.UTF8String, error.localizedDescription.UTF8String);
    }];
  }
}
// Once no private window is left, the private sessions' in-memory contexts go (see `privateContexts`).
static void ReleasePrivateContextsIfNone() {
  if (privateContexts.empty()) return;
  for (FlareNativeShell* shell in shells.allValues) if (shell.isPrivateWindow) return;
  privateContexts.clear();
}
