// Per-page DevTools session used by -[LanBrowser sendDevToolsMethod:params:completion:].
// The browser process handles the Lan.* methods, independently of the page's renderer.
#ifndef LAN_PAGE_PROTOCOL_H_
#define LAN_PAGE_PROTOCOL_H_

#import <Foundation/Foundation.h>

#include <string>

#include "base/functional/callback.h"
#include "base/memory/raw_ptr.h"
#include "base/memory/scoped_refptr.h"
#include "base/memory/weak_ptr.h"
#include "base/values.h"
#include "content/public/browser/devtools_agent_host_client.h"

namespace content {
class DevToolsAgentHost;
class WebContents;
}  // namespace content

class Profile;

namespace lan {

// Installs a Chrome Web Store item in `profile` as the store's "Add to Chrome" does, as Lan.installFromWebStore
// does for a page's profile (GitHub #203): `manifest` is the copy the person has, whose permissions the store's may
// not exceed. `done` gets an empty error once it is installed, or was already.
void InstallFromWebStore(Profile* profile,
                         const std::string& id,
                         const base::DictValue& manifest,
                         base::OnceCallback<void(std::string error)> done);

// Result JSON (the reply's "result" object) or error JSON (its "error" object), on the main queue.
using ProtocolReply = void (^)(NSString* result, NSString* error);
// An event: its method and its params JSON.
using ProtocolEvent = void (^)(NSString* method, NSString* params);

// The page's media session changed: its state as LanEngine.h's LanMediaSessionState (0 inactive, 1 active,
// 2 ducking, 3 suspended) and whether Chrome's global media controls offer it (MediaSessionImpl::IsControllable).
using MediaSessionChanged = void (^)(NSInteger state, bool controllable);

// Starts following the page's media session (the actions its handlers take, for Lan.mediaSession, and its
// state, for `changed`). Once per page, as it is made.
void WatchMediaSession(content::WebContents* contents, MediaSessionChanged changed);

// Where the page's media is now and how long it is, in seconds (its media session's position, Chrome's media
// controls' scrubber). False when the session has no position.
bool MediaPositionNow(content::WebContents* contents, double* position, double* duration);

// Puts a saved back and forward list (Lan.getHistory's "history", base64) into a page that hasn't navigated yet
// and loads entry `index`, as Lan.restoreHistory does. The number of entries, or 0 with `error` set.
int RestorePageHistory(content::WebContents* contents, const std::string& history, int index, std::string* error);

class PageSession : public content::DevToolsAgentHostClient {
 public:
  PageSession(content::WebContents* contents, ProtocolEvent events);
  PageSession(const PageSession&) = delete;
  PageSession& operator=(const PageSession&) = delete;
  ~PageSession() override;

  void Send(const std::string& method, const std::string& params_json, ProtocolReply reply);

  // content::DevToolsAgentHostClient:
  void DispatchProtocolMessage(content::DevToolsAgentHost* host, base::span<const uint8_t> message) override;
  void AgentHostClosed(content::DevToolsAgentHost* host) override;
  bool IsTrusted() override;
  bool MayReadLocalFiles() override;
  bool AllowUnsafeOperations() override;
  // Lan's page scripts never pause the page: a page that stops answering still gets Chrome's "Page Unresponsive"
  // (patches/lan-page-hang.patch).
  bool MayPauseRenderer() override;

 private:
  void Answer(int id, NSString* result, NSString* error);

  raw_ptr<content::WebContents> contents_;
  scoped_refptr<content::DevToolsAgentHost> host_;
  ProtocolEvent events_;
  NSMutableDictionary<NSNumber*, ProtocolReply>* pending_;
  int next_id_ = 100000;  // clear of ids Chromium's own clients use, as in the CEF bridge
  base::WeakPtrFactory<PageSession> weak_factory_{this};
};

}  // namespace lan

#endif  // LAN_PAGE_PROTOCOL_H_
