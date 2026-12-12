// The embedder's quit request can be deferred by AppKit or cancelled by a
// Chromium page. Only the app-terminating notification commits the quit.
#ifndef LAN_QUIT_STATE_H_
#define LAN_QUIT_STATE_H_

namespace lan {

class QuitState {
 public:
  enum class DelegateReply { kCancel, kNow, kLater };

  bool BeginDelegateRequest() {
    if (phase_ != Phase::kIdle) {
      return false;
    }
    phase_ = Phase::kAskingDelegate;
    return true;
  }

  // True means the caller can now request that Chromium close its browsers.
  bool AnswerDelegate(DelegateReply reply) {
    if (phase_ != Phase::kAskingDelegate) {
      return false;
    }
    phase_ = reply == DelegateReply::kLater ? Phase::kWaitingForReply
                                          : Phase::kIdle;
    return reply == DelegateReply::kNow;
  }

  bool ReplyToDeferredRequest(bool allow) {
    if (phase_ != Phase::kWaitingForReply) {
      return false;
    }
    phase_ = Phase::kIdle;
    return allow;
  }

  bool RequestBrowserQuit() {
    if (phase_ != Phase::kIdle) {
      return false;
    }
    phase_ = Phase::kRequested;
    return true;
  }

  // Chromium has finished asking the pages and is starting to close windows.
  // A cancellation still resets the attempt until termination is committed.
  bool BeginBrowserShutdown() {
    if (IsClosing()) {
      return false;
    }
    phase_ = Phase::kClosing;
    return true;
  }

  // The last browser is gone, or there were no browsers. Destructive cleanup
  // is safe now, and it must happen only once.
  bool Commit() {
    if (phase_ == Phase::kCommitted) {
      return false;
    }
    phase_ = Phase::kCommitted;
    return true;
  }

  void Cancel() {
    if (phase_ != Phase::kCommitted) {
      phase_ = Phase::kIdle;
    }
  }

  bool IsClosing() const {
    return phase_ == Phase::kClosing || phase_ == Phase::kCommitted;
  }

 private:
  enum class Phase {
    kIdle,
    kAskingDelegate,
    kWaitingForReply,
    kRequested,
    kClosing,
    kCommitted,
  };

  Phase phase_ = Phase::kIdle;
};

}  // namespace lan

#endif  // LAN_QUIT_STATE_H_
