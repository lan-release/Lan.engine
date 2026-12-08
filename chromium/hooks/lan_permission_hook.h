// The embedder installs its permission prompt here. A standalone Chrome process
// leaves the hook unset and uses its own prompt.
#ifndef CHROME_BROWSER_LAN_PERMISSION_HOOK_H_
#define CHROME_BROWSER_LAN_PERMISSION_HOOK_H_

#include <memory>

#include "components/permissions/permission_prompt.h"

namespace lan {

// The prompt for a page of Lan's: Lan's own (its app asks), or nullptr for a page that isn't Lan's, which gets
// Chrome's.
using PermissionPromptHook = std::unique_ptr<permissions::PermissionPrompt> (*)(
    content::WebContents* web_contents,
    permissions::PermissionPrompt::Delegate* delegate);
inline PermissionPromptHook g_permission_prompt = nullptr;

}  // namespace lan

#endif  // CHROME_BROWSER_LAN_PERMISSION_HOOK_H_
