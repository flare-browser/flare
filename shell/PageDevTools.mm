#import "PageDevTools.h"
#include <cmath>
#include <map>
#include <vector>
#include <string>
#include "include/cef_parser.h"
#include "include/cef_task.h"
#import "LayoutBridge.h"
#import "EngineExports.h"

namespace {

class DevToolsCall;
// Every call that has been started and not finished, by the browser it was sent to. CEF's registration is the only
// other owner of a pending call, so without this table a call to a page that never answers keeps its browser alive past
// the browser's close and past CefShutdown. Closing a browser or shutting down aborts every entry for it.
std::map<int, std::vector<CefRefPtr<DevToolsCall>>> pendingCalls;

// One DevTools call. Its registration and this observer reference each other through CEF, so both are dropped
// explicitly outside the observer callback; otherwise the browser would outlive Chromium's shutdown.
class DevToolsCall : public CefDevToolsMessageObserver {
 public:
  DevToolsCall(CefRefPtr<CefBrowser> browser, FlareDevToolsDone done) : browser_(browser), done_(done) {}
  void Start(const char* method, CefRefPtr<CefDictionaryValue> params) {
    browserId_ = browser_->GetIdentifier();
    pendingCalls[browserId_].push_back(CefRefPtr<DevToolsCall>(this));
    registration_ = browser_->GetHost()->AddDevToolsMessageObserver(this);
    id_ = browser_->GetHost()->ExecuteDevToolsMethod(0, method, params);
    if (!id_) Finish(false, nil);
  }
  void OnDevToolsMethodResult(CefRefPtr<CefBrowser>, int message_id, bool success, const void* result, size_t size) override {
    if (message_id != id_) return;
    Finish(success, result && size ? [NSData dataWithBytes:result length:size] : [NSData data]);
  }
  // The browser is closing or the app is quitting: drops the registration and the browser reference now. The caller's
  // `done` runs once with a failure unless `notify` is false (Quit: nothing may run after this).
  void Abort(bool notify) {
    if (finished_) return;
    finished_ = true;
    CefRefPtr<DevToolsCall> self(this);
    registration_ = nullptr;
    browser_ = nullptr;
    FlareDevToolsDone done = done_;
    done_ = nil;
    if (notify && done) dispatch_async(dispatch_get_main_queue(), ^{ done(false, nil); });
  }
 private:
  void Forget() {
    auto found = pendingCalls.find(browserId_);
    if (found == pendingCalls.end()) return;
    auto& calls = found->second;
    for (size_t index = 0; index < calls.size(); index++)
      if (calls[index].get() == this) { calls.erase(calls.begin() + index); break; }
    if (calls.empty()) pendingCalls.erase(found);
  }
  void Finish(bool success, NSData* data) {
    if (finished_) return;
    finished_ = true;
    CefRefPtr<DevToolsCall> self(this);
    Forget();
    dispatch_async(dispatch_get_main_queue(), ^{
      self->registration_ = nullptr;
      self->browser_ = nullptr;
      FlareDevToolsDone done = self->done_;
      self->done_ = nil;
      if (done) done(success, data);
    });
  }
  CefRefPtr<CefBrowser> browser_;
  FlareDevToolsDone done_;
  CefRefPtr<CefRegistration> registration_;
  int id_ = 0;
  int browserId_ = 0;
  bool finished_ = false;
  IMPLEMENT_REFCOUNTING(DevToolsCall);
};

// Aborts and forgets the pending calls of one browser (identifier 0: every browser). Entries are moved out first because
// aborting releases the last reference that may be the table's own.
void AbortPendingCalls(int browser, bool notify) {
  std::vector<CefRefPtr<DevToolsCall>> taken;
  if (browser == 0) {
    for (auto& entry : pendingCalls) for (auto& call : entry.second) taken.push_back(call);
    pendingCalls.clear();
  } else {
    auto found = pendingCalls.find(browser);
    if (found == pendingCalls.end()) return;
    taken = found->second;
    pendingCalls.erase(found);
  }
  for (auto& call : taken) call->Abort(notify);
}

}  // namespace

void FlareDevToolsCall(CefRefPtr<CefBrowser> browser, const char* method, CefRefPtr<CefDictionaryValue> params, FlareDevToolsDone done) {
  CefRefPtr<DevToolsCall> call = new DevToolsCall(browser, done);
  call->Start(method, params);
}

namespace {

CefRefPtr<CefDictionaryValue> ParamsFromJSON(NSString* json) {
  auto value = CefParseJSON(json.UTF8String, JSON_PARSER_RFC);
  return value && value->GetType() == VTYPE_DICTIONARY ? value->GetDictionary() : nullptr;
}

id JSONObject(NSData* data) { return data.length ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil; }
NSString* JSONString(id object) {
  if (!object || ![NSJSONSerialization isValidJSONObject:object]) return nil;
  NSData* data = [NSJSONSerialization dataWithJSONObject:object options:0 error:nil];
  return data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : nil;
}
NSDictionary* TakeReply(char* text) {
  if (!text) return nil;
  NSDictionary* reply = [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:text length:strlen(text)] options:0 error:nil];
  FlareLayoutFreeString(text);
  return [reply isKindOfClass:NSDictionary.class] ? reply : nil;
}

NSView* PageView(CefRefPtr<CefBrowser> browser) {
  id handle = (__bridge id)browser->GetHost()->GetWindowHandle();
  return [handle isKindOfClass:NSView.class] ? (NSView*)handle : nil;
}
NSWindow* PageWindow(CefRefPtr<CefBrowser> browser) {
  id handle = (__bridge id)browser->GetHost()->GetWindowHandle();
  if ([handle isKindOfClass:NSView.class]) return [(NSView*)handle window];
  return [handle isKindOfClass:NSWindow.class] ? handle : nil;
}
double DisplayScale(CefRefPtr<CefBrowser> browser) {
  NSWindow* window = PageWindow(browser);
  return window ? window.backingScaleFactor : (NSScreen.mainScreen.backingScaleFactor ?: 2);
}
bool IsBlank(CefRefPtr<CefBrowser> browser) {
  std::string url = browser->GetMainFrame()->GetURL().ToString();
  return url.empty() || url == "about:blank";
}
bool Usable(CefRefPtr<CefBrowser> browser) {
  return browser && browser->IsValid() && !browser->IsPopup() && browser->GetMainFrame() && !IsBlank(browser);
}

