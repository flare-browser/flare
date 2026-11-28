// Peek for the Chromium preview. The page runs in an Alloy-style CEF browser inside a native panel attached to its
// window, sharing the source page's request context (cookies and sign-ins). Alloy pages carry no Chrome UI or
// extensions, which suits a short preview; Open as Tab moves the address into a real Flare page.
//
// the panel is borderless, transparent and covers its window exactly, so what shows is a rounded card over a
// dimmed page with round close and expand buttons beside it. The CEF page is a native child view, so it cannot be parented
// inside the main window's Views hierarchy; this child panel is the closest app-side form.
#import <Cocoa/Cocoa.h>
#import <QuartzCore/QuartzCore.h>
#include "include/cef_browser.h"
#include "include/cef_client.h"
#include "include/cef_keyboard_handler.h"
#include "include/wrapper/cef_helpers.h"
#include "Peek.h"
#import "PanelFind.h"
#include "NativeShell.h"
#import "PageDevTools.h"
#include "include/cef_find_handler.h"

@interface FlarePeekPanel : NSPanel
@end
@interface FlarePeekHost : NSView
@end
// The panel's content: a click on the dimmed page outside the card closes Peek.
@interface FlarePeekRoot : NSView
@end
@interface FlarePeekTarget : NSObject <NSWindowDelegate>
@end
// A round control beside the card: translucent dark disc with a hairline, lighter on hover, darker while pressed.
@interface FlarePeekRoundButton : NSButton
@property(nonatomic) BOOL hovered;
@end

