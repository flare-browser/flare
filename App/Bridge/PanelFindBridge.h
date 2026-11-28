// Flare's find bar for windows that are not Flare's own window: Peek, Quick Window and the attached-panel layout.
#pragma once
#include <stdbool.h>
#ifdef __cplusplus
extern "C" {
#endif
// kind: "find", "stop", "selection", "focusPage". `text` is set for "find".
typedef void (*FlarePanelFindSend)(void* context, const char* kind, const char* text, bool backwards, bool restart);
typedef bool (*FlarePanelFindHasPage)(void* context);
// The bar was shown, hidden or resized: the host places its view.
typedef void (*FlarePanelFindChanged)(void* context);
// Main thread only. Returns an opaque handle that owns the bar; free it with FlarePanelFindDestroy.
void* FlarePanelFindCreate(void* context, FlarePanelFindSend send, FlarePanelFindHasPage hasPage, FlarePanelFindChanged changed);
// The bar's NSView (not retained).
void* FlarePanelFindView(void* handle);
bool FlarePanelFindVisible(void* handle);
// "show", "next", "previous", "selection", "close".
bool FlarePanelFindAction(void* handle, const char* action);
bool FlarePanelFindResult(void* handle, int count, int ordinal, bool final_update);
bool FlarePanelFindSelection(void* handle, const char* text);
void FlarePanelFindDestroy(void* handle);
#ifdef __cplusplus
}
#endif