// MARK: Emulation state (used by captures: an emulated page is drawn at the device's pixel density)

// Registered observers keep the browser's DevTools session attached while a device is emulated. They do nothing else
// and hold no reference back to their registration, so dropping the entry releases both.
class EmulationHold : public CefDevToolsMessageObserver {
 public:
  IMPLEMENT_REFCOUNTING(EmulationHold);
};
struct Emulation {
  std::string name;
  CefRefPtr<EmulationHold> observer;
  CefRefPtr<CefRegistration> registration;
  double deviceScale = 1;
};
std::map<int, Emulation> emulations;
std::map<int, bool> emulating;


// MARK: Site Style scripts (document start, isolated world)

// Site Style JavaScript is registered with Page.addScriptToEvaluateOnNewDocument in the "flare-boost" isolated world, so it runs
// before the page's own scripts in every frame of every later navigation and the page's Content-Security-Policy does not
// apply to it. The registration lives as long as the browser's DevTools session, which `hold` keeps attached. The state
// owns the browser reference; closing the browser or shutting down drops it, so no chain below keeps a browser alive.
// The engine's registration (cef-patches 0020, `flare_add_document_start_script_for_all_frames`) runs the same scripts in the engine's
// own isolated world at document start (`RunScriptsAtDocumentStart`: the document element exists, nothing else does) in every frame,
// same-site and cross-site. Page.addScriptToEvaluateOnNewDocument runs earlier, before the document element exists, and does not
// reach cross-site frames. The docstart pass found the engine route silent: its first engine hook forbade script, and the DevTools
// route threw on `document.documentElement` after setting the shared performance mark, so the engine route skipped. With the fixed
// engine `kEngineDocumentStart` relies on the engine alone (the DevTools registration is then made only for entries that must also run
// in the open document); without the 0019-0020 engine the DevTools route is the only one. (An auto-attach route that paused and resumed
// cross-site frames hung the page load in CEF's DevTools routing, so it was removed and is not used.)
constexpr bool kEngineDocumentStart = true;
struct BoostSync {
  CefRefPtr<CefBrowser> browser;
  CefRefPtr<EmulationHold> hold;
  CefRefPtr<CefRegistration> registration;
  NSMutableArray<NSString*>* identifiers = [NSMutableArray array];  // registered script identifiers
  NSMutableArray<NSNumber*>* engineScripts = [NSMutableArray array]; // the engine's all-frames registrations (0017), removed with each pass
  bool engineCovers = false;                                        // the engine registered every script of this pass (0020)
  NSArray<NSDictionary*>* applied = nil;                            // what the last pass was started with
  NSArray<NSDictionary*>* before = nil;                             // what the pass before it had registered: those entries already ran in the open document
  NSArray<NSDictionary*>* wanted = nil;                             // the next list to register, once the running pass ends
  bool wantedImmediately = false;
  bool running = false;
  NSMutableArray* waiters = [NSMutableArray array];                 // `done` blocks to run when the registration ends
};
std::map<int, BoostSync> boostSyncs;

void RunBoostSync(int identifier);

// Steps of one pass: Page.enable, remove what is registered, add what is wanted. Each step looks the state up again, so a
// browser that closed in between ends the pass.
void BoostStep(int identifier, NSArray<NSDictionary*>* entries, NSMutableArray<NSString*>* stale, NSUInteger index, bool immediately) {
  auto found = boostSyncs.find(identifier);
  if (found == boostSyncs.end()) return;
  BoostSync& state = found->second;
  if (!state.browser || !state.browser->IsValid()) { boostSyncs.erase(found); return; }
  if (stale.count) {
    NSString* old = stale.lastObject;
    [stale removeLastObject];
    NSString* params = JSONString(@{@"identifier": old});
    FlareDevToolsCall(state.browser, "Page.removeScriptToEvaluateOnNewDocument", ParamsFromJSON(params), ^(bool, NSData*) {
      BoostStep(identifier, entries, stale, index, immediately);
    });
    return;
  }
  if (index >= entries.count) {
    state.running = false;
    fprintf(stderr, "Flare: site style scripts %lu registered for browser %d\n", (unsigned long)state.identifiers.count, identifier);
    if (state.wanted) { RunBoostSync(identifier); return; }
    NSArray* waiting = [state.waiters copy];
    [state.waiters removeAllObjects];
    if (!entries.count) boostSyncs.erase(found);  // nothing left: release the session hold with the state
    for (id waiter in waiting) ((void (^)())waiter)();
    return;
  }
  NSDictionary* entry = entries[index];
  // A script the page already ran in its open document (the same source as the earlier pass) is not run a second time.
  const bool alreadyRan = [state.before containsObject:entry];
  if (state.engineCovers && !(immediately && !alreadyRan)) {
    // The engine route runs it at document start in every frame of every later document; nothing needs to run in the open one.
    BoostStep(identifier, entries, stale, index + 1, immediately);
    return;
  }
  NSString* params = JSONString(@{@"source": entry[@"source"], @"worldName": @"flare-boost", @"runImmediately": @(immediately && !alreadyRan)});
  FlareDevToolsCall(state.browser, "Page.addScriptToEvaluateOnNewDocument", ParamsFromJSON(params), ^(bool success, NSData* data) {
    auto again = boostSyncs.find(identifier);
    if (again == boostSyncs.end()) return;
    id reply = success ? JSONObject(data) : nil;
    NSString* added = [reply isKindOfClass:NSDictionary.class] ? reply[@"identifier"] : nil;
    if ([added isKindOfClass:NSString.class]) [again->second.identifiers addObject:added];
    else fprintf(stderr, "Flare: site style script %s was not registered\n", [entry[@"id"] UTF8String]);
    BoostStep(identifier, entries, stale, index + 1, immediately);
  });
}

