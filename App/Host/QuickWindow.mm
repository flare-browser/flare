// Quick Window for the Chromium preview. Each window is a floating panel with an Alloy-style CEF browser (as Peek uses)
// sharing its source page's request context. The layout owns the decisions (when a window is due, what the Archive keeps);
// this file draws the window and closes pages.
#import <Cocoa/Cocoa.h>
#import <QuartzCore/QuartzCore.h>
#include "include/cef_browser.h"
#include "include/cef_client.h"
#include "include/cef_keyboard_handler.h"
#include "include/wrapper/cef_helpers.h"
#include "QuickWindow.h"
#import "PanelFind.h"
#include "PageDevTools.h"
#import "PanelThemeBridge.h"
#include "include/cef_find_handler.h"

@class FlareLittleWindow;

namespace {
NSMutableArray<FlareLittleWindow*>* littleWindows;
FlareQuickWindowHooks littleHooks{};
void (*afterClose)() = nullptr;
NSTimer* sweepTimer;
double Now() { return NSDate.date.timeIntervalSince1970; }
// Flare's empty launcher opens at a fixed 560 x 420 OUTER frame, centred on the main screen (stepped 28 pt per further open
// window), with its address field focused, and fades in over 0.117 s (6 frames); it grows to the page content size once a page loads. A window opened with a URL starts at page size (520 x 640 content).
constexpr CGFloat kLauncherWidth = 560, kLauncherHeight = 420;
constexpr CGFloat kPageWidth = 520, kPageHeight = 640;
constexpr NSTimeInterval kLittleOpenDuration = 0.117;
}

// The Space theme over Quick Window's frosted material: the theme's colours as a top-to-bottom wash, then the black or white
// scrim that keeps text readable on it. Both are layers of one view that never takes a click or an accessibility focus.
@interface FlareLittleTint : NSView
- (void)applyColors:(NSArray<NSColor*>*)colors alpha:(double)alpha scrim:(double)scrim dark:(BOOL)dark;
@end
@implementation FlareLittleTint {
  CAGradientLayer* _wash;
  CALayer* _scrim;
}
- (instancetype)initWithFrame:(NSRect)frame {
  if ((self = [super initWithFrame:frame])) {
    self.wantsLayer = YES;
    self.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    _wash = [CAGradientLayer layer];
    _wash.startPoint = CGPointMake(0.5, 1); _wash.endPoint = CGPointMake(0.5, 0);
    _scrim = [CALayer layer];
    [self.layer addSublayer:_wash];
    [self.layer addSublayer:_scrim];
  }
  return self;
}
- (NSView*)hitTest:(NSPoint)point { return nil; }
- (BOOL)isAccessibilityElement { return NO; }
- (void)layout {
  [super layout];
  [CATransaction begin];
  [CATransaction setDisableActions:YES];
  _wash.frame = self.bounds; _scrim.frame = self.bounds;
  [CATransaction commit];
}
- (void)applyColors:(NSArray<NSColor*>*)colors alpha:(double)alpha scrim:(double)scrim dark:(BOOL)dark {
  [CATransaction begin];
  [CATransaction setDisableActions:YES];
  NSMutableArray* cg = [NSMutableArray array];
  for (NSColor* color in colors) [cg addObject:(__bridge id)[color colorWithAlphaComponent:alpha].CGColor];
  // One colour is a flat wash: the gradient needs two stops.
  if (cg.count == 1) [cg addObject:cg[0]];
  _wash.colors = cg.count ? cg : nil;
  _scrim.backgroundColor = scrim > 0 ? [(dark ? NSColor.blackColor : NSColor.whiteColor) colorWithAlphaComponent:scrim].CGColor : nil;
  [CATransaction commit];
}
@end

