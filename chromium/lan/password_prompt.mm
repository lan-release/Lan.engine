// Present a pending save in Lan's sheet (#1513). Chromium keeps the password
// and handles all actions through its own SaveUpdateBubbleController. Other
// password bubbles, including updates, keep their original UI.

#include "lan/password_prompt.h"

#include <memory>
#include <string>
#include <utility>

#include "base/memory/weak_ptr.h"
#include "base/strings/sys_string_conversions.h"
#include "chrome/browser/ui/passwords/bubble_controllers/save_update_bubble_controller.h"
#include "chrome/browser/ui/passwords/passwords_model_delegate.h"
#include "components/password_manager/core/browser/password_form.h"
#include "components/password_manager/core/common/password_manager_ui.h"
#include "content/public/browser/web_contents.h"
#include "content/public/browser/web_contents_observer.h"
#include "url/origin.h"

namespace lan {
namespace {

// PasswordSavePrompt.Answer's raw values (Packages/LanCore/Sources/LanCore/PasswordSavePrompt.swift).
enum Answer : NSInteger { kSave = 0, kNotNow = 1, kNever = 2, kDismissed = 3 };

// The prompt Lan's sheet asks now: the controller Chrome's view would hold, and how to take the sheet down.
class SaveAsk : public content::WebContentsObserver {
 public:
  SaveAsk(content::WebContents* contents,
          base::WeakPtr<PasswordsModelDelegate> delegate,
          PasswordBubbleControllerBase::DisplayReason reason)
      : content::WebContentsObserver(contents), delegate_(std::move(delegate)), reason_(reason) {}

  base::WeakPtr<SaveAsk> GetWeakPtr() { return weak_factory_.GetWeakPtr(); }

  // The app's sheet is up: the bubble's controller is made, which tells Chrome the bubble showed.
  void Asked(PasswordPromptWithdraw withdraw) {
    withdraw_ = withdraw;
    Show();
  }

  // The sheet's answer, as the bubble's buttons give it. Destroying the controller after it is the bubble closing.
  void Answer(NSInteger answer) {
    // Answered before the app said its sheet was up: shown now, so the answer counts.
    Show();
    if (!controller_ || !delegate_ || delegate_->GetState() != password_manager::ui::PENDING_PASSWORD_STATE) {
      return;  // The page's original save request is no longer pending.
    }
    switch (answer) {
      case kSave:
        controller_->OnSaveClicked();
        break;
      case kNotNow:
        controller_->OnNotNowClicked();
        break;
      case kNever:
        controller_->OnNeverForThisSiteClicked();
        break;
      default:
        break;
    }
    controller_.reset();
  }

  // Chrome took the prompt back: the sheet goes, and its answer, now or later, finds nothing to answer.
  void Withdraw() {
    PasswordPromptWithdraw withdraw = withdraw_;
    withdraw_ = nil;
    controller_.reset();
    if (withdraw) {
      withdraw();
    }
  }

 private:
  // content::WebContentsObserver: the page went, and its prompt with it.
  void WebContentsDestroyed() override;

  void Show() {
    if (!controller_ && !shown_ && delegate_ && delegate_->GetState() == password_manager::ui::PENDING_PASSWORD_STATE) {
      controller_ = std::make_unique<SaveUpdateBubbleController>(delegate_, reason_);
    }
    shown_ = true;
  }

  base::WeakPtr<PasswordsModelDelegate> delegate_;
  const PasswordBubbleControllerBase::DisplayReason reason_;
  bool shown_ = false;
  std::unique_ptr<SaveUpdateBubbleController> controller_;
  PasswordPromptWithdraw withdraw_ = nil;
  base::WeakPtrFactory<SaveAsk> weak_factory_{this};
};

// The one prompt up, as Chrome's g_manage_passwords_bubble_.
SaveAsk* g_asking = nullptr;

// Takes the prompt up out of g_asking first, so whatever its answer or withdrawal makes Chrome do (close its bubble,
// show the next) finds none up.
std::unique_ptr<SaveAsk> TakeAsking() {
  return std::unique_ptr<SaveAsk>(std::exchange(g_asking, nullptr));
}

void SaveAsk::WebContentsDestroyed() {
  if (g_asking == this) {
    TakeAsking()->Withdraw();
  }
}

}  // namespace

bool TakePasswordPrompt(content::WebContents* contents, bool user_action, PasswordPromptAsker ask) {
  base::WeakPtr<PasswordsModelDelegate> delegate = PasswordsModelDelegateFromWebContents(contents);
  if (!delegate || delegate->GetState() != password_manager::ui::PENDING_PASSWORD_STATE) {
    return false;
  }
  // Closing a bubble can synchronously present the next queued one.
  ClosePasswordPrompt(nullptr);
  if (g_asking || !delegate || delegate->GetState() != password_manager::ui::PENDING_PASSWORD_STATE) {
    return true;
  }
  const password_manager::PasswordForm& form = delegate->GetPendingPassword();
  url::Origin origin = url::Origin::Create(form.url);
  NSDictionary<NSString*, id>* prompt = @{
    @"host" : base::SysUTF8ToNSString(origin.opaque() ? std::string() : origin.host()),
    @"username" : base::SysUTF16ToNSString(form.username_value),
  };
  g_asking = new SaveAsk(contents, delegate,
                         user_action ? PasswordBubbleControllerBase::DisplayReason::kUserAction
                                     : PasswordBubbleControllerBase::DisplayReason::kAutomatic);
  // A late answer must not apply to a replacement prompt at the same address.
  base::WeakPtr<SaveAsk> asking = g_asking->GetWeakPtr();
  __block bool answered = false;
  PasswordPromptWithdraw withdraw = ask(contents, prompt, ^(NSInteger answer) {
    if (asking && g_asking == asking.get()) {
      answered = true;
      TakeAsking()->Answer(answer);
    }
  });
  if (!asking || g_asking != asking.get()) {
    // The page or the prompt went away while the app was presenting the sheet.
    if (!answered && withdraw) {
      withdraw();
    }
    return true;
  }
  if (!withdraw) {
    // The app left it to Chrome, which never hears of Lan's: its own bubble shows.
    TakeAsking();
    return false;
  }
  asking->Asked(withdraw);
  return true;
}

void ClosePasswordPrompt(content::WebContents* contents) {
  if (g_asking && (!contents || g_asking->web_contents() == contents)) {
    TakeAsking()->Withdraw();
  }
}

}  // namespace lan
