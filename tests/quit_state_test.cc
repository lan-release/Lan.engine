#include "chromium/lan/quit_state.h"

#include <cassert>

using lan::QuitState;
using Reply = QuitState::DelegateReply;

int main() {
  // AppKit may send another quit while the delegate is asking or saving.
  {
    QuitState quit;
    assert(quit.BeginDelegateRequest());
    assert(!quit.BeginDelegateRequest());
    assert(!quit.ReplyToDeferredRequest(true));
    assert(!quit.AnswerDelegate(Reply::kLater));
    assert(!quit.RequestBrowserQuit());
    assert(!quit.BeginDelegateRequest());
    assert(!quit.IsClosing());
    assert(quit.ReplyToDeferredRequest(true));
    assert(!quit.ReplyToDeferredRequest(true));
    assert(quit.RequestBrowserQuit());
    // Beforeunload can still cancel at this point.
    assert(!quit.IsClosing());
    assert(!quit.RequestBrowserQuit());
    quit.Cancel();
    assert(!quit.IsClosing());
    assert(quit.BeginDelegateRequest());
  }

  // A cancelled deferred request cannot be approved by its late reply.
  {
    QuitState quit;
    assert(quit.BeginDelegateRequest());
    assert(!quit.AnswerDelegate(Reply::kLater));
    quit.Cancel();
    assert(!quit.ReplyToDeferredRequest(true));
    assert(quit.BeginDelegateRequest());
    assert(!quit.AnswerDelegate(Reply::kCancel));
    assert(quit.BeginDelegateRequest());
    assert(!quit.AnswerDelegate(Reply::kLater));
    assert(!quit.ReplyToDeferredRequest(false));
    assert(quit.BeginDelegateRequest());
    assert(quit.AnswerDelegate(Reply::kNow));
    assert(quit.RequestBrowserQuit());
  }

  // Only the termination notification makes a close attempt irreversible.
  {
    QuitState quit;
    assert(quit.RequestBrowserQuit());
    assert(quit.BeginBrowserShutdown());
    assert(quit.IsClosing());
    assert(!quit.BeginBrowserShutdown());
    quit.Cancel();
    assert(!quit.IsClosing());
    assert(quit.RequestBrowserQuit());
    assert(quit.BeginBrowserShutdown());
    assert(quit.Commit());
    assert(!quit.Commit());
    quit.Cancel();
    assert(quit.IsClosing());
    assert(!quit.BeginDelegateRequest());
    assert(!quit.RequestBrowserQuit());
    assert(!quit.BeginBrowserShutdown());
  }

  // Chromium can terminate an app with no browser windows.
  {
    QuitState quit;
    assert(quit.RequestBrowserQuit());
    assert(quit.Commit());
    assert(quit.IsClosing());
    assert(!quit.Commit());
  }
}