class LittleClient;
@interface FlareLittleWindow : NSObject <NSWindowDelegate, NSTextFieldDelegate> {
 @public
  CefRefPtr<CefBrowser> browser;
  CefRefPtr<CefRequestContext> context;
  CefRefPtr<LittleClient> client;
}
@property(nonatomic, strong) NSPanel* panel;
@property(nonatomic, strong) NSView* host;
@property(nonatomic, strong) NSTextField* titleLabel;
@property(nonatomic, strong) NSTextField* hostLabel;
@property(nonatomic, strong) NSTextField* address;
// Why the last address could not be opened, under the field; empty while there is nothing to say.
@property(nonatomic, strong) NSTextField* addressProblem;
@property(nonatomic, strong) NSButton* openButton;
// The launcher's command-bar content: a search mark, the field, a hairline and the key hints under it.
@property(nonatomic, strong) NSView* launcher;
// The Space theme's wash over the content and over the transparent title bar strip (nil strip when there is none).
@property(nonatomic, strong) FlareLittleTint* contentTint;
@property(nonatomic, strong) FlareLittleTint* titleTint;
// Flare's find bar over this window's page.
@property(nonatomic, strong) FlarePanelFinder* finder;
@property(nonatomic, copy) NSString* url;
@property(nonatomic, copy) NSString* title;
@property(nonatomic) double lastUsed;
@property(nonatomic) BOOL creating, closing, closeWhenCreated;
// Set by DoClose: the panel close that follows is CEF's own and must go through (CefLifeSpanHandler::DoClose).
@property(nonatomic) BOOL closeAllowed;
- (instancetype)initWithContext:(CefRefPtr<CefRequestContext>)context;
- (void)loadAddress:(NSString*)url;
- (void)applyTheme;
- (void)useLauncherSize;
- (void)closeArchiving:(BOOL)archive;
- (void)finish;
- (void)pageChanged;
@end

class LittleClient : public CefClient, public CefLifeSpanHandler, public CefDisplayHandler, public CefLoadHandler,
                     public CefKeyboardHandler, public CefFindHandler {
 public:
  explicit LittleClient(FlareLittleWindow* window) : window_(window) {}
  CefRefPtr<CefKeyboardHandler> GetKeyboardHandler() override { return this; }
  CefRefPtr<CefFindHandler> GetFindHandler() override { return this; }
  void OnFindResult(CefRefPtr<CefBrowser>, int, int count, const CefRect&, int activeMatchOrdinal, bool finalUpdate) override {
    [window_.finder result:count ordinal:activeMatchOrdinal final:finalUpdate];
  }
  // A page that leaves Escape unhandled closes its window, like Peek.
  bool OnKeyEvent(CefRefPtr<CefBrowser>, const CefKeyEvent& event, CefEventHandle) override {
    if (event.type != KEYEVENT_RAWKEYDOWN || event.windows_key_code != 0x1B) return false;
    FlareLittleWindow* window = window_;
    // Escape closes the find bar first, as in Chrome; with none open it closes the window.
    dispatch_async(dispatch_get_main_queue(), ^{ if (window.finder.visible) [window.finder perform:"close"]; else [window closeArchiving:YES]; });
    return true;
  }
  CefRefPtr<CefLifeSpanHandler> GetLifeSpanHandler() override { return this; }
  CefRefPtr<CefDisplayHandler> GetDisplayHandler() override { return this; }
  CefRefPtr<CefLoadHandler> GetLoadHandler() override { return this; }
  void OnAfterCreated(CefRefPtr<CefBrowser> browser) override {
    CEF_REQUIRE_UI_THREAD();
    FlareLittleWindow* window = window_;
    if (!window) return;
    window.creating = NO;
    window->browser = browser;
    if (window.closeWhenCreated) browser->GetHost()->CloseBrowser(true);
  }
  bool DoClose(CefRefPtr<CefBrowser>) override {
    window_.closeAllowed = YES;
    return false;
  }
  void OnBeforeClose(CefRefPtr<CefBrowser> browser) override {
    CEF_REQUIRE_UI_THREAD();
    FlareLittleWindow* window = window_;
    if (window && window->browser && window->browser->IsSame(browser)) window->browser = nullptr;
    // As Peek does: a DevTools call still waiting (find's selection, ⌘E) must not keep the closed page alive until quit.
    FlareDevToolsBrowserClosed(browser->GetIdentifier());
    [window finish];
  }
  // A link that asks for a new window stays in this one.
  bool OnBeforePopup(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame>, int, const CefString& url, const CefString&,
                     WindowOpenDisposition, bool, const CefPopupFeatures&, CefWindowInfo&, CefRefPtr<CefClient>&,
                     CefBrowserSettings&, CefRefPtr<CefDictionaryValue>&, bool*) override {
    if (!url.empty()) browser->GetMainFrame()->LoadURL(url);
    return true;
  }
  void OnTitleChange(CefRefPtr<CefBrowser>, const CefString& title) override {
    FlareLittleWindow* window = window_;
    if (title.empty()) return;
    window.title = [NSString stringWithUTF8String:title.ToString().c_str()] ?: @"";
    [window pageChanged];
  }
  void OnAddressChange(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame> frame, const CefString& url) override {
    if (!frame->IsMain()) return;
    FlareLittleWindow* window = window_;
    window.url = [NSString stringWithUTF8String:url.ToString().c_str()] ?: @"";
    [window pageChanged];
  }
  void OnLoadEnd(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame> frame, int status) override {
    if (frame->IsMain()) fprintf(stderr, "Flare: quick window loaded %s, HTTP %d\n", frame->GetURL().ToString().c_str(), status);
  }
  void Detach() { window_ = nil; }
 private:
  __weak FlareLittleWindow* window_;
  IMPLEMENT_REFCOUNTING(LittleClient);
};

