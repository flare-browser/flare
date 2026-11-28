// Flare's Chromium migration target. Uses full Chrome windows deliberately:
// embedding Chrome BrowserViews currently breaks extension popup ownership.
#import <Cocoa/Cocoa.h>
#include "EngineABI.h"
#include <list>
#include <memory>
#include <filesystem>
#include <utility>
#include "include/cef_app.h"
#include "include/cef_application_mac.h"
#include "include/cef_browser.h"
#include "include/cef_client.h"
#include "include/cef_command_line.h"
#include "include/cef_version.h"
#include "include/cef_id_mappers.h"
#include "include/cef_command_handler.h"
#include "include/cef_jsdialog_handler.h"
#include "include/cef_dialog_handler.h"
#include "include/cef_permission_handler.h"
#include <string>
#include <vector>
#include "include/wrapper/cef_helpers.h"
#include "include/wrapper/cef_library_loader.h"
#include "NativeShell.h"
#import "PageDevTools.h"
#include "Peek.h"
#import "PanelFind.h"
#include "QuickWindow.h"
#include "include/cef_request_handler.h"
#include "include/cef_context_menu_handler.h"
#include "include/wrapper/cef_message_router.h"
#include "BeforeUnload.h"
#include "LayoutBridge.h"
#include "ViewsHost.h"