void RunBoostSync(int identifier) {
  auto found = boostSyncs.find(identifier);
  if (found == boostSyncs.end() || found->second.running) return;
  BoostSync& state = found->second;
  NSArray<NSDictionary*>* entries = state.wanted ?: @[];
  const bool immediately = state.wantedImmediately;
  state.wanted = nil;
  state.wantedImmediately = false;
  state.before = state.applied;
  state.applied = entries;
  state.running = true;
  // The engine's registrations are synchronous: drop the earlier pass's, then add this pass's. A Site Style turned off or edited
  // is gone from `entries`, so its old script is not registered again.
  state.engineCovers = false;
  if (FlareEngineHasAllFramesScripts()) {
    for (NSNumber* old in state.engineScripts) {
      if (!FlareEngineRemoveAllFramesScript(identifier, old.intValue)) fprintf(stderr, "Flare: all-frames site style script id %d was not removed for browser %d\n", old.intValue, identifier);
    }
    [state.engineScripts removeAllObjects];
    for (NSDictionary* entry in entries) {
      const int added = FlareEngineAddAllFramesScript(identifier, entry[@"source"], @"flare-boost");
      if (added > 0) { if (![state.engineScripts containsObject:@(added)]) [state.engineScripts addObject:@(added)]; }
      else fprintf(stderr, "Flare: all-frames site style script %s was not registered\n", [entry[@"id"] UTF8String]);
    }
    // flare_download_resume_info (0019) marks an engine of the 0019-0020 series (a guess, not a version query).
    state.engineCovers = kEngineDocumentStart && FlareEngineHasResumeInfo() && state.engineScripts.count == entries.count;
    fprintf(stderr, "Flare: all-frames site style scripts %lu registered for browser %d (document-start route %s)\n", (unsigned long)state.engineScripts.count, identifier,
            state.engineCovers ? "engine" : "DevTools and engine");
  }
  NSMutableArray<NSString*>* stale = [state.identifiers mutableCopy];  // what the earlier pass registered, removed first
  [state.identifiers removeAllObjects];
  FlareDevToolsCall(state.browser, "Page.enable", ParamsFromJSON(@"{}"), ^(bool, NSData*) { BoostStep(identifier, entries, stale, 0, immediately); });
}

// MARK: Screenshot

std::map<int, bool> capturing;

// Page.getLayoutMetrics, the layout owner's plan, then Page.captureScreenshot. `done` gets the screenshot result JSON
// (or nil with a reason) and the size the plan expects.
typedef void (^ScreenshotDone)(NSData* result, NSString* error, NSString* expected);
void Screenshot(CefRefPtr<CefBrowser> browser, NSString* kind, NSArray<NSNumber*>* region, double width, ScreenshotDone done) {
  const int identifier = browser->GetIdentifier();
  NSString* source = [NSString stringWithUTF8String:browser->GetMainFrame()->GetURL().ToString().c_str()];
  auto finish = ^(NSData* result, NSString* error, NSString* expected) {
    capturing.erase(identifier);
    done(result, error, expected);
  };
  FlareDevToolsCall(browser, "Page.getLayoutMetrics", nullptr, ^(bool success, NSData* layout) {
    id layoutObject = success ? JSONObject(layout) : nil;
    if (!browser->IsValid() || !layoutObject) { finish(nil, @"The page did not report its size.", nil); return; }
    auto emulated = emulations.find(identifier);
    const double scale = emulated == emulations.end() ? DisplayScale(browser) : emulated->second.deviceScale;
    NSMutableDictionary* request = [@{@"kind":kind,@"layout":layoutObject,@"deviceScale":@(scale),
                                      @"zoom":@(std::pow(1.2, browser->GetHost()->GetZoomLevel()))} mutableCopy];
    if (region) request[@"region"] = region;
    if (width > 0) request[@"width"] = @(width);
    NSString* requestJSON = JSONString(request);
    NSDictionary* plan = requestJSON ? TakeReply(FlareLayoutCapturePlan(requestJSON.UTF8String)) : nil;
    if (![plan[@"ok"] boolValue]) { finish(nil, plan[@"error"] ?: @"The capture could not be planned.", nil); return; }
    NSString* expected = [NSString stringWithFormat:@"%dx%d", (int)[plan[@"width"] doubleValue], (int)[plan[@"height"] doubleValue]];
    auto params = ParamsFromJSON(plan[@"params"]);
    if (!params) { finish(nil, @"The capture could not be planned.", nil); return; }
    FlareDevToolsCall(browser, "Page.captureScreenshot", params, ^(bool shot, NSData* picture) {
      NSString* now = browser->IsValid() ? [NSString stringWithUTF8String:browser->GetMainFrame()->GetURL().ToString().c_str()] : nil;
      if (!shot || !picture.length) finish(nil, @"The browser could not capture the page.", expected);
      else if (![now isEqual:source]) finish(nil, @"The page changed during capture. Try again.", expected);
      else finish(picture, nil, expected);
    });
  });
}

NSString* SummaryOf(NSDictionary* delivery) {
  if (![delivery[@"ok"] boolValue]) return delivery[@"error"] ?: @"The capture could not be saved.";
  NSMutableArray* where = [NSMutableArray array];
  if ([delivery[@"copied"] boolValue]) [where addObject:@"copied"];
  if ([delivery[@"media"] boolValue]) [where addObject:@"saved to Media"];
  if ([delivery[@"file"] boolValue]) [where addObject:@"saved as a file"];
  return where.count ? [@"Capture " stringByAppendingString:[where componentsJoinedByString:@" and "]] : @"Capture taken";
}

