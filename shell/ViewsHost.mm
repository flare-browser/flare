#import <Cocoa/Cocoa.h>
#include "EngineABI.h"
#include <map>
#include "ViewsHost.h"
#include "include/cef_command_line.h"
#include "include/views/cef_box_layout.h"
#include "include/views/cef_browser_view.h"
#include "include/views/cef_browser_view_delegate.h"
#include "include/views/cef_panel.h"
#include "include/views/cef_panel_delegate.h"
#include "include/views/cef_window.h"
#include "include/views/cef_window_delegate.h"
#include "include/wrapper/cef_helpers.h"

namespace {
// The leading panel only reserves room; Flare's AppKit sidebar is drawn over it.
class SidebarSlot : public CefPanelDelegate {
 public:
  int width = 240;
  CefSize GetPreferredSize(CefRefPtr<CefView>) override { return CefSize(width, 1); }
  CefSize GetMinimumSize(CefRefPtr<CefView>) override { return CefSize(width, 1); }
 private:
  IMPLEMENT_REFCOUNTING(SidebarSlot);
};

class PageDelegate : public CefBrowserViewDelegate {
 public:
  cef_runtime_style_t GetBrowserRuntimeStyle() override { return CEF_RUNTIME_STYLE_CHROME; }
  // Flare draws its own address and tab interface.
  ChromeToolbarType GetChromeToolbarType(CefRefPtr<CefBrowserView>) override { return CEF_CTT_NONE; }
 private:
  IMPLEMENT_REFCOUNTING(PageDelegate);
};

// Flare's frame around the page, in points, matching the WebKit app (Theme.cardInset) and SidebarView.swift's
// ChromiumWindowMetrics: the card's inset from the window edges and the page bar at the top of the card: 5 pt.
constexpr int kCardInset = 5;
// the toolbar row is 32 pt (was 38).
constexpr int kPageBarHeight = 32;

// `barShown` is Flare's toolbar visibility setting: without the page bar the page takes the whole card. With the sidebar hidden
// the page meets the window edges: no inset, no radius, no page bar; the setting applies again when it returns.
// With the sidebar hidden the strip (TopStripView.swift) draws the Space's chrome and tells us how much of the window it keeps:
// `chromeTop` over the page and `chromeSide` on its left, right and bottom (FlareViewsHostSetHiddenSidebarChrome). Without it the
// page ran edge to edge to the window's top, under the traffic lights.
// `developer`: the Developer Mode bar's height while it shows across the page's top (FlareViewsHostSetDeveloperBar); the page
// starts below it. It was drawn over the page and hid its first 26 points.
struct HiddenChrome { int top = 0; int side = 0; int developer = 0; };
CefInsets PageInsets(bool sidebarShown, bool barShown, bool immersive, HiddenChrome chrome) {
  if (immersive || !sidebarShown) return CefInsets(chrome.top + chrome.developer, chrome.side, chrome.side, chrome.side);
  return CefInsets(kCardInset + (barShown ? kPageBarHeight : 0) + chrome.developer, 0, kCardInset, kCardInset);
}

struct HostedWindow {
  CefRefPtr<CefWindow> window;
  CefRefPtr<CefPanel> slot;
  CefRefPtr<SidebarSlot> slotDelegate;
  CefRefPtr<CefPanel> card;
  CefRefPtr<CefBrowserView> page;
  bool sidebarShown = true;
  bool barShown = true;
  // Full screen with the sidebar hidden: the page meets the window edges.
  bool immersive = false;
  HiddenChrome chrome;
  // What the request that made this window attached to it (0 for none).
  uint64_t tag = 0;
};

// Lays the page out inside the card, below Flare's page bar.
void LayOutCard(CefRefPtr<CefPanel> card, CefRefPtr<CefBrowserView> page, bool sidebarShown, bool barShown, bool immersive, HiddenChrome chrome) {
  CefBoxLayoutSettings settings;
  settings.horizontal = false;
  settings.inside_border_insets = PageInsets(sidebarShown, barShown, immersive, chrome);
  auto layout = card->SetToBoxLayout(settings);
  layout->SetFlexForView(page, 1);
}
std::map<void*, HostedWindow> hosted;

NSWindow* NativeWindow(CefRefPtr<CefWindow> window) {
  id handle = (__bridge id)window->GetWindowHandle();
  if ([handle isKindOfClass:NSWindow.class]) return handle;
  if ([handle isKindOfClass:NSView.class]) return [(NSView*)handle window];
  return nil;
}

class WindowDelegate : public CefWindowDelegate {
 public:
  WindowDelegate(CefRefPtr<CefBrowserView> page, uint64_t tag) : page_(page), tag_(tag) {}
  cef_runtime_style_t GetWindowRuntimeStyle() override { return CEF_RUNTIME_STYLE_CHROME; }
  void OnWindowCreated(CefRefPtr<CefWindow> window) override {
    // Registered before the page is added: adding it creates the browser, and the native shell asks
    // FlareViewsHostOwnsWindow from the browser's creation callback.
    NSWindow* native = NativeWindow(window);
    auto slotDelegate = CefRefPtr<SidebarSlot>(new SidebarSlot());
    auto slot = CefPanel::CreatePanel(slotDelegate);
    auto card = CefPanel::CreatePanel(nullptr);
    if (native) {
      key_ = (__bridge void*)native;
      hosted[key_] = {window, slot, slotDelegate, card, page_};
      hosted[key_].tag = tag_;
    } else {
      fprintf(stderr, "Flare: views window has no native window; the sidebar cannot be attached\n");
    }
    CefBoxLayoutSettings settings;
    settings.horizontal = true;
    auto layout = window->SetToBoxLayout(settings);
    window->AddChildView(slot);
    window->AddChildView(card);
    card->AddChildView(page_);
    // Adding the page above created the browser, whose native shell may already have changed the sidebar, page bar or immersive
    // state of this window; laying out with fixed defaults here undid that and left the recorded state out of step with the view.
    {
      bool sidebar = true, bar = true, immersive = false;
      HiddenChrome chrome;
      if (key_) { const auto& entry = hosted[key_]; sidebar = entry.sidebarShown; bar = entry.barShown; immersive = entry.immersive; chrome = entry.chrome; }
      LayOutCard(card, page_, sidebar, bar, immersive, chrome);
    }
    layout->SetFlexForView(card, 1);
    window->SetTitle("Flare");
    window->CenterWindow(CefSize(1280, 800));
    window->Show();
    page_->RequestFocus();
    fprintf(stderr, "Flare: views window shown\n");
  }
  void OnWindowDestroyed(CefRefPtr<CefWindow>) override {
    if (key_) hosted.erase(key_);
    key_ = nullptr;
    page_ = nullptr;
  }
  bool CanClose(CefRefPtr<CefWindow>) override {
    auto browser = page_ ? page_->GetBrowser() : nullptr;
    return browser ? browser->GetHost()->TryCloseBrowser() : true;
  }
  CefSize GetPreferredSize(CefRefPtr<CefView>) override { return CefSize(1280, 800); }
  // The WebKit app's smallest window.
  CefSize GetMinimumSize(CefRefPtr<CefView>) override { return CefSize(760, 480); }
  // No title bar: Flare draws its own frame, with the standard window buttons beside the sidebar's top row.
  bool IsFrameless(CefRefPtr<CefWindow>) override { return true; }
  bool WithStandardWindowButtons(CefRefPtr<CefWindow>) override { return true; }
  bool GetTitlebarHeight(CefRefPtr<CefWindow>, float* height) override {
    // Centres the buttons on the sidebar's top row: card inset 5, row padding 8, row height 22 (SidebarView.swift).
    *height = 2 * (kCardInset + 8 + 11);
    // With the sidebar hidden in a normal window the strip is the top row: centre them on its 32 pt , not 24 pt down.
    if (key_) {
      auto found = hosted.find(key_);
      if (found != hosted.end() && !found->second.sidebarShown && !found->second.immersive && found->second.chrome.top > 0)
        *height = found->second.chrome.top;
    }
    return true;
  }
 private:
  CefRefPtr<CefBrowserView> page_;
  uint64_t tag_ = 0;
  void* key_ = nullptr;
  IMPLEMENT_REFCOUNTING(WindowDelegate);
};
}