namespace {
int runtimeResult = 0;
// Requests from Flare's link preview script (`flareQuery` in pages). Only main-frame requests are considered, and the
// native shell applies the settings and site rules again before anything is fetched.
// The packaged app (FlareUseDefaultProfile, no explicit data root) is opened from Finder with no switches: it gets
// Flare's sidebar. Test and lab launches pass --flare-data-root and ask for the sidebar with --flare-native-sidebar.
static bool FlareWantsNativeSidebar(CefRefPtr<CefCommandLine> line) {
  if (line->HasSwitch("flare-native-sidebar")) return true;
  return !line->HasSwitch("flare-data-root") && !line->HasSwitch("flare-no-tabbed-views") &&
    [[NSBundle.mainBundle objectForInfoDictionaryKey:@"FlareUseDefaultProfile"] boolValue];
}
// The packaged app's data root: `<Application Support>/FlareChromiumPreview`.
static NSString* FlareDefaultDataRoot(NSString* support) {
  return [support stringByAppendingPathComponent:@"FlareChromiumPreview"];
}
class LinkQueryHandler : public CefMessageRouterBrowserSide::Handler {
 public:
  bool OnQuery(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame, int64_t, const CefString& request, bool,
               CefRefPtr<Callback> callback) override {
    if (!frame || !frame->IsMain()) { callback->Failure(0, "main frame only"); return true; }
    FlareNativePageQuery(browser, request.ToString());
    callback->Success("");
    return true;
  }
};
// The find bar action a Chrome find command stands for, or nullptr.
static const char* FlareFindAction(int command) {
  if (command < 0) return nullptr;
  if (command == cef_id_for_command_id_name("IDC_FIND")) return "show";
  if (command == cef_id_for_command_id_name("IDC_FIND_NEXT")) return "next";
  if (command == cef_id_for_command_id_name("IDC_FIND_PREVIOUS")) return "previous";
  return nullptr;
}
class BrowserClient : public CefClient,
                      public CefLifeSpanHandler,
                      public CefLoadHandler,
                      public CefDisplayHandler,
                      public CefFocusHandler,
                      public CefCommandHandler,
                      public CefFindHandler,
                      public CefJSDialogHandler,
                      public CefDialogHandler,
                      public CefDownloadHandler,
                      public CefRequestHandler,
                      public CefPermissionHandler,
                      public CefContextMenuHandler {
 public:
  BrowserClient() {
    CefMessageRouterConfig config;
    config.js_query_function = "flareQuery";
    config.js_cancel_function = "flareQueryCancel";
    router_ = CefMessageRouterBrowserSide::Create(config);
    router_->AddHandler(&linkQueries_, false);
  }
  bool OnProcessMessageReceived(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame, CefProcessId source,
                                CefRefPtr<CefProcessMessage> message) override {
    return router_->OnProcessMessageReceived(browser, frame, source, message);
  }
  void OnRenderProcessTerminated(CefRefPtr<CefBrowser> browser, TerminationStatus, int, const CefString&) override {
    router_->OnRenderProcessTerminated(browser);
  }
  CefRefPtr<CefContextMenuHandler> GetContextMenuHandler() override { return this; }
  static constexpr int kSummarizeLink = MENU_ID_USER_FIRST + 1;
  // Link summaries: a link's context menu offers Flare's summary when the Powerup is on. CEF hands over the link
  // address; nothing runs in the page.
  void OnBeforeContextMenu(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame>, CefRefPtr<CefContextMenuParams> params,
                           CefRefPtr<CefMenuModel> model) override {
    // Chromium's Reading Mode crashes in Flare's window (it builds Chrome's find bar on a Widget Flare does not have).
    const int reading = cef_id_for_command_id_name("IDC_CONTENT_CONTEXT_OPEN_IN_READING_MODE");
    if (reading >= 0) model->Remove(reading);
    if (params->GetLinkUrl().empty() || !FlareNativePowerup("linkSummaries")) return;
    model->AddSeparator();
    model->AddItem(kSummarizeLink, "Summarize Link with Flare");
  }
  bool OnContextMenuCommand(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame>, CefRefPtr<CefContextMenuParams> params,
                            int command, cef_event_flags_t) override {
    if (command != kSummarizeLink) return false;
    FlareNativeSummarizeLink(browser, params->GetLinkUrl().ToString());
    return true;
  }
  CefRefPtr<CefRequestHandler> GetRequestHandler() override { return this; }
  CefRefPtr<CefPermissionHandler> GetPermissionHandler() override { return this; }
  // Site permissions are Flare's decision, per site and per profile (see FlareNativeRequestSitePermission). Camera and microphone
  // arrive here; screen and tab capture are never granted. A request that is not answered allow is cancelled.
  bool OnRequestMediaAccessPermission(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame>, const CefString& origin,
                                      uint32_t requested, CefRefPtr<CefMediaAccessCallback> callback) override {
    const uint32_t devices = CEF_MEDIA_PERMISSION_DEVICE_AUDIO_CAPTURE | CEF_MEDIA_PERMISSION_DEVICE_VIDEO_CAPTURE;
    std::vector<std::string> kinds;
    if (requested & CEF_MEDIA_PERMISSION_DEVICE_VIDEO_CAPTURE) kinds.push_back("camera");
    if (requested & CEF_MEDIA_PERMISSION_DEVICE_AUDIO_CAPTURE) kinds.push_back("microphone");
    if ((requested & ~devices) || kinds.empty()) { callback->Cancel(); return true; }
    FlareNativeRequestSitePermission(browser, origin.ToString(), kinds, [callback, requested](bool allowed) {
      if (allowed) callback->Continue(requested); else callback->Cancel();
    });
    return true;
  }
  // Notifications and location arrive here, with camera and microphone should Chrome route them as prompts. Every other
  // prompt kind keeps Chrome's own handling; a managed kind combined with an unmanaged one is refused whole.
  bool OnShowPermissionPrompt(CefRefPtr<CefBrowser> browser, uint64_t, const CefString& origin, uint32_t requested,
                              CefRefPtr<CefPermissionPromptCallback> callback) override {
    const uint32_t managed = CEF_PERMISSION_TYPE_CAMERA_STREAM | CEF_PERMISSION_TYPE_MIC_STREAM |
                             CEF_PERMISSION_TYPE_NOTIFICATIONS | CEF_PERMISSION_TYPE_GEOLOCATION;
    if (!(requested & managed)) return false;
    if (requested & ~managed) { callback->Continue(CEF_PERMISSION_RESULT_DENY); return true; }
    std::vector<std::string> kinds;
    if (requested & CEF_PERMISSION_TYPE_CAMERA_STREAM) kinds.push_back("camera");
    if (requested & CEF_PERMISSION_TYPE_MIC_STREAM) kinds.push_back("microphone");
    if (requested & CEF_PERMISSION_TYPE_NOTIFICATIONS) kinds.push_back("notifications");
    if (requested & CEF_PERMISSION_TYPE_GEOLOCATION) kinds.push_back("geolocation");
    FlareNativeRequestSitePermission(browser, origin.ToString(), kinds, [callback](bool allowed) {
      callback->Continue(allowed ? CEF_PERMISSION_RESULT_ACCEPT : CEF_PERMISSION_RESULT_DENY);
    });
    return true;
  }
  // Peek: a Shift-click asks Chrome for a new window; Flare shows the link in Peek instead when the page is one of
  // its own and the link is a web page.
  bool OnOpenURLFromTab(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame>, const CefString& url,
                        cef_window_open_disposition_t disposition, bool user_gesture) override {
    if (CefCommandLine::GetGlobalCommandLine()->HasSwitch("flare-test-controls"))
      fprintf(stderr, "Flare: open url from tab %s disposition=%d gesture=%d\n", url.ToString().c_str(), (int)disposition, user_gesture);
    FlareNativeNoteTabOpen(browser, url.ToString(), user_gesture && (disposition == CEF_WOD_NEW_FOREGROUND_TAB || disposition == CEF_WOD_NEW_BACKGROUND_TAB));
    if (!user_gesture) return false;
    if (disposition == CEF_WOD_NEW_WINDOW) return FlareNativePeekLink(browser, url.ToString(), true);
    // Option-Command-click: Chrome reads that gesture as a request for a split-view tab (observed as disposition 12 on a
    // synthesized Option+Command click). Flare shows the link in Quick Window instead.
    return disposition == CEF_WOD_NEW_SPLIT_VIEW && FlareNativeQuickWindowLink(browser, url.ToString());
  }
  // A plain link click on a pinned page or Favorite that leaves its site previews the link, so the page stays put.
  bool OnBeforeBrowse(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame, CefRefPtr<CefRequest> request,
                      bool user_gesture, bool is_redirect) override {
    router_->OnBeforeBrowse(browser, frame);
    if (CefCommandLine::GetGlobalCommandLine()->HasSwitch("flare-test-controls"))
      fprintf(stderr, "Flare: before browse %s gesture=%d redirect=%d main=%d transition=%#x\n", request->GetURL().ToString().c_str(), user_gesture, is_redirect, frame->IsMain(), request->GetTransitionType());
    if (frame->IsMain() && FlareNativeRedirectNewTab(browser, request->GetURL().ToString())) return true;
    if (!user_gesture || is_redirect || !frame->IsMain() || request->GetMethod() != "GET") return false;
    if ((request->GetTransitionType() & TT_SOURCE_MASK) != TT_LINK) return false;
    return FlareNativePeekLink(browser, request->GetURL().ToString(), false);
  }
  CefRefPtr<CefLifeSpanHandler> GetLifeSpanHandler() override { return this; }
  CefRefPtr<CefLoadHandler> GetLoadHandler() override { return this; }
  CefRefPtr<CefDisplayHandler> GetDisplayHandler() override { return this; }
  CefRefPtr<CefFocusHandler> GetFocusHandler() override { return this; }
  CefRefPtr<CefCommandHandler> GetCommandHandler() override { return this; }
  CefRefPtr<CefFindHandler> GetFindHandler() override { return this; }
  // Chromium's answer to a search Flare's find bar started (CefBrowserHost::Find): how many matches, and which is highlighted.
  void OnFindResult(CefRefPtr<CefBrowser> browser, int, int count, const CefRect&, int activeMatchOrdinal, bool finalUpdate) override {
    FlareNativeFindResult(browser, count, activeMatchOrdinal, finalUpdate);
  }
  CefRefPtr<CefDownloadHandler> GetDownloadHandler() override { return this; }
  // Where a download goes is Flare's decision: its profile's chosen folder and "ask where to save" choice (private windows use
  // Flare's own), the page-named file of Tidy Downloads, and the shared fallback when a chosen folder is gone. When none of
  // those applies, Chrome handles the download unchanged. Either way the layout keeps the list from OnDownloadUpdated.
  bool OnBeforeDownload(CefRefPtr<CefBrowser> browser, CefRefPtr<CefDownloadItem> item, const CefString& suggested,
                        CefRefPtr<CefBeforeDownloadCallback> callback) override {
    // Not continuing ends this item; the same download starts again from the page that opened the link.
    if (FlareNativeDownloadHandoff(browser, item)) return true;
    NSDictionary* plan = FlareNativeDownloadPlan(browser, suggested.ToString(), item->GetURL().ToString());
    if (!plan) return false;
    NSString* path = plan[@"path"];
    auto ask = browser->GetHost()->GetRequestContext()->GetPreference("download.prompt_for_download");
    // Flare's own choice decides; Chrome's "ask where to save" preference applies only when Flare chose nothing (Tidy Downloads alone).
    const bool chromeAsks = ask && ask->GetType() == VTYPE_BOOL && ask->GetBool();
    const bool prompt = ![plan[@"testFolder"] boolValue] && ([plan[@"ask"] boolValue] || (![plan[@"explicit"] boolValue] && chromeAsks));
    FlareNativeDownloadPlanned(browser, item->GetId(), path);
    fprintf(stderr, "Flare: download named %s%s\n", path.lastPathComponent.UTF8String, prompt ? " (asks where to save)" : "");
    if ([plan[@"fellBack"] boolValue]) fprintf(stderr, "Flare: download folder is gone; using the default folder\n");
    callback->Continue(path.UTF8String, prompt);
    return true;
  }
  void OnDownloadUpdated(CefRefPtr<CefBrowser> browser, CefRefPtr<CefDownloadItem> item, CefRefPtr<CefDownloadItemCallback> callback) override {
    FlareNativeDownloadUpdated(browser, item, callback);
  }
  CefRefPtr<CefJSDialogHandler> GetJSDialogHandler() override { return this; }
  CefRefPtr<CefDialogHandler> GetDialogHandler() override { return this; }
  void SelectExtensionFolderForTest(const std::string& path) {
    CEF_REQUIRE_UI_THREAD();
    std::error_code error;
    const std::filesystem::path directory(path);
    testExtensionFolder_.clear();
    if (directory.is_absolute() && std::filesystem::is_directory(directory,error) &&
        std::filesystem::is_regular_file(directory / "manifest.json",error)) testExtensionFolder_ = path;
  }
  bool OnFileDialog(CefRefPtr<CefBrowser> browser, FileDialogMode,
                    const CefString&, const CefString&, const std::vector<CefString>&,
                    const std::vector<CefString>&, const std::vector<CefString>&,
                    CefRefPtr<CefFileDialogCallback> callback) override {
    // The opt-in fixture pipe substitutes only the human folder selection.
    // Chrome's manager still performs validation and persistent installation.
    auto frame = browser->GetMainFrame();
    if (testExtensionFolder_.empty() || !frame ||
        !frame->GetURL().ToString().starts_with("chrome://extensions/")) return false;
    const std::string folder = std::exchange(testExtensionFolder_,{});
    callback->Continue({CefString(folder)});
    fprintf(stderr,"Flare: fixture extension folder selected\n");
    return true;
  }
  bool OnChromeCommand(CefRefPtr<CefBrowser> browser, int command, cef_window_open_disposition_t) override {
    if (command == cef_id_for_command_id_name("IDC_NEW_TAB")) return FlareNativeHandleNewTabCommand(browser);
    // Chromium's Reading Mode dereferences a null Widget in Flare's window (crash 2026-11-24): refuse it everywhere.
    for (const char* name : {"IDC_SHOW_READING_MODE_SIDE_PANEL", "IDC_SHOW_READING_MODE_KEYBOARD", "IDC_CONTENT_CONTEXT_OPEN_IN_READING_MODE"})
      if (command == cef_id_for_command_id_name(name)) return true;
    // ⌘L pressed while a page has focus reaches Chromium's own key handling, not the menu item: open Flare's command bar on the page's address.
    if (command == cef_id_for_command_id_name("IDC_FOCUS_LOCATION")) return FlareNativeShowCommandBar(browser);
    if (command == cef_id_for_command_id_name("IDC_NEW_INCOGNITO_WINDOW") && FlareNativeOpenPrivateWindow(browser)) return true;
    // Chrome's New Window is a stock Chrome window; Flare's own window mode opens a Flare window instead.
    if (command == cef_id_for_command_id_name("IDC_NEW_WINDOW") && FlareNativeNewWindow(browser)) return true;
    if (command == cef_id_for_command_id_name("IDC_CLOSE_TAB")) FlareNativeWillCloseTab(browser);
    if (command == cef_id_for_command_id_name("IDC_RESTORE_TAB")) return FlareNativeReopenClosed(browser);
    // Find in Flare's own window is Flare's find bar; Chrome's find bar keeps the commands everywhere else.
    if (const char* find = FlareFindAction(command)) return FlareNativeFind(browser, find);
    // ⌘Q in a Chrome window arrives here as Chrome's own exit (with its hold-to-quit prompt). Chrome's path left the
    // process alive after a later Quit Flare, so route it through Flare's quit, which saves the window session first.
    if (command == cef_id_for_command_id_name("IDC_EXIT")) { RequestQuit(); return true; }
    return false;
  }
  bool OnBeforeUnloadDialog(CefRefPtr<CefBrowser> browser, const CefString&, bool reload,
                            CefRefPtr<CefJSDialogCallback> callback) override {
    return FlareBeforeUnloadShow(browser, reload, callback);
  }
  void OnResetDialogState(CefRefPtr<CefBrowser> browser) override {
    FlareBeforeUnloadReset(browser->GetIdentifier());
  }
  CefRefPtr<CefBrowser> FrontBrowser() {
    NSWindow* window = FlareNativeBrowserWindowForUIWindow(NSApp.keyWindow);
    if (!window || window.sheetParent) return nullptr;
    // The sidebar's selected page, not the window's oldest one (a window holds many page browsers).
    if (auto selected = FlareNativeSelectedBrowserInWindow(window)) for (const auto& browser : browsers_) if (browser->IsSame(selected)) return browser;
    for (const auto& browser : browsers_) if (FlareNativeWindowForBrowser(browser) == window) return browser;
    return nullptr;
  }
  void FocusForTest(int identifier) {
    CEF_REQUIRE_UI_THREAD();
    for (const auto& browser : browsers_) {
      if (browser->GetIdentifier() != identifier) continue;
      NSWindow* window = FlareNativeWindowForBrowser(browser);
      if (!window) return;
      [NSApp activateIgnoringOtherApps:YES];
      [window makeKeyAndOrderFront:nil];
      browser->GetHost()->SetFocus(true);
      return;
    }
  }
  void OnGotFocus(CefRefPtr<CefBrowser> browser) override { UpdateNative(browser); FlareNativeFocusChanged(browser); }
  void OnLoadingStateChange(CefRefPtr<CefBrowser> browser, bool, bool, bool) override { UpdateNative(browser); }
  void OnTitleChange(CefRefPtr<CefBrowser> browser, const CefString& title) override {
    // Store the title first: one page update with the new title, not one with the old title and a second with the new.
    FlareNativeTitleChanged(browser, title.ToString()); UpdateNative(browser);
  }
  void OnFaviconURLChange(CefRefPtr<CefBrowser> browser, const std::vector<CefString>& icon_urls) override {
    std::vector<std::string> urls;
    for (const auto& url : icon_urls) urls.push_back(url.ToString());
    FlareNativeFaviconURLs(browser, urls);
  }
  void OnAddressChange(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame, const CefString& url) override {
    // Safety net for navigations OnBeforeBrowse never sees (the chrome runtime's own new tab commits).
    if (frame->IsMain() && FlareNativeRedirectNewTab(browser, url.ToString())) return;
    if (frame->IsMain()) UpdateNative(browser);
    // A same-document navigation keeps the document, so Site Style styles are checked again for this frame.
    if (frame->IsValid()) FlareNativeFrameFinished(browser, frame);
  }
  void UpdateNative(CefRefPtr<CefBrowser> browser) {
    FlareNativeBrowserChanged(browser, FlareWantsNativeSidebar(CefCommandLine::GetGlobalCommandLine()));
  }
  void OnAfterCreated(CefRefPtr<CefBrowser> browser) override {
    CEF_REQUIRE_UI_THREAD();
    browsers_.push_back(browser);
    FlareNativeBrowserCreated(browser);
    fprintf(stderr, "Flare: browser %d created, runtime=%s\n",
            browser->GetIdentifier(),
            browser->GetHost()->GetRuntimeStyle() == CEF_RUNTIME_STYLE_CHROME
                ? "chrome" : "unexpected");
    if (browser->GetHost()->GetRuntimeStyle() != CEF_RUNTIME_STYLE_CHROME) {
      runtimeResult = 1;
      browser->GetHost()->CloseBrowser(true);
      return;
    }
    if (quitting_) browser->GetHost()->CloseBrowser(false);
    UpdateNative(browser);
  }
  void OnBeforeClose(CefRefPtr<CefBrowser> browser) override {
    CEF_REQUIRE_UI_THREAD();
    if (CefCommandLine::GetGlobalCommandLine()->HasSwitch("flare-test-controls")) fprintf(stderr, "Flare: browser %d closing\n", browser->GetIdentifier());
    FlareBeforeUnloadReset(browser->GetIdentifier());
    router_->OnBeforeClose(browser);
    browsers_.remove_if([&](const auto& b) { return b->IsSame(browser); });
    FlareNativeBrowserClosed(browser->GetIdentifier());
    if (browsers_.empty()) QuitAfterPeek();
  }
  void OnLoadEnd(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame,
                 int status) override {
    if (frame->IsMain())
      fprintf(stderr, "Flare: browser %d loaded, HTTP %d\n",
              browser->GetIdentifier(), status);
    if (frame->IsMain()) { UpdateNative(browser); FlareNativeNavigationFinished(browser); }
    else FlareNativeFrameFinished(browser, frame);
  }
  // A page that could not be opened: Flare's failure toast (and, with sound effects on, its failure cue), as for any failed action.
  // A navigation that was replaced or stopped (ERR_ABORTED) is not a failure.
  void OnLoadError(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame, ErrorCode errorCode, const CefString& errorText,
                   const CefString& failedUrl) override {
    if (frame && frame->IsMain() && errorCode != ERR_ABORTED) FlareNativeLoadFailed(browser, errorText.ToString().c_str(), failedUrl.ToString().c_str());
  }
  void CancelQuit() {
    CEF_REQUIRE_UI_THREAD();
    quitting_ = false;
    FlareNativeQuitCanceled();
  }
  void RequestQuit() {
    CEF_REQUIRE_UI_THREAD();
    fprintf(stderr, "Flare: quit requested\n");
    if (quitting_) return;
    quitting_ = true;
    // Quick Window pages go to the Archive while a normal window can still take them.
    FlareQuickWindowCloseAll();
    FlareNativePrepareForQuit();
    if (browsers_.empty()) { QuitAfterPeek(); return; }
    // Copy because closing may synchronously change the owning list. Respect
    // beforeunload; a user cancellation leaves the app running and permits retry.
    auto copy = browsers_;
    for (auto& browser : copy) browser->GetHost()->CloseBrowser(false);
    quitting_ = false;
  }
 private:
  CefRefPtr<CefMessageRouterBrowserSide> router_;
  LinkQueryHandler linkQueries_;
  // A Peek page is a browser too; CEF must not shut down while it is open.
  // Quick Window pages are browsers too.
  static void QuitAfterQuickWindow() { if (!FlareQuickWindowCloseThen([] { CefQuitMessageLoop(); })) CefQuitMessageLoop(); }
  static void QuitAfterPeek() { if (!FlarePeekCloseThen(QuitAfterQuickWindow)) QuitAfterQuickWindow(); }
  std::string testExtensionFolder_;
  bool quitting_ = false;
  std::list<CefRefPtr<CefBrowser>> browsers_;
  IMPLEMENT_REFCOUNTING(BrowserClient);
};
CefRefPtr<BrowserClient> client;

class Runtime : public CefApp, public CefBrowserProcessHandler {
 public:
  CefRefPtr<CefBrowserProcessHandler> GetBrowserProcessHandler() override { return this; }
  // Chrome UI can create windows independently of CreateBrowser (including
  // incognito and restored windows). They must join the same lifecycle owner.
  CefRefPtr<CefClient> GetDefaultClient() override { return client; }
  // Chrome starts in its last-used profile, which becomes a Flare profile once one of its windows was used. The first
  // window and the global context are always Default; Flare opens profile windows itself.
  void OnBeforeCommandLineProcessing(const CefString& processType, CefRefPtr<CefCommandLine> commandLine) override {
    if (processType.empty()) commandLine->AppendSwitchWithValue("profile-directory", "Default");
#if FLARE_TABBED_VIEWS_DEFAULT
    // Built against Flare's patched CEF: Flare's own single window unless --flare-no-tabbed-views asks for Chrome's.
    if (processType.empty() && !commandLine->HasSwitch("flare-no-tabbed-views")) commandLine->AppendSwitch(FLARE_ENGINE_SWITCH("tabbed-views"));
    // The nested split engine owns the draggable divider and saved weights; opt out with --flare-no-nested-splits.
    if (processType.empty() && !commandLine->HasSwitch("flare-no-tabbed-views") && !commandLine->HasSwitch("flare-no-nested-splits"))
      commandLine->AppendSwitch(FLARE_ENGINE_SWITCH("nested-split-prototype"));
#endif
  }
  void OnContextInitialized() override {
    CEF_REQUIRE_UI_THREAD();
    client = new BrowserClient();
    auto args = CefCommandLine::GetGlobalCommandLine();
    std::string url = args->GetSwitchValue("flare-url");
    if (url.empty()) url = "chrome://new-tab-page/";
    CefWindowInfo window;
    window.runtime_style = CEF_RUNTIME_STYLE_CHROME;
    CefBrowserSettings settings;
    const bool created = FlareViewsHostRequested() ? FlareViewsHostCreateWindow(client, url, nullptr)
                                                 : CefBrowserHost::CreateBrowser(window, client, url, settings, nullptr, nullptr);
    if (!created) {
      runtimeResult = 1;
      fprintf(stderr, "Flare: browser creation refused\n");
      CefQuitMessageLoop();
    }
  }
  IMPLEMENT_REFCOUNTING(Runtime);
};
}