// MARK: Selection overlay

}  // namespace

@interface FlareCaptureOverlayView : NSView
@property(nonatomic) NSPoint start;
@property(nonatomic) NSPoint current;
@property(nonatomic) BOOL dragging;
@property(nonatomic, copy) void (^onRegion)(NSRect rect);
@property(nonatomic, copy) void (^onAction)(NSString* name);
@end
@implementation FlareCaptureOverlayView
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }
- (void)resetCursorRects { [self addCursorRect:self.bounds cursor:NSCursor.crosshairCursor]; }
- (NSRect)selection {
  return NSMakeRect(MIN(_start.x, _current.x), MIN(_start.y, _current.y), fabs(_start.x - _current.x), fabs(_start.y - _current.y));
}
- (void)mouseDown:(NSEvent*)event { _start = _current = [self convertPoint:event.locationInWindow fromView:nil]; _dragging = YES; [self setNeedsDisplay:YES]; }
- (void)mouseDragged:(NSEvent*)event { _current = [self convertPoint:event.locationInWindow fromView:nil]; [self setNeedsDisplay:YES]; }
- (void)mouseUp:(NSEvent*)event {
  _current = [self convertPoint:event.locationInWindow fromView:nil];
  [self finishDrag];
}
- (void)finishDrag {
  const NSRect rect = [self selection];
  _dragging = NO;
  [self setNeedsDisplay:YES];
  if (hypot(_current.x - _start.x, _current.y - _start.y) < 4) return;  // A click selects nothing.
  if (_onRegion) _onRegion(rect);
}
- (void)keyDown:(NSEvent*)event { if (event.keyCode == 53) { if (_onAction) _onAction(@"cancel"); } else [super keyDown:event]; }
- (void)drawRect:(NSRect)dirty {
  NSBezierPath* path = [NSBezierPath bezierPathWithRect:self.bounds];
  if (_dragging) [path appendBezierPath:[NSBezierPath bezierPathWithRoundedRect:[self selection] xRadius:4 yRadius:4]];
  path.windingRule = NSWindingRuleEvenOdd;
  [[NSColor colorWithWhite:0 alpha:0.32] setFill];
  [path fill];
  if (_dragging) {
    NSBezierPath* edge = [NSBezierPath bezierPathWithRoundedRect:[self selection] xRadius:4 yRadius:4];
    const CGFloat dash[] = {6, 4};
    [edge setLineDash:dash count:2 phase:0];
    edge.lineWidth = 1.5;
    [NSColor.whiteColor setStroke];
    [edge stroke];
  }
}
@end

@interface FlareCaptureOverlayPanel : NSPanel
@end
@implementation FlareCaptureOverlayPanel
- (BOOL)canBecomeKeyWindow { return YES; }
- (void)cancelOperation:(id)sender { FlareDevToolsCloseOverlay(); }
@end

@interface FlareCaptureBubbleTarget : NSObject
@property(nonatomic, copy) void (^onAction)(NSString* name);
- (void)press:(NSButton*)sender;
@end
@implementation FlareCaptureBubbleTarget
- (void)press:(NSButton*)sender { if (_onAction) _onAction(sender.identifier); }
@end

namespace {
FlareCaptureOverlayPanel* overlayPanel;
FlareCaptureOverlayView* overlayView;
FlareCaptureBubbleTarget* overlayTarget;

void CloseOverlay() {
  if (!overlayPanel) return;
  [overlayPanel.parentWindow removeChildWindow:overlayPanel];
  [overlayPanel orderOut:nil];
  overlayPanel.contentView = nil;
  overlayPanel = nil; overlayView = nil; overlayTarget = nil;
}
}  // namespace

void FlareDevToolsCloseOverlay() { CloseOverlay(); }
bool FlareDevToolsOverlayOpen() { return overlayPanel != nil; }
bool FlareDevToolsOverlayDragForTest(double x1, double y1, double x2, double y2) {
  if (!overlayView) return false;
  overlayView.start = NSMakePoint(x1, y1);
  overlayView.current = NSMakePoint(x2, y2);
  [overlayView finishDrag];
  return true;
}

bool FlareDevToolsCapture(CefRefPtr<CefBrowser> browser, NSString* kind, NSArray<NSNumber*>* region, NSString* destinations, NSString* path,
                        NSString* profile, void* connection, FlareDevToolsFeedback feedback) {
  if (!Usable(browser) || !connection || capturing.count(browser->GetIdentifier())) return false;
  capturing[browser->GetIdentifier()] = true;
  NSString* title = [NSString stringWithUTF8String:browser->GetMainFrame()->GetURL().ToString().c_str()];
  NSString* address = title;
  // The page title is not tracked here; Media items are named for the page's host, which is what identifies it.
  NSString* host = [NSURLComponents componentsWithString:address].host;
  if (host.length) title = host;
  NSWindow* window = PageWindow(browser);
  Screenshot(browser, kind, region, 0, ^(NSData* result, NSString* error, NSString* expected) {
    if (!result) { feedback(error, true); fprintf(stderr, "Flare: capture %s failed: %s\n", kind.UTF8String, error.UTF8String); return; }
    NSDictionary* delivery = TakeReply(FlareLayoutCaptureDeliver(connection, (__bridge void*)window, static_cast<const uint8_t*>(result.bytes), result.length,
                                                              title.UTF8String, address.UTF8String, destinations.UTF8String, path.UTF8String));
    fprintf(stderr, "Flare: capture %s expected %s %s\n", kind.UTF8String, expected.UTF8String, JSONString(delivery).UTF8String ?: "{}");
    feedback(SummaryOf(delivery), ![delivery[@"ok"] boolValue]);
  });
  return true;
}

