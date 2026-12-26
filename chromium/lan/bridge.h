// What Lan's start-up part (engine_main.mm) calls in the bridge (bridge.mm).
#ifndef LAN_BRIDGE_H_
#define LAN_BRIDGE_H_

#include <string>

namespace base {
class DictValue;
}  // namespace base

namespace content {
class WebContents;
}  // namespace content

namespace lan {

// ChromeMain records a successful single-instance handoff before folding normal exits into zero.
inline bool g_another_instance_was_notified = false;

// Chrome is up (PostBrowserStart): runs what Lan's app asked for with +[LanEngineRuntime whenReady:].
void RunReadyBlocks();

// Chrome's main loop ended (PostMainMessageLoopRun): the bridge lets go of what it watches before Chrome tears it
// down (lists that must be empty by then).
void StopBridge();

// Reclaims browser PartitionAlloc pages; on app hide or memory pressure also drops Chromium's spare renderer,
// trims background non-audible renderers, and schedules or runs unlocked frame eviction. Only memory pressure trims
// GPU caches and flushes BackForwardCache.
void TrimMemory(bool app_hidden, bool immediate_frame_eviction = false);

// Lan.debug* methods (page_protocol.mm) that let a scenario reach what Chrome does to the bridge's hidden pieces.
// False when `method` is none of them.
bool HandleDebugMethod(content::WebContents* contents,
                       const std::string& method,
                       const base::DictValue* params,
                       base::DictValue* result,
                       std::string* error);

}  // namespace lan

#endif  // LAN_BRIDGE_H_
