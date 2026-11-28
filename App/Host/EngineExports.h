#pragma once
#import <Foundation/Foundation.h>

// Optional exports of Flare's patched CEF (cef-patches 0014-0020), found with dlsym like the extension exports of 0004/0010.
// Each is absent from stock CEF and older patched builds; every wrapper then reports "unavailable" (false, nil or -1) and the
// caller keeps its earlier behaviour. All of them are called on the browser-process UI thread.

// 0014: clears the HTTP cache entries of the page's origin (whole_site: its registrable domain). `done(success)` runs once on the UI
// thread after a true return. False when the export is missing, the browser is unknown or the address is not http(s).
bool FlareEngineClearHttpCacheOrigin(int browser, NSString* url, bool wholeSite, void (^done)(bool success));
bool FlareEngineHasHttpCacheClear(void);

// 0015: registers the window's extension-popup anchor, a screen rectangle (top-left origin, DIP); width or height <= 0 clears it.
bool FlareEnginePopupAnchorSet(int browser, int x, int y, int width, int height);

// 0016: minimum font size override for a browser (0 clears) and its readback (-1 when unknown or unavailable).
bool FlareEngineMinimumFontSet(int browser, int px);
int FlareEngineMinimumFontRead(int browser);

// 0017/0020: runs a script in the named isolated world at document start (0020: before the document's own scripts) in every frame
// of the browser, cross-site frames included, for every document created after the registration. Returns an id > 0, or 0.
// Remove with the id.
int FlareEngineAddAllFramesScript(int browser, NSString* script, NSString* world);
bool FlareEngineRemoveAllFramesScript(int browser, int identifier);
bool FlareEngineHasAllFramesScripts(void);

// 0018: interrupted or paused downloads the engine kept across a restart (nil when unavailable), one download's current state
// (nil when unknown or unavailable) and a resume request.
NSArray<NSDictionary*>* FlareEngineResumableDownloads(int browser);
NSDictionary* FlareEngineDownloadStatus(int browser, NSString* guid);
bool FlareEngineResumeDownload(int browser, NSString* guid);
bool FlareEngineHasResumableDownloads(void);

// 0019: what the engine knows about continuing one restored download: {target_path, path, received_bytes, total_bytes, file_bytes,
// can_resume, reason_if_not}. can_resume is true only for a real byte-range continuation. The engine examines the partial file on
// a worker thread (a stat on the UI thread aborts the process), so the answer arrives later: `done` runs once on the UI thread with
// the answer, or nil when the engine did not know the browser or answered nothing usable. False (and `done` never runs) when the
// export is missing or the request was not sent. Counts are delivered as whole numbers.
bool FlareEngineResumeInfo(int browser, NSString* guid, void (^done)(NSDictionary* info));
bool FlareEngineHasResumeInfo(void);