@interface FlareApplicationMenu : NSObject <NSMenuItemValidation>
- (void)installWithSidebar:(BOOL)sidebar;
@end
@implementation FlareApplicationMenu
- (void)command:(NSMenuItem*)item {
  // Peek, Quick Windows and the attached bar have their own find bar.
  if (const char* panelFind = FlarePanelFindActionForCommand(item.representedObject); panelFind && FlarePanelFinderPerform(NSApp.keyWindow, panelFind)) return;
  auto browser = client ? client->FrontBrowser() : nullptr;
  const int identifier = cef_id_for_command_id_name([item.representedObject UTF8String]);
  if ([item.representedObject isEqual:@"IDC_RESTORE_TAB"] && FlareNativeReopenClosed(browser)) return;
  // Open Location: Flare's command bar in Flare's own window; Chrome's location field otherwise.
  if ([item.representedObject isEqual:@"IDC_FOCUS_LOCATION"] && FlareNativeShowCommandBar(browser)) return;
  if ([item.representedObject isEqual:@"IDC_NEW_INCOGNITO_WINDOW"] && FlareNativeOpenPrivateWindow(browser)) return;
  if ([item.representedObject isEqual:@"IDC_NEW_WINDOW"] && FlareNativeNewWindow(browser)) return;
  if ([item.representedObject isEqual:@"IDC_NEW_TAB"] && FlareNativeHandleNewTabCommand(browser)) return;
  if (const char* find = FlareFindAction(identifier); find && FlareNativeFind(browser, find)) return;
  if (browser && identifier >= 0 && browser->GetHost()->CanExecuteChromeCommand(identifier))
    browser->GetHost()->ExecuteChromeCommand(identifier, CEF_WOD_CURRENT_TAB);
}
- (void)closeCurrent:(id)sender {
  auto browser = client ? client->FrontBrowser() : nullptr;
  if (!browser) { [NSApp.keyWindow performClose:sender]; return; }
  if (FlareNativeCloseSelectedPage(browser)) return;
  const int identifier = cef_id_for_command_id_name("IDC_CLOSE_TAB");
  if (identifier >= 0 && browser->GetHost()->CanExecuteChromeCommand(identifier))
    browser->GetHost()->ExecuteChromeCommand(identifier, CEF_WOD_CURRENT_TAB);
}
- (void)importBrowser:(id)sender { if (client) FlareNativeShowImport(client->FrontBrowser()); }
- (void)exportBookmarks:(id)sender { if (client) FlareNativeShowExport(client->FrontBrowser()); }
- (void)exportFlareData:(id)sender { if (client) FlareNativeShowExportData(client->FrontBrowser()); }
- (void)showArchive:(id)sender { if (client) FlareNativeShowArchive(client->FrontBrowser()); }
- (void)showBoosts:(id)sender { FlareNativeShowBoosts(); }
- (void)switchSpace:(NSMenuItem*)item {
  if (client) FlareNativeSwitchSpace(client->FrontBrowser(), [item.representedObject isEqual:@"next"] ? 1 : [item.representedObject isEqual:@"previous"] ? -1 : 0,
                                   [item.representedObject isKindOfClass:NSNumber.class] ? [item.representedObject intValue] : 0);
}
- (void)showDownloads:(id)sender { if (client) FlareNativeShowDownloads(client->FrontBrowser()); }
// Tools ▸ Download Settings: Flare's own download folder and "ask where to save" choice. Each profile can choose its own in
// Profile Settings.
- (void)chooseDownloadFolder:(id)sender {
  NSOpenPanel* panel = [NSOpenPanel openPanel];
  panel.canChooseDirectories = YES; panel.canChooseFiles = NO; panel.canCreateDirectories = YES; panel.prompt = @"Choose";
  if ([panel runModal] == NSModalResponseOK && panel.URL.path.length) FlareNativeSetDownloadFolder(panel.URL.path.UTF8String);
}
- (void)useDefaultDownloadFolder:(id)sender { FlareNativeSetDownloadFolder(nullptr); }
- (void)toggleAskWhereToSave:(id)sender { FlareNativeSetAskWhereToSave(!FlareNativeAskWhereToSave()); }
- (void)showProfileSettings:(id)sender { FlareNativeShowProfileSettings(); }
// Flare ▸ Settings…: Flare's own Settings window (Chrome's settings page is not part of Flare).
- (void)showSettings:(id)sender { FlareNativeShowSettings(nullptr); }
- (void)checkForUpdates:(id)sender { FlareLayoutCheckForUpdates(); }
- (void)setDefaultBrowser:(id)sender { FlareNativeSetDefaultBrowser(); }
// The workspace operations the shell exposes; the selector names are the shortcut registry IDs (newSplit:, ...).
- (void)workspaceAction:(const char*)operation { auto browser = client ? client->FrontBrowser() : nullptr; if (browser) FlareNativeWorkspaceAction(browser, operation); }
- (void)newSplit:(id)sender { [self workspaceAction:"newSplit"]; }
- (void)newBoost:(id)sender { [self workspaceAction:"newBoost"]; }
- (void)newFolder:(id)sender { [self workspaceAction:"createFolder"]; }
- (void)newSpace:(id)sender { [self workspaceAction:"beginNewSpace"]; }
// Spaces and Tabs menu items about the shown Space or page (NativeShell.mm resolves which one).
- (void)editSpaceTheme:(id)sender { [self workspaceAction:"editCurrentSpaceTheme"]; }
- (void)renameSpace:(id)sender { [self workspaceAction:"renameCurrentSpace"]; }
// Spaces ▸ Delete Space…: the sidebar asks first (Cancel is the default), then sends deleteWorkspace to the layout.
- (void)deleteSpace:(id)sender { [self workspaceAction:"deleteCurrentSpace"]; }
- (void)pinTab:(id)sender { [self workspaceAction:"pinSelectedPage"]; }
- (void)revealTab:(id)sender { [self workspaceAction:"revealSelectedPage"]; }
- (void)clearToday:(id)sender { [self workspaceAction:"clearToday"]; }
- (void)showLibrary:(NSMenuItem*)sender { if (client) FlareNativeShowLibrary(client->FrontBrowser(), [sender.representedObject UTF8String]); }
// Tools ▸ Passwords…, Addresses…, Payment Methods…: Chrome's own managers, opened in the current window's profile.
- (void)showAutofillManager:(NSMenuItem*)sender {
  if (!client || !FlareNativeShowAutofillManager(client->FrontBrowser(), sender.representedObject)) NSBeep();
}
// Tools ▸ Autofill and Passwords: each switch is a Chrome preference of the current window's profile.
- (void)toggleAutofillSwitch:(NSMenuItem*)sender {
  auto browser = client ? client->FrontBrowser() : nullptr;
  if (!browser || !FlareNativeSetAutofillSwitch(browser, sender.representedObject, sender.state != NSControlStateValueOn)) NSBeep();
}
- (void)clearCookiesAndReload:(id)sender { if (client) FlareNativeClearSiteData(client->FrontBrowser(), "cookies"); }
- (void)clearCacheAndReload:(id)sender { if (client) FlareNativeClearSiteData(client->FrontBrowser(), "cache"); }
// Edit ▸ Use Selection for Find: the page's selected text becomes the search and Flare's find bar opens on it.
- (void)useSelectionForFind:(id)sender {
  if (FlarePanelFinderPerform(NSApp.keyWindow, "selection")) return;
  if (client) FlareNativeFind(client->FrontBrowser(), "selection");
}
// Capture items carry their mode ("overlay", "visible", "fullPage", "portrait"); device items a preset name or "off".
- (void)capturePage:(NSMenuItem*)sender { if (client) FlareNativeCapture(client->FrontBrowser(), [sender.representedObject UTF8String]); }
- (void)emulateDevice:(NSMenuItem*)sender { if (client) FlareNativeEmulateDevice(client->FrontBrowser(), [sender.representedObject UTF8String]); }
- (void)askOnPage:(id)sender { if (client) FlareNativeShowAssistant(client->FrontBrowser()); }
// Powerups menu items carry their setting name.
- (void)togglePowerup:(NSMenuItem*)sender {
  const char* name = [sender.representedObject UTF8String];
  FlareNativeSetPowerup(name, !FlareNativePowerup(name));
}
// Items that act as the sidebar's own actions do.
- (void)newDocument:(id)sender { auto browser = client ? client->FrontBrowser() : nullptr; if (browser) FlareNativeWorkspaceAction(browser, "newDocument"); }
- (void)toggleToolbar:(id)sender { auto browser = client ? client->FrontBrowser() : nullptr; if (browser) FlareNativeWorkspaceAction(browser, "toggleToolbar"); }
- (void)showShortcuts:(id)sender { FlareNativeShowShortcuts(); }
- (void)newQuickWindow:(id)sender { FlareNativeNewQuickWindow(); }
- (void)moveBlankTab:(id)sender { if (!client || !FlareNativeMoveBlankTab(client->FrontBrowser())) NSBeep(); }
- (void)newBlankWindow:(id)sender { if (!client || !FlareNativeNewBlankWindow(client->FrontBrowser())) NSBeep(); }
// Quick Window menu items carry the setting they change and its value, separated by a slash ("archive/hours1").
- (void)chooseQuickWindow:(NSMenuItem*)sender {
  NSArray<NSString*>* parts = [sender.representedObject componentsSeparatedByString:@"/"];
  if (parts.count == 2) FlareNativeSetQuickWindowSetting(parts[0].UTF8String, parts[1].UTF8String);
}
- (void)chooseDocumentApp:(NSMenuItem*)sender { FlareNativeSetDocumentApp([sender.representedObject UTF8String]); }
- (void)chooseAppIcon:(NSMenuItem*)sender { FlareNativeSetAppIcon([sender.representedObject UTF8String]); }
- (void)toggleTidyDownloads:(id)sender { FlareNativeSetTidyDownloads(!FlareNativeTidyDownloads()); }
- (void)toggleSidebar:(id)sender {
  auto browser = client ? client->FrontBrowser() : nullptr;
  if (browser) FlareNativeToggleSidebar(browser);
}
- (BOOL)validateMenuItem:(NSMenuItem*)item {
  auto browser = client ? client->FrontBrowser() : nullptr;
  // Tools ▸ Site Styles… stays enabled: right after launch the layout is not connected yet and the choice waits for it.
  if (item.action == @selector(showBoosts:)) return YES;
  if (item.action == @selector(checkForUpdates:)) return YES;
  if (item.action == @selector(setDefaultBrowser:)) {
    item.state = FlareNativeIsDefaultBrowser() ? NSControlStateValueOn : NSControlStateValueOff;
    return FlareNativeBoostsAvailable();
  }
  if (item.action == @selector(newSplit:) || item.action == @selector(newFolder:)
      || item.action == @selector(newSpace:) || item.action == @selector(clearToday:) || item.action == @selector(editSpaceTheme:)
      || item.action == @selector(renameSpace:) || item.action == @selector(deleteSpace:) || item.action == @selector(pinTab:) || item.action == @selector(revealTab:)) return browser && FlareNativeHasSidebar(browser);
  if (item.action == @selector(showLibrary:)) return FlareNativeBoostsAvailable();
  if (item.action == @selector(useSelectionForFind:)) return FlarePanelFinderForWindow(NSApp.keyWindow) != nil || (browser && FlareNativeHasSidebar(browser));
  if (item.action == @selector(clearCookiesAndReload:) || item.action == @selector(clearCacheAndReload:)) return FlareNativeBoostsAvailable() && browser;
  if (item.action == @selector(capturePage:)) return FlareNativeBoostsAvailable() && browser;
  if (item.action == @selector(emulateDevice:)) {
    const std::string current = FlareNativeEmulationName(browser);
    const char* name = [item.representedObject UTF8String];
    item.state = (current.empty() ? !strcmp(name, "off") : current == name) ? NSControlStateValueOn : NSControlStateValueOff;
    return FlareNativeBoostsAvailable() && browser;
  }
  if (item.action == @selector(askOnPage:)) return FlareNativeBoostsAvailable() && FlareNativePowerup("askPage") && browser;
  if (item.action == @selector(togglePowerup:)) {
    item.state = FlareNativePowerup([item.representedObject UTF8String]) ? NSControlStateValueOn : NSControlStateValueOff;
    return FlareNativeBoostsAvailable();
  }
  if (item.action == @selector(showAutofillManager:)) return browser != nullptr;
  if (item.action == @selector(toggleAutofillSwitch:)) {
    NSDictionary* state = FlareNativeAutofillState(browser);
    for (NSDictionary* row in state[@"switches"]) if ([row[@"id"] isEqual:item.representedObject]) item.state = [row[@"on"] boolValue] ? NSControlStateValueOn : NSControlStateValueOff;
    return [state[@"editable"] boolValue];
  }
  if (item.action == @selector(showShortcuts:) || item.action == @selector(newQuickWindow:) || item.action == @selector(newBlankWindow:)) return FlareNativeBoostsAvailable();
  if (item.action == @selector(moveBlankTab:)) return browser != nullptr && FlareNativeIsBlankWindow(browser);
  if (item.action == @selector(chooseQuickWindow:)) {
    NSArray<NSString*>* parts = [item.representedObject componentsSeparatedByString:@"/"];
    item.state = parts.count == 2 && FlareNativeQuickWindowSetting(parts[0].UTF8String) == parts[1].UTF8String ? NSControlStateValueOn : NSControlStateValueOff;
    return FlareNativeBoostsAvailable();
  }
  if (item.action == @selector(newDocument:)) return browser && FlareNativeHasSidebar(browser);
  if (item.action == @selector(toggleToolbar:)) {
    item.title = browser && !FlareNativeToolbarVisible(browser) ? @"Show Toolbar" : @"Hide Toolbar";
    return browser && FlareNativeHasSidebar(browser);
  }
  if (item.action == @selector(chooseDocumentApp:)) {
    item.state = FlareNativeDocumentAppIs([item.representedObject UTF8String]) ? NSControlStateValueOn : NSControlStateValueOff;
    return FlareNativeBoostsAvailable();
  }
  if (item.action == @selector(chooseAppIcon:)) {
    item.state = FlareNativeAppIconIs([item.representedObject UTF8String]) ? NSControlStateValueOn : NSControlStateValueOff;
    return FlareNativeBoostsAvailable();
  }
  if (item.action == @selector(toggleAskWhereToSave:)) {
    item.state = FlareNativeAskWhereToSave() ? NSControlStateValueOn : NSControlStateValueOff;
    return FlareNativeBoostsAvailable();
  }
  if (item.action == @selector(showDownloads:) || item.action == @selector(chooseDownloadFolder:) || item.action == @selector(useDefaultDownloadFolder:)
      || item.action == @selector(showProfileSettings:) || item.action == @selector(showSettings:)) return FlareNativeBoostsAvailable();
  if (item.action == @selector(toggleTidyDownloads:)) {
    item.state = FlareNativeTidyDownloads() ? NSControlStateValueOn : NSControlStateValueOff;
    return FlareNativeBoostsAvailable();
  }
  if (item.action == @selector(importBrowser:) || item.action == @selector(exportBookmarks:) || item.action == @selector(exportFlareData:) || item.action == @selector(showArchive:)) return FlareNativeCanTransfer(browser);
  if (item.action == @selector(toggleSidebar:)) return browser && FlareNativeHasSidebar(browser);
  if (item.action == @selector(switchSpace:)) {
    const int count = browser ? FlareNativeSpaceCount(browser) : 0;
    return [item.representedObject isKindOfClass:NSNumber.class] ? [item.representedObject intValue] <= count : count > 1;
  }
  if (item.action == @selector(closeCurrent:)) return NSApp.keyWindow != nil;
  if (item.action != @selector(command:)) return YES;
  const int identifier = cef_id_for_command_id_name([item.representedObject UTF8String]);
  if (FlarePanelFindActionForCommand(item.representedObject) && FlarePanelFinderForWindow(NSApp.keyWindow)) return YES;
  if ([item.representedObject isEqual:@"IDC_RESTORE_TAB"] && FlareNativeCanTransfer(browser)) return FlareNativeCanReopen(browser);
  // Open Location (⌘L) is Flare's command bar in Flare's own window, where Chrome has no location field to focus (and so reports the
  // command as unavailable, which used to leave the item and its key disabled).
  if ([item.representedObject isEqual:@"IDC_FOCUS_LOCATION"] && browser && FlareNativeHasSidebar(browser)) return YES;
  return browser && identifier >= 0 && browser->GetHost()->CanExecuteChromeCommand(identifier);
}
- (NSMenu*)section:(NSString*)title bar:(NSMenu*)bar {
  NSMenuItem* parent = [[NSMenuItem alloc] initWithTitle:title action:nil keyEquivalent:@""];
  parent.submenu = [[NSMenu alloc] initWithTitle:title];
  [bar addItem:parent];
  return parent.submenu;
}
- (void)add:(NSString*)title command:(NSString*)name key:(NSString*)key modifiers:(NSEventModifierFlags)modifiers menu:(NSMenu*)menu {
  NSMenuItem* item = [[NSMenuItem alloc] initWithTitle:title action:@selector(command:) keyEquivalent:key];
  item.target = self; item.representedObject = name; item.keyEquivalentModifierMask = modifiers;
  [menu addItem:item];
}
- (void)installWithSidebar:(BOOL)sidebar {
  NSMenu* bar = [[NSMenu alloc] init];
  const NSEventModifierFlags cmd = NSEventModifierFlagCommand;
  const NSEventModifierFlags shift = cmd | NSEventModifierFlagShift;
  NSMenu* app = [self section:@"Flare" bar:bar];
  [app addItemWithTitle:@"About Flare" action:@selector(orderFrontStandardAboutPanel:) keyEquivalent:@""];
  [app addItemWithTitle:@"Check for Updates…" action:@selector(checkForUpdates:) keyEquivalent:@""].target = self;
  [app addItem:NSMenuItem.separatorItem];
  NSMenuItem* settingsItem = [app addItemWithTitle:@"Settings…" action:@selector(showSettings:) keyEquivalent:@","];
  settingsItem.target = self; settingsItem.keyEquivalentModifierMask = cmd;
  if (sidebar) {
    [app addItemWithTitle:@"Set as Default Browser" action:@selector(setDefaultBrowser:) keyEquivalent:@""].target = self;
    NSMenuItem* importItem = [app addItemWithTitle:@"Import from Another Browser…" action:@selector(importBrowser:) keyEquivalent:@""];
    importItem.target = self;
  }
  [app addItem:NSMenuItem.separatorItem];
  NSMenuItem* servicesItem = [app addItemWithTitle:@"Services" action:nil keyEquivalent:@""];
  servicesItem.submenu = [[NSMenu alloc] initWithTitle:@"Services"];
  NSApp.servicesMenu = servicesItem.submenu;
  [app addItem:NSMenuItem.separatorItem];
  [app addItemWithTitle:@"Hide Flare" action:@selector(hide:) keyEquivalent:@"h"];
  NSMenuItem* others = [app addItemWithTitle:@"Hide Others" action:@selector(hideOtherApplications:) keyEquivalent:@"h"];
  others.keyEquivalentModifierMask = cmd | NSEventModifierFlagOption;
  [app addItemWithTitle:@"Show All" action:@selector(unhideAllApplications:) keyEquivalent:@""];
  [app addItem:NSMenuItem.separatorItem];
  [app addItemWithTitle:@"Quit Flare" action:@selector(terminate:) keyEquivalent:@"q"];
  NSMenu* file = [self section:@"File" bar:bar];
  [self add:@"New Tab" command:@"IDC_NEW_TAB" key:@"t" modifiers:cmd menu:file];
  if (sidebar) {
    [file addItemWithTitle:@"New Folder" action:@selector(newFolder:) keyEquivalent:@""].target = self;
    [file addItemWithTitle:@"New Quick Window" action:@selector(newQuickWindow:) keyEquivalent:@""].target = self;
  }
  [self add:@"New Window" command:@"IDC_NEW_WINDOW" key:@"n" modifiers:cmd menu:file];
  if (sidebar) {
    NSMenuItem* blank = [file addItemWithTitle:@"New Blank Window" action:@selector(newBlankWindow:) keyEquivalent:@"n"];
    blank.keyEquivalentModifierMask = shift | NSEventModifierFlagOption;
    blank.target = self;
    [file addItemWithTitle:@"Move Tab to Saved Window" action:@selector(moveBlankTab:) keyEquivalent:@""].target = self;
  }
  [self add:@"New Private Window" command:@"IDC_NEW_INCOGNITO_WINDOW" key:@"n" modifiers:shift menu:file];
  [self add:@"Open File…" command:@"IDC_OPEN_FILE" key:@"o" modifiers:cmd menu:file];
  [self add:@"Open Location…" command:@"IDC_FOCUS_LOCATION" key:@"l" modifiers:cmd menu:file];
  if (sidebar) {
    NSMenuItem* exportItem = [file addItemWithTitle:@"Export Bookmarks…" action:@selector(exportBookmarks:) keyEquivalent:@""];
    exportItem.target = self;
    NSMenuItem* exportDataItem = [file addItemWithTitle:@"Export Flare Data…" action:@selector(exportFlareData:) keyEquivalent:@""];
    exportDataItem.target = self;
  }
  [file addItem:NSMenuItem.separatorItem];
  NSMenuItem* close = [file addItemWithTitle:@"Close" action:@selector(closeCurrent:) keyEquivalent:@"w"];
  close.target = self;
  [self add:@"Save Page As…" command:@"IDC_SAVE_PAGE" key:@"s" modifiers:sidebar ? shift : cmd menu:file];
  [self add:@"Print…" command:@"IDC_PRINT" key:@"p" modifiers:cmd menu:file];
  NSMenu* edit = [self section:@"Edit" bar:bar];
  for (NSArray<NSString*>* entry in @[@[@"Undo",@"undo:",@"z"], @[@"Redo",@"redo:",@"Z"],
      @[@"Cut",@"cut:",@"x"], @[@"Copy",@"copy:",@"c"], @[@"Paste",@"paste:",@"v"], @[@"Select All",@"selectAll:",@"a"]]) {
    NSMenuItem* item = [edit addItemWithTitle:entry[0] action:NSSelectorFromString(entry[1]) keyEquivalent:entry[2].lowercaseString];
    item.keyEquivalentModifierMask = [entry[2] isEqualToString:@"Z"] ? shift : cmd;
  }
  [edit addItem:NSMenuItem.separatorItem];
  [self add:@"Find in Page…" command:@"IDC_FIND" key:@"f" modifiers:cmd menu:edit];
  [self add:@"Find Next" command:@"IDC_FIND_NEXT" key:@"g" modifiers:cmd menu:edit];
  [self add:@"Find Previous" command:@"IDC_FIND_PREVIOUS" key:@"g" modifiers:shift menu:edit];
  if (sidebar) [edit addItemWithTitle:@"Use Selection for Find" action:@selector(useSelectionForFind:) keyEquivalent:@"e"].target = self;
  NSMenu* view = [self section:@"View" bar:bar];
  // Flare's own sidebar is the vertical tab strip (Toggle Sidebar below); Chromium's toggle has nothing to act on there.
  if (!sidebar) [self add:@"Toggle Vertical Tabs" command:@"IDC_TOGGLE_VERTICAL_TABS" key:@"" modifiers:0 menu:view];
  if (sidebar) {
    NSMenuItem* toggle = [view addItemWithTitle:@"Toggle Sidebar" action:@selector(toggleSidebar:) keyEquivalent:@"s"];
    toggle.target = self;
  }
  if (sidebar) {
    // The WebKit app's default is ⇧⌘B; the title follows the setting.
    NSMenuItem* toolbar = [view addItemWithTitle:@"Hide Toolbar" action:@selector(toggleToolbar:) keyEquivalent:@"b"];
    toolbar.keyEquivalentModifierMask = shift; toolbar.target = self;
  }
  [self add:@"Reload" command:@"IDC_RELOAD" key:@"r" modifiers:cmd menu:view];
  [self add:@"Reload Without Cache" command:@"IDC_RELOAD_BYPASSING_CACHE" key:@"r" modifiers:shift menu:view];
  if (sidebar) {
    [view addItemWithTitle:@"Clear Cookies and Reload" action:@selector(clearCookiesAndReload:) keyEquivalent:@""].target = self;
    [view addItemWithTitle:@"Clear Cache and Reload" action:@selector(clearCacheAndReload:) keyEquivalent:@""].target = self;
  }
  [view addItem:NSMenuItem.separatorItem];
  [self add:@"Zoom In" command:@"IDC_ZOOM_PLUS" key:@"+" modifiers:cmd menu:view];
  [self add:@"Zoom Out" command:@"IDC_ZOOM_MINUS" key:@"-" modifiers:cmd menu:view];
  [self add:@"Actual Size" command:@"IDC_ZOOM_NORMAL" key:@"0" modifiers:cmd menu:view];
  [self add:@"Toggle Full Screen" command:@"IDC_FULLSCREEN" key:@"f" modifiers:cmd | NSEventModifierFlagControl menu:view];
  [self add:@"Developer Tools" command:@"IDC_DEV_TOOLS" key:@"i" modifiers:cmd | NSEventModifierFlagOption menu:view];
  if (sidebar) {
    // The WebKit app's keys: ⌥⌘] and ⌥⌘[ for next and previous, ⌃1…⌃9 for a numbered Space.
    NSMenu* spaces = [self section:@"Spaces" bar:bar];
    [spaces addItemWithTitle:@"New Space" action:@selector(newSpace:) keyEquivalent:@""].target = self;
    [spaces addItemWithTitle:@"Edit Theme…" action:@selector(editSpaceTheme:) keyEquivalent:@""].target = self;
    [spaces addItemWithTitle:@"Rename Space" action:@selector(renameSpace:) keyEquivalent:@""].target = self;
    [spaces addItemWithTitle:@"Delete Space…" action:@selector(deleteSpace:) keyEquivalent:@""].target = self;
    [spaces addItem:NSMenuItem.separatorItem];
    NSMenuItem* next = [spaces addItemWithTitle:@"Next Space" action:@selector(switchSpace:) keyEquivalent:@"]"];
    next.keyEquivalentModifierMask = cmd | NSEventModifierFlagOption; next.target = self; next.representedObject = @"next";
    NSMenuItem* previous = [spaces addItemWithTitle:@"Previous Space" action:@selector(switchSpace:) keyEquivalent:@"["];
    previous.keyEquivalentModifierMask = cmd | NSEventModifierFlagOption; previous.target = self; previous.representedObject = @"previous";
    [spaces addItem:NSMenuItem.separatorItem];
    for (int n = 1; n <= 9; n++) {
      NSMenuItem* go = [spaces addItemWithTitle:[NSString stringWithFormat:@"Go to Space %d", n] action:@selector(switchSpace:) keyEquivalent:[NSString stringWithFormat:@"%d", n]];
      go.keyEquivalentModifierMask = NSEventModifierFlagControl; go.target = self; go.representedObject = @(n);
    }
    [spaces addItem:NSMenuItem.separatorItem];
    NSMenuItem* manage = [spaces addItemWithTitle:@"Manage Spaces…" action:@selector(showLibrary:) keyEquivalent:@""];
    manage.target = self; manage.representedObject = @"spaces";
  }
  [view addItem:NSMenuItem.separatorItem];
  NSMenuItem* toolsParent = [view addItemWithTitle:@"Tools" action:nil keyEquivalent:@""];
  NSMenu* tools = [[NSMenu alloc] initWithTitle:@"Tools"];
  toolsParent.submenu = tools;
  if (sidebar) {
    // The WebKit app's default is ⇧⌘2 for Capture.
    NSMenuItem* capture = [tools addItemWithTitle:@"Capture…" action:@selector(capturePage:) keyEquivalent:@"2"];
    capture.keyEquivalentModifierMask = shift; capture.target = self; capture.representedObject = @"overlay";
    for (NSArray* entry in @[@[@"Capture Visible Page", @"visible"], @[@"Capture Full Page", @"fullPage"], @[@"Capture in Portrait Mode…", @"portrait"]]) {
      NSMenuItem* item = [tools addItemWithTitle:entry[0] action:@selector(capturePage:) keyEquivalent:@""];
      item.target = self; item.representedObject = entry[1];
    }
    NSMenuItem* deviceItem = [tools addItemWithTitle:@"Emulate Device" action:nil keyEquivalent:@""];
    NSMenu* devices = [[NSMenu alloc] initWithTitle:@"Emulate Device"];
    for (NSArray* entry in @[@[@"Off", @"off"], @[@"Phone", @"phone"], @[@"Large Phone", @"largePhone"], @[@"Tablet", @"tablet"], @[@"Small Laptop", @"laptop"]]) {
      NSMenuItem* item = [devices addItemWithTitle:entry[0] action:@selector(emulateDevice:) keyEquivalent:@""];
      item.target = self; item.representedObject = entry[1];
    }
    deviceItem.submenu = devices;
  }
  if (sidebar) [tools addItemWithTitle:@"Tidy Downloads" action:@selector(toggleTidyDownloads:) keyEquivalent:@""].target = self;
  if (sidebar) {
    [tools addItemWithTitle:@"Ask on Page…" action:@selector(askOnPage:) keyEquivalent:@""].target = self;
  }
  [self add:sidebar ? @"Open Chrome Downloads Page" : @"Downloads" command:@"IDC_SHOW_DOWNLOADS" key:sidebar ? @"" : @"j" modifiers:sidebar ? 0 : shift menu:tools];
  if (sidebar) {
  [tools addItem:NSMenuItem.separatorItem];
  for (NSArray* entry in @[@[@"Passwords…", @"passwords"], @[@"Addresses…", @"addresses"], @[@"Payment Methods…", @"payments"]]) {
    NSMenuItem* item = [tools addItemWithTitle:entry[0] action:@selector(showAutofillManager:) keyEquivalent:@""];
    item.target = self; item.representedObject = entry[1];
  }
  [tools addItem:NSMenuItem.separatorItem];
  }
  // History: Chrome's History command ids. Reopen Closed Tab goes through Flare's own record of closed pages (see `command:`).
  NSMenu* history = [self section:@"History" bar:bar];
  [self add:@"Show History" command:@"IDC_SHOW_HISTORY" key:@"y" modifiers:cmd menu:history];
  [self add:@"Reopen Closed Tab" command:@"IDC_RESTORE_TAB" key:@"t" modifiers:shift menu:history];
  [history addItem:NSMenuItem.separatorItem];
  [self add:@"Back" command:@"IDC_BACK" key:@"[" modifiers:cmd menu:history];
  [self add:@"Forward" command:@"IDC_FORWARD" key:@"]" modifiers:cmd menu:history];
  NSMenu* tabs = [self section:@"Tabs" bar:bar];
  if (sidebar) [tabs addItemWithTitle:@"New Split" action:@selector(newSplit:) keyEquivalent:@""].target = self;
  if (sidebar) {
    // ⌘D is Chrome's bookmark key; Flare has no bookmark bar in the sidebar window, so Pin Tab takes it there.
    NSMenuItem* pin = [tabs addItemWithTitle:@"Pin Tab" action:@selector(pinTab:) keyEquivalent:@"d"];
    pin.keyEquivalentModifierMask = cmd; pin.target = self;
    [tabs addItemWithTitle:@"New Folder…" action:@selector(newFolder:) keyEquivalent:@""].target = self;
    [tabs addItemWithTitle:@"Reveal Tab in Sidebar" action:@selector(revealTab:) keyEquivalent:@""].target = self;
    [tabs addItem:NSMenuItem.separatorItem];
  }
  [self add:@"Duplicate Tab" command:@"IDC_DUPLICATE_TAB" key:@"" modifiers:0 menu:tabs];
  // Next/Previous Tab are Chrome tab-strip commands (IDC_SELECT_NEXT_TAB / IDC_SELECT_PREVIOUS_TAB). Flare's sidebar window has no
  // Chrome tab strip, so Chrome reports them unavailable there and they could never be enabled; only Chrome's own frame gets them.
  if (!sidebar) {
    [self add:@"Next Tab" command:@"IDC_SELECT_NEXT_TAB" key:@"" modifiers:0 menu:tabs];
    [self add:@"Previous Tab" command:@"IDC_SELECT_PREVIOUS_TAB" key:@"" modifiers:0 menu:tabs];
  }
  if (sidebar) {
    NSMenu* archiveMenu = [self section:@"Archive" bar:bar];
    NSMenuItem* archiveItem = [archiveMenu addItemWithTitle:@"Archive…" action:@selector(showLibrary:) keyEquivalent:@"a"];
    archiveItem.keyEquivalentModifierMask = shift;
    archiveItem.target = self;
    archiveItem.representedObject = @"archive";
    [archiveMenu addItemWithTitle:@"Clear Today's Tabs" action:@selector(clearToday:) keyEquivalent:@""].target = self;
    [archiveMenu addItem:NSMenuItem.separatorItem];
    NSMenuItem* library = [archiveMenu addItemWithTitle:@"Library…" action:@selector(showLibrary:) keyEquivalent:@""];
    library.target = self; library.representedObject = @"spaces";
    NSMenuItem* downloadsItem = [archiveMenu addItemWithTitle:@"Downloads…" action:@selector(showLibrary:) keyEquivalent:@"j"];
    downloadsItem.keyEquivalentModifierMask = shift; downloadsItem.target = self; downloadsItem.representedObject = @"downloads";
  }
  NSMenu* extensions = [self section:@"Extensions" bar:bar];
  [self add:@"Manage Extensions…" command:@"IDC_MANAGE_EXTENSIONS" key:@"" modifiers:0 menu:extensions];
  [self add:@"Chrome Web Store…" command:@"IDC_EXTENSIONS_SUBMENU_VISIT_CHROME_WEB_STORE" key:@"" modifiers:0 menu:extensions];
  NSMenu* window = [self section:@"Window" bar:bar];
  [window addItemWithTitle:@"Minimize" action:@selector(performMiniaturize:) keyEquivalent:@"m"];
  [window addItemWithTitle:@"Zoom" action:@selector(performZoom:) keyEquivalent:@""];
  [window addItemWithTitle:@"Bring All to Front" action:@selector(arrangeInFront:) keyEquivalent:@""];
  NSApp.windowsMenu = window;
  NSMenu* help = [self section:@"Help" bar:bar];
  if (sidebar) [help addItemWithTitle:@"Keyboard Shortcuts…" action:@selector(showShortcuts:) keyEquivalent:@""].target = self;
  NSApp.helpMenu = help;
  NSApp.mainMenu = bar;
}
@end