bool FlareDevToolsStartOverlay(CefRefPtr<CefBrowser> browser, NSString* profile, void* connection, FlareDevToolsFeedback feedback) {
  NSView* view = PageView(browser);
  if (!Usable(browser) || !connection || !view || !view.window) {
    if (feedback) feedback(@"Open a page to capture it.", true);
    return false;
  }
  CloseOverlay();
  NSWindow* parent = view.window;
  NSRect screenRect = [parent convertRectToScreen:[view convertRect:view.bounds toView:nil]];
  overlayPanel = [[FlareCaptureOverlayPanel alloc] initWithContentRect:screenRect styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
  overlayPanel.releasedWhenClosed = NO;
  overlayPanel.opaque = NO;
  overlayPanel.backgroundColor = NSColor.clearColor;
  overlayPanel.hasShadow = NO;
  overlayPanel.hidesOnDeactivate = NO;
  overlayView = [[FlareCaptureOverlayView alloc] initWithFrame:NSMakeRect(0, 0, screenRect.size.width, screenRect.size.height)];
  overlayView.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  overlayTarget = [FlareCaptureBubbleTarget new];
  __block CefRefPtr<CefBrowser> target = browser;
  void (^capture)(NSString*, NSArray<NSNumber*>*) = ^(NSString* kind, NSArray<NSNumber*>* region) {
    CloseOverlay();
    if (target && target->IsValid()) FlareDevToolsCapture(target, kind, region, @"clipboard,media,card", nil, profile, connection, feedback);
  };
  overlayView.onRegion = ^(NSRect rect) { capture(@"region", @[@(rect.origin.x), @(rect.origin.y), @(rect.size.width), @(rect.size.height)]); };
  overlayTarget.onAction = ^(NSString* name) {
    if ([name isEqual:@"visible"] || [name isEqual:@"fullPage"]) capture(name, nil);
    else if ([name isEqual:@"portrait"]) { CloseOverlay(); FlareDevToolsShowPortrait(target, connection, feedback); }
    else CloseOverlay();
  };
  overlayView.onAction = overlayTarget.onAction;
  // The hint and its choices sit at the top, like the WebKit app's bubble.
  // The hint is measured, not guessed, so it keeps a gap before the first button in any font size or language.
  NSTextField* hint = [NSTextField labelWithString:@"Drag to capture part of this page"];
  hint.font = [NSFont systemFontOfSize:12 weight:NSFontWeightMedium];
  const CGFloat hintWidth = ceil([hint sizeThatFits:NSMakeSize(CGFLOAT_MAX, 18)].width);
  const CGFloat bubbleWidth = 14 + hintWidth + 16 + (66 + 76 + 66 + 60) + 3 * 2 + 10;
  NSVisualEffectView* bubble = [[NSVisualEffectView alloc] initWithFrame:NSMakeRect(0, 0, bubbleWidth, 36)];
  bubble.material = NSVisualEffectMaterialHUDWindow;
  bubble.blendingMode = NSVisualEffectBlendingModeWithinWindow;
  bubble.state = NSVisualEffectStateActive;
  bubble.wantsLayer = YES;
  bubble.layer.cornerRadius = 18;
  hint.frame = NSMakeRect(14, 9, hintWidth, 18);
  [bubble addSubview:hint];
  CGFloat x = 14 + hintWidth + 16;
  for (NSArray* entry in @[@[@"Visible", @"visible", @66], @[@"Full Page", @"fullPage", @76], @[@"Portrait", @"portrait", @66], @[@"Cancel", @"cancel", @60]]) {
    NSButton* button = [NSButton buttonWithTitle:entry[0] target:overlayTarget action:@selector(press:)];
    button.identifier = entry[1];
    button.controlSize = NSControlSizeSmall;
    button.bezelStyle = NSBezelStyleRounded;
    button.frame = NSMakeRect(x, 6, [entry[2] doubleValue], 24);
    x += [entry[2] doubleValue] + 2;
    [bubble addSubview:button];
  }
  bubble.frame = NSMakeRect((screenRect.size.width - bubbleWidth) / 2, 14, bubbleWidth, 36);
  bubble.autoresizingMask = NSViewMinXMargin | NSViewMaxXMargin | NSViewMaxYMargin;
  [overlayView addSubview:bubble];
  overlayPanel.contentView = overlayView;
  [parent addChildWindow:overlayPanel ordered:NSWindowAbove];
  [overlayPanel makeKeyAndOrderFront:nil];
  [overlayPanel makeFirstResponder:overlayView];
  fprintf(stderr, "Flare: capture overlay opened %dx%d\n", (int)screenRect.size.width, (int)screenRect.size.height);
  return true;
}

// MARK: Portrait

namespace {
CefRefPtr<CefBrowser> portraitBrowser;
void PortraitRequest(uint64_t token) {
  CefRefPtr<CefBrowser> browser = portraitBrowser;
  auto fail = ^(NSString* message) { FlareLayoutPortraitDeliver(token, nullptr, 0, message.UTF8String); };
  if (!Usable(browser) || capturing.count(browser->GetIdentifier())) { fail(@"The page is not ready to capture."); return; }
  capturing[browser->GetIdentifier()] = true;
  Screenshot(browser, @"portrait", nil, 1200, ^(NSData* result, NSString* error, NSString* expected) {
    if (!result) { fail(error); return; }
    fprintf(stderr, "Flare: portrait capture expected %s\n", expected.UTF8String);
    FlareLayoutPortraitDeliver(token, static_cast<const uint8_t*>(result.bytes), result.length, nullptr);
  });
}
}  // namespace

bool FlareDevToolsShowPortrait(CefRefPtr<CefBrowser> browser, void* connection, FlareDevToolsFeedback feedback) {
  if (!Usable(browser) || !connection) { if (feedback) feedback(@"Open a page to capture it in portrait mode.", true); return false; }
  portraitBrowser = browser;
  NSString* address = [NSString stringWithUTF8String:browser->GetMainFrame()->GetURL().ToString().c_str()];
  NSString* host = [NSURLComponents componentsWithString:address].host;
  return FlareLayoutShowPortrait(connection, (__bridge void*)PageWindow(browser), (host.length ? host : address).UTF8String, address.UTF8String, PortraitRequest);
}

// MARK: Emulation

namespace {

typedef void (^Finished)(bool ok);
void Sequence(CefRefPtr<CefBrowser> browser, NSArray<NSArray*>* steps, NSUInteger index, Finished finished) {
  if (index >= steps.count) { finished(true); return; }
  CefRefPtr<CefDictionaryValue> params = ParamsFromJSON(steps[index][1]);
  FlareDevToolsCall(browser, [steps[index][0] UTF8String], params ?: CefDictionaryValue::Create(), ^(bool success, NSData*) {
    if (!success || !browser->IsValid()) { finished(false); return; }
    Sequence(browser, steps, index + 1, finished);
  });
}
}  // namespace

bool FlareDevToolsEmulate(CefRefPtr<CefBrowser> browser, NSString* name, FlareDevToolsFeedback feedback) {
  if (!browser || !browser->IsValid() || browser->IsPopup() || !browser->GetMainFrame()) return false;
  const int identifier = browser->GetIdentifier();
  if (emulating.count(identifier)) return false;
  const bool off = [name isEqual:@"off"];
  NSDictionary* plan = off ? nil : TakeReply(FlareLayoutDevicePlan(name.UTF8String));
  if (!off && ![plan[@"ok"] boolValue]) return false;
  const std::string previous = emulations.count(identifier) ? emulations[identifier].name : "";
  if (off && previous.empty()) { if (feedback) feedback(@"Device emulation is already off.", false); return true; }
  emulating[identifier] = true;
  NSArray<NSArray*>* steps = off
    ? @[@[@"Emulation.clearDeviceMetricsOverride", @"{}"], @[@"Emulation.setTouchEmulationEnabled", @"{\"enabled\":false}"],
        @[@"Emulation.setUserAgentOverride", @"{\"userAgent\":\"\"}"]]
    : @[@[@"Emulation.setDeviceMetricsOverride", plan[@"metrics"]], @[@"Emulation.setTouchEmulationEnabled", [plan[@"mobile"] boolValue] ? @"{\"enabled\":true,\"maxTouchPoints\":5}" : @"{\"enabled\":false}"],
        @[@"Emulation.setUserAgentOverride", plan[@"userAgent"]]];
  NSString* title = plan[@"title"];
  Sequence(browser, steps, 0, ^(bool ok) {
    emulating.erase(identifier);
    if (!browser->IsValid()) return;
    if (!ok) {
      // Part of the device may have been applied: remove all of it rather than leave a half-emulated page.
      emulations.erase(identifier);
      Sequence(browser, @[@[@"Emulation.clearDeviceMetricsOverride", @"{}"], @[@"Emulation.setTouchEmulationEnabled", @"{\"enabled\":false}"],
                          @[@"Emulation.setUserAgentOverride", @"{\"userAgent\":\"\"}"]], 0, ^(bool) {});
      if (feedback) feedback(@"The device could not be emulated.", true);
      fprintf(stderr, "Flare: emulation failed\n");
      return;
    }
    if (off) {
      emulations.erase(identifier);
      fprintf(stderr, "Flare: emulation off %d\n", identifier);
    } else {
      Emulation state;
      state.name = name.UTF8String;
      state.deviceScale = [plan[@"deviceScaleFactor"] doubleValue];
      state.observer = new EmulationHold();
      state.registration = browser->GetHost()->AddDevToolsMessageObserver(state.observer);
      emulations[identifier] = state;
      fprintf(stderr, "Flare: emulation on %d %s\n", identifier, state.name.c_str());
    }
    // A page only sees a new browser identity when it loads again.
    if (!IsBlank(browser)) browser->Reload();
    if (feedback) feedback(off ? @"Device emulation off" : [NSString stringWithFormat:@"Emulating %@", title], false);
  });
  return true;
}

std::string FlareDevToolsEmulation(int browser) {
  auto found = emulations.find(browser);
  return found == emulations.end() ? std::string() : found->second.name;
}

namespace {

// MARK: Site Style element picker (isolated world)

// The picker runs in an isolated world named "flare-pick" of the main frame: its own JavaScript globals and built-ins, so a page
// that replaced Element.prototype.getAttribute or JSON.stringify changes nothing the picker calls. It cannot reach CEF's
// message router (a main-world object), so it reports through a Runtime binding that exists only in that world; the binding's
// calls arrive here as Runtime.bindingCalled events. The session owns the browser reference and is dropped when the browser
// closes, the pick stops, or the app quits.
class PickObserver : public CefDevToolsMessageObserver {
 public:
  PickObserver(int browser, int generation) : browser_(browser), generation_(generation) {}
  void OnDevToolsEvent(CefRefPtr<CefBrowser>, const CefString& method, const void* params, size_t size) override;
  IMPLEMENT_REFCOUNTING(PickObserver);
 private:
  int browser_, generation_;
};
struct PickSession {
  CefRefPtr<CefBrowser> browser;
  CefRefPtr<PickObserver> observer;
  CefRefPtr<CefRegistration> registration;
  FlarePickMessage message;
  int generation = 0;
  int context = 0;  // the isolated world's execution context, once created
};
std::map<int, PickSession> pickSessions;
int pickGeneration = 0;

void PickObserver::OnDevToolsEvent(CefRefPtr<CefBrowser>, const CefString& method, const void* params, size_t size) {
  if (method.ToString() != "Runtime.bindingCalled" || !params || !size) return;
  NSData* data = [NSData dataWithBytes:params length:size];
  id body = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
  if (![body isKindOfClass:NSDictionary.class] || ![body[@"name"] isEqual:@FLARE_PICK_BINDING] || ![body[@"payload"] isKindOfClass:NSString.class]) return;
  NSString* payload = body[@"payload"];
  if (payload.length > 16384) return;
  const int browser = browser_, generation = generation_;
  dispatch_async(dispatch_get_main_queue(), ^{
    auto found = pickSessions.find(browser);
    if (found == pickSessions.end() || found->second.generation != generation || !found->second.message) return;
    // Only the world this session created may report.
    id context = body[@"executionContextId"];
    if (found->second.context && [context isKindOfClass:NSNumber.class] && [context intValue] != found->second.context) return;
    FlarePickMessage message = found->second.message;
    message(payload);
  });
}

}  // namespace

bool PickCurrent(int browser, int generation) {
  auto found = pickSessions.find(browser);
  return found != pickSessions.end() && found->second.generation == generation && found->second.browser && found->second.browser->IsValid();
}

void FlareBoostPickStop(int browser) {
  auto found = pickSessions.find(browser);
  if (found == pickSessions.end()) return;
  const int generation = found->second.generation, context = found->second.context;
  found->second.message = nil;  // no report is delivered after the stop
  if (!context || !found->second.browser || !found->second.browser->IsValid()) { pickSessions.erase(found); return; }
  NSString* params = JSONString(@{@"expression": @"if (globalThis.__flarePicker) { globalThis.__flarePicker.stop(); } true;", @"contextId": @(context), @"silent": @YES});
  FlareDevToolsCall(found->second.browser, "Runtime.evaluate", ParamsFromJSON(params), ^(bool, NSData*) {
    auto again = pickSessions.find(browser);
    if (again != pickSessions.end() && again->second.generation == generation) pickSessions.erase(again);
  });
}

void FlareBoostPickStart(CefRefPtr<CefBrowser> browser, NSString* script, FlarePickMessage message, void (^failed)(NSString* why)) {
  if (!browser || !browser->IsValid() || !browser->GetMainFrame() || !script.length) { if (failed) failed(@"This page cannot be picked from."); return; }
  const int identifier = browser->GetIdentifier();
  pickSessions.erase(identifier);
  const int generation = ++pickGeneration;
  PickSession session;
  session.browser = browser;
  session.observer = new PickObserver(identifier, generation);
  session.registration = browser->GetHost()->AddDevToolsMessageObserver(session.observer);
  session.message = [message copy];
  session.generation = generation;
  pickSessions[identifier] = session;
  void (^fail)(NSString*) = ^(NSString* why) {
    if (!PickCurrent(identifier, generation)) return;
    pickSessions.erase(identifier);
    if (failed) failed(why);
  };
  // Runtime.enable (binding events need it), the binding for the world, the main frame's id, the world, then the script.
  auto call = ^(const char* method, NSDictionary* params, void (^next)(NSDictionary*)) {
    if (!PickCurrent(identifier, generation)) return;
    FlareDevToolsCall(pickSessions[identifier].browser, method, params ? ParamsFromJSON(JSONString(params)) : CefDictionaryValue::Create(), ^(bool success, NSData* data) {
      if (!PickCurrent(identifier, generation)) return;
      id reply = success ? JSONObject(data) : nil;
      if (!success) { fail(@"This page cannot be picked from."); return; }
      next([reply isKindOfClass:NSDictionary.class] ? reply : @{});
    });
  };
  call("Runtime.enable", nil, ^(NSDictionary*) {
    call("Runtime.addBinding", @{@"name": @FLARE_PICK_BINDING, @"executionContextName": @"flare-pick"}, ^(NSDictionary*) {
      call("Page.getFrameTree", nil, ^(NSDictionary* tree) {
        NSString* frame = tree[@"frameTree"][@"frame"][@"id"];
        if (![frame isKindOfClass:NSString.class]) { fail(@"This page has nothing to pick yet."); return; }
        call("Page.createIsolatedWorld", @{@"frameId": frame, @"worldName": @"flare-pick"}, ^(NSDictionary* world) {
          NSNumber* context = world[@"executionContextId"];
          if (![context isKindOfClass:NSNumber.class]) { fail(@"This page cannot be picked from."); return; }
          pickSessions[identifier].context = context.intValue;
          call("Runtime.evaluate", @{@"expression": script, @"contextId": context, @"returnByValue": @YES, @"silent": @YES}, ^(NSDictionary* result) {
            if (![result[@"result"][@"value"] isEqual:@"started"]) fail(@"This page has nothing to pick yet.");
          });
        });
      });
    });
  });
}

namespace {

// MARK: Page-world bridge (web notifications)

// A script registered in the page's own world at document start, with a Runtime binding it calls. Unlike the picker the
// binding lives in the main world, so the page can call it too: every message is only a request that native code decides.
// The session owns the browser reference and is dropped when the browser closes or the app quits.
class BridgeObserver : public CefDevToolsMessageObserver {
 public:
  BridgeObserver(int browser, NSString* binding) : browser_(browser), binding_(binding) {}
  void OnDevToolsEvent(CefRefPtr<CefBrowser>, const CefString& method, const void* params, size_t size) override;
  IMPLEMENT_REFCOUNTING(BridgeObserver);
 private:
  int browser_;
  NSString* binding_;
};
struct BridgeSession {
  CefRefPtr<CefBrowser> browser;
  CefRefPtr<BridgeObserver> observer;
  CefRefPtr<CefRegistration> registration;
  void (^message)(NSString* payload) = nil;
};
std::map<int, BridgeSession> bridgeSessions;

void BridgeObserver::OnDevToolsEvent(CefRefPtr<CefBrowser>, const CefString& method, const void* params, size_t size) {
  if (method.ToString() != "Runtime.bindingCalled" || !params || !size) return;
  id body = [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:params length:size] options:0 error:nil];
  if (![body isKindOfClass:NSDictionary.class] || ![body[@"name"] isEqual:binding_] || ![body[@"payload"] isKindOfClass:NSString.class]) return;
  NSString* payload = body[@"payload"];
  if (payload.length > 16384) return;
  const int browser = browser_;
  dispatch_async(dispatch_get_main_queue(), ^{
    auto found = bridgeSessions.find(browser);
    if (found != bridgeSessions.end() && found->second.message) found->second.message(payload);
  });
}

}  // namespace