namespace {
// Peek (window 1280x776): card 78% of the window wide (sidebar included), centred on the window, 11.75 pt from the top,
// 12.5 pt from the bottom, always leaving room for the round buttons beside it, radius 8.25; backdrop blurred and shaded; round buttons about 33 pt beside the card; open 0.35 s, close 0.217 s.
// The window-corner radius masking the dim and the 10 pt button gap are guesses.
constexpr CGFloat kPeekWidthFraction = 0.78;
// Each side keeps at least this much, so the buttons beside the card fit in narrow windows.
constexpr CGFloat kPeekSideMinimum = 56;
constexpr CGFloat kPeekTopInset = 11.75;
constexpr CGFloat kPeekBottomInset = 12.5;
constexpr CGFloat kPeekRadius = 8.25;
// A light tint over a blur of the window behind (not a flat black dim), so the page under Peek stays calm context.
constexpr CGFloat kPeekDim = 0.34;
// How much of the blurred backdrop covers the page: below 1 the sharp page shows through, so the blur reads lighter.
constexpr CGFloat kPeekBlur = 1.0;
constexpr CGFloat kPeekButton = 33;
constexpr CGFloat kPeekButtonGap = 10;
constexpr CGFloat kPeekWindowRadius = 12;
constexpr NSTimeInterval kPeekOpenDuration = 0.35;
constexpr NSTimeInterval kPeekCloseDuration = 0.217;
// Card settles from 97.5% on open and to 98.5% on close (guesses; the curve is not measured), shadow is a soft lift.
constexpr CGFloat kPeekOpenScale = 0.975;
constexpr CGFloat kPeekCloseScale = 0.985;
constexpr float kPeekShadowOpacity = 0.5;
constexpr CGFloat kPeekShadowRadius = 36;
constexpr CGFloat kPeekShadowOffset = -12;
class PeekClient;
CefRefPtr<PeekClient> peekClient;
CefRefPtr<CefBrowser> peekBrowser;
FlarePeekPanel* panel;
FlarePeekHost* hostView;
// Set by DoClose: the next panel close is CEF's own and must go through (CefLifeSpanHandler::DoClose, example 2).
bool closeAllowed = false;
FlarePeekTarget* target;
NSView* dimView;
NSView* cardView;
NSView* shadowView;
NSButton* closeButton;
NSButton* expandButton;
id parentResizing;
bool closing = false;
unsigned peekGeneration = 0;
__weak NSWindow* parentWindow;
FlarePeekOpenAsTab openAsTabHandler = nullptr;
std::string currentURL;
bool creating = false;
bool closeWhenCreated = false;
void (*afterClose)() = nullptr;
id parentClosing;
// Flare's find bar over the preview (⌘F, ⌘G, ⇧⌘G, ⌘E while Peek is key).
FlarePanelFinder* finder;

// The card shows this until the page has loaded (or its error page has appeared), so it is never an unexplained blank.
NSView* statusView;
NSProgressIndicator* statusSpinner;

void ShowPeekLoading() {
  if (!statusView) return;
  statusView.hidden = NO;
  // Reduce Motion: the words alone; no spinning indicator.
  const BOOL reduced = NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion;
  statusSpinner.hidden = reduced;
  if (reduced) [statusSpinner stopAnimation:nil]; else [statusSpinner startAnimation:nil];
}

void HidePeekStatus() {
  if (!statusView) return;
  [statusSpinner stopAnimation:nil];
  statusView.hidden = YES;
}

void Dismiss() {
  if (panel) {
    [parentWindow removeChildWindow:panel];
    [panel orderOut:nil];
  }
}

void Destroy() {
  if (parentClosing) { [NSNotificationCenter.defaultCenter removeObserver:parentClosing]; parentClosing = nil; }
  if (parentResizing) { [NSNotificationCenter.defaultCenter removeObserver:parentResizing]; parentResizing = nil; }
  if (finder) { FlarePanelFinderRegister(panel, nil); [finder invalidate]; finder = nil; }
  if (panel) { panel.delegate = nil; [panel close]; }
  panel = nil; hostView = nil; closeAllowed = false; dimView = nil; cardView = nil; shadowView = nil; closeButton = nil; expandButton = nil; statusView = nil; statusSpinner = nil; closing = false; target = nil; parentWindow = nil; openAsTabHandler = nullptr; currentURL.clear();
  fprintf(stderr, "Flare: peek closed\n");
  if (auto done = afterClose) { afterClose = nullptr; done(); }
}

class PeekClient : public CefClient, public CefLifeSpanHandler, public CefDisplayHandler, public CefLoadHandler,
                   public CefKeyboardHandler, public CefFindHandler {
 public:
  CefRefPtr<CefKeyboardHandler> GetKeyboardHandler() override { return this; }
  CefRefPtr<CefFindHandler> GetFindHandler() override { return this; }
  void OnFindResult(CefRefPtr<CefBrowser>, int, int count, const CefRect&, int activeMatchOrdinal, bool finalUpdate) override {
    [finder result:count ordinal:activeMatchOrdinal final:finalUpdate];
  }
  // The page has focus, so Escape reaches it first; one the page leaves unhandled closes Peek.
  bool OnKeyEvent(CefRefPtr<CefBrowser>, const CefKeyEvent& event, CefEventHandle) override {
    if (event.type != KEYEVENT_RAWKEYDOWN || event.windows_key_code != 0x1B) return false;
    // Escape closes the find bar first, as in Chrome; with none open it closes Peek.
    dispatch_async(dispatch_get_main_queue(), ^{ if (finder.visible) [finder perform:"close"]; else FlarePeekClose(); });
    return true;
  }
  CefRefPtr<CefLifeSpanHandler> GetLifeSpanHandler() override { return this; }
  CefRefPtr<CefDisplayHandler> GetDisplayHandler() override { return this; }
  CefRefPtr<CefLoadHandler> GetLoadHandler() override { return this; }
  void OnAfterCreated(CefRefPtr<CefBrowser> browser) override {
    CEF_REQUIRE_UI_THREAD();
    creating = false;
    peekBrowser = browser;
    // The site's Site Style JavaScript is registered as soon as the page exists, so it runs at the start of the documents it loads.
    FlareNativeRegisterBoostScripts(browser, nil);
    if (closeWhenCreated) { closeWhenCreated = false; browser->GetHost()->CloseBrowser(true); }
  }
  bool DoClose(CefRefPtr<CefBrowser>) override {
    closeAllowed = true;
    return false;
  }
  void OnBeforeClose(CefRefPtr<CefBrowser> browser) override {
    CEF_REQUIRE_UI_THREAD();
    if (peekBrowser && peekBrowser->IsSame(browser)) peekBrowser = nullptr;
    FlareDevToolsBrowserClosed(browser->GetIdentifier());
    Destroy();
  }
  // A link that asks for a new window stays in Peek.
  bool OnBeforePopup(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame>, int, const CefString& url, const CefString&,
                     WindowOpenDisposition, bool, const CefPopupFeatures&, CefWindowInfo&, CefRefPtr<CefClient>&,
                     CefBrowserSettings&, CefRefPtr<CefDictionaryValue>&, bool*) override {
    if (!url.empty()) browser->GetMainFrame()->LoadURL(url);
    return true;
  }
  void OnAddressChange(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame> frame, const CefString& url) override {
    if (frame->IsMain()) currentURL = url.ToString();
  }
  // A main-frame load that ends (or fails, when the engine draws its error page) clears the loading state.
  void OnLoadError(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame> frame, ErrorCode, const CefString&, const CefString&) override {
    if (frame->IsMain()) dispatch_async(dispatch_get_main_queue(), ^{ HidePeekStatus(); });
  }
  void OnLoadEnd(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame, int status) override {
    if (frame->IsMain()) dispatch_async(dispatch_get_main_queue(), ^{ HidePeekStatus(); });
    // The page's site's Site Styles (CSS in every frame, JavaScript registered for the page) apply here as in a tab.
    FlareNativeApplyBoostsToAuxiliaryPage(browser, frame);
    if (frame->IsMain()) fprintf(stderr, "Flare: peek loaded %s, HTTP %d\n", frame->GetURL().ToString().c_str(), status);
  }
  IMPLEMENT_REFCOUNTING(PeekClient);
};

// The panel covers its window; the card sits inside it as measured (AppKit coordinates, bottom-left origin).
NSRect PeekCard(NSSize size) {
  const CGFloat width = round(MAX(1, MIN(size.width * kPeekWidthFraction, size.width - 2 * kPeekSideMinimum)));
  const CGFloat x = round((size.width - width) / 2);
  return NSMakeRect(MAX(0, x), kPeekBottomInset, width, MAX(1, size.height - kPeekTopInset - kPeekBottomInset));
}

// Sizes the panel to its window and places the card, dim and buttons in it.
void LayoutPeek() {
  if (!panel || !parentWindow) return;
  [panel setFrame:parentWindow.frame display:YES];
  NSView* root = panel.contentView;
  const NSSize size = root.bounds.size;
  const NSRect card = PeekCard(size);
  dimView.frame = root.bounds;
  cardView.frame = card;
  shadowView.frame = card;
  // The layer retains the path; release this reference (it leaked one path per layout pass).
  CGPathRef shadowPath = CGPathCreateWithRoundedRect(shadowView.bounds, kPeekRadius, kPeekRadius, nullptr);
  shadowView.layer.shadowPath = shadowPath;
  CGPathRelease(shadowPath);
  const CGFloat x = NSMaxX(card) + MAX(4, (size.width - NSMaxX(card) - kPeekButton) / 2);
  const CGFloat top = size.height - kPeekTopInset - kPeekButton;
  closeButton.frame = NSMakeRect(x, top, kPeekButton, kPeekButton);
  expandButton.frame = NSMakeRect(x, top - kPeekButton - kPeekButtonGap, kPeekButton, kPeekButton);
}

NSButton* RoundButton(NSString* symbol, NSString* label, id buttonTarget, SEL action) {
  NSImage* image = [NSImage imageWithSystemSymbolName:symbol accessibilityDescription:label];
  image = [image imageWithSymbolConfiguration:[NSImageSymbolConfiguration configurationWithPointSize:13 weight:NSFontWeightSemibold]];
  FlarePeekRoundButton* button = [FlarePeekRoundButton buttonWithImage:image target:buttonTarget action:action];
  button.bordered = NO;
  button.focusRingType = NSFocusRingTypeExterior;
  button.imagePosition = NSImageOnly;
  button.contentTintColor = NSColor.whiteColor;
  button.wantsLayer = YES;
  button.layer.cornerRadius = kPeekButton / 2;
  button.layer.borderWidth = 0.5;
  button.layer.borderColor = [NSColor colorWithWhite:0.5 alpha:0.24].CGColor;
  button.layer.backgroundColor = [NSColor colorWithWhite:0.14 alpha:0.92].CGColor;
  button.layer.shadowColor = NSColor.blackColor.CGColor;
  button.layer.shadowOpacity = 0.25;
  button.layer.shadowRadius = 6;
  button.layer.shadowOffset = CGSizeMake(0, -2);
  button.toolTip = label;
  button.accessibilityLabel = label;
  return button;
}

// Card and shadow ease between `from` and `to` scale (about their centres) with Flare-themed ease-out.
void ScaleCard(CGFloat from, CGFloat to, NSTimeInterval duration) {
  for (CALayer* layer in [NSArray arrayWithObjects:cardView.layer, shadowView.layer, nil]) {
    CABasicAnimation* scale = [CABasicAnimation animationWithKeyPath:@"transform"];
    scale.fromValue = [NSValue valueWithCATransform3D:CATransform3DMakeScale(from, from, 1)];
    scale.toValue = [NSValue valueWithCATransform3D:CATransform3DMakeScale(to, to, 1)];
    scale.duration = duration;
    scale.timingFunction = [CAMediaTimingFunction functionWithControlPoints:0.16 :1 :0.3 :1];
    scale.fillMode = kCAFillModeForwards;
    scale.removedOnCompletion = NO;
    [layer addAnimation:scale forKey:@"flarePeekScale"];
  }
}

bool ReducedMotion() { return NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion; }

// The page is gone from view: the window closes it.
void FinishClose(unsigned generation) {
  if (!panel || generation != peekGeneration) return;
  Dismiss();
  if (peekBrowser) peekBrowser->GetHost()->CloseBrowser(true);
  else if (creating) closeWhenCreated = true;
  else Destroy();
}

// `animated` fades the panel out over 0.217 s ; shutdown and window closing skip the fade.
void BeginClose(bool animated) {
  if (!panel || closing) return;
  closing = true;
  const unsigned generation = peekGeneration;
  if (!animated || ReducedMotion() || !panel.isVisible) { FinishClose(generation); return; }
  [NSAnimationContext runAnimationGroup:^(NSAnimationContext* context) {
    context.duration = kPeekCloseDuration;
    context.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
    panel.animator.alphaValue = 0;
    ScaleCard(1, kPeekCloseScale, kPeekCloseDuration);
  } completionHandler:^{ FinishClose(generation); }];
}
}