// Finder double-clicks and Dock drops arrive as the open-documents Apple event. Space files (.flarespace) go to the normal Import Space card; any other file is handed on to the application delegate as before.
@interface FlareDocumentOpener : NSObject
+ (void)install;
@end
@implementation FlareDocumentOpener
+ (void)install {
  static FlareDocumentOpener* opener;
  if (opener) return;
  opener = [[FlareDocumentOpener alloc] init];
  [[NSAppleEventManager sharedAppleEventManager] setEventHandler:opener andSelector:@selector(open:withReply:)
                                                  forEventClass:kCoreEventClass andEventID:kAEOpenDocuments];
}
- (void)open:(NSAppleEventDescriptor*)event withReply:(NSAppleEventDescriptor*)reply {
  NSAppleEventDescriptor* list = [event paramDescriptorForKeyword:keyDirectObject];
  NSMutableArray<NSString*>* others = [NSMutableArray array];
  for (NSInteger i = 1; i <= list.numberOfItems; i++) {
    NSAppleEventDescriptor* item = [[list descriptorAtIndex:i] coerceToDescriptorType:typeFileURL];
    NSURL* url = item.stringValue.length ? [NSURL URLWithString:item.stringValue] : nil;
    if (!url.isFileURL || !url.path.length) continue;
    if (!FlareLayoutImportSpaceFile(url.path.UTF8String)) [others addObject:url.path];
  }
  id<NSApplicationDelegate> delegate = NSApp.delegate;
  if (others.count && [delegate respondsToSelector:@selector(application:openFiles:)]) [delegate application:NSApp openFiles:others];
}
@end