void FlarePageBridgeInstall(CefRefPtr<CefBrowser> browser, NSString* binding, NSString* source, void (^message)(NSString* payload)) {
  if (!browser || !browser->IsValid() || browser->IsPopup() || !source.length || !message) return;
  const int identifier = browser->GetIdentifier();
  if (bridgeSessions.count(identifier)) return;
  BridgeSession session;
  session.browser = browser;
  session.observer = new BridgeObserver(identifier, binding);
  session.registration = browser->GetHost()->AddDevToolsMessageObserver(session.observer);
  session.message = [message copy];
  bridgeSessions[identifier] = session;
  auto call = ^(const char* method, NSDictionary* params, void (^next)()) {
    auto found = bridgeSessions.find(identifier);
    if (found == bridgeSessions.end() || !found->second.browser->IsValid()) return;
    FlareDevToolsCall(found->second.browser, method, params ? ParamsFromJSON(JSONString(params)) : CefDictionaryValue::Create(), ^(bool success, NSData*) {
      if (!success || !bridgeSessions.count(identifier)) return;
      next();
    });
  };
  call("Runtime.enable", nil, ^{
    call("Runtime.addBinding", @{@"name": binding}, ^{
      call("Page.enable", nil, ^{
        call("Page.addScriptToEvaluateOnNewDocument", @{@"source": source, @"runImmediately": @YES}, ^{
          fprintf(stderr, "Flare: page bridge %s installed for browser %d\n", binding.UTF8String, identifier);
        });
      });
    });
  });
}