bool FlareViewsHostRequested() {
  return CefCommandLine::GetGlobalCommandLine()->HasSwitch(FLARE_ENGINE_SWITCH("tabbed-views"));
}

bool FlareViewsHostCreateWindow(CefRefPtr<CefClient> client, const std::string& url,
                              CefRefPtr<CefRequestContext> context, uint64_t tag) {
  CEF_REQUIRE_UI_THREAD();
  CefBrowserSettings settings;
  // A page with no background of its own paints white, as in the later tabs; the card and window behind it are dark.
  settings.background_color = 0xFFFFFFFF;
  auto page = CefBrowserView::CreateBrowserView(client, url, settings, nullptr, context, new PageDelegate());
  if (!page) return false;
  return CefWindow::CreateTopLevelWindow(new WindowDelegate(page, tag)) != nullptr;
}

bool FlareViewsHostOwnsWindow(NSWindow* window) {
  return window && hosted.count((__bridge void*)window);
}

uint64_t FlareViewsHostWindowTag(NSWindow* window) {
  auto found = hosted.find((__bridge void*)window);
  return found == hosted.end() ? 0 : found->second.tag;
}

void FlareViewsHostSetSidebarWidth(NSWindow* window, int width) {
  auto found = hosted.find((__bridge void*)window);
  if (found == hosted.end()) return;
  auto& entry = found->second;
  // A hidden view takes no room in the box layout; a width change alone kept the cached size.
  if (width) entry.slotDelegate->width = width;
  entry.slot->SetVisible(width > 0);
  entry.sidebarShown = width > 0;
  LayOutCard(entry.card, entry.page, entry.sidebarShown, entry.barShown, entry.immersive, entry.chrome);
  entry.slot->InvalidateLayout();
  entry.window->InvalidateLayout();
  entry.window->Layout();
}

