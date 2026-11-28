// Optional engine exports (cef-patches 0014-0020): see EngineExports.h.
#import "EngineExports.h"
#include "EngineABI.h"
#import <Cocoa/Cocoa.h>
#include <dlfcn.h>

namespace {
struct Exports {
  void (*release)(char*) = nullptr;
  int (*cacheClear)(int, const char*, int, void (*)(void*, int), void*) = nullptr;
  int (*popupAnchor)(int, int, int, int, int) = nullptr;
  int (*fontSet)(int, int) = nullptr;
  int (*fontRead)(int) = nullptr;
  int (*scriptAdd)(int, const char*, const char*) = nullptr;
  int (*scriptRemove)(int, int) = nullptr;
  char* (*downloadsList)(int) = nullptr;
  char* (*downloadStatus)(int, const char*) = nullptr;
  int (*downloadResume)(int, const char*) = nullptr;
  void (*resumeInfo)(int, const char*, void (*)(void*, char*), void*) = nullptr;
};
const Exports& Found() {
  static const Exports exports = [] {
    Exports found;
    NSString* path = [NSBundle.mainBundle.privateFrameworksPath
      stringByAppendingPathComponent:@"Chromium Embedded Framework.framework/Chromium Embedded Framework"];
    void* framework = dlopen(path.fileSystemRepresentation, RTLD_LAZY | RTLD_NOLOAD);
    if (!framework) return found;
    // engine ABI name, kept (dlsym targets exported by Chromium/cef-patches).
    found.release = reinterpret_cast<void (*)(char*)>(dlsym(framework, FLARE_ENGINE_SYMBOL("extension_free")));
    found.cacheClear = reinterpret_cast<int (*)(int, const char*, int, void (*)(void*, int), void*)>(dlsym(framework, FLARE_ENGINE_SYMBOL("http_cache_clear_origin")));
    found.popupAnchor = reinterpret_cast<int (*)(int, int, int, int, int)>(dlsym(framework, FLARE_ENGINE_SYMBOL("extension_popup_anchor_set")));
    found.fontSet = reinterpret_cast<int (*)(int, int)>(dlsym(framework, FLARE_ENGINE_SYMBOL("browser_minimum_font_size_set")));
    found.fontRead = reinterpret_cast<int (*)(int)>(dlsym(framework, FLARE_ENGINE_SYMBOL("browser_minimum_font_size")));
    found.scriptAdd = reinterpret_cast<int (*)(int, const char*, const char*)>(dlsym(framework, FLARE_ENGINE_SYMBOL("add_document_start_script_for_all_frames")));
    found.scriptRemove = reinterpret_cast<int (*)(int, int)>(dlsym(framework, FLARE_ENGINE_SYMBOL("remove_document_start_script")));
    found.downloadsList = reinterpret_cast<char* (*)(int)>(dlsym(framework, FLARE_ENGINE_SYMBOL("download_resumable")));
    found.downloadStatus = reinterpret_cast<char* (*)(int, const char*)>(dlsym(framework, FLARE_ENGINE_SYMBOL("download_status")));
    found.downloadResume = reinterpret_cast<int (*)(int, const char*)>(dlsym(framework, FLARE_ENGINE_SYMBOL("download_resume")));
    found.resumeInfo = reinterpret_cast<void (*)(int, const char*, void (*)(void*, char*), void*)>(dlsym(framework, FLARE_ENGINE_SYMBOL("download_resume_info_async")));
    if (!found.release) found.resumeInfo = nullptr;
    // Each feature needs its own complete set; the JSON ones also need the release function.
    if (!found.release) { found.downloadsList = nullptr; found.downloadStatus = nullptr; }
    if (!found.downloadsList || !found.downloadStatus || !found.downloadResume) { found.downloadsList = nullptr; found.downloadStatus = nullptr; found.downloadResume = nullptr; }
    if (!found.scriptAdd || !found.scriptRemove) { found.scriptAdd = nullptr; found.scriptRemove = nullptr; }
    if (!found.fontSet || !found.fontRead) { found.fontSet = nullptr; found.fontRead = nullptr; }
    return found;
  }();
  return exports;
}

// The engine calls back once per request on the UI thread; the block is released there.
void CacheDone(void* context, int success) {
  void (^done)(bool) = (__bridge_transfer void (^)(bool))context;
  if (done) done(success != 0);
}

id JSONFromEngine(char* text) {
  if (!text) return nil;
  NSData* data = [NSData dataWithBytes:text length:strlen(text)];
  Found().release(text);
  return [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
}
}  // namespace

bool FlareEngineHasHttpCacheClear(void) { return Found().cacheClear != nullptr; }

bool FlareEngineClearHttpCacheOrigin(int browser, NSString* url, bool wholeSite, void (^done)(bool success)) {
  if (!Found().cacheClear || !url.length) return false;
  void* context = (__bridge_retained void*)[done copy];
  if (Found().cacheClear(browser, url.UTF8String, wholeSite ? 1 : 0, CacheDone, context)) return true;
  // Not sent, so `done` will never run: release the retained block here.
  (void)(__bridge_transfer void (^)(bool))context;
  return false;
}

bool FlareEnginePopupAnchorSet(int browser, int x, int y, int width, int height) {
  return Found().popupAnchor && Found().popupAnchor(browser, x, y, width, height) != 0;
}

bool FlareEngineMinimumFontSet(int browser, int px) { return Found().fontSet && Found().fontSet(browser, px) != 0; }
int FlareEngineMinimumFontRead(int browser) { return Found().fontRead ? Found().fontRead(browser) : -1; }

int FlareEngineAddAllFramesScript(int browser, NSString* script, NSString* world) {
  if (!Found().scriptAdd || !script.length) return 0;
  return Found().scriptAdd(browser, script.UTF8String, world.length ? world.UTF8String : nullptr);
}
bool FlareEngineRemoveAllFramesScript(int browser, int identifier) {
  return Found().scriptRemove && identifier > 0 && Found().scriptRemove(browser, identifier) != 0;
}
bool FlareEngineHasAllFramesScripts(void) { return Found().scriptAdd != nullptr; }

bool FlareEngineHasResumableDownloads(void) { return Found().downloadsList != nullptr; }

NSArray<NSDictionary*>* FlareEngineResumableDownloads(int browser) {
  if (!Found().downloadsList) return nil;
  id parsed = JSONFromEngine(Found().downloadsList(browser));
  if (![parsed isKindOfClass:NSArray.class]) return nil;
  NSMutableArray* kept = [NSMutableArray array];
  for (id item in (NSArray*)parsed) if ([item isKindOfClass:NSDictionary.class] && [item[@"guid"] isKindOfClass:NSString.class]) [kept addObject:item];
  return kept;
}

NSDictionary* FlareEngineDownloadStatus(int browser, NSString* guid) {
  if (!Found().downloadStatus || !guid.length) return nil;
  id parsed = JSONFromEngine(Found().downloadStatus(browser, guid.UTF8String));
  return [parsed isKindOfClass:NSDictionary.class] ? parsed : nil;
}

bool FlareEngineResumeDownload(int browser, NSString* guid) {
  return Found().downloadResume && guid.length && Found().downloadResume(browser, guid.UTF8String) != 0;
}

bool FlareEngineHasResumeInfo(void) { return Found().resumeInfo != nullptr; }

// The engine calls back once per request on the UI thread; the block is released there.
static void ResumeInfoDone(void* context, char* text) {
  void (^done)(NSDictionary*) = (__bridge_transfer void (^)(NSDictionary*))context;
  id parsed = JSONFromEngine(text);
  NSMutableDictionary* info = [parsed isKindOfClass:NSDictionary.class] ? [parsed mutableCopy] : nil;
  // The engine writes counts as doubles; the layout takes whole numbers.
  for (NSString* key in @[@"received_bytes", @"total_bytes", @"file_bytes"]) if ([info[key] isKindOfClass:NSNumber.class]) info[key] = @([info[key] longLongValue]);
  if (done) done(info);
}

bool FlareEngineResumeInfo(int browser, NSString* guid, void (^done)(NSDictionary* info)) {
  if (!Found().resumeInfo || !guid.length || !done) return false;
  Found().resumeInfo(browser, guid.UTF8String, ResumeInfoDone, (__bridge_retained void*)[done copy]);
  return true;
}