void FlarePageEvaluate(CefRefPtr<CefBrowser> browser, NSString* expression) {
  if (!browser || !browser->IsValid() || !expression.length) return;
  FlareDevToolsCall(browser, "Runtime.evaluate", ParamsFromJSON(JSONString(@{@"expression": expression, @"silent": @YES})), ^(bool, NSData*) {});
}

void FlareBoostScriptsSync(CefRefPtr<CefBrowser> browser, NSArray<NSDictionary*>* entries, bool runNow, void (^done)()) {
  auto finishNow = ^{ if (done) dispatch_async(dispatch_get_main_queue(), done); };
  if (!browser || !browser->IsValid()) { finishNow(); return; }
  const int identifier = browser->GetIdentifier();
  auto found = boostSyncs.find(identifier);
  if (found == boostSyncs.end()) {
    if (!entries.count) { finishNow(); return; }  // never registered and nothing to register
    BoostSync created;
    created.browser = browser;
    created.hold = new EmulationHold();
    created.registration = browser->GetHost()->AddDevToolsMessageObserver(created.hold);
    found = boostSyncs.emplace(identifier, created).first;
  }
  entries = entries ?: @[];
  BoostSync& state = found->second;
  // The same list as the newest one asked for (the queued list, else the running or last pass's) changes nothing: no pass,
  // so a page's registration is not torn down and rebuilt for nothing, and two callers with one list share one pass.
  const bool same = state.wanted ? [state.wanted isEqual:entries] : [state.applied isEqual:entries];
  if (same) {
    if (state.wanted) state.wantedImmediately = state.wantedImmediately || runNow;
    if (done) { if (state.running || state.wanted) [state.waiters addObject:[done copy]]; else finishNow(); }
    return;
  }
  if (done) [state.waiters addObject:[done copy]];
  state.wanted = entries;
  state.wantedImmediately = runNow;
  RunBoostSync(identifier);
}