@implementation FlareLittleWindow
- (instancetype)initWithContext:(CefRefPtr<CefRequestContext>)requestContext {
  if ((self = [super init])) {
    context = requestContext;
    client = new LittleClient(self);
    self.lastUsed = Now();
    self.url = @""; self.title = @"";
    NSPanel* panel = [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, kPageWidth, kPageHeight)
                                                styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskResizable
                                                  backing:NSBackingStoreBuffered defer:NO];
    panel.title = @"Quick Window";
    // Launcher styling: no visible title bar or title, only the close button, draggable from its background.
    panel.titlebarAppearsTransparent = YES;
    panel.titleVisibility = NSWindowTitleHidden;
    panel.movableByWindowBackground = YES;
    [panel standardWindowButton:NSWindowMiniaturizeButton].hidden = YES;
    [panel standardWindowButton:NSWindowZoomButton].hidden = YES;
    panel.releasedWhenClosed = NO;
    panel.level = NSFloatingWindowLevel;
    panel.hidesOnDeactivate = NO;
    panel.minSize = NSMakeSize(360, 300);
    panel.delegate = self;
    // Back, Reload, Copy Link and Open in Flare follow reading order inside the panel (the page is the last stop).
    panel.autorecalculatesKeyViewLoop = YES;
    self.panel = panel;
    NSRect screen = NSScreen.mainScreen.visibleFrame;
    const CGFloat step = 28.0 * (CGFloat)(littleWindows.count % 6);
    [panel setFrameOrigin:NSMakePoint(NSMaxX(screen) - panel.frame.size.width - 24 - step, NSMaxY(screen) - panel.frame.size.height - 24 - step)];
    NSView* content = panel.contentView;
    const NSRect bounds = content.bounds;
    const CGFloat bar = 40;
    NSView* header = [[NSView alloc] initWithFrame:NSMakeRect(0, bounds.size.height - bar, bounds.size.width, bar)];
    header.autoresizingMask = NSViewWidthSizable | NSViewMinYMargin;
    // Back and Reload are quiet symbol buttons (28 pt targets); the labels stay as accessibility names and tooltips.
    auto symbolButton = [&](NSString* symbol, NSString* label, SEL action) {
      NSImage* image = [NSImage imageWithSystemSymbolName:symbol accessibilityDescription:label];
      NSButton* button = [NSButton buttonWithImage:image target:self action:action];
      button.bezelStyle = NSBezelStyleTexturedRounded; button.bordered = NO; button.imagePosition = NSImageOnly;
      button.toolTip = label; button.accessibilityLabel = label;
      return button;
    };
    NSButton* back = symbolButton(@"chevron.left", @"Back", @selector(goBack:));
    back.frame = NSMakeRect(8, 6, 30, 28); back.autoresizingMask = NSViewMaxXMargin;
    NSButton* reload = symbolButton(@"arrow.clockwise", @"Reload", @selector(reload:));
    reload.frame = NSMakeRect(40, 6, 30, 28); reload.autoresizingMask = NSViewMaxXMargin;
    // Quick Window's header: the address is the centre of one line, Copy Link is a quiet link symbol, and the one labelled
    // action ("Open in Flare" with its key) sits at the right.
    NSButton* copy = symbolButton(@"link", @"Copy Link", @selector(copyLink:));
    copy.frame = NSMakeRect(bounds.size.width - 176, 6, 30, 28); copy.autoresizingMask = NSViewMinXMargin;
    self.openButton = [NSButton buttonWithTitle:@"Open in Flare  \u2318O" target:self action:@selector(openInFlare:)];
    self.openButton.bezelStyle = NSBezelStyleRounded; self.openButton.controlSize = NSControlSizeSmall; self.openButton.font = [NSFont systemFontOfSize:11.5];
    self.openButton.frame = NSMakeRect(bounds.size.width - 140, 6, 132, 28); self.openButton.autoresizingMask = NSViewMinXMargin;
    self.openButton.keyEquivalent = @"o"; self.openButton.keyEquivalentModifierMask = NSEventModifierFlagCommand;
    self.titleLabel = [NSTextField labelWithString:@""];
    self.titleLabel.font = [NSFont systemFontOfSize:12 weight:NSFontWeightSemibold];
    self.titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    self.titleLabel.frame = NSMakeRect(80, 20, bounds.size.width - 306, 16); self.titleLabel.autoresizingMask = NSViewWidthSizable;
    self.titleLabel.hidden = YES;  // the title stays as the host label's tooltip; the header is one line
    self.hostLabel = [NSTextField labelWithString:@""];
    self.hostLabel.font = [NSFont systemFontOfSize:13 weight:NSFontWeightMedium];
    self.hostLabel.alignment = NSTextAlignmentCenter;
    self.hostLabel.textColor = NSColor.labelColor;
    self.hostLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    self.hostLabel.frame = NSMakeRect(80, 11, bounds.size.width - 262, 18); self.hostLabel.autoresizingMask = NSViewWidthSizable;
    for (NSView* view in @[back, reload, self.titleLabel, self.hostLabel, copy, self.openButton]) [header addSubview:view];
    // Frosted background under the launcher and the header (the page's own view covers it once a page loads).
    NSVisualEffectView* frost = [[NSVisualEffectView alloc] initWithFrame:bounds];
    // Popover material, not the HUD one: HUD is always dark while the labels (secondaryLabelColor) follow the system, so
    // light mode drew grey on near-black. This one is a soft blur in the window's own light or dark appearance.
    frost.material = NSVisualEffectMaterialPopover; frost.blendingMode = NSVisualEffectBlendingModeBehindWindow;
    frost.state = NSVisualEffectStateActive; frost.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [content addSubview:frost];
    self.contentTint = [[FlareLittleTint alloc] initWithFrame:bounds];
    [content addSubview:self.contentTint];
    // The transparent title bar is outside the content view, so it showed the solid window colour while the rest was
    // frosted. Give it the same material, under the content view, so the whole window is one surface.
    if (NSView* themeFrame = content.superview) {
      const CGFloat strip = themeFrame.bounds.size.height - NSMaxY(content.frame);
      NSVisualEffectView* titleFrost = [[NSVisualEffectView alloc] initWithFrame:NSMakeRect(0, themeFrame.bounds.size.height - strip, themeFrame.bounds.size.width, strip)];
      titleFrost.material = NSVisualEffectMaterialPopover; titleFrost.blendingMode = NSVisualEffectBlendingModeBehindWindow;
      titleFrost.state = NSVisualEffectStateActive; titleFrost.autoresizingMask = NSViewWidthSizable | NSViewMinYMargin;
      [themeFrame addSubview:titleFrost positioned:NSWindowBelow relativeTo:content];
      self.titleTint = [[FlareLittleTint alloc] initWithFrame:titleFrost.frame];
      self.titleTint.autoresizingMask = NSViewWidthSizable | NSViewMinYMargin;
      [themeFrame addSubview:self.titleTint positioned:NSWindowAbove relativeTo:titleFrost];
    }
    // Command-bar content: [search mark][field] over a hairline, then the keys the field answers to.
    NSView* launcher = self.launcher = [[NSView alloc] initWithFrame:bounds];
    launcher.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    const CGFloat fieldTop = bounds.size.height - 72;
    NSImageView* mark = [NSImageView imageViewWithImage:[[NSImage imageWithSystemSymbolName:@"magnifyingglass" accessibilityDescription:nil]
        imageWithSymbolConfiguration:[NSImageSymbolConfiguration configurationWithPointSize:16 weight:NSFontWeightMedium]]];
    mark.contentTintColor = NSColor.secondaryLabelColor;
    mark.frame = NSMakeRect(20, fieldTop + 14, 22, 22); mark.autoresizingMask = NSViewMinYMargin;
    self.address = [[NSTextField alloc] initWithFrame:NSMakeRect(50, fieldTop + 12, bounds.size.width - 70, 26)];
    self.address.bordered = NO; self.address.drawsBackground = NO;
    // The system focus ring stays: it is the only keyboard-focus indication on the launcher's primary control.
    self.address.focusRingType = NSFocusRingTypeDefault;
    self.address.font = [NSFont systemFontOfSize:17];
    self.address.placeholderString = @"Search or enter address";
    self.address.autoresizingMask = NSViewWidthSizable | NSViewMinYMargin;
    self.address.delegate = self;
    self.address.target = self; self.address.action = @selector(submitAddress:);
    self.address.accessibilityLabel = @"Quick Window address";
    NSBox* rule = [[NSBox alloc] initWithFrame:NSMakeRect(0, fieldTop - 1, bounds.size.width, 1)];
    rule.boxType = NSBoxSeparator; rule.autoresizingMask = NSViewWidthSizable | NSViewMinYMargin;
    // Hints (secondary label: 4.5:1 or better in both appearances).
    CGFloat hintY = fieldTop - 40;
    for (NSArray<NSString*>* hint in @[@[@"return", @"Open the address or search the web"]]) {
      NSTextField* key = [NSTextField labelWithString:hint[0]];
      key.font = [NSFont systemFontOfSize:11 weight:NSFontWeightMedium]; key.textColor = NSColor.secondaryLabelColor;
      key.frame = NSMakeRect(24, hintY, 52, 16); key.autoresizingMask = NSViewMinYMargin;
      NSTextField* text = [NSTextField labelWithString:hint[1]];
      text.font = [NSFont systemFontOfSize:13]; text.textColor = NSColor.secondaryLabelColor;
      text.frame = NSMakeRect(80, hintY - 1, bounds.size.width - 100, 18); text.autoresizingMask = NSViewWidthSizable | NSViewMinYMargin;
      for (NSView* view in @[key, text]) { [launcher addSubview:view]; }
      hintY -= 28;
    }
    self.addressProblem = [NSTextField labelWithString:@""];
    self.addressProblem.font = [NSFont systemFontOfSize:12];
    self.addressProblem.textColor = NSColor.systemRedColor;
    self.addressProblem.lineBreakMode = NSLineBreakByTruncatingTail;
    self.addressProblem.frame = NSMakeRect(24, fieldTop - 22, bounds.size.width - 48, 16);
    self.addressProblem.autoresizingMask = NSViewWidthSizable | NSViewMinYMargin;
    self.addressProblem.hidden = YES;
    for (NSView* view in @[mark, self.address, rule, self.addressProblem]) [launcher addSubview:view];
    [content addSubview:header];
    [content addSubview:launcher];
    header.hidden = YES;
    header.identifier = @"littleHeader";
    [self applyTheme];
  }
  return self;
}
// Quick Window follows the active Space's theme, not the system appearance: the window takes the appearance that reads on the
// theme (so labels, hints and the bezel buttons follow), and the theme's colours and scrim sit over the frosted material.
// Without a theme (private window, Monochrome) it keeps the system's own popover look.
- (void)applyTheme {
  double surface[FlarePanelThemeSurfaceLength] = {0};
  if (!FlarePanelThemeSurfaceCurrent(surface, FlarePanelThemeSurfaceLength)) return;
  const int count = MIN(3, MAX(0, (int)surface[1]));
  const BOOL dark = surface[0] > 0.5;
  NSMutableArray<NSColor*>* colors = [NSMutableArray array];
  for (int i = 0; i < count; i++)
    [colors addObject:[NSColor colorWithSRGBRed:surface[4 + i * 3] green:surface[5 + i * 3] blue:surface[6 + i * 3] alpha:1]];
  self.panel.appearance = count == 0 ? nil : [NSAppearance appearanceNamed:dark ? NSAppearanceNameDarkAqua : NSAppearanceNameAqua];
  [self.contentTint applyColors:colors alpha:surface[2] scrim:surface[3] dark:dark];
  // The strip is a few points tall: it takes the top colour so it meets the top of the content wash.
  [self.titleTint applyColors:(colors.count ? @[colors[0]] : @[]) alpha:surface[2] scrim:surface[3] dark:dark];
}
// The empty window is the launcher size, anchored at the same top-right corner the page-size window would use.
- (void)useLauncherSize {
  const NSRect screen = (NSScreen.mainScreen ?: NSScreen.screens.firstObject).visibleFrame;
  const CGFloat step = 28.0 * (CGFloat)(littleWindows.count % 6);
  const NSSize size = NSMakeSize(kLauncherWidth, kLauncherHeight);
  const NSRect frame = NSMakeRect(NSMidX(screen) - size.width / 2 + step, NSMidY(screen) - size.height / 2 - step, size.width, size.height);
  [self.panel setFrame:frame display:NO];
}
- (NSView*)header { for (NSView* view in self.panel.contentView.subviews) if ([view.identifier isEqual:@"littleHeader"]) return view; return nil; }
- (void)goBack:(id)sender { if (browser && browser->CanGoBack()) browser->GoBack(); }
- (void)reload:(id)sender { if (browser) browser->Reload(); }
- (void)copyLink:(id)sender {
  NSURLComponents* parts = [NSURLComponents componentsWithString:self.url];
  parts.user = nil; parts.password = nil;
  if (!parts.URL) return;
  [NSPasteboard.generalPasteboard clearContents];
  [NSPasteboard.generalPasteboard setString:parts.URL.absoluteString forType:NSPasteboardTypeString];
}
- (void)openInFlare:(id)sender {
  if (!self.url.length || !littleHooks.openInFlare) return;
  littleHooks.openInFlare(self.url.UTF8String);
  [self closeArchiving:NO];
}
- (void)submitAddress:(id)sender {
  if (!littleHooks.resolve) return;
  std::string address = littleHooks.resolve(self.address.stringValue.UTF8String);
  if (address.empty()) {
    NSBeep();
    // Say why, in words, under the field; typing again clears it.
    NSString* problem = self.address.stringValue.length ? @"Couldn’t open that address. Enter a web address or search terms."
                                                          : @"Enter a web address or search terms.";
    self.addressProblem.stringValue = problem; self.addressProblem.hidden = NO;
    self.address.accessibilityHelp = problem;
    NSAccessibilityPostNotificationWithUserInfo(self.address, NSAccessibilityAnnouncementRequestedNotification,
        @{NSAccessibilityAnnouncementKey: problem, NSAccessibilityPriorityKey: @(NSAccessibilityPriorityHigh)});
    return;
  }
  self.addressProblem.hidden = YES;
  [self loadAddress:[NSString stringWithUTF8String:address.c_str()]];
}
- (void)controlTextDidChange:(NSNotification*)notification {
  if (notification.object == self.address && !self.addressProblem.hidden) { self.addressProblem.hidden = YES; self.address.accessibilityHelp = nil; }
}
- (void)pageChanged {
  self.titleLabel.stringValue = self.title.length ? self.title : self.url;
  NSURL* parsed = [NSURL URLWithString:self.url];
  // Without a title the title line already shows the address: the host line then shows the host, or nothing, never a repeat.
  self.hostLabel.stringValue = parsed.host ?: (self.title.length ? self.url : @"");
  // Both lines truncate at the panel's width: the full text is in the tooltip.
  self.titleLabel.toolTip = self.titleLabel.stringValue;
  self.hostLabel.toolTip = self.url.length ? [NSString stringWithFormat:@"%@\n%@", self.titleLabel.stringValue, self.url] : nil;
  self.openButton.enabled = self.url.length > 0;
}
- (void)loadAddress:(NSString*)address {
  self.url = address;
  if (self.panel.contentView.bounds.size.height < kPageHeight - 1) {
    // A page replaces the launcher: grow to the page size, keeping the top-right corner.
    NSRect frame = self.panel.frame;
    const NSRect target = [self.panel frameRectForContentRect:NSMakeRect(0, 0, kPageWidth, kPageHeight)];
    frame.origin.x += frame.size.width - target.size.width;
    frame.origin.y += frame.size.height - target.size.height;
    frame.size = target.size;
    [self.panel setFrame:frame display:NO];
  }
  [self header].hidden = NO;
  self.launcher.hidden = YES;
  NSView* content = self.panel.contentView;
  const CGFloat bar = 40;
  NSView* view = self.host = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, content.bounds.size.width, content.bounds.size.height - bar)];
  view.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  [content addSubview:view];
  if (!self.finder) {
    __weak FlareLittleWindow* weakSelf = self;
    self.finder = [[FlarePanelFinder alloc] initWithBrowser:[weakSelf]() -> CefRefPtr<CefBrowser> { FlareLittleWindow* window = weakSelf; return window ? window->browser : nullptr; }];
    [self.finder embedIn:content topInset:bar];
    FlarePanelFinderRegister(self.panel, self.finder);
  }
  [self pageChanged];
  CefWindowInfo info;
  info.SetAsChild((__bridge void*)view, CefRect(0, 0, (int)view.bounds.size.width, (int)view.bounds.size.height));
  info.runtime_style = CEF_RUNTIME_STYLE_ALLOY;
  CefBrowserSettings settings;
  self.creating = YES;
  if (!CefBrowserHost::CreateBrowser(info, client, address.UTF8String, settings, nullptr, context)) {
    self.creating = NO;
    fprintf(stderr, "Flare: quick window page could not be created\n");
    [self closeArchiving:NO];
    return;
  }
  fprintf(stderr, "Flare: quick window opened %s\n", address.UTF8String);
}
- (void)closeArchiving:(BOOL)archive {
  if (self.closing) return;
  self.closing = YES;
  if (archive && self.url.length && littleHooks.archive) littleHooks.archive(self.url.UTF8String, self.title.UTF8String ?: "", self.lastUsed);
  [self.panel orderOut:nil];
  if (browser) browser->GetHost()->CloseBrowser(true);
  else if (self.creating) self.closeWhenCreated = YES;
  else [self finish];
}
// The page is gone (or never existed): the window can go.
- (void)finish {
  if (![littleWindows containsObject:self]) return;
  self.closing = YES;
  client->Detach();
  if (self.finder) { FlarePanelFinderRegister(self.panel, nil); [self.finder invalidate]; self.finder = nil; }
  [self.host removeFromSuperview];
  self.panel.delegate = nil;
  [self.panel close];
  [littleWindows removeObject:self];
  fprintf(stderr, "Flare: quick window closed\n");
  if (littleWindows.count == 0) {
    [sweepTimer invalidate]; sweepTimer = nil;
    if (auto done = afterClose) { afterClose = nullptr; done(); }
  }
}
- (BOOL)windowShouldClose:(NSWindow*)sender {
  if (self.closeAllowed) return YES;
  [self closeArchiving:YES];
  return NO;
}
// Removing the page's parent view destroys the page, which ends in OnBeforeClose.
- (void)windowWillClose:(NSNotification*)notification {
  [self.host removeFromSuperview];
  self.host = nil;
}
- (void)windowDidResignKey:(NSNotification*)notification { self.lastUsed = Now(); }
// A Space switch in a browser window, then a click here: pick up the theme it left active.
- (void)windowDidBecomeKey:(NSNotification*)notification { self.lastUsed = Now(); [self applyTheme]; }
@end

