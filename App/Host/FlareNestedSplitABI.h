// Engine ABI names (FlareSplit*, FLARE_NESTED_SPLIT_ABI_H_), kept: the CEF patches (0006/0007) declare the same wire types.
#ifndef FLARE_NESTED_SPLIT_ABI_H_
#define FLARE_NESTED_SPLIT_ABI_H_

#include <stdint.h>

// Private optional CEF ABI. UI thread only, outside tab-model notifications.
// Node zero is the root. A leaf has child_count=0 and browser_id>0. A branch
// has browser_id=0, axis 0 (physical horizontal) or 1 (physical vertical),
// 2..4 children and finite positive weights. Keys are nonzero, unique runtime
// projections of saved UUIDs, never persisted CEF IDs or Chromium handles.
// Unused slots and reserved fields must be zero. sizeof is 80 on arm64/x86_64.
typedef struct FlareSplitNodeV2 {
  uint32_t size;
  uint32_t version;
  uint64_t key;
  int32_t browser_id;
  uint32_t axis;
  uint32_t child_count;
  uint32_t reserved;
  uint32_t children[4];
  double weights[4];
} FlareSplitNodeV2;

// Result codes 0..10 preserve v1. 11=stale generation, 12=invalid tree.
// A postcondition failure (10) means native state may have changed: inspect
// before issuing another action or saving the candidate document.
// Version zero means unavailable. Version 2 requires the prototype switch.
typedef int32_t (*FlareSplitLayoutVersionFn)(void);
typedef int32_t (*FlareSplitApplyLayoutV2Fn)(
    int32_t active_browser_id, uint64_t expected_generation,
    const FlareSplitNodeV2* nodes, uint32_t node_count,
    uint64_t* resulting_generation);

// Inspection of an ordinary page returns node_count=0. A stock two-pane split
// is projected with native handle keys and UINT64_MAX as its transient root key.
// Supply capacity>=7. Output is committed only on success.
typedef int32_t (*FlareSplitInspectLayoutV2Fn)(
    int32_t browser_id, FlareSplitNodeV2* nodes, uint32_t capacity,
    uint32_t* node_count, int32_t* active_browser_id, uint64_t* generation);
typedef int32_t (*FlareSplitClearLayoutV2Fn)(
    int32_t browser_id, uint64_t expected_generation,
    uint64_t* resulting_generation);

// Optional window-owned resize commit observer. Clearing requires the same owner.
typedef int32_t (*FlareSplitObserveResizeV2Fn)(
    int32_t browser_id, uint64_t owner, void (*callback)(uint64_t owner));

#endif