@implementation FlarePeekPanel
- (BOOL)canBecomeKeyWindow { return YES; }
- (void)cancelOperation:(id)sender { if (finder.visible) [finder perform:"close"]; else FlarePeekClose(); }
// CEF's DoClose sends performClose: to the top-level window; a borderless panel has no close button, so the stock
// implementation would refuse and the page would never close. Close directly.
- (void)performClose:(id)sender { [self close]; }
@end

@implementation FlarePeekRoundButton
- (void)updateTrackingAreas {
  [super updateTrackingAreas];
  for (NSTrackingArea* area in self.trackingAreas) [self removeTrackingArea:area];
  [self addTrackingArea:[[NSTrackingArea alloc] initWithRect:self.bounds
      options:NSTrackingMouseEnteredAndExited | NSTrackingActiveAlways | NSTrackingInVisibleRect owner:self userInfo:nil]];
}
- (void)resetCursorRects { [self addCursorRect:self.bounds cursor:NSCursor.pointingHandCursor]; }
// The disc is layer-drawn and borderless, so the system ring is told its shape: a circle, drawn while the button has keyboard focus.
- (NSRect)focusRingMaskBounds { return self.bounds; }
- (void)drawFocusRingMask { [[NSBezierPath bezierPathWithOvalInRect:self.bounds] fill]; }
- (void)refreshFill:(BOOL)pressed {
  const CGFloat white = pressed ? 0.08 : (self.hovered ? 0.24 : 0.14);
  self.layer.backgroundColor = [NSColor colorWithWhite:white alpha:0.92].CGColor;
}
- (void)mouseEntered:(NSEvent*)event { self.hovered = YES; [self refreshFill:NO]; }
- (void)mouseExited:(NSEvent*)event { self.hovered = NO; [self refreshFill:NO]; }
- (void)mouseDown:(NSEvent*)event { [self refreshFill:YES]; [super mouseDown:event]; [self refreshFill:NO]; }
@end