void FlareQuickWindowOpen(CefRefPtr<CefRequestContext> context, const std::string& url, const FlareQuickWindowHooks& hooks, bool activate) {
  CEF_REQUIRE_UI_THREAD();
  if (!context) context = CefRequestContext::GetGlobalContext();
  if (littleWindows.count >= 12) { fprintf(stderr, "Flare: too many Quick Windows\n"); return; }
  littleHooks = hooks;
  if (!littleWindows) littleWindows = [NSMutableArray array];
  FlareLittleWindow* window = [[FlareLittleWindow alloc] initWithContext:context];
  [littleWindows addObject:window];
  if (!sweepTimer) {
    sweepTimer = [NSTimer scheduledTimerWithTimeInterval:60 repeats:YES block:^(NSTimer*) { FlareQuickWindowSweep(Now()); }];
    sweepTimer.tolerance = 10;
  }
  if (url.empty()) [window useLauncherSize];
  if (activate) [NSApp activateIgnoringOtherApps:YES];
  const BOOL fade = !NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion;
  // Fades in while settling down 10 pt (guess; the opening is 6 frames, 0.117 s, curve not measured).
  const NSRect settled = window.panel.frame;
  if (fade) {
    window.panel.alphaValue = 0;
    [window.panel setFrame:NSOffsetRect(settled, 0, 10) display:NO];
  }
  [window.panel makeKeyAndOrderFront:nil];
  if (fade) {
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext* context) {
      context.duration = kLittleOpenDuration;
      context.timingFunction = [CAMediaTimingFunction functionWithControlPoints:0.16 :1 :0.3 :1];
      window.panel.animator.alphaValue = 1;
      [window.panel.animator setFrame:settled display:YES];
    }];
  }
  if (url.empty()) { fprintf(stderr, "Flare: quick window opened empty\n"); [window.panel makeFirstResponder:window.address]; }
  else [window loadAddress:[NSString stringWithUTF8String:url.c_str()]];
}
size_t FlareQuickWindowCount() { return littleWindows.count; }
bool FlareQuickWindowCloseFront() {
  FlareLittleWindow* front = nil;
  for (FlareLittleWindow* window in littleWindows) if (!window.closing) front = window;
  if (!front) return false;
  [front closeArchiving:YES];
  return true;
}
void FlareQuickWindowCloseAll() {
  for (FlareLittleWindow* window in [littleWindows copy]) [window closeArchiving:YES];
}
size_t FlareQuickWindowSweep(double now) {
  size_t closed = 0;
  for (FlareLittleWindow* window in [littleWindows copy]) {
    // The key window counts as in use only while Flare is the active app: a Quick Window left in front when the person moved
    // to another app stays Flare's key window, and would otherwise never be archived.
    const bool inUse = window.panel.isKeyWindow && NSApp.isActive;
    if (window.closing || inUse || !littleHooks.due || !littleHooks.due(window.lastUsed, now)) continue;
    [window closeArchiving:YES];
    closed++;
  }
  return closed;
}
bool FlareQuickWindowCloseThen(void (*done)()) {
  if (littleWindows.count == 0) return false;
  afterClose = done;
  FlareQuickWindowCloseAll();
  return true;
}
bool FlareQuickWindowOwnsWindow(NSWindow* window) {
  for (FlareLittleWindow* little in littleWindows) if (little.panel == window) return true;
  return false;
}
void FlareQuickWindowReportStatus() {
  if (littleWindows.count == 0) { fprintf(stderr, "Flare: quick window none\n"); return; }
  for (FlareLittleWindow* window in littleWindows)
    fprintf(stderr, "Flare: quick window open %lu %s\n", (unsigned long)littleWindows.count, window.url.length ? window.url.UTF8String : "(empty)");
}