void FlareBoostScriptsRefresh(NSArray<NSDictionary*>* entries, bool runNow) {
  std::vector<int> identifiers;
  for (const auto& state : boostSyncs) identifiers.push_back(state.first);
  for (int identifier : identifiers) {
    auto found = boostSyncs.find(identifier);
    if (found != boostSyncs.end()) FlareBoostScriptsSync(found->second.browser, entries, runNow);
  }
}

void FlareDevToolsBrowserClosed(int browser) {
  AbortPendingCalls(browser, true);
  pickSessions.erase(browser);
  bridgeSessions.erase(browser);
  boostSyncs.erase(browser);
  if (emulations.erase(browser)) fprintf(stderr, "Flare: emulation ended %d\n", browser);
  emulating.erase(browser);
  capturing.erase(browser);
  if (portraitBrowser && portraitBrowser->GetIdentifier() == browser) { portraitBrowser = nullptr; FlareLayoutCloseCapturePanels(); }
}

NSString* FlareDevToolsPageGeometry(CefRefPtr<CefBrowser> browser) {
  NSView* view = PageView(browser);
  NSSize size = view ? view.bounds.size : NSZeroSize;
  return [NSString stringWithFormat:@"%dx%d scale %g", (int)size.width, (int)size.height, DisplayScale(browser)];
}

// CEF needs every browser reference gone before CefShutdown: the overlay, the portrait page and emulation holds.
void FlareDevToolsShutdown() {
  AbortPendingCalls(0, false);
  pickSessions.clear();
  bridgeSessions.clear();
  CloseOverlay();
  portraitBrowser = nullptr;
  boostSyncs.clear();
  emulations.clear();
  emulating.clear();
  capturing.clear();
}