@implementation FlarePeekRoot
- (BOOL)acceptsFirstMouse:(NSEvent*)event { return YES; }
- (void)mouseDown:(NSEvent*)event { FlarePeekClose(); }
@end

@implementation FlarePeekHost
// CEF adds the page view as this view's only subview; keep it filling the space.
- (void)resizeSubviewsWithOldSize:(NSSize)size {
  for (NSView* view in self.subviews) view.frame = self.bounds;
}
@end

@implementation FlarePeekTarget
- (BOOL)windowShouldClose:(NSWindow*)sender {
  if (closeAllowed) return YES;
  FlarePeekClose();
  return NO;
}
// Removing the page's parent view destroys the page, which ends in OnBeforeClose.
- (void)windowWillClose:(NSNotification*)notification {
  [hostView removeFromSuperview];
  hostView = nil;
}
- (void)close:(id)sender { FlarePeekClose(); }
- (void)openAsTab:(id)sender { FlarePeekOpenAsTabNow(); }
@end

// A Peek waiting for the one open over another window to finish closing (see FlarePeekOpen).
struct PendingPeek { CefRefPtr<CefBrowser> source; __weak NSWindow* window = nil; std::string url; FlarePeekOpenAsTab openAsTab = nullptr; };
static PendingPeek pendingOpen;
static void OpenPendingPeek() {
  PendingPeek next = pendingOpen;
  pendingOpen = PendingPeek();
  // Called from the closing Peek's teardown: the new one is created on the next turn of the main queue.
  dispatch_async(dispatch_get_main_queue(), ^{
    NSWindow* window = next.window;
    if (next.source && next.source->IsValid() && window) FlarePeekOpen(next.source, window, next.url, next.openAsTab);
  });
}