@interface FlareChromiumApplication : NSApplication <CefAppProtocol>
@property(nonatomic) BOOL handlingSendEvent;
- (void)cancelTerminate:(id)sender;
@end
@implementation FlareChromiumApplication
- (BOOL)isHandlingSendEvent { return self.handlingSendEvent; }
- (void)sendEvent:(NSEvent*)event {
  CefScopedSendingEvent scope;
  [super sendEvent:event];
}
- (void)terminate:(id)sender { if (client) client->RequestQuit(); }
// Chrome calls this application hook when a beforeunload dialog is declined,
// including a tab-only close. NSApplication does not implement it itself.
- (void)cancelTerminate:(id)sender { if (client) client->CancelQuit(); }
@end

int main(int argc, char* argv[]) {
  @autoreleasepool {
    CefScopedLibraryLoader loader;
    if (!loader.LoadInMain()) return 1;
    [FlareChromiumApplication sharedApplication];
    if (![NSApp isKindOfClass:FlareChromiumApplication.class]) {
      fprintf(stderr, "Flare: application initialized before the CEF event adapter\n");
      return 2;
    }
    [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
    // Flare draws its own tabs. AppKit's window tabbing adds Show Tab Bar, Show All Tabs, Merge All Windows and Move Tab to New
    // Window to the View and Window menus, where they are always disabled.
    NSWindow.allowsAutomaticWindowTabbing = NO;
    // The shared colour panel belongs to no window of ours and is never restored at launch. It is not created here (building
    // it took tens of milliseconds before the engine could start): the Site Style colour well marks it not restorable when
    // it opens it, so it is never saved for restoring. A panel restored from an older saved state, or shown by something
    // outside our code, is closed once the app finishes launching and shortly after.
    // The theme designer's colour picker opens the same panel: it is made not restorable as soon as it is used or focused.
    for (NSNotificationName name in @[NSWindowDidBecomeKeyNotification, NSColorPanelColorDidChangeNotification])
      [NSNotificationCenter.defaultCenter addObserverForName:name object:nil queue:nil usingBlock:^(NSNotification* note) {
        if ([note.object isKindOfClass:NSColorPanel.class]) ((NSColorPanel*)note.object).restorable = NO;
      }];
    [NSNotificationCenter.defaultCenter addObserverForName:NSApplicationDidFinishLaunchingNotification object:nil queue:nil
        usingBlock:^(NSNotification*) {
      for (double delay : {0.0, 0.5, 1.5})
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
          if (NSColorPanel.sharedColorPanelExists) [NSColorPanel.sharedColorPanel orderOut:nil];
        });
    }];
    CefMainArgs mainArgs(argc, argv);
    auto args = CefCommandLine::CreateCommandLine();
    args->InitFromArgv(argc, argv);
    if (args->HasSwitch("no-sandbox") || args->HasSwitch("disable-web-security") ||
        args->HasSwitch("remote-debugging-address") || args->HasSwitch("user-data-dir") ||
        args->HasSwitch("profile-directory")) {
      fprintf(stderr, "Flare: unsafe runtime override refused\n"); return 2;
    }
    NSString* root = [NSString stringWithUTF8String:
        args->GetSwitchValue("flare-data-root").ToString().c_str()];
    if (!root.length && [[NSBundle.mainBundle objectForInfoDictionaryKey:@"FlareUseDefaultProfile"] boolValue]) {
      NSString* support = NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES).firstObject;
      root = FlareDefaultDataRoot(support);
    }
    // An explicit new root prevents a migration preview from opening or
    // rewriting a WebKit, Chrome, Brave or existing Flare profile by accident.
    if (!root.isAbsolutePath || [root isEqualToString:@"/"]) {
      fprintf(stderr, "Usage: FlareChromium --flare-data-root=<new absolute directory> [--flare-url=https://example.com]\n");
      return 2;
    }
    NSError* error = nil;
    if (![[NSFileManager defaultManager] createDirectoryAtPath:root
          withIntermediateDirectories:YES attributes:@{NSFilePosixPermissions:@0700} error:&error]) {
      fprintf(stderr, "Flare: cannot create data root\n"); return 2;
    }
    // CEF canonicalizes root_cache_path itself. Give BOTH paths the same
    // canonical owner, including macOS's /var -> /private/var mapping.
    char* resolved = realpath(root.fileSystemRepresentation, nullptr);
    if (!resolved) { fprintf(stderr, "Flare: cannot canonicalize data root\n"); return 2; }
    const std::string canonicalRoot(resolved);
    free(resolved);
    NSString* owner = [root stringByAppendingPathComponent:@"flare-chromium-owner"];
    if (![[NSFileManager defaultManager] fileExistsAtPath:owner]) {
      NSArray* files = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:root error:&error];
      if (!files || files.count != 0) {
        fprintf(stderr, "Flare: refusing an unowned nonempty data root\n"); return 2;
      }
      if (![@"flare-chromium-preview-v1\n" writeToFile:owner atomically:YES
           encoding:NSUTF8StringEncoding error:&error]) return 2;
    } else if (![[NSString stringWithContentsOfFile:owner encoding:NSUTF8StringEncoding error:&error]
                 isEqualToString:@"flare-chromium-preview-v1\n"]) {
      fprintf(stderr, "Flare: invalid data-root ownership marker\n"); return 2;
    }
    CefSettings settings;
    CefString(&settings.root_cache_path) = canonicalRoot;
    CefString(&settings.cache_path) = canonicalRoot + "/Default";
    CefString(&settings.keychain_service_name) = "Flare Safe Storage";
    CefString(&settings.keychain_account_name) = "Flare";
    CefString(&settings.log_file) = [root stringByAppendingPathComponent:@"chromium.log"].UTF8String;
    const std::string layoutPath = canonicalRoot + "/FlareLayout";
    std::unique_ptr<void, decltype(&FlareLayoutDestroy)> layout(
      FlareLayoutCreate(reinterpret_cast<const uint8_t*>(layoutPath.data()), layoutPath.size()), FlareLayoutDestroy);
    if (!layout) { fprintf(stderr, "Flare: cannot open the layout adapter\n"); return 2; }
    void* layoutHandle = layout.get();
    FlareNativeConfigureWorkspaces(layoutHandle,FlareWantsNativeSidebar(args),!args->HasSwitch("flare-url"));
    CefRefPtr<Runtime> runtime = new Runtime();
    if (!CefInitialize(mainArgs, settings, runtime, nullptr)) { FlareNativeShutdown(); return CefGetExitCode(); }
    __attribute__((objc_precise_lifetime)) FlareApplicationMenu* menu = [[FlareApplicationMenu alloc] init];
    [menu installWithSidebar:FlareWantsNativeSidebar(args)];
    if (FlareWantsNativeSidebar(args)) [FlareDocumentOpener install];
    // Remember the menu's own shortcuts and apply the user's changes to them.
    if (FlareWantsNativeSidebar(args) && !FlareLayoutInstallShortcuts(layoutHandle)) fprintf(stderr, "Flare: menu shortcuts could not be applied\n");
    if (FlareWantsNativeSidebar(args)) FlareNativeApplyAppIcon();
    if (FlareWantsNativeSidebar(args)) FlareNativeInstallExtensionKeys();
    // Test runs never open a downloaded file or a Finder window.
    FlareLayoutDownloadFilesSimulated(args->HasSwitch("flare-test-controls"));
    // The global shortcut stays off unless Flare's saved setting names a key; test runs only log what would be registered.
    if (FlareWantsNativeSidebar(args)) { FlareNativeStartQuickWindow(args->HasSwitch("flare-test-controls")); FlareNativeStartMaintenance(args->HasSwitch("flare-test-controls")); }
    fprintf(stderr, "Flare: CEF %s initialized\n", CEF_VERSION);
    // Test drivers terminate only their owned process. Route SIGTERM through
    // Chromium's normal close path, then release all browser refs before shutdown.
    signal(SIGTERM, SIG_IGN);
    dispatch_source_t term = dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL,
                                                    SIGTERM, 0, dispatch_get_main_queue());
    dispatch_source_set_event_handler(term, ^{ if (client) client->RequestQuit(); });
    dispatch_resume(term);
    dispatch_source_t controls = nil;
    __block BOOL controlsOpen = YES;
    // Test-only pipe, never a page binding or a production debugger. It drives
    // the same native control actions used by a person in the sidebar.
    if (args->HasSwitch("flare-test-controls")) {
      controls = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, STDIN_FILENO, 0, dispatch_get_main_queue());
      __block NSMutableData* pending = [NSMutableData data];
      dispatch_source_set_event_handler(controls, ^{
        if (!controlsOpen) return;
        char bytes[1024];
        ssize_t count = read(STDIN_FILENO, bytes, sizeof(bytes));
        if (count <= 0) { dispatch_source_cancel(controls); return; }
        [pending appendBytes:bytes length:count];
        if (pending.length > 4096) { pending.length = 0; return; }
        NSString* lines = [[NSString alloc] initWithData:pending encoding:NSUTF8StringEncoding];
        if (!lines) { pending.length = 0; return; }
        NSRange newline;
        while ((newline = [lines rangeOfString:@"\n"]).location != NSNotFound) {
          NSString* command = [lines substringToIndex:newline.location];
          if ([command isEqualToString:@"quit"]) [NSApp terminate:nil];
          else if ([command hasPrefix:@"layout "]) {
            NSData* request = [[command substringFromIndex:7] dataUsingEncoding:NSUTF8StringEncoding];
            char* reply = FlareLayoutExecute(layoutHandle, static_cast<const uint8_t*>(request.bytes), request.length);
            if (reply) { fprintf(stdout, "FLARE_LAYOUT %s\n", reply); fflush(stdout); FlareLayoutFreeString(reply); }
            // The Site Styles window reports its own edits to native code; a test driving the layout directly does it here.
            for (NSString* name in @[@"importBoost", @"saveBoost", @"setBoostEnabled", @"setBoostScript", @"deleteBoost"])
              if ([command containsString:[NSString stringWithFormat:@"\"operation\":\"%@\"", name]]) { FlareNativeBoostsChanged(); break; }
          }
          else if ([command hasPrefix:@"select-extension-folder "]) {
            if (client) client->SelectExtensionFolderForTest([command substringFromIndex:24].UTF8String);
            FlareNativeRunTestCommand("status");
          }
          else if ([command hasPrefix:@"focus "]) {
            if (client) client->FocusForTest([[command substringFromIndex:6] intValue]);
            FlareNativeRunTestCommand("status");
          }
          else if ([command hasPrefix:@"dialog "]) {
            NSArray<NSString*>* parts = [command componentsSeparatedByString:@" "];
            if (parts.count == 3 && ([parts[1] isEqual:@"stay"] || [parts[1] isEqual:@"leave"]))
              FlareBeforeUnloadRespondForTest(parts[2].intValue, [parts[1] isEqual:@"leave"]);
            FlareNativeRunTestCommand("status");
          }
          else if ([command isEqualToString:@"notifications"]) {
            // Runtime checks with --flare-test-notifications: the notifications recorded instead of posted.
            char* recorded = FlareNotificationRecorded();
            if (recorded) { fprintf(stdout, "FLARE_NOTIFICATIONS %s\n", recorded); fflush(stdout); FlareLayoutFreeString(recorded); }
          }
          else if ([command isEqualToString:@"close-window"]) {
            [FlareNativeBrowserWindowForUIWindow(NSApp.keyWindow) performClose:nil];
            FlareNativeRunTestCommand("status");
          }
          else if ([command hasPrefix:@"download "]) {
            // Runtime checks: "download <action> <record> [private]" runs a Downloads action as the panel's button would,
            // including Chromium's part, and reports the layout's answer.
            NSArray<NSString*>* parts = [command componentsSeparatedByString:@" "];
            if (parts.count >= 2) {
              NSDictionary* reply = FlareNativeDownloadAction(parts[1], parts.count > 2 ? parts[2] : nil, parts.count > 3 && [parts[3] isEqual:@"private"]);
              NSData* json = reply ? [NSJSONSerialization dataWithJSONObject:reply options:0 error:nil] : nil;
              if (json) { fprintf(stdout, "FLARE_LAYOUT %.*s\n", (int)json.length, (const char*)json.bytes); fflush(stdout); }
            }
          }
          else if ([command hasPrefix:@"autofill "]) {
            // Runtime checks: "autofill state", "autofill set <passwords|addresses|payments> <true|false>" and "autofill open <id>" act
            // on the front window as the menu items do, and report the profile's switches as a layout reply.
            NSArray<NSString*>* parts = [command componentsSeparatedByString:@" "];
            auto front = client ? client->FrontBrowser() : nullptr;
            bool done = parts.count >= 2;
            if (parts.count == 4 && [parts[1] isEqual:@"set"]) done = FlareNativeSetAutofillSwitch(front, parts[2], [parts[3] isEqual:@"true"]);
            else if (parts.count == 3 && [parts[1] isEqual:@"open"]) done = FlareNativeShowAutofillManager(front, parts[2]);
            NSMutableDictionary* reply = [@{@"ok":@(done)} mutableCopy];
            if (NSDictionary* state = FlareNativeAutofillState(front)) reply[@"autofill"] = state;
            NSData* json = [NSJSONSerialization dataWithJSONObject:reply options:0 error:nil];
            if (json) { fprintf(stdout, "FLARE_LAYOUT %.*s\n", (int)json.length, (const char*)json.bytes); fflush(stdout); }
          }
          else if ([command hasPrefix:@"ext-commands "]) {
            // Runtime checks of the engine's extension command exports on the front window's page: "ext-commands list",
            // "ext-commands set <id> <command> [keystroke]" and "ext-commands run <id> <command>". The reply is a layout reply.
            NSArray<NSString*>* parts = [command componentsSeparatedByString:@" "];
            auto front = client ? client->FrontBrowser() : nullptr;
            std::string text;
            bool done = parts.count >= 2 && FlareNativeExtensionCommandsTest(front, parts[1].UTF8String, parts.count > 2 ? parts[2].UTF8String : nullptr,
                                                                           parts.count > 3 ? parts[3].UTF8String : nullptr, parts.count > 4 ? [[parts subarrayWithRange:NSMakeRange(4, parts.count - 4)] componentsJoinedByString:@" "].UTF8String : "", &text);
            NSMutableDictionary* reply = [@{@"ok":@(done)} mutableCopy];
            if (done) reply[@"result"] = [NSString stringWithUTF8String:text.c_str()];
            NSData* json = [NSJSONSerialization dataWithJSONObject:reply options:0 error:nil];
            if (json) { fprintf(stdout, "FLARE_LAYOUT %.*s\n", (int)json.length, (const char*)json.bytes); fflush(stdout); }
          }
          else if ([command isEqualToString:@"show-shortcuts"] || [command hasPrefix:@"shortcuts-ext "]) {
            // Runtime checks: open the shortcuts window ("show-shortcuts"), or act on its extension rows ("shortcuts-ext state",
            // "shortcuts-ext record {...}", "shortcuts-ext clear <key>"). The reply is a layout reply.
            if ([command isEqualToString:@"show-shortcuts"]) FlareNativeShowShortcuts();
            NSArray<NSString*>* parts = [command componentsSeparatedByString:@" "];
            NSString* operation = parts.count > 1 ? parts[1] : @"state";
            NSString* argument = parts.count > 2 ? [[parts subarrayWithRange:NSMakeRange(2, parts.count - 2)] componentsJoinedByString:@" "] : @"";
            char* state = FlareLayoutShortcutsForTest(operation.UTF8String, argument.UTF8String);
            if (state) { fprintf(stdout, "FLARE_LAYOUT {\"ok\":true,\"shortcuts\":%s}\n", state); fflush(stdout); free(state); }
            else { fprintf(stdout, "FLARE_LAYOUT {\"ok\":false}\n"); fflush(stdout); }
          }
          else if ([command isEqualToString:@"close-shortcuts"]) {
            FlareLayoutCloseShortcuts();
            fprintf(stdout, "FLARE_LAYOUT {\"ok\":true}\n"); fflush(stdout);
          }
          else if ([command isEqualToString:@"show-downloads"]) {
            FlareNativeShowDownloads(client ? client->FrontBrowser() : nullptr);
            FlareNativeRunTestCommand("status");
          }
          else if ([command isEqualToString:@"close-downloads"]) {
            FlareLayoutCloseDownloadsPanels();
            FlareNativeRunTestCommand("status");
          }
          else if ([command isEqualToString:@"close-profile-settings"]) {
            FlareLayoutCloseProfileSettings();
            FlareNativeRunTestCommand("status");
          }
          else if ([command isEqualToString:@"show-profile-settings"] || [command isEqualToString:@"profile-settings-state"]) {
            // Runtime checks: open Profile Settings (or only read its state); the state is reported as a layout reply.
            if ([command isEqualToString:@"show-profile-settings"]) FlareNativeShowProfileSettings();
            char* state = FlareLayoutProfileSettingsState();
            if (state) { fprintf(stdout, "FLARE_LAYOUT {\"ok\":true,\"profileSettings\":%s}\n", state); fflush(stdout); FlareLayoutFreeString(state); }
          }
          else if ([command isEqualToString:@"media-state"]) {
            fprintf(stdout, "FLARE_LAYOUT {\"ok\":true,\"mediaRows\":%s,\"muteRows\":%s}\n", FlareNativeMediaStateJSON().UTF8String, FlareNativeMuteRowsJSON().UTF8String); fflush(stdout);
          }
          else if ([command hasPrefix:@"translation-test "]) {
            // Runtime checks: translate or restore the front page through the production host with a stand-in translator.
            const bool started = client && FlareNativeTranslationTest(client->FrontBrowser(), [command substringFromIndex:17].UTF8String, [](const char* json) {
              fprintf(stdout, "FLARE_LAYOUT {\"ok\":true,\"translation\":%s}\n", json ? json : "{}"); fflush(stdout);
            });
            if (!started) { fprintf(stdout, "FLARE_LAYOUT {\"ok\":false}\n"); fflush(stdout); }
          }
          else if ([command isEqualToString:@"translate-selection-text"]) {
            const bool started = client && FlareNativeTranslateSelection(client->FrontBrowser(), ^(NSString* text) {
              NSData* json = [NSJSONSerialization dataWithJSONObject:@{@"ok":@YES,@"selection":text ?: @""} options:0 error:nil];
              fprintf(stdout, "FLARE_LAYOUT %.*s\n", (int)json.length, (const char*)json.bytes); fflush(stdout);
            });
            if (!started) { fprintf(stdout, "FLARE_LAYOUT {\"ok\":false}\n"); fflush(stdout); }
          }
          else if ([command isEqualToString:@"show-translation"] || [command isEqualToString:@"translation-state"]) {
            if ([command isEqualToString:@"show-translation"] && client) FlareNativeShowTranslation(client->FrontBrowser());
            char* state = FlareLayoutTranslationState();
            if (state) { fprintf(stdout, "FLARE_LAYOUT {\"ok\":true,\"translationWindow\":%s}\n", state); fflush(stdout); FlareLayoutFreeString(state); }
          }
          else if ([command isEqualToString:@"close-translation"]) {
            FlareLayoutCloseTranslation();
            FlareNativeRunTestCommand("status");
          }
          else if ([command hasPrefix:@"permission-answer "]) {
            FlareNativeSetTestPermissionAnswer([command substringFromIndex:18].UTF8String);
            FlareNativeRunTestCommand("status");
          }
          else if ([command isEqualToString:@"close-site-settings"]) {
            FlareLayoutCloseSiteSettings();
            FlareNativeRunTestCommand("status");
          }
          else if ([command isEqualToString:@"show-site-settings"] || [command isEqualToString:@"site-settings-state"]) {
            // Runtime checks: open Site Settings for the front page (or only read its state), reported as a layout reply.
            if ([command isEqualToString:@"show-site-settings"] && client) FlareNativeShowSiteSettings(client->FrontBrowser());
            char* state = FlareLayoutSiteSettingsState();
            if (state) { fprintf(stdout, "FLARE_LAYOUT {\"ok\":true,\"siteSettings\":%s}\n", state); fflush(stdout); FlareLayoutFreeString(state); }
          }
          // find <action>[ <text>]: Flare's find bar as ⌘F, ⌘G, ⇧⌘G, ⌘E, typing ("query") and Escape ("close") drive it.
          // find-state reports the bar, as a layout reply.
          else if ([command hasPrefix:@"find "] || [command isEqualToString:@"find-state"]) {
            auto front = client ? client->FrontBrowser() : nullptr;
            bool taken = true;
            if ([command hasPrefix:@"find "]) {
              NSString* rest = [command substringFromIndex:5];
              const NSRange space = [rest rangeOfString:@" "];
              NSString* action = space.location == NSNotFound ? rest : [rest substringToIndex:space.location];
              NSString* text = space.location == NSNotFound ? nil : [rest substringFromIndex:space.location + 1];
              taken = FlareNativeFind(front, action.UTF8String, text.UTF8String);
            }
            const std::string state = FlareNativeFindStateJSON(front);
            fprintf(stdout, "FLARE_LAYOUT {\"ok\":%s,\"find\":%s}\n", taken && !state.empty() ? "true" : "false", state.empty() ? "null" : state.c_str());
            fflush(stdout);
          }
          // Capture and emulation checks. Captures go to a private pasteboard, never the user's clipboard.
          else if ([command hasPrefix:@"capture-pasteboard "]) {
            FlareLayoutCaptureTestPasteboard([command substringFromIndex:19].UTF8String);
            FlareNativeRunTestCommand("status");
          }
          else if ([command hasPrefix:@"clipboard-pasteboard "]) {
            FlareLayoutClipboardTestPasteboard([command substringFromIndex:21].UTF8String);
            FlareNativeRunTestCommand("status");
          }
          else if ([command hasPrefix:@"capture "]) {
            NSDictionary* request = [NSJSONSerialization JSONObjectWithData:[[command substringFromIndex:8] dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
            NSArray* region = request[@"region"];
            double rect[4] = {0, 0, 0, 0};
            if (region.count == 4) for (int n = 0; n < 4; n++) rect[n] = [region[n] doubleValue];
            NSString* kind = request[@"kind"];
            bool started = [kind isKindOfClass:NSString.class] && client &&
                FlareNativeCaptureForTest(client->FrontBrowser(), kind.UTF8String, region.count == 4 ? rect : nullptr,
                                        [request[@"destinations"] UTF8String] ?: "", [request[@"path"] UTF8String]);
            if (!started) fprintf(stderr, "Flare: capture not started\n");
            FlareNativeRunTestCommand("status");
          }
          else if ([command hasPrefix:@"capture-state "]) {
            char* state = FlareLayoutCaptureTestState([command substringFromIndex:14].UTF8String);
            fprintf(stderr, "Flare: capture state %s %s\n", [command substringFromIndex:14].UTF8String, state ?: "{}");
            if (state) FlareLayoutFreeString(state);
            FlareNativeRunTestCommand("status");
          }
          else if ([command isEqualToString:@"capture-geometry"]) {
            fprintf(stderr, "Flare: capture geometry %s\n", client ? FlareDevToolsPageGeometry(client->FrontBrowser()).UTF8String : "none");
            FlareNativeRunTestCommand("status");
          }
          else if ([command isEqualToString:@"capture-overlay"]) {
            fprintf(stderr, "Flare: capture overlay %s\n", client && FlareNativeCapture(client->FrontBrowser(), "overlay") ? "started" : "refused");
            FlareNativeRunTestCommand("status");
          }
          else if ([command hasPrefix:@"capture-overlay-drag "]) {
            NSArray<NSString*>* v = [[command substringFromIndex:21] componentsSeparatedByString:@" "];
            fprintf(stderr, "Flare: capture overlay drag %s\n",
                    v.count == 4 && FlareDevToolsOverlayDragForTest(v[0].doubleValue, v[1].doubleValue, v[2].doubleValue, v[3].doubleValue) ? "sent" : "refused");
            FlareNativeRunTestCommand("status");
          }
          else if ([command isEqualToString:@"capture-overlay-close"]) {
            FlareDevToolsCloseOverlay();
            fprintf(stderr, "Flare: capture overlay %s\n", FlareDevToolsOverlayOpen() ? "open" : "closed");
            FlareNativeRunTestCommand("status");
          }
          else if ([command isEqualToString:@"capture-panels-close"]) {
            FlareLayoutCloseCapturePanels();
            FlareNativeRunTestCommand("status");
          }
          else if ([command isEqualToString:@"capture-portrait"]) {
            fprintf(stderr, "Flare: portrait panel %s\n", client && FlareNativeCapture(client->FrontBrowser(), "portrait") ? "started" : "refused");
            FlareNativeRunTestCommand("status");
          }
          else if ([command hasPrefix:@"portrait-control "]) {
            NSArray<NSString*>* v = [[command substringFromIndex:17] componentsSeparatedByString:@" "];
            fprintf(stderr, "Flare: portrait control %s\n", v.count >= 1 && FlareLayoutCaptureTestPortrait(v[0].UTF8String, v.count > 1 ? v[1].doubleValue : 0) ? "ok" : "refused");
            FlareNativeRunTestCommand("status");
          }
          else if ([command hasPrefix:@"emulate "]) {
            fprintf(stderr, "Flare: emulate %s\n", client && FlareNativeEmulateDevice(client->FrontBrowser(), [command substringFromIndex:8].UTF8String) ? "started" : "refused");
            FlareNativeRunTestCommand("status");
          }
          else if ([command isEqualToString:@"emulation-status"]) {
            std::string name = client ? FlareNativeEmulationName(client->FrontBrowser()) : std::string();
            fprintf(stderr, "Flare: emulation status %s\n", name.empty() ? "off" : name.c_str());
            FlareNativeRunTestCommand("status");
          }
          else if ([command isEqualToString:@"ask-page"]) {
            if (client) FlareNativeShowAssistant(client->FrontBrowser());
            FlareNativeRunTestCommand("status");
          }
          else if ([command hasPrefix:@"ask "]) {
            FlareLayoutAssistantAskForTest([command substringFromIndex:4].UTF8String);
            FlareNativeRunTestCommand("status");
          }
          else if ([command hasPrefix:@"summarize-link "]) {
            if (client) FlareNativeSummarizeLink(client->FrontBrowser(), [command substringFromIndex:15].UTF8String);
            FlareNativeRunTestCommand("status");
          }
          else if ([command isEqualToString:@"quick-window-status"]) { FlareQuickWindowReportStatus(); FlareNativeRunTestCommand("status"); }
          else if ([command isEqualToString:@"blank-window"]) {
            if (!client || !FlareNativeNewBlankWindow(client->FrontBrowser())) fprintf(stderr, "Flare: blank window refused\n");
            FlareNativeRunTestCommand("status");
          }
          else if ([command isEqualToString:@"quick-window-new"]) { FlareNativeNewQuickWindow(); FlareNativeRunTestCommand("status"); }
          else if ([command isEqualToString:@"quick-window-close"]) { if (!FlareQuickWindowCloseFront()) fprintf(stderr, "Flare: no Quick Window page to close\n"); FlareNativeRunTestCommand("status"); }
          else if ([command hasPrefix:@"quick-window-sweep "]) {
            fprintf(stderr, "Flare: quick window swept %lu\n", (unsigned long)FlareNativeSweepQuickWindow([command substringFromIndex:17].doubleValue));
            FlareNativeRunTestCommand("status");
          }
          else if ([command hasPrefix:@"sweep-idle "]) {
            // sweep-idle <unload after seconds> <clock advance seconds> <record,record,…>: one sweep over the named records.
            NSArray<NSString*>* parts = [command componentsSeparatedByString:@" "];
            if (parts.count == 4) FlareNativeSweepIdlePages([parts[1] doubleValue], [parts[2] doubleValue], [NSSet setWithArray:[parts[3] componentsSeparatedByString:@","]]);
            else fprintf(stderr, "Flare: idle sweep skipped\n");
            FlareNativeRunTestCommand("status");
          }
          else if ([command isEqualToString:@"peek-status"]) { FlarePeekReportStatus(); FlareNativeRunTestCommand("status"); }
          else if ([command isEqualToString:@"peek-close"]) { FlarePeekClose(); FlareNativeRunTestCommand("status"); }
          else if ([command isEqualToString:@"peek-open-tab"]) {
            if (!FlarePeekOpenAsTabNow()) fprintf(stderr, "Flare: no Peek page to open\n");
            FlareNativeRunTestCommand("status");
          }
          else if ([command isEqualToString:@"show-boosts"]) {
            FlareNativeShowBoosts();
            FlareNativeRunTestCommand("status");
          }
          else if ([command hasPrefix:@"powerup "]) {
            // Runtime checks: the Powerups menu item of that name, as a click toggles it.
            NSMenuItem* item = [[NSMenuItem alloc] initWithTitle:@"" action:nil keyEquivalent:@""];
            item.representedObject = [command substringFromIndex:8];
            [menu togglePowerup:item];
            FlareNativeRunTestCommand("status");
          }
          else if ([command isEqualToString:@"boost-close"]) { FlareLayoutCloseBoostPanels(); FlareNativeRunTestCommand("status"); }
          else if ([command isEqualToString:@"boost-pick"] || [command isEqualToString:@"boost-state"]) {
            // Runtime checks: press the open Site Style editor's Pick button, or only read its state; both report the state.
            char* state = FlareLayoutBoostEditorForTest([command isEqualToString:@"boost-pick"] ? "toggle" : "state");
            if (state) { fprintf(stdout, "FLARE_BOOST %s\n", state); fflush(stdout); FlareLayoutFreeString(state); }
          }
          else if ([command isEqualToString:@"reopen-closed"]) {
            NSMenuItem* item = [[NSMenuItem alloc] initWithTitle:@"Reopen Closed Tab" action:nil keyEquivalent:@""];
            item.representedObject = @"IDC_RESTORE_TAB";
            [menu command:item];
            FlareNativeRunTestCommand("status");
          }
          else if ([command hasPrefix:@"archive-restore "]) {
            if (client && !FlareNativeRestoreArchivedForTest(client->FrontBrowser(), [command substringFromIndex:16].UTF8String))
              fprintf(stderr, "Flare: archive restore was refused\n");
            FlareNativeRunTestCommand("status");
          }
          else if ([command isEqualToString:@"close-current"]) {
            [menu closeCurrent:nil];
            FlareNativeRunTestCommand("status");
          }
          else if ([command hasPrefix:@"menu-key "]) {
            // Runtime checks: a menu item's key equivalent as the menu bar holds it right now.
            NSString* title = [command substringFromIndex:9];
            __block NSMenuItem* found = nil;
            __block void (^search)(NSMenu*);
            search = ^(NSMenu* items) { for (NSMenuItem* entry in items.itemArray) { if (!found && [entry.title isEqualToString:title] && !entry.submenu) found = entry; if (entry.submenu) search(entry.submenu); } };
            search(NSApp.mainMenu);
            NSDictionary* report = @{@"title":title,@"found":@(found != nil),@"key":found.keyEquivalent ?: @"",@"mask":@(found ? (unsigned long)found.keyEquivalentModifierMask : 0ul)};
            NSData* json = [NSJSONSerialization dataWithJSONObject:report options:0 error:nil];
            fprintf(stdout, "FLARE_MENU %.*s\n", (int)json.length, (const char*)json.bytes); fflush(stdout);
            search = nil;
          }
          else if ([command hasPrefix:@"menu-perform "]) {
            // Runtime checks: choose a menu item by title, as a click or its key equivalent would.
            NSString* title = [command substringFromIndex:13];
            __block NSMenuItem* found = nil;
            __block void (^search)(NSMenu*);
            search = ^(NSMenu* items) { for (NSMenuItem* entry in items.itemArray) { if (!found && [entry.title isEqualToString:title] && !entry.submenu) found = entry; if (entry.submenu) search(entry.submenu); } };
            search(NSApp.mainMenu);
            search = nil;
            if (found && [menu validateMenuItem:found]) [NSApp sendAction:found.action to:found.target from:found];
            else fprintf(stderr, "Flare: menu item %s was not available\n", title.UTF8String);
            FlareNativeRunTestCommand("status");
          }
          else if ([command isEqualToString:@"vertical"]) {
            NSMenuItem* item = [[NSMenuItem alloc] initWithTitle:@"" action:nil keyEquivalent:@""];
            item.representedObject = @"IDC_TOGGLE_VERTICAL_TABS";
            [menu command:item];
            FlareNativeRunTestCommand("status");
          }
          else FlareNativeRunTestCommand(command.UTF8String);
          lines = [lines substringFromIndex:newline.location + 1];
        }
        pending = [[lines dataUsingEncoding:NSUTF8StringEncoding] mutableCopy];
      });
      dispatch_resume(controls);
    }
    CefRunMessageLoop();
    controlsOpen = NO;
    if (controls) dispatch_source_cancel(controls);
    dispatch_source_cancel(term);
    FlareBeforeUnloadShutdown();
    FlareNativeShutdown();
    client = nullptr;
    runtime = nullptr;
    CefShutdown();
    fprintf(stderr, "Flare: shutdown complete\n");
    return runtimeResult;
  }
}
