// Lan's hook into Chrome's remote debugging (Lan.engine/chromium;
// patches/lan-remote-debugging.patch). //lan sets it; Chrome never does.
#ifndef CHROME_BROWSER_LAN_DEBUGGING_HOOK_H_
#define CHROME_BROWSER_LAN_DEBUGGING_HOOK_H_

#include "base/functional/callback.h"

namespace lan {

// A tool on this Mac wants to debug the browser, with "Allow remote debugging" on at chrome://inspect
// (ChromeDevToolsManagerDelegate::AcceptDebugging): Lan asks in its own dialog, where Chrome's would sit on a window
// Lan never shows (GitHub #2427). Lan runs `answer` once: true lets that one connection in, false refuses it.
using DebuggingApprovalHook = void (*)(base::OnceCallback<void(bool)> answer);
inline DebuggingApprovalHook g_debugging_approval = nullptr;

}  // namespace lan

#endif  // CHROME_BROWSER_LAN_DEBUGGING_HOOK_H_
