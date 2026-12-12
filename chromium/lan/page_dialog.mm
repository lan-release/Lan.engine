#include "lan/page_dialog.h"

#import "lan/page_dialog_sheet.h"

#include <memory>
#include <utility>

#include "base/check.h"
#include "base/functional/callback.h"
#include "base/memory/ref_counted.h"
#include "base/strings/sys_string_conversions.h"
#include "components/javascript_dialogs/tab_modal_dialog_view.h"
#include "components/tabs/public/tab_interface.h"
#include "content/public/browser/web_contents.h"
#include "ui/base/l10n/l10n_util_mac.h"
#include "ui/gfx/native_ui_types.h"
#include "ui/strings/grit/ui_strings.h"

namespace lan {
namespace {

using DialogReply = content::JavaScriptDialogManager::DialogClosedCallback;

// The sheet owns its completion until the user answers or Chromium withdraws it.
// Chromium's manager keeps a weak view and still handles navigation, DevTools and tab closure.
class PageDialog final : public javascript_dialogs::TabModalDialogView,
                         public base::RefCounted<PageDialog> {
 public:
  PageDialog(LanPageDialogSheet* sheet,
             std::unique_ptr<tabs::ScopedTabModalUI> modal,
             DialogReply reply,
             base::OnceClosure force_close)
      : sheet_(sheet), modal_(std::move(modal)), reply_(std::move(reply)),
        force_close_(std::move(force_close)) {}

  base::WeakPtr<PageDialog> Show(NSView* view) {
    scoped_refptr<PageDialog> dialog(this);
    [sheet_ showOverView:view completion:^(NSModalResponse response) {
      dialog->DidEnd(response);
    }];
    return weak_factory_.GetWeakPtr();
  }

  void CloseDialogWithoutCallback() override {
    scoped_refptr<PageDialog> keep_alive(this);
    // The manager already resolved the dialog. Remove its completion and sheet
    // before releasing the tab's modal token, which can notify other observers.
    reply_.Reset();
    force_close_.Reset();
    [sheet_ close];
    modal_.reset();
  }

  std::u16string GetUserInput() override {
    return base::SysNSStringToUTF16([sheet_ userInput]);
  }

 private:
  friend class base::RefCounted<PageDialog>;
  ~PageDialog() override = default;

  void DidEnd(NSModalResponse response) {
    scoped_refptr<PageDialog> keep_alive(this);
    modal_.reset();
    if (response == NSAlertFirstButtonReturn || response == NSAlertSecondButtonReturn) {
      const bool accept = response == NSAlertFirstButtonReturn;
      force_close_.Reset();
      if (reply_) {
        std::move(reply_).Run(accept, accept ? GetUserInput() : std::u16string());
      }
    } else if (force_close_) {
      reply_.Reset();
      std::move(force_close_).Run();
    }
  }

  LanPageDialogSheet* __strong sheet_;
  std::unique_ptr<tabs::ScopedTabModalUI> modal_;
  DialogReply reply_;
  base::OnceClosure force_close_;
  base::WeakPtrFactory<PageDialog> weak_factory_{this};
};

}  // namespace

base::WeakPtr<javascript_dialogs::TabModalDialogView> ShowPageDialog(
    content::WebContents* contents,
    const std::u16string& title,
    content::JavaScriptDialogType type,
    const std::u16string& message,
    const std::u16string& default_prompt,
    DialogReply reply,
    base::OnceClosure force_close) {
  auto* tab = tabs::TabInterface::GetFromContents(contents);
  CHECK(tab && tab->CanShowModalUI());
  LanPageDialogSheet* sheet = [[LanPageDialogSheet alloc]
      initWithTitle:base::SysUTF16ToNSString(title)
            message:base::SysUTF16ToNSString(message)
             accept:l10n_util::GetNSString(IDS_APP_OK)
             cancel:type == content::JAVASCRIPT_DIALOG_TYPE_ALERT ? nil : l10n_util::GetNSString(IDS_APP_CANCEL)
             prompt:type == content::JAVASCRIPT_DIALOG_TYPE_PROMPT ? base::SysUTF16ToNSString(default_prompt) : nil];
  auto dialog = base::MakeRefCounted<PageDialog>(sheet, tab->ShowModalUI(),
                                                 std::move(reply), std::move(force_close));
  return dialog->Show(contents->GetNativeView().GetNativeNSView());
}

}  // namespace lan
