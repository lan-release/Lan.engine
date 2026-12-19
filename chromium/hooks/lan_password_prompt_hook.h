// Lan's hook into Chrome's password bubble (engine/chromium in the Lan repository;
// patches/lan-password-save-prompt.patch). //lan sets both; Chrome never does.
#ifndef CHROME_BROWSER_LAN_PASSWORD_PROMPT_HOOK_H_
#define CHROME_BROWSER_LAN_PASSWORD_PROMPT_HOOK_H_

namespace content {
class WebContents;
}

namespace lan {

// Chrome is about to show its password bubble for `web_contents` (PasswordBubbleViewBase::ShowBubble): Lan may ask a
// "Save password?" in its own sheet instead (GitHub #1513). True when Lan took it, and Chrome shows nothing: Lan then
// answers it as the bubble would, through a SaveUpdateBubbleController of its own. False shows Chrome's bubble.
using PasswordPromptHook = bool (*)(content::WebContents* web_contents, bool user_action);
inline PasswordPromptHook g_password_prompt = nullptr;

// Chrome takes its password bubble down: the one up, wherever it is (`web_contents` null, CloseCurrentBubble), or the
// one for `web_contents` (TabDialogsViews::HideManagePasswordsBubble). Lan's sheet goes the same way, unanswered.
using PasswordPromptCloseHook = void (*)(content::WebContents* web_contents);
inline PasswordPromptCloseHook g_password_prompt_close = nullptr;

}  // namespace lan

#endif  // CHROME_BROWSER_LAN_PASSWORD_PROMPT_HOOK_H_