void FlarePeekOpen(CefRefPtr<CefBrowser> source, NSWindow* window, const std::string& url, FlarePeekOpenAsTab openAsTab) {
  CEF_REQUIRE_UI_THREAD();
  if (!source || !window || url.empty()) return;
  if (panel && closing) return;  // The previous Peek is fading out.
  if (panel && (peekBrowser || creating) && !closeWhenCreated && window != parentWindow) {
    // A Peek asked for over another window: the open one closes, and the new one opens over the window that asked.
    pendingOpen = {source, window, url, openAsTab};
    FlarePeekCloseThen(OpenPendingPeek);
    return;
  }
  if (panel && (peekBrowser || creating) && !closeWhenCreated) {
    // Replace the page in the open Peek rather than stacking previews.
    if (peekBrowser) { ShowPeekLoading(); peekBrowser->GetMainFrame()->LoadURL(url); }
    currentURL = url;
    [panel makeKeyAndOrderFront:nil];
    fprintf(stderr, "Flare: peek opened %s\n", url.c_str());
    return;
  }
  if (panel) return;  // The previous Peek is still closing.
  if (!peekClient) peekClient = new PeekClient();
  // The pointer moves onto Peek's panel without the page below ever seeing it leave, so the hovered link's address
  // bubble (the engine's status bubble) would stay up beside the card. Tell the page the pointer left.
  { CefMouseEvent leave; leave.x = 0; leave.y = 0; leave.modifiers = 0; source->GetHost()->SendMouseMoveEvent(leave, true); }
  parentWindow = window;
  openAsTabHandler = openAsTab;
  currentURL = url;
  target = [FlarePeekTarget new];
  peekGeneration++;
  closing = false;
  panel = [[FlarePeekPanel alloc] initWithContentRect:window.frame styleMask:NSWindowStyleMaskBorderless
                                            backing:NSBackingStoreBuffered defer:NO];
  panel.releasedWhenClosed = NO;
  panel.title = @"Peek";
  panel.delegate = target;
  panel.hidesOnDeactivate = NO;
  panel.floatingPanel = NO;
  panel.opaque = NO;
  panel.backgroundColor = NSColor.clearColor;
  panel.hasShadow = NO;

  FlarePeekRoot* root = [[FlarePeekRoot alloc] initWithFrame:NSMakeRect(0, 0, window.frame.size.width, window.frame.size.height)];
  root.wantsLayer = YES;
  root.layer.cornerRadius = kPeekWindowRadius;
  root.layer.masksToBounds = YES;
  panel.contentView = root;
  NSVisualEffectView* backdrop = [[NSVisualEffectView alloc] initWithFrame:root.bounds];
  backdrop.material = NSVisualEffectMaterialFullScreenUI;
  backdrop.blendingMode = NSVisualEffectBlendingModeBehindWindow;
  backdrop.state = NSVisualEffectStateActive;
  // A behind-window blur is drawn by the window server, which ignores the root layer's corner mask; this mask rounds it.
  backdrop.maskImage = [NSImage imageWithSize:NSMakeSize(kPeekWindowRadius * 2 + 1, kPeekWindowRadius * 2 + 1) flipped:NO
                                drawingHandler:^BOOL(NSRect rect) {
    [NSColor.blackColor setFill];
    [[NSBezierPath bezierPathWithRoundedRect:rect xRadius:kPeekWindowRadius yRadius:kPeekWindowRadius] fill];
    return YES;
  }];
  backdrop.maskImage.capInsets = NSEdgeInsetsMake(kPeekWindowRadius, kPeekWindowRadius, kPeekWindowRadius, kPeekWindowRadius);
  backdrop.maskImage.resizingMode = NSImageResizingModeStretch;
  NSView* tint = [[NSView alloc] initWithFrame:backdrop.bounds];
  tint.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  tint.wantsLayer = YES;
  tint.layer.backgroundColor = [NSColor colorWithWhite:0 alpha:kPeekDim].CGColor;
  [backdrop addSubview:tint];
  backdrop.alphaValue = kPeekBlur;
  dimView = backdrop;
  shadowView = [[NSView alloc] initWithFrame:PeekCard(root.bounds.size)];
  shadowView.wantsLayer = YES;
  shadowView.layer.cornerRadius = kPeekRadius;
  shadowView.layer.backgroundColor = NSColor.blackColor.CGColor;
  shadowView.layer.shadowColor = NSColor.blackColor.CGColor;
  shadowView.layer.shadowOpacity = kPeekShadowOpacity;
  shadowView.layer.shadowRadius = kPeekShadowRadius;
  shadowView.layer.shadowOffset = CGSizeMake(0, kPeekShadowOffset);
  cardView = [[NSView alloc] initWithFrame:PeekCard(root.bounds.size)];
  cardView.wantsLayer = YES;
  cardView.layer.cornerRadius = kPeekRadius;
  cardView.layer.masksToBounds = YES;
  cardView.layer.borderWidth = 0.5;
  // A mid-grey hairline reads on light and dark pages alike (a white one vanished on light pages).
  cardView.layer.borderColor = [NSColor colorWithWhite:0.5 alpha:0.22].CGColor;
  cardView.layer.cornerCurve = kCACornerCurveContinuous;
  FlarePeekHost* host = hostView = [[FlarePeekHost alloc] initWithFrame:cardView.bounds];
  host.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  [cardView addSubview:host];
  // Loading state over the blank card: a spinner and "Loading…" on the system window colour.
  statusView = [[NSView alloc] initWithFrame:cardView.bounds];
  statusView.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  statusView.wantsLayer = YES;
  statusView.layer.backgroundColor = NSColor.windowBackgroundColor.CGColor;
  NSTextField* statusLabel = [NSTextField labelWithString:@"Loading…"];
  statusLabel.font = [NSFont systemFontOfSize:13];
  statusLabel.textColor = NSColor.secondaryLabelColor;
  statusLabel.alignment = NSTextAlignmentCenter;
  statusLabel.frame = NSMakeRect(0, NSMidY(cardView.bounds) - 28, cardView.bounds.size.width, 18);
  statusLabel.autoresizingMask = NSViewWidthSizable | NSViewMinYMargin | NSViewMaxYMargin;
  statusSpinner = [[NSProgressIndicator alloc] initWithFrame:NSMakeRect(NSMidX(cardView.bounds) - 10, NSMidY(cardView.bounds) + 2, 20, 20)];
  statusSpinner.style = NSProgressIndicatorStyleSpinning;
  statusSpinner.indeterminate = YES;
  statusSpinner.autoresizingMask = NSViewMinXMargin | NSViewMaxXMargin | NSViewMinYMargin | NSViewMaxYMargin;
  statusView.accessibilityLabel = @"Loading the preview";
  for (NSView* view in @[statusSpinner, statusLabel]) [statusView addSubview:view];
  [cardView addSubview:statusView];
  ShowPeekLoading();
  closeButton = RoundButton(@"xmark", @"Close Peek", target, @selector(close:));
  expandButton = RoundButton(@"arrow.up.left.and.arrow.down.right", @"Open as Tab", target, @selector(openAsTab:));
  for (NSView* view in @[dimView, shadowView, cardView, closeButton, expandButton]) [root addSubview:view];
  LayoutPeek();
  finder = [[FlarePanelFinder alloc] initWithBrowser:[]() -> CefRefPtr<CefBrowser> { return peekBrowser; }];
  [finder embedIn:cardView topInset:8];
  FlarePanelFinderRegister(panel, finder);
  [window addChildWindow:panel ordered:NSWindowAbove];
  // Peek belongs to its window; closing the window closes it, and resizing it resizes Peek with it.
  parentClosing = [NSNotificationCenter.defaultCenter addObserverForName:NSWindowWillCloseNotification object:window
                                                                   queue:nil usingBlock:^(NSNotification*) { BeginClose(false); }];
  parentResizing = [NSNotificationCenter.defaultCenter addObserverForName:NSWindowDidResizeNotification object:window
                                                                    queue:nil usingBlock:^(NSNotification*) { LayoutPeek(); }];
  if (!ReducedMotion()) {
    panel.alphaValue = 0;
    [panel makeKeyAndOrderFront:nil];
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext* context) {
      context.duration = kPeekOpenDuration;
      context.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
      panel.animator.alphaValue = 1;
      ScaleCard(kPeekOpenScale, 1, kPeekOpenDuration);
    }];
  }
  [panel makeKeyAndOrderFront:nil];

  CefWindowInfo info;
  info.SetAsChild((__bridge void*)host, CefRect(0, 0, (int)host.bounds.size.width, (int)host.bounds.size.height));
  info.runtime_style = CEF_RUNTIME_STYLE_ALLOY;
  CefBrowserSettings settings;
  creating = true;
  if (!CefBrowserHost::CreateBrowser(info, peekClient, url, settings, nullptr, source->GetHost()->GetRequestContext())) {
    creating = false;
    fprintf(stderr, "Flare: peek could not be created\n");
    Destroy();
    return;
  }
  fprintf(stderr, "Flare: peek opened %s\n", url.c_str());
}

bool FlarePeekIsOpen() { return panel != nil; }

void FlarePeekClose() { BeginClose(true); }

bool FlarePeekOpenAsTabNow() {
  if (!panel || closing || !peekBrowser || currentURL.empty()) return false;
  NSWindow* window = parentWindow;
  std::string url = currentURL;
  auto handler = openAsTabHandler;
  FlarePeekClose();
  if (handler && window) handler(window, url);
  return true;
}

bool FlarePeekCloseThen(void (*done)()) {
  if (!panel) return false;
  afterClose = done;
  BeginClose(false);
  return true;
}

void FlarePeekReportStatus() {
  if (panel && (peekBrowser || creating)) fprintf(stderr, "Flare: peek open %s\n", currentURL.c_str());
  else fprintf(stderr, "Flare: peek none\n");
}
