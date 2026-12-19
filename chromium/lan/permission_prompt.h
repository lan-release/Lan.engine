// Lan's permission prompt (permission_prompt.mm says what it is).
#ifndef LAN_PERMISSION_PROMPT_H_
#define LAN_PERMISSION_PROMPT_H_

#import <Foundation/Foundation.h>

#include <memory>

#include "components/permissions/permission_prompt.h"

namespace lan {

// Asks Lan's app: the requesting origin and LanEngine.h's `kinds` bits; `answer` once decided.
using PermissionAsker = void (^)(NSString* origin, NSUInteger kinds, void (^answer)(BOOL allowed));
// Chrome dropped the request before the app answered.
using PermissionWithdrawn = void (^)(void);

// `agent`: an agent's windowless page, whose requests are ignored at once without counting toward the site's embargo.
std::unique_ptr<permissions::PermissionPrompt> MakePermissionPrompt(permissions::PermissionPrompt::Delegate* delegate,
                                                                    bool agent,
                                                                    PermissionAsker ask,
                                                                    PermissionWithdrawn withdrawn);

}  // namespace lan

#endif  // LAN_PERMISSION_PROMPT_H_