void FlareViewsHostSetPageBar(NSWindow* window, bool shown) {
  auto found = hosted.find((__bridge void*)window);
  if (found == hosted.end() || found->second.barShown == shown) return;
  auto& entry = found->second;
  entry.barShown = shown;
  LayOutCard(entry.card, entry.page, entry.sidebarShown, entry.barShown, entry.immersive, entry.chrome);
  // As for immersive: only the card's insets changed, so its own cached layout must be invalidated, not just the window's.
  entry.card->InvalidateLayout();
  entry.page->InvalidateLayout();
  entry.window->InvalidateLayout();
  entry.window->Layout();
}

void FlareViewsHostSetImmersive(NSWindow* window, bool immersive) {
  auto found = hosted.find((__bridge void*)window);
  if (found == hosted.end() || found->second.immersive == immersive) return;
  auto& entry = found->second;
  entry.immersive = immersive;
  LayOutCard(entry.card, entry.page, entry.sidebarShown, entry.barShown, entry.immersive, entry.chrome);
  // Only the card's insets changed, so its own cached layout must be invalidated, not just the window's.
  entry.card->InvalidateLayout();
  entry.page->InvalidateLayout();
  entry.window->InvalidateLayout();
  entry.window->Layout();
}

void FlareViewsHostSetHiddenSidebarChrome(NSWindow* window, int top, int side) {
  auto found = hosted.find((__bridge void*)window);
  if (found == hosted.end()) return;
  auto& entry = found->second;
  top = top < 0 ? 0 : top; side = side < 0 ? 0 : side;
  if (entry.chrome.top == top && entry.chrome.side == side) return;
  entry.chrome.top = top; entry.chrome.side = side;
  LayOutCard(entry.card, entry.page, entry.sidebarShown, entry.barShown, entry.immersive, entry.chrome);
  entry.card->InvalidateLayout();
  entry.page->InvalidateLayout();
  entry.window->InvalidateLayout();
  entry.window->Layout();
}

void FlareViewsHostSetDeveloperBar(NSWindow* window, int height) {
  auto found = hosted.find((__bridge void*)window);
  if (found == hosted.end()) return;
  auto& entry = found->second;
  height = height < 0 ? 0 : height;
  if (entry.chrome.developer == height) return;
  entry.chrome.developer = height;
  LayOutCard(entry.card, entry.page, entry.sidebarShown, entry.barShown, entry.immersive, entry.chrome);
  entry.card->InvalidateLayout();
  entry.page->InvalidateLayout();
  entry.window->InvalidateLayout();
  entry.window->Layout();
}

bool FlareViewsHostPageSize(NSWindow* window, double* width, double* height) {
  auto found = hosted.find((__bridge void*)window);
  if (found == hosted.end() || !found->second.page) return false;
  const CefRect bounds = found->second.page->GetBounds();
  *width = bounds.width; *height = bounds.height;
  return true;
}
