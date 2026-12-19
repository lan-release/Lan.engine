// The Objective-C interface in lan/LanEngine.h is implemented inside Lan Framework.
// The Swift client links these classes when it embeds a Chromium page in its own window.
//
// Shape: one hidden Chrome Browser per profile holds that profile's pages as tabs, behind a blank first tab
// that keeps the Browser open when Lan has no page in it. Each of Lan's pages carries views::LanHostedPageKey,
// so Chrome's (never shown) window never attaches its view (patches/lan-hosted-pages.patch); Lan puts it in
// its own windows (containerView), and Chrome's active tab follows the page Lan focuses.
//
// What isn't done yet does nothing and returns an empty answer. Each such method says "Not yet".

// LanEngine.h's properties are synthesized as the CEF bridge has them; Chrome's own code spells it out.
#pragma clang diagnostic ignored "-Wobjc-missing-property-synthesis"

#define LAN_APPLICATION_SUPERCLASS BrowserCrApplication
#import "chrome/browser/chrome_browser_application_mac.h"
#import "lan/LanEngine.h"

#include "lan/bridge.h"
#include "lan/LanContentBlocker.h"
#include "lan/downloads.h"
#include "lan/fetch.h"
#include "lan/history.h"
#include "lan/managed_extensions.h"
#include "lan/page_protocol.h"
#include "lan/password_prompt.h"
#include "lan/permission_prompt.h"
#include "lan/profile_prefs.h"
#include "lan/quit_state.h"

#include <fcntl.h>
#include <objc/message.h>
#include <objc/runtime.h>
#include <unistd.h>

#include <algorithm>
#include <cstring>
#include <map>
#include <set>
#include <string>
#include <string_view>
#include <vector>

#include "base/no_destructor.h"
#include "base/command_line.h"
#include "base/functional/bind.h"
#include "base/functional/callback_helpers.h"
#include "base/json/json_reader.h"
#include "base/location.h"
#include "base/memory/raw_ptr.h"
#include "base/scoped_observation.h"
#include "base/strings/string_split.h"
#include "base/strings/string_util.h"
#include "base/strings/sys_string_conversions.h"
#include "base/strings/utf_string_conversions.h"
#include "base/task/single_thread_task_runner.h"
#include "base/version_info/version_info.h"
#include "chrome/app/chrome_command_ids.h"
#include "chrome/browser/browser_process.h"
#include "chrome/browser/download/download_prefs.h"
#include "chrome/browser/external_protocol/external_protocol_handler.h"
#include "chrome/browser/ui/browser_commands.h"
#include "chrome/grit/generated_resources.h"
#include "components/renderer_context_menu/render_view_context_menu_base.h"
#include "content/public/browser/context_menu_params.h"
#include "third_party/blink/public/mojom/context_menu/context_menu.mojom.h"
#include "ui/base/l10n/l10n_util.h"
#include "ui/menus/simple_menu_model.h"
#include "chrome/browser/media/webrtc/media_capture_devices_dispatcher.h"
#include "chrome/browser/media/webrtc/media_stream_capture_indicator.h"
#include "chrome/browser/content_settings/host_content_settings_map_factory.h"
#include "chrome/browser/printing/print_view_manager_common.h"
#include "chrome/browser/devtools/devtools_toggle_action.h"
#include "chrome/browser/devtools/devtools_window.h"
#include "chrome/browser/lan_engine_hooks.h"
#include "chrome/browser/lan_password_prompt_hook.h"
#include "chrome/browser/lan_permission_hook.h"
#include "chrome/browser/lifetime/application_lifetime.h"
#include "chrome/browser/lifetime/application_lifetime_desktop.h"
#include "chrome/browser/lifetime/browser_shutdown.h"
#include "chrome/browser/lifetime/termination_notification.h"
#include "chrome/browser/permissions/system/system_permission_settings.h"
#include "chrome/browser/tab_group_sync/tab_group_sync_service_factory.h"
#include "chrome/browser/profiles/profile.h"
#include "chrome/browser/ui/exclusive_access/exclusive_access_manager.h"
#include "chrome/browser/ui/exclusive_access/keyboard_lock_controller.h"
#include "chrome/browser/profiles/profile_manager.h"
#include "chrome/browser/ui/browser_tabstrip.h"
#include "chrome/browser/ui/browser_window/public/browser_collection_observer.h"
#include "chrome/browser/ui/browser_window/public/browser_window_interface.h"
#include "chrome/browser/ui/browser_window/public/create_browser_window.h"
#include "chrome/browser/ui/browser_window/public/global_browser_collection.h"
#include "chrome/browser/ui/tabs/tab_strip_model.h"
#include "chrome/browser/ui/tabs/tab_strip_model_observer.h"
#include "chrome/browser/ui/unload_controller.h"
#include "components/saved_tab_groups/public/saved_tab_group.h"
#include "components/saved_tab_groups/public/saved_tab_group_tab.h"
#include "components/saved_tab_groups/public/tab_group_sync_service.h"
#include "components/saved_tab_groups/public/types.h"
#include "components/tab_groups/tab_group_color.h"
#include "components/tab_groups/tab_group_id.h"
#include "components/javascript_dialogs/tab_modal_dialog_manager.h"
#include "components/keep_alive_registry/keep_alive_types.h"
#include "components/keep_alive_registry/scoped_keep_alive.h"
#include "components/tabs/public/tab_interface.h"
#include "content/public/browser/navigation_controller.h"
#include "content/public/browser/navigation_entry.h"
#include "content/public/browser/navigation_handle.h"
#include "content/public/browser/media_player_id.h"
#include "content/public/browser/navigation_throttle.h"
#include "content/public/browser/navigation_throttle_registry.h"
#include "ui/base/cocoa/secure_password_input.h"
#include "ui/base/page_transition_types.h"
#include "content/public/browser/reload_type.h"
#include "content/public/browser/global_routing_id.h"
#include "content/public/browser/render_frame_host.h"
#include "content/public/browser/render_widget_host.h"
#include "content/public/browser/render_widget_host_view.h"
#include "content/public/browser/child_process_termination_info.h"
#include "content/public/browser/render_process_host.h"
#include "content/public/browser/render_process_host_observer.h"
#include "content/public/browser/site_instance.h"
#include "content/public/common/result_codes.h"
#include "content/public/browser/web_contents.h"
#include "content/public/browser/web_contents_observer.h"
#include "components/blocked_content/popup_blocker_tab_helper.h"
#include "chrome/browser/ui/tabs/tab_muted_utils.h"
#include "chrome/browser/ui/tab_sharing/tab_sharing_infobar_delegate.h"
#include "chrome/browser/ui/views/tab_sharing/tab_capture_contents_border_helper.h"
#include "chrome/browser/ui/views/tabs/lan_page_host_tab_strip.h"
#include "partition_alloc/buildflags.h"
#if PA_BUILDFLAG(USE_PARTITION_ALLOC_AS_MALLOC)
#include "partition_alloc/shim/allocator_shim.h"
#include "partition_alloc/shim/lan_zone_fallback_apple.h"
#endif
#include "components/infobars/content/content_infobar_manager.h"
#include "components/permissions/lan_permission_tabs.h"
#include "content/public/browser/lan_live_connection.h"
#include "components/infobars/core/confirm_infobar_delegate.h"
#include "components/infobars/core/infobar.h"
#include "components/content_settings/core/browser/host_content_settings_map.h"
#include "components/favicon/content/content_favicon_driver.h"
#include "components/favicon/core/favicon_driver_observer.h"
#include "components/find_in_page/find_result_observer.h"
#include "components/find_in_page/find_tab_helper.h"
#include "components/find_in_page/find_types.h"
#include "components/zoom/zoom_controller.h"
#include "chrome/browser/ui/views/location_bar/zoom_bubble_coordinator.h"
#include "components/download/public/common/download_item.h"
#include "content/public/browser/download_item_utils.h"
#include "extensions/browser/webstore_installer.h"
#include "content/public/browser/download_manager.h"
#include "content/public/browser/download_request_utils.h"
#include "components/download/public/common/download_url_parameters.h"
#include "base/functional/callback_helpers.h"
#include "net/traffic_annotation/network_traffic_annotation.h"
#include "content/public/browser/ssl_status.h"
#include "net/cert/x509_certificate.h"
#include "net/cert/x509_util.h"
#include "third_party/skia/include/core/SkColor.h"
#include "ui/gfx/image/image.h"
#include "components/input/native_web_keyboard_event.h"
#include "third_party/blink/public/common/input/web_input_event.h"
#include "net/base/net_errors.h"
#include "ui/base/base_window.h"
#include "extensions/browser/view_type_utils.h"
#include "extensions/common/mojom/context_type.mojom.h"
#include "extensions/browser/permissions/active_tab_permission_granter.h"
#include "extensions/browser/permissions/site_permissions_helper.h"
#include "extensions/browser/permissions_manager.h"
#include "components/url_formatter/url_formatter.h"
#include "extensions/browser/event_router.h"
#include "extensions/common/api/extension_action/action_info.h"
#include "extensions/browser/disable_reason.h"
#include "extensions/browser/extension_registrar.h"
#include "chrome/browser/extensions/menu_manager.h"
#include "extensions/browser/extension_system.h"
#include "extensions/browser/unpacked_installer.h"
#include "extensions/browser/extension_registry.h"
#include "extensions/browser/extension_prefs.h"
#include "extensions/browser/extensions_browser_client.h"
#include "extensions/browser/api/declarative_net_request/composite_matcher.h"
#include "extensions/browser/api/declarative_net_request/rules_monitor_service.h"
#include "extensions/browser/api/declarative_net_request/ruleset_manager.h"
#include "extensions/common/api/declarative_net_request/constants.h"
#include "chrome/browser/extensions/extension_tab_util.h"
#include "extensions/common/mojom/view_type.mojom.h"
#include "ui/views/controls/webview/lan_hosted_page.h"
#include "ui/compositor/compositor.h"
#include "ui/views/widget/widget.h"
#include "chrome/browser/ui/browser_element_identifiers.h"
#include "chrome/browser/ui/interaction/browser_elements.h"
#include "ui/base/interaction/element_tracker.h"
#include "ui/views/view.h"
#include "ui/views/view_class_properties.h"
#include "ui/base/page_transition_types.h"
#include "url/gurl.h"
#include "url/origin.h"

extern "C" int LanEngineMain(int argc, const char** argv);

@interface LanBrowser ()
- (void)adoptContents:(content::WebContents*)contents;
/// The new setDocumentStartScript: scripts for the page's next document (#845).
- (void)refreshDocumentStartScripts;
/// The page's Boost colorize for its WebPreferences (#602), empty for none.
- (std::string)boostTintForPrefs;
- (void)contentsCreated:(content::WebContents*)contents;
- (void)pageStartedNavigation:(content::NavigationHandle*)handle;
- (void)pageFinishedNavigation:(content::NavigationHandle*)handle;
- (void)pageLoadingChanged;
- (void)pageProgress:(double)progress;
- (void)pageFinishedLoad;
- (void)pageTitleChanged;
- (void)pageAudible:(BOOL)audible;
- (void)pageMediaSession:(LanMediaSessionState)state controllable:(BOOL)controllable;
- (void)pageFocused;
- (void)pageDestroyed;
- (void)pageBackgroundColor;
- (void)applyPageCanvasTo:(content::RenderWidgetHostView*)view;
- (void)applyCanvasBaseTo:(content::WebContents*)contents;
- (void)applySpareCanvas;
- (void)refreshCanvasBase:(content::WebContents*)contents;
- (void)pageFirstPaint;
- (void)pageFavicon:(NSImage*)image url:(NSString*)url;
- (void)pageFindResult;
- (void)pagePictureInPicture:(BOOL)active;
- (void)pageProcessEvent:(NSString*)kind detail:(NSString*)detail url:(const GURL&)url;
- (void)pageCaptureChanged;
- (void)agentDownloadItem:(download::DownloadItem*)item;
- (bool)agentDownloadTakes:(download::DownloadItem*)item;
- (void)pageMediaPlaying:(BOOL)playing;
- (void)pageSoundPlaying:(BOOL)playing;
- (void)dropSpareContents;
- (void)pageInfoBarsChanged;
- (void)pageTabSharingChanged;
- (void)pagePictureInPictureTime;
@property(nonatomic) BOOL inPageFullscreen;
- (void)devToolsOpened:(BrowserWindowInterface*)devtools;
- (void)devToolsClosed:(BrowserWindowInterface*)devtools;
- (void)devToolsShowsPanel:(NSString*)panel;
- (void)devToolsFrontendWantsKeys;
- (void)devToolsFrontendDocked:(BOOL)docked;
- (void)devToolsFrontendPageBounds:(NSRect)bounds;
- (void)makeChromeActiveTab;
@end

// The window that holds a page's DevTools frontend for the app (-devToolsWindow): docked in a card it lends its
// view, undocked it is the DevTools window. Its title bar's close button closes DevTools, as Chrome's does.
@interface LanDevToolsHostWindow : NSWindow
@property(nonatomic, weak) LanBrowser* page;
@end

// A page's view: counted once for lan://debug?pageWindows= when it first shows in a window (a Lan window, the only
// kind it goes in, so never away).
@interface LanPageContainerView : NSView
@end

namespace {

NSString* NS(const std::string& s) {
  return base::SysUTF8ToNSString(s);
}

std::string UTF8(NSString* s) {
  return s ? base::SysNSStringToUTF8(s) : std::string();
}

// Start-up, as initialize… left it for runMessageLoop.
NSString* g_cache_path = nil;
NSString* g_log_path = nil;
NSString* g_locale = nil;
// Features Lan turns on for the Mac it runs on (ChromiumStartFeatures, +setEnabledFeatures:).
NSArray<NSString*>* g_start_features = nil;
BOOL g_mock_keychain = NO;
NSArray<NSString*>* g_extension_paths = nil;
// Page.addScriptToEvaluateOnNewDocument params every page gets once it exists (setDocumentStartScript:…).
NSArray<NSString*>* g_document_start_params = nil;
// Which setDocumentStartScript: call the params are from: a page drops what an older one installed (#845).
NSUInteger g_document_start_generation = 0;
NSString* g_extension_profiles = nil;
bool g_ready = false;
lan::QuitState g_quit;
// Published from the app’s filter queue. Chromium installs dynamic rules separately in each profile.
std::atomic<bool> g_bundled_network_rules_expected{false};
NSMutableArray<void (^)(void)>* g_ready_blocks = nil;
// Chrome quits once nothing keeps it alive; in Chrome AppController does, which Lan's app replaces. Held from
// start-up to Lan's quit.
ScopedKeepAlive* g_keep_alive = nullptr;

// The app's handlers (LanEngine.h says what each is for).
LanBrowser* _Nullable (^g_extension_tab_handler)(NSString*, NSString* _Nullable, BOOL, LanBrowser* _Nullable) = nil;
void (^g_stray_page_handler)(NSString*, NSString* _Nullable) = nil;
void (^g_process_event_handler)(NSString*, NSString*, NSString* _Nullable) = nil;
void (^g_view_source_handler)(LanBrowser*, NSString*) = nil;
void (^g_relaunch_handler)(NSArray<NSString*>*) = nil;
NSString* _Nullable (^g_image_search_title)(NSString*) = nil;
// The "Open Link in New Tab" item: its title and whether its tab opens behind (LinkMenu, GitHub #276).
NSString* g_link_menu_title = @"Open Link in New Tab";
BOOL g_link_menu_background = YES;
// A test's command for the next page menu, run instead of showing it (-1: none).
int g_next_page_menu_command = -1;

// Lan's own page menu items (lan_engine_hooks.h's range).
constexpr int kMenuOpenLinkNewTab = lan::kLanMenuFirst;
constexpr int kMenuOpenLinkSplitView = lan::kLanMenuFirst + 1;
constexpr int kMenuOpenLinkLittleWindow = lan::kLanMenuFirst + 2;
constexpr int kMenuCaptureImage = lan::kLanMenuFirst + 3;
void (^g_download_destination_handler)(NSString* _Nullable, NSString*, void (^)(NSString* _Nullable)) = nil;
// Chrome windows an extension opened as popups (windows.create type popup), which stay Chrome's.
NSHashTable<NSWindow*>* g_extension_windows = nil;
// Set while the bridge makes one of its own hidden Browsers.
bool g_making_host = false;

// The profile folder's name ("Default", "Profile 1"), nil off the record: what the app's handlers take.
NSString* ProfileFolder(Profile* profile) {
  return profile->IsOffTheRecord() ? nil : base::SysUTF8ToNSString(profile->GetBaseName().AsUTF8Unsafe());
}

// The address each new page was opened for (DidOpenRequestedURL on its opener), until Lan adopts it: a page's
// own pop-up has no visible address before its navigation starts, and Lan matches it to a blocked one (#357).
std::map<content::WebContents*, GURL>& OpenedURLs() {
  static auto* urls = new std::map<content::WebContents*, GURL>();
  return *urls;
}
// The page each new page was opened from (DidOpenRequestedURL on it), until Lan adopts it: a ⌘-click's tab has no
// JavaScript opener, and Chrome's tab strip names the tab that was active then (a Little Window's page, say).
std::map<content::WebContents*, base::WeakPtr<content::WebContents>>& OpenedFrom() {
  static auto* sources = new std::map<content::WebContents*, base::WeakPtr<content::WebContents>>();
  return *sources;
}

// Every LanBrowser that has a page, by its page.
std::map<content::WebContents*, LanBrowser* __weak>& PagesByContents() {
  static auto* pages = new std::map<content::WebContents*, LanBrowser* __weak>();
  return *pages;
}
// Tie the PagesByContents entry to the page. A favorite's preview releases its LanBrowser and observer as soon
// as it closes the hidden page. Chrome deletes the page on the next turn. Relying on -pageDestroyed left a stale
// entry that +setWebsiteAppearance: read when the user changed View ▸ Appearance in 0.1.56 and 0.1.57.
// See website-appearance-after-hidden-page.scenario.
const char kPageEntry = 0;
class PageEntry : public base::SupportsUserData::Data {
 public:
  explicit PageEntry(content::WebContents* contents) : contents_(contents) {}
  ~PageEntry() override { PagesByContents().erase(contents_); }

 private:
  // The page this is part of, so never dangling while this lives; only its address is used.
  raw_ptr<content::WebContents, DisableDanglingPtrDetection> contents_;
};
NSInteger g_live_browsers = 0;
// Pages made ahead for the next tab, outside any tab strip: they go before Chrome destroys their profile at quit,
// which CHECKs that no page of it is left (WebContentsOfBrowserContext).
NSHashTable<LanBrowser*>* SparePages() {
  static NSHashTable<LanBrowser*>* spares = [NSHashTable weakObjectsHashTable];
  return spares;
}
// Set while Lan adds a page of its own, so the tab strip observer leaves it alone.
bool g_adding_own_page = false;

LanBrowser* BrowserFor(content::WebContents* contents) {
  auto it = PagesByContents().find(contents);
  return it == PagesByContents().end() ? nil : it->second;
}

// The Boost colours of a page of Lan's, every colour it draws but its images (#602; lan_engine_hooks.h).
std::string BoostTint(content::WebContents* contents) {
  LanBrowser* page = BrowserFor(contents);
  return page ? [page boostTintForPrefs] : std::string();
}

// A page Lan is closing (-[LanBrowser close]): its "Leave site?" is answered Leave without showing (#705).
const char kClosingWithoutAsking = 0;
bool ClosingWithoutAsking(content::WebContents* contents) {
  return contents && contents->GetUserData(&kClosingWithoutAsking);
}
// How long a closing page's handlers may keep it before it is deleted outright. Chrome ends a hung beforeunload
// or unload sooner (its hang timeouts); this is for a close Chrome never finishes.
constexpr base::TimeDelta kCloseGiveUp = base::Seconds(5);

void Later(base::OnceClosure task) {
  base::SingleThreadTaskRunner::GetCurrentDefault()->PostTask(FROM_HERE, std::move(task));
}

// The page observer reports Picture in Picture changes, so the script's send callback is a no-op.
NSString* PictureInPictureScript(BOOL automatic, int x, int y) {
    return [NSString stringWithFormat:
        @"(function(send){var auto=%d,x=%d,y=%d;try{"
        "if(document.pictureInPictureElement){if(!auto){document.exitPictureInPicture().catch(function(){});}return;}"
        "var area=function(v){var r=v.getBoundingClientRect();return r.width*r.height;};"
        "var c=Array.prototype.slice.call(document.querySelectorAll('video')).filter(function(v){return !v.disablePictureInPicture&&v.readyState>=1&&v.videoWidth>0;});"
        "if(auto){c=c.filter(function(v){return !v.paused&&!v.ended&&!v.muted&&v.volume>0&&area(v)>=20000;});}"
        "if(!c.length){send('pip:none');return;}"
        "var v=null;"
        "if(x>=0){v=c.filter(function(e){var r=e.getBoundingClientRect();return x>=r.left&&x<=r.right&&y>=r.top&&y<=r.bottom;}).sort(function(a,b){return area(a)-area(b);})[0]||null;}"
        "if(!v){c.sort(function(a,b){return ((b.paused?0:1)-(a.paused?0:1))||(area(b)-area(a));});v=c[0];}"
        "var go=function(){v.requestPictureInPicture().then(function(){send('pip:ok');}).catch(function(e){send('pip:err '+e.name+': '+e.message);});};"
        "send('pip:want');"
        "var n=0;var t=setInterval(function(){if((navigator.userActivation&&navigator.userActivation.isActive)||++n>20){clearInterval(t);go();}},50);"
        "}catch(e){send('pip:err '+e);}})", automatic ? 1 : 0, x, y];
}


// Runs `script` in every frame of the page (embedded players live in iframes), with a user gesture when asked
// (a page's requestPictureInPicture and play() need one).
void RunInFrames(content::WebContents* contents, NSString* script, bool gesture) {
  std::u16string js = base::SysNSStringToUTF16(script);
  contents->GetPrimaryMainFrame()->ForEachRenderFrameHost([&](content::RenderFrameHost* frame) {
    if (!frame->IsRenderFrameLive()) {
      return;
    }
    if (gesture) {
      frame->ExecuteJavaScriptWithUserGestureForTests(js, base::NullCallback(), /*world_id=*/0);
    } else {
      frame->ExecuteJavaScriptForTests(js, base::NullCallback(), /*world_id=*/0);
    }
  });
}

// Whether pages see a dark Mac: View ▸ Appearance, or the Mac's own on Automatic.
BOOL PagesAreDark() {
  NSInteger mode = lan::WebsiteAppearance();
  return mode == 2 || (mode == 0 && [NSApp.effectiveAppearance
                                        bestMatchFromAppearancesWithNames:@[ NSAppearanceNameAqua,
                                                                             NSAppearanceNameDarkAqua ]] ==
                                        NSAppearanceNameDarkAqua);
}

// "#RRGGBB", or "" for no colour.
NSString* Hex(std::optional<SkColor> color) {
  if (!color) {
    return @"";
  }
  return [NSString stringWithFormat:@"#%02X%02X%02X", SkColorGetR(*color), SkColorGetG(*color), SkColorGetB(*color)];
}

// A page of Lan's tells its LanBrowser what happens to it: the page itself, its favicon and its find results.
class PageObserver : public content::WebContentsObserver,
                     public favicon::FaviconDriverObserver,
                     public find_in_page::FindResultObserver,
                     public infobars::InfoBarManager::Observer {
 public:
  PageObserver(content::WebContents* contents, LanBrowser* owner)
      : content::WebContentsObserver(contents), owner_(owner) {
    WatchInfoBars();
    WatchTabCapture();
    if (auto* favicons = favicon::ContentFaviconDriver::FromWebContents(contents)) {
      favicons->AddObserver(this);
      favicons_ = favicons;
    }
    if (auto* find = find_in_page::FindTabHelper::FromWebContents(contents)) {
      find->AddObserver(this);
      find_ = find;
    }
  }

  ~PageObserver() override {
    if (infobars_) {
      infobars_->RemoveObserver(this);
    }
    if (favicons_) {
      favicons_->RemoveObserver(this);
    }
    if (find_) {
      find_->RemoveObserver(this);
    }
  }

  // favicon::FaviconDriverObserver:
  void OnFaviconUpdated(favicon::FaviconDriver* driver,
                        NotificationIconType type,
                        const GURL& icon_url,
                        bool icon_url_changed,
                        const gfx::Image& image) override {
    if (type == NON_TOUCH_16_DIP && !image.IsEmpty()) {
      [owner_ pageFavicon:image.ToNSImage() url:base::SysUTF8ToNSString(icon_url.spec())];
    }
  }

  // find_in_page::FindResultObserver:
  void OnFindResultAvailable(content::WebContents* contents) override { [owner_ pageFindResult]; }
  void OnFindTabHelperDestroyed(find_in_page::FindTabHelper* helper) override { find_ = nullptr; }

  void DidOpenRequestedURL(content::WebContents* new_contents,
                           content::RenderFrameHost* source,
                           const GURL& url,
                           const content::Referrer& referrer,
                           WindowOpenDisposition disposition,
                           ui::PageTransition transition,
                           bool started_from_context_menu,
                           bool renderer_initiated) override {
    if (new_contents != web_contents()) {
      OpenedURLs()[new_contents] = url;
      OpenedFrom()[new_contents] = web_contents()->GetWeakPtr();
    }
  }
  // Chromium calls this for a Document Picture in Picture window too (documentPictureInPicture.requestWindow): a
  // page of the site's own, with its own player controls. Lan's Picture in Picture is the video's, as CEF reported
  // it, so only a video counts; its controls over a document window doubled the site's (GitHub #460).
  void MediaPictureInPictureChanged(bool) override {
    [owner_ pagePictureInPicture:web_contents()->HasPictureInPictureVideo()];
  }

  // "Aw, Snap!" and "Page Unresponsive", for Lan's performance recorder (GitHub #91).
  void PrimaryMainFrameRenderProcessGone(base::TerminationStatus status) override {
    // The page's next renderer (a tab slept by discarding, then shown again) starts on Arc's canvas too (#712).
    [owner_ applyCanvasBaseTo:web_contents()];
    const char* what = "unknown";
    switch (status) {
      // Chromium can stop a renderer after a tab discard (Lan's tab sleep or chrome.tabs.discard, #811)
      // or after the last frame goes away. Record these as normal exits in lan.log.
      case base::TERMINATION_STATUS_NORMAL_TERMINATION:
        what = "normal exit";
        break;
      case base::TERMINATION_STATUS_ABNORMAL_TERMINATION:
        what = "abnormal termination";
        break;
      case base::TERMINATION_STATUS_PROCESS_WAS_KILLED:
        what = "killed";
        break;
      case base::TERMINATION_STATUS_PROCESS_CRASHED:
        what = "crashed";
        break;
      case base::TERMINATION_STATUS_OOM:
        what = "out of memory";
        break;
      case base::TERMINATION_STATUS_LAUNCH_FAILED:
        what = "launch failed";
        break;
      default:
        break;
    }
    [owner_ pageProcessEvent:@"terminated" detail:@(what) url:GURL()];
  }
  void OnRendererUnresponsive(content::RenderProcessHost* host) override {
    [owner_ pageProcessEvent:@"unresponsive" detail:@"" url:GURL()];
  }
  void OnRendererResponsive(content::RenderProcessHost* host) override {
    [owner_ pageProcessEvent:@"responsive" detail:@"" url:GURL()];
  }
  void MediaStartedPlaying(const MediaPlayerInfo& info, const content::MediaPlayerId& id) override {
    [owner_ pageMediaPlaying:YES];
    if (info.has_audio && sounding_.insert(id).second && sounding_.size() == 1) {
      [owner_ pageSoundPlaying:YES];
    }
  }
  void MediaStoppedPlaying(const MediaPlayerInfo& info,
                           const content::MediaPlayerId& id,
                           WebContentsObserver::MediaStoppedReason reason) override {
    [owner_ pageMediaPlaying:NO];
    if (sounding_.erase(id) && sounding_.empty()) {
      [owner_ pageSoundPlaying:NO];
    }
  }
  void OnBackgroundColorChanged() override { [owner_ pageBackgroundColor]; }
  // A main frame's new view (a new page, or a site that moves to another process) shows Arc's canvas until its
  // first frame, not Chromium's white or Chrome's grey.
  void RenderFrameCreated(content::RenderFrameHost* frame) override {
    if (!frame->GetParent()) {
      [owner_ applyPageCanvasTo:frame->GetView()];
    }
  }
  void RenderFrameHostChanged(content::RenderFrameHost* old_host, content::RenderFrameHost* new_host) override {
    if (new_host && !new_host->GetParent()) {
      [owner_ applyPageCanvasTo:new_host->GetView()];
    }
  }
  void RenderViewReady() override { [owner_ applyPageCanvasTo:web_contents()->GetRenderWidgetHostView()]; }

  void DidStartNavigation(content::NavigationHandle* handle) override {
    WatchInfoBars();
    WatchTabCapture();
    if (handle->IsInPrimaryMainFrame() && !handle->IsSameDocument()) {
      [owner_ pageStartedNavigation:handle];
    }
  }
  void DidFinishNavigation(content::NavigationHandle* handle) override {
    if (handle->IsInPrimaryMainFrame()) {
      [owner_ pageFinishedNavigation:handle];
    }
  }
  void DidStartLoading() override { [owner_ pageLoadingChanged]; }
  void DidFirstVisuallyNonEmptyPaint() override { [owner_ pageFirstPaint]; }
  void DidStopLoading() override { [owner_ pageLoadingChanged]; }
  void LoadProgressChanged(double progress) override { [owner_ pageProgress:progress]; }
  void DidFinishLoad(content::RenderFrameHost* frame, const GURL& url) override {
    if (frame->IsInPrimaryMainFrame()) {
      [owner_ pageFinishedLoad];
    }
  }
  void TitleWasSet(content::NavigationEntry* entry) override { [owner_ pageTitleChanged]; }
  void OnAudioStateChanged(bool audible) override { [owner_ pageAudible:audible]; }
  void OnWebContentsFocused(content::RenderWidgetHost* widget) override { [owner_ pageFocused]; }
  void WebContentsDestroyed() override { [owner_ pageDestroyed]; }

 private:
  LanBrowser* __weak owner_;
  raw_ptr<favicon::ContentFaviconDriver> favicons_ = nullptr;
  raw_ptr<find_in_page::FindTabHelper> find_ = nullptr;
  // Players playing sound now, for the immediate sound state (music notes).
  std::set<content::MediaPlayerId> sounding_;
  raw_ptr<infobars::InfoBarManager> infobars_ = nullptr;

 public:
  // Chrome's bars over the page (infobars::ContentInfoBarManager, made when the page becomes a tab): Lan shows them
  // itself; Chrome would draw them in its never-shown window.
  void WatchInfoBars() {
    if (infobars_) {
      return;
    }
    if (auto* manager = infobars::ContentInfoBarManager::FromWebContents(web_contents())) {
      manager->AddObserver(this);
      infobars_ = manager;
      if (!manager->infobars().empty()) {
        [owner_ pageInfoBarsChanged];
      }
    }
  }
  void OnInfoBarAdded(infobars::InfoBar* infobar) override { [owner_ pageInfoBarsChanged]; }
  void OnInfoBarRemoved(infobars::InfoBar* infobar, bool animate) override { [owner_ pageInfoBarsChanged]; }
  void OnInfoBarReplaced(infobars::InfoBar* old_infobar, infobars::InfoBar* new_infobar) override {
    [owner_ pageInfoBarsChanged];
  }
  void OnManagerWillBeDestroyed(infobars::InfoBarManager* manager) override {
    manager->RemoveObserver(this);
    infobars_ = nullptr;
  }

  // The tab a call shares (TabSharingUIViews tells the shared tab's TabCaptureContentsBorderHelper, which Chrome
  // makes with the tab's features): Arc rings it in yellow. Chrome's blue border would go in its never-shown window.
  // A page that moves to another Browser gets a new helper, so the subscription follows the current one.
  void WatchTabCapture() {
    auto* helper = TabCaptureContentsBorderHelper::FromWebContents(web_contents());
    uintptr_t id = reinterpret_cast<uintptr_t>(helper);
    if (!helper || id == capture_helper_) {
      return;
    }
    capture_helper_ = id;
    // Unretained: the subscription is this observer's, and ends with it.
    capture_subscription_ =
        helper->AddOnTabCaptureChangeCallback(base::BindRepeating(&PageObserver::TabCaptureChanged, base::Unretained(this)));
    if (helper->IsTabCapturing()) {
      [owner_ pageTabSharingChanged];
    }
  }
  void TabCaptureChanged(bool border_shown) { [owner_ pageTabSharingChanged]; }

 private:
  // The helper subscribed to, by address only: it belongs to the tab's features and may go first.
  uintptr_t capture_helper_ = 0;
  base::CallbackListSubscription capture_subscription_;
};

// A Browser's window that holds Lan's pages: never seen, never clicked, never captured, never key or main (keys
// would go to a window with nothing in it). Chrome still anchors bubbles to it (an extension's popup), which Lan's
// app finds as a child of a page window (ExtensionPopupCandidate) and frames under its own button.
// The windows MakeHostWindow made, and the unseen stray windows (StrayWindows); Chrome's window class answers NO for
// them (swapped once, as Lan's app does for CEF's page windows in EmbeddedPages: the window's own class may be a KVO
// subclass, so it isn't replaced).
NSHashTable<NSWindow*>* g_host_windows = nil;

// Where and how pages and Chrome's windows for them came on screen: lan://debug?pageWindows= (#354), as the CEF
// bridge counts them. On the engine a page is a view in a Lan window, and Chrome's only windows for pages are a
// profile's hidden window and a page's DevTools window: a window shown on a display brings that display to a
// desktop, so they start on the Lan window in use (g_page_window_start), without macOS's animation.
NSInteger g_page_windows_shown = 0;
NSInteger g_page_windows_away = 0;
NSInteger g_page_windows_animated = 0;
NSRect (^g_page_window_start)(NSSize) = nil;

// Whether one of Lan's windows fills the screen on the Space the user is looking at.
BOOL FullScreenWindowOnActiveSpace(NSWindow* except) {
  for (NSWindow* window in NSApp.windows) {
    if (window != except && window.visible && (window.styleMask & NSWindowStyleMaskFullScreen) && window.onActiveSpace) {
      return YES;
    }
  }
  return NO;
}

// An extension's own window (Bitwarden's vault unlock prompt, chrome.windows.create) that opens over a full-screen
// Lan joins that Space as a full-screen auxiliary, as the CEF bridge's did: as an ordinary window it opened on a
// desktop and macOS switched there. Only over a full-screen Lan: an auxiliary window can't go full screen itself.
void JoinFullScreenSpace(NSWindow* window) {
  NSWindowCollectionBehavior behavior = window.collectionBehavior;
  behavior &= ~(NSWindowCollectionBehaviorPrimary | NSWindowCollectionBehaviorFullScreenPrimary |
                NSWindowCollectionBehaviorFullScreenAllowsTiling | NSWindowCollectionBehaviorCanJoinAllSpaces);
  behavior |= NSWindowCollectionBehaviorFullScreenAuxiliary | NSWindowCollectionBehaviorMoveToActiveSpace;
  window.collectionBehavior = behavior;
}

// A Chrome window Lan keeps out of sight (a profile's, a page's DevTools) never goes full screen itself. Made while a
// Lan window was full screen, macOS took it into full screen with it, and Chrome moved its tab strip and toolbar into
// windows of their own at the top of the screen, which the window's alpha doesn't reach: Chrome's whole top bar over
// the page (GitHub #472, #486). An auxiliary window still sits on Lan's full-screen Space, where Chrome anchors its
// bubbles (an extension's popup) to it.
void NeverFullScreen(NSWindow* window) {
  NSWindowCollectionBehavior behavior = window.collectionBehavior;
  behavior &= ~(NSWindowCollectionBehaviorPrimary | NSWindowCollectionBehaviorFullScreenPrimary |
                NSWindowCollectionBehaviorFullScreenAllowsTiling);
  behavior |= NSWindowCollectionBehaviorFullScreenAuxiliary;
  window.collectionBehavior = behavior;
}

void PlaceChromeWindow(NSWindow* window) {
  if (!window) {
    return;
  }
  NSRect frame = g_page_window_start ? g_page_window_start(window.frame.size) : NSZeroRect;
  if (!NSIsEmptyRect(frame)) {
    [window setFrame:frame display:NO];
  }
  window.animationBehavior = NSWindowAnimationBehaviorNone;
}

// Whether a window's centre is on no Lan window on screen (and there is one).
BOOL AwayFromLanWindows(NSWindow* window) {
  NSPoint centre = NSMakePoint(NSMidX(window.frame), NSMidY(window.frame));
  BOOL anyLanWindow = NO;
  for (NSWindow* w in NSApp.windows) {
    if (w == window || !w.isVisible || w.parentWindow || w.alphaValue == 0 || [g_host_windows containsObject:w]) {
      continue;
    }
    if (NSPointInRect(centre, w.frame)) {
      return NO;
    }
    anyLanWindow = YES;
  }
  return anyLanWindow;
}

// A window of Chrome's for a page, where it is now: away when its centre is on no Lan window on screen.
void NoteChromeWindowShown(NSWindow* window) {
  if (!window) {
    return;
  }
  g_page_windows_shown++;
  if (window.animationBehavior != NSWindowAnimationBehaviorNone) {
    g_page_windows_animated++;
  }
  if (AwayFromLanWindows(window)) {
    g_page_windows_away++;
  }
}

// Every window of Chrome's views (NativeWidgetMacNSWindow: a bubble, a popup, an animation, Chrome's own windows) as
// it comes on screen, and the ones that came on screen off every Lan window, with where the last of those was: for
// lan://debug?pageWindows=. With Lan on a second display, a window of Lan's ordered in on the primary display takes
// that display off a full-screen Space to a desktop: Chrome's download arrow did, from the primary display's corner
// (GitHub #774), as page windows did (#354).
NSInteger g_chrome_windows_shown = 0;
NSInteger g_chrome_windows_away = 0;
NSString* g_chrome_window_away_last = @"none";

void CountChromeWindowsShown() {
  Class cls = NSClassFromString(@"NativeWidgetMacNSWindow");
  SEL selector = @selector(orderWindow:relativeTo:);
  Method method = cls ? class_getInstanceMethod(cls, selector) : nullptr;
  if (!method) {
    return;
  }
  using OrderIMP = void (*)(id, SEL, NSWindowOrderingMode, NSInteger);
  OrderIMP original = reinterpret_cast<OrderIMP>(method_getImplementation(method));
  IMP counting = imp_implementationWithBlock(^(NSWindow* me, NSWindowOrderingMode place, NSInteger other) {
    if (place != NSWindowOut && !me.visible) {
      g_chrome_windows_shown++;
      if (AwayFromLanWindows(me)) {
        g_chrome_windows_away++;
        NSRect f = me.frame;
        g_chrome_window_away_last = [NSString stringWithFormat:@"%@@%.0f,%.0f,%.0fx%.0f", NSStringFromClass([me class]),
                                                               f.origin.x, f.origin.y, f.size.width, f.size.height];
      }
    }
    original(me, selector, place, other);
  });
  // NativeWidgetMacNSWindow's own method, or NSWindow's, which only Chrome's windows get here.
  if (!class_addMethod(cls, selector, counting, method_getTypeEncoding(method))) {
    method_setImplementation(method, counting);
  }
}

// A Chrome window nobody sees never becomes key or main: keys would go to a window with nothing in it on screen.
// Nor is it a row of the Window menu, which the Dock icon's menu lists too: it stays ordered in at alpha 0, titled
// after its active page, and one browser window showed there twice (scenario dock-menu-windows).
void NeverKeyOrMain(NSWindow* window) {
  if (!window) {
    return;
  }
  if (!g_host_windows) {
    g_host_windows = [NSHashTable weakObjectsHashTable];
  }
  // Once per class: a page's host and a page's DevTools window can be different kinds of Chrome window.
  static NSMutableSet<NSString*>* patched = [NSMutableSet set];
  Class cls = [window class];
  if (![patched containsObject:NSStringFromClass(cls)]) {
    [patched addObject:NSStringFromClass(cls)];
    for (NSString* name in @[ @"canBecomeKeyWindow", @"canBecomeMainWindow" ]) {
      SEL selector = NSSelectorFromString(name);
      Method method = class_getInstanceMethod(cls, selector);
      if (!method) {
        continue;
      }
      using BoolIMP = BOOL (*)(id, SEL);
      BoolIMP original = reinterpret_cast<BoolIMP>(method_getImplementation(method));
      method_setImplementation(method, imp_implementationWithBlock(^BOOL(id me) {
                                 return [g_host_windows containsObject:me] ? NO : original(me, selector);
                               }));
    }
  }
  [g_host_windows addObject:window];
  window.excludedFromWindowsMenu = YES;
}

void MakeHostWindow(NSWindow* window) {
  if (!window) {
    return;
  }
  PlaceChromeWindow(window);
  NoteChromeWindowShown(window);
  window.alphaValue = 0;
  window.ignoresMouseEvents = YES;
  window.sharingType = NSWindowSharingNone;
  NeverFullScreen(window);
  NeverKeyOrMain(window);
}

// The DevTools frontend of a page of Lan's: the panel it shows, on load and on every switch, so ⌥⌘J and Network
// tell a switch from a close (GitHub #138), as the CEF bridge's frontend hooks report it. And when the element
// picker lets go (an element picked on the page, or Esc), the frontend asks for the keys: the click that picked
// left them with the page, and the arrows and DevTools' shortcuts are for the element just picked.
const char kDevToolsPanelScript[] =
    "(function(){if(window.__lanPanel)return;window.__lanPanel=1;"
    "function find(root,sel){var r=root.querySelector(sel);if(r)return r;var all=root.querySelectorAll('*');"
    "for(var i=0;i<all.length;i++){if(all[i].shadowRoot){var f=find(all[i].shadowRoot,sel);if(f)return f;}}return null;}"
    "var now=null,n=0,w=setInterval(function(){var e=find(document,'#tab-elements'),tabs=e&&e.parentNode;"
    "if(tabs){clearInterval(w);var report=function(){var t=tabs.querySelector('.tabbed-pane-header-tab.selected');"
    "var p=t&&t.id.indexOf('tab-')==0?t.id.slice(4):null;if(p&&p!==now){now=p;console.log('__lan_devtools_panel:'+p);}};"
    "report();new MutationObserver(report).observe(tabs,{attributes:true,subtree:true,attributeFilter:['class']});"
    "picker(0);return;}if(++n>200)clearInterval(w);},150);"
    // The picker's action is registered a moment after the tabs show.
    "function picker(k){import('./ui/legacy/legacy.js').then(function(UI){var r=UI.ActionRegistry.ActionRegistry.instance();"
    "if(!r.hasAction('elements.toggle-element-search')){if(k<50)setTimeout(function(){picker(k+1);},100);return;}"
    "r.getAction('elements.toggle-element-search').addEventListener('Toggled',function(e){"
    "if(!e.data)console.log('__lan_devtools_keys');});});}})();";

// The frontend is docked in Lan's card. Chrome's DevTools window
// is never shown and stays undocked (patches/lan-devtools.patch), while the frontend loads with can_dock=true, so
// it draws the page's place, its splitter, its close button and its dock menu. Its embedder calls for docking come
// back here as console messages instead of going to Chrome: setIsDocked (acknowledged at once; Lan lays the window
// out), setInspectedPageBounds (where Lan puts the page), closeWindow (the close button) and bringToFront (the
// frontend asks for the keys: Chrome would activate its never-shown window).
const char kDevToolsDockScript[] =
    "(function(){var h=window.InspectorFrontendHost;if(!h||h.__lanDock)return;h.__lanDock=1;"
    "if(!/[?&]can_dock=true/.test(location.search))return;"
    "h.closeWindow=function(){console.log('__lan_devtools_close');};"
    "h.bringToFront=function(){console.log('__lan_devtools_keys');};"
    "var sent=false;"
    "h.setInspectedPageBounds=function(b){sent=true;try{console.log('__lan_devtools_bounds:'+JSON.stringify("
    "{x:b.x,y:b.y,width:b.width,height:b.height}));}catch(e){}};"
    "h.setIsDocked=function(d,cb){console.log('__lan_devtools_docked:'+(d?1:0));if(cb)setTimeout(function(){cb();},0);};"
    // The frontend may have laid out before these hooks: a resize makes a docked one send its placeholder again,
    // and one that stays silent is undocked.
    "window.dispatchEvent(new Event('resize'));"
    "requestAnimationFrame(function(){requestAnimationFrame(function(){setTimeout(function(){"
    "if(!sent)console.log('__lan_devtools_docked:0');},80);});});"
    "})();";

class DevToolsFrontendObserver : public content::WebContentsObserver {
 public:
  DevToolsFrontendObserver(content::WebContents* frontend, LanBrowser* page)
      : content::WebContentsObserver(frontend), page_(page) {
    Run();
  }

  void DidFinishLoad(content::RenderFrameHost* frame, const GURL& url) override {
    if (frame->IsInPrimaryMainFrame()) {
      Run();
    }
  }

  void OnDidAddMessageToConsole(content::RenderFrameHost* frame,
                                blink::mojom::ConsoleMessageLevel level,
                                const std::u16string& message,
                                int32_t line,
                                const std::u16string& source,
                                const std::optional<std::u16string>& stack) override {
    constexpr std::u16string_view kPanel = u"__lan_devtools_panel:";
    constexpr std::u16string_view kClose = u"__lan_devtools_close";
    constexpr std::u16string_view kKeys = u"__lan_devtools_keys";
    constexpr std::u16string_view kDocked = u"__lan_devtools_docked:";
    constexpr std::u16string_view kBounds = u"__lan_devtools_bounds:";
    if (message.starts_with(kPanel) && message.size() > kPanel.size()) {
      [page_ devToolsShowsPanel:base::SysUTF16ToNSString(message.substr(kPanel.size()))];
    } else if (message == kKeys) {
      [page_ devToolsFrontendWantsKeys];
    } else if (message == kClose) {
      // Later: closing destroys this observer's WebContents.
      LanBrowser* page = page_;
      dispatch_async(dispatch_get_main_queue(), ^{
        [page closeDevTools];
      });
    } else if (message.starts_with(kDocked) && message.size() > kDocked.size()) {
      [page_ devToolsFrontendDocked:message[kDocked.size()] == u'1'];
    } else if (message.starts_with(kBounds)) {
      NSData* data = [base::SysUTF16ToNSString(message.substr(kBounds.size())) dataUsingEncoding:NSUTF8StringEncoding];
      id d = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
      if ([d isKindOfClass:[NSDictionary class]]) {
        NSDictionary* b = d;
        [page_ devToolsFrontendPageBounds:NSMakeRect([b[@"x"] doubleValue], [b[@"y"] doubleValue],
                                                     [b[@"width"] doubleValue], [b[@"height"] doubleValue])];
      }
    }
  }

  void Execute(const std::u16string& script) {
    web_contents()->GetPrimaryMainFrame()->ExecuteJavaScriptForTests(script, base::NullCallback(), /*world_id=*/0);
  }

  void Run() {
    for (const char* script : {kDevToolsDockScript, kDevToolsPanelScript}) {
      web_contents()->GetPrimaryMainFrame()->ExecuteJavaScriptForTests(base::UTF8ToUTF16(std::string_view(script)),
                                                                       base::NullCallback(), /*world_id=*/0);
    }
  }

  LanBrowser* __weak page_;
};

// The hidden Browser that holds a profile's pages, and what arrives in it that Lan didn't put there: a
// page's popup or link opened in a new tab, which becomes a Lan tab through the opener's delegate.
class PageHost : public TabStripModelObserver {
 public:
  explicit PageHost(BrowserWindowInterface* browser) : browser_(browser) {
    // The blank page: the Browser stays open with no page of Lan's in it. Never navigated, so it has no renderer
    // process; about:blank took one of its own for as long as Lan ran.
    std::unique_ptr<content::WebContents> blank =
        content::WebContents::Create(content::WebContents::CreateParams(browser->GetProfile()));
    placeholder_ = blank->GetWeakPtr();
    // Not a tab to extensions (chrome.tabs.query, chrome.windows.getAll), as a spare page isn't.
    placeholder_->SetUserData(content::LanSparePageKey(), std::make_unique<base::SupportsUserData::Data>());
    browser->GetTabStripModel()->AppendWebContents(std::move(blank), /*foreground=*/true);
    browser->GetTabStripModel()->AddObserver(this);
    MakeHostWindow(window());
    StopDrawing();
  }

  // The window is never seen, but on screen (a bubble Chrome anchors to it, an extension's popup, only shows over a
  // window that is), and its compositor drew for it: the display link that ticked in the GPU process at idle (20 tabs
  // idle: 95 wakeups a second against CEF's 46-50; 41 without, docs/speed.md). Chrome's macOS widgets set their
  // compositor's visibility only with the NotifyCompositorOf* features, off, so it stays hidden. The bubbles are
  // windows with compositors of their own.
  void StopDrawing() {
    NSWindow* hidden = window();
    views::Widget* widget = hidden ? views::Widget::GetWidgetForNativeWindow(gfx::NativeWindow(hidden)) : nullptr;
    if (ui::Compositor* compositor = widget ? widget->GetCompositor() : nullptr) {
      compositor->SetVisible(false);
    }
  }

  BrowserWindowInterface* browser() { return browser_; }

  NSWindow* window() {
    return browser_ ? browser_->GetWindow()->GetNativeWindow().GetNativeNSWindow() : nil;
  }

  // The window rides along with the Lan window of the page in use, as a child, so a bubble Chrome anchors to it
  // (an extension's popup) is found where Lan looks for it.
  void FollowWindow(NSWindow* lan) {
    NSWindow* hidden = window();
    if (!hidden || !lan || hidden.parentWindow == lan) {
      return;
    }
    [hidden.parentWindow removeChildWindow:hidden];
    [hidden setFrame:lan.frame display:NO];
    [lan addChildWindow:hidden ordered:NSWindowAbove];
    StopDrawing();
  }

  // Makes the blank page the active one, so a popup that opened in front leaves Chrome's window before Lan
  // marks it as its own and takes its view.
  void KeepPlaceholderActive() {
    TabStripModel* tabs = browser_->GetTabStripModel();
    int index = tabs->GetIndexOfWebContents(placeholder_.get());
    if (index != TabStripModel::kNoTab && tabs->active_index() != index) {
      tabs->ActivateTabAt(index);
    }
  }

  void OnTabStripModelChanged(TabStripModel* model,
                              const TabStripModelChange& change,
                              const TabStripSelectionChange& selection) override {
    if (change.type() != TabStripModelChange::kInserted || g_adding_own_page) {
      return;
    }
    for (const auto& inserted : change.GetInsert()->contents) {
      content::WebContents* page = inserted.contents;
      if (page == placeholder_.get() || BrowserFor(page)) {
        continue;
      }
      // The page that opened it: the frame for window.open, else the tab strip's opener (a link opened
      // in a new tab).
      content::WebContents* opener = nullptr;
      if (content::RenderFrameHost* frame = page->GetOpener()) {
        opener = content::WebContents::FromRenderFrameHost(frame);
      }
      if (!opener) {
        if (tabs::TabInterface* tab = model->GetOpenerOfTabAt(inserted.index)) {
          opener = tab->GetContents();
        }
      }
      bool background = model->GetActiveWebContents() != page;
      // The page in front before this one came: an extension's tab opens beside it (its "current window").
      content::WebContents* before = selection.old_contents;
      Later(base::BindOnce(&PageHost::Adopt, base::Unretained(this), page->GetWeakPtr(),
                           opener ? opener->GetWeakPtr() : base::WeakPtr<content::WebContents>(),
                           before ? before->GetWeakPtr() : base::WeakPtr<content::WebContents>(), background));
    }
  }

  void OnTabStripModelDestroyed(TabStripModel* model) override;

 private:
  void Adopt(base::WeakPtr<content::WebContents> page,
             base::WeakPtr<content::WebContents> opener,
             base::WeakPtr<content::WebContents> before,
             bool background) {
    if (!page || !browser_) {
      return;
    }
    // Only a page that opened in front: a background one (an extension's tabs.create with active: false) leaves
    // Chrome's active tab on the page the user is on, which extensions read.
    if (!background) {
      KeepPlaceholderActive();
    }
    // A page's own pop-up has no visible address yet (renderer-initiated): the one it was opened for.
    GURL target = page->GetVisibleURL();
    if (auto opened = OpenedURLs().find(page.get()); opened != OpenedURLs().end()) {
      target = opened->second;
      OpenedURLs().erase(opened);
    } else if (content::NavigationEntry* pending = page->GetController().GetPendingEntry()) {
      target = pending->GetURL();
    }
    NSString* url = NS(target.spec());
    // The page the link was clicked in, which Chrome names after inserting the tab (DidOpenRequestedURL), beats
    // the tab strip's opener.
    if (auto clicked = OpenedFrom().find(page.get()); clicked != OpenedFrom().end()) {
      if (clicked->second) {
        opener = clicked->second;
      }
      OpenedFrom().erase(clicked);
    }
    LanBrowser* from = opener ? BrowserFor(opener.get()) : nil;
    // A page's DevTools: their own helper pages (the device toolbar's frame when undocked) never become tabs, as
    // Chrome never shows them either; a link they open (a source's URL) is a tab from the page they inspect.
    if (!from && opener) {
      if (DevToolsWindow* devtools = DevToolsWindow::AsDevToolsWindow(opener.get())) {
        if (target.SchemeIs("devtools") || target.is_empty() || target.IsAboutBlank()) {
          chrome::CloseWebContents(browser_, page.get(), false);
          // KeepPlaceholderActive made the blank page Chrome's active tab for it: the page is again.
          [BrowserFor(devtools->GetInspectedWebContents()) makeChromeActiveTab];
          return;
        }
        from = BrowserFor(devtools->GetInspectedWebContents());
      }
    }
    LanBrowser* host = nil;
    if (from && [from.delegate respondsToSelector:@selector(browser:popupHostForURL:inBackground:)]) {
      host = [from.delegate browser:from popupHostForURL:url inBackground:background];
    } else if (!from && g_extension_tab_handler) {
      // No page of Lan's opened it: an extension's chrome.tabs.create. Lan opens it as one of its tabs, and the
      // extension keeps this page (its tab id) (GitHub #292).
      Profile* profile = Profile::FromBrowserContext(page->GetBrowserContext());
      host = g_extension_tab_handler(url, ProfileFolder(profile), background, before ? BrowserFor(before.get()) : nil);
    }
    if (!host) {
      // Not Lan's to show (blocked, or no page of Lan's opened it): it goes.
      chrome::CloseWebContents(browser_, page.get(), false);
      return;
    }
    [host adoptContents:page.get()];
  }

  raw_ptr<BrowserWindowInterface> browser_;
  base::WeakPtr<content::WebContents> placeholder_;
};

std::map<Profile*, PageHost*>& Hosts() {
  static auto* hosts = new std::map<Profile*, PageHost*>();
  return *hosts;
}

// The Browser closed (Chrome quits): its profile gets a new one if a page asks again. The host itself stays
// (it is still in the model's observer list while this runs); a few bytes, once per Browser.
void PageHost::OnTabStripModelDestroyed(TabStripModel* model) {
  for (auto it = Hosts().begin(); it != Hosts().end(); ++it) {
    if (it->second == this) {
      Hosts().erase(it);
      break;
    }
  }
  browser_ = nullptr;
  placeholder_ = nullptr;
}

// The page's tab in its host Browser, or nullptr.
PageHost* HostOf(content::WebContents* contents) {
  for (auto& [profile, host] : Hosts()) {
    if (host->browser() && host->browser()->GetTabStripModel()->GetIndexOfWebContents(contents) != TabStripModel::kNoTab) {
      return host;
    }
  }
  return nullptr;
}

void PageActivation(content::WebContents* contents, bool by_page) {
  LanBrowser* browser = BrowserFor(contents);
  if ([browser.delegate respondsToSelector:@selector(browserRequestsActivation:byPage:)]) {
    [browser.delegate browserRequestsActivation:browser byPage:by_page];
  }
}

// Keys in Lan's pages (patches/lan-keys.patch), as CEF's OnPreKeyEvent and OnKeyEvent gave them: Lan's
// reserved shortcuts before the page, the rest after it; what both leave goes to the menu bar (⌘C, ⌘V, ⌘Z are
// Edit menu items sent to the page).
int KeyEvent(content::WebContents* contents, const input::NativeWebKeyboardEvent& event, bool unhandled) {
  LanBrowser* browser = BrowserFor(contents);
  // A page's DevTools: their keys are the page's, as in Chrome, where the frontend sits in the page's window (⌥⌘I
  // closes them, ⌘L goes to the address). Chrome's DevTools window, which would get them otherwise, is never shown.
  if (!browser) {
    if (DevToolsWindow* devtools = DevToolsWindow::AsDevToolsWindow(contents)) {
      browser = BrowserFor(devtools->GetInspectedWebContents());
    }
  }
  if (!browser) {
    return -1;
  }
  NSEvent* key = event.os_event.Get();
  // Modifier-only presses arrive as flagsChanged.
  if (!key || key.type != NSEventTypeKeyDown || event.GetType() != blink::WebInputEvent::Type::kRawKeyDown) {
    return 0;
  }
  if (!unhandled) {
    return [browser.delegate browser:browser handleKeyEvent:key] ? 1 : 0;
  }
  if ([browser.delegate browser:browser handleUnhandledKeyEvent:key]) {
    return 1;
  }
  return [NSApp.mainMenu performKeyEquivalent:key] ? 1 : 0;
}

// The page used last in each profile (Chrome's active tab follows it): a download that no page of Lan's started
// (an extension's popup, side panel or service worker, GitHub #218) is listed with it.
std::map<content::BrowserContext*, LanBrowser* __weak>& LastPages() {
  static auto* pages = new std::map<content::BrowserContext*, LanBrowser* __weak>();
  return *pages;
}

// The page a download belongs to: the one that started it, else the profile's last page. None for a Web Store
// install's own CRX download, which is Chrome's (WebstoreInstaller sets its path, #203) and which Chrome's
// downloads never show: an imported extension's install, or the store page's Add to Chrome. Its source says so
// from the start; WebstoreInstaller attaches its approval only after Chrome has reported the item, so the
// approval alone let the first report through, and a failed install (an extension the store no longer has)
// stayed in Lan's downloads as a file named <id>_<number>.crx at every launch.
LanBrowser* DownloadPage(download::DownloadItem* item) {
  if (item->GetDownloadSource() == download::DownloadSource::EXTENSION_INSTALLER ||
      extensions::WebstoreInstaller::GetAssociatedApproval(*item)) {
    return nil;
  }
  if (LanBrowser* page = BrowserFor(content::DownloadItemUtils::GetWebContents(item))) {
    return page;
  }
  auto it = LastPages().find(content::DownloadItemUtils::GetBrowserContext(item));
  return it == LastPages().end() ? nil : it->second;
}

// A download's progress, for the page that started it (the CEF bridge's OnDownloadUpdated).
void ReportDownload(download::DownloadItem* item) {
  LanBrowser* browser = DownloadPage(item);
  if (!browser) {
    return;
  }
  if (browser.isAgent) {
    [browser agentDownloadItem:item];
    return;
  }
  LanDownloadInfo* info = [[LanDownloadInfo alloc] init];
  info.identifier = item->GetId();
  info.paused = item->IsPaused();
  info.url = NS(item->GetURL().spec());
  info.fullPath = NS(item->GetTargetFilePath().value());
  info.suggestedName = NS(item->GetFileNameToReportUser().value());
  info.receivedBytes = item->GetReceivedBytes();
  info.totalBytes = item->GetTotalBytes();
  info.percent = item->PercentComplete();
  switch (item->GetState()) {
    case download::DownloadItem::COMPLETE:
      info.state = LanDownloadStateComplete;
      break;
    case download::DownloadItem::CANCELLED:
      info.state = LanDownloadStateCancelled;
      break;
    case download::DownloadItem::INTERRUPTED:
      info.state = LanDownloadStateInterrupted;
      break;
    default:
      info.state = LanDownloadStateInProgress;
  }
  [browser.delegate browser:browser didUpdateDownload:info];
}

// Where a download goes (patches/lan-downloads.patch): the app's handler, with the page's profile folder (nil
// for Default and off the record) and the name Chrome suggests; without one, where Chrome suggests.
void DownloadPath(download::DownloadItem* item,
                  const base::FilePath& suggested,
                  base::OnceCallback<void(std::optional<base::FilePath>)> done) {
  if (!g_download_destination_handler) {
    std::move(done).Run(suggested);
    return;
  }
  LanBrowser* browser = DownloadPage(item);
  // A hidden page permits only an explicitly requested download.
  if (browser.isAgent) {
    std::move(done).Run([browser agentDownloadTakes:item] ? std::optional<base::FilePath>(suggested) : std::nullopt);
    return;
  }
  NSString* profile = browser && !browser.isIncognito ? browser.profilePath : nil;
  NSString* name = NS(suggested.BaseName().value());
  // Extension downloads can name subfolders. Pass only paths relative to this
  // profile's Downloads folder, so Lan can place them under its chosen folder.
  if (auto* context = content::DownloadItemUtils::GetBrowserContext(item)) {
    base::FilePath relative;
    if (DownloadPrefs::FromBrowserContext(context)->DownloadPath().AppendRelativePath(suggested, &relative) &&
        !relative.empty()) {
      name = NS(relative.value());
    }
  }
  __block base::OnceCallback<void(std::optional<base::FilePath>)> answer = std::move(done);
  g_download_destination_handler(profile, name.length ? name : @"download", ^(NSString* path) {
    if (answer) {
      std::move(answer).Run(path.length ? std::optional<base::FilePath>(base::FilePath(UTF8(path))) : std::nullopt);
    }
  });
}

// A page's permission request (patches/lan-permissions.patch): the app asks, as from the CEF bridge's
// OnShowPermissionPrompt. nullptr for a page that isn't Lan's.
std::unique_ptr<permissions::PermissionPrompt> MakeLanPrompt(content::WebContents* contents,
                                                             permissions::PermissionPrompt::Delegate* delegate) {
  LanBrowser* browser = BrowserFor(contents);
  if (!browser) {
    return nullptr;
  }
  LanBrowser* __weak weak = browser;
  return lan::MakePermissionPrompt(
      delegate, browser.isAgent,
      ^(NSString* origin, NSUInteger kinds, void (^answer)(BOOL)) {
        LanBrowser* page = weak;
        if (page) {
          [page.delegate browser:page requestsPermissionForOrigin:origin kinds:kinds completion:answer];
        }
      },
      ^{
        LanBrowser* page = weak;
        if ([page.delegate respondsToSelector:@selector(browserWithdrewPermissionRequest:)]) {
          [page.delegate browserWithdrewPermissionRequest:page];
        }
      });
}

// Let Chromium handle other bubbles and pages whose host doesn't offer a save sheet.
bool AskPasswordSave(content::WebContents* contents, bool user_action) {
  LanBrowser* browser = BrowserFor(contents);
  if (![browser.delegate respondsToSelector:@selector(browser:asksPasswordSave:completion:)]) {
    return false;
  }
  return lan::TakePasswordPrompt(
      contents, user_action,
      ^lan::PasswordPromptWithdraw(content::WebContents* page, NSDictionary<NSString*, id>* prompt,
                                   void (^answer)(NSInteger)) {
        LanBrowser* current = BrowserFor(page);
        id<LanBrowserDelegate> delegate = current.delegate;
        if (current != browser || ![delegate respondsToSelector:@selector(browser:asksPasswordSave:completion:)]) {
          return nil;
        }
        return [delegate browser:current asksPasswordSave:prompt completion:answer];
      });
}

// Element fullscreen (patches/lan-fullscreen-status.patch): Lan's window shows it, as from CEF's
// OnFullscreenModeChange; the page then lays out at its new size.
bool PageFullscreen(content::WebContents* contents, bool enter) {
  LanBrowser* browser = BrowserFor(contents);
  if (!browser) {
    return false;
  }
  if (browser.inPageFullscreen == enter) {
    return true;
  }
  browser.inPageFullscreen = enter;
  [browser.delegate browser:browser didChangeFullscreen:enter];
  if (content::RenderWidgetHostView* view = contents->GetRenderWidgetHostView()) {
    view->GetRenderWidgetHost()->SynchronizeVisualProperties();
  }
  return true;
}

int PageIsFullscreen(const content::WebContents* contents) {
  LanBrowser* browser = BrowserFor(const_cast<content::WebContents*>(contents));
  return browser ? (browser.inPageFullscreen ? 1 : 0) : -1;
}

// Whether a page of Lan's is in the window the user is in (lan_engine_hooks.h, g_page_window_active).
int PageWindowActive(content::WebContents* contents) {
  if (!BrowserFor(contents)) {
    return -1;
  }
  NSWindow* window = contents->GetNativeView().GetNativeNSView().window;
  return NSApp.isActive && window.isKeyWindow ? 1 : 0;
}

// Chrome's exclusive-access notice for a page (lan_engine_hooks.h, g_exclusive_access_notice). Chrome's types
// are LanExclusiveAccessNotice's values.
bool ExclusiveAccessNotice(content::WebContents* contents, int type, bool force_update) {
  LanBrowser* browser = contents ? BrowserFor(contents) : nil;
  if (!browser) {
    return false;
  }
  if ([browser.delegate respondsToSelector:@selector(browser:exclusiveAccessNotice:force:)]) {
    [browser.delegate browser:browser
        exclusiveAccessNotice:static_cast<LanExclusiveAccessNotice>(type)
                        force:force_update];
  }
  return true;
}

// The link under the pointer, for Lan's status line ("" when none).
bool TargetURL(content::WebContents* contents, const GURL& url) {
  LanBrowser* browser = BrowserFor(contents);
  if (!browser) {
    return false;
  }
  [browser.delegate browser:browser didChangeStatusMessage:url.is_empty() ? @"" : NS(url.spec())];
  return true;
}

// Lan's ad and tracker blocking (patches/lan-content-blocking.patch): a request third-party to its top-level
// page, to a listed domain. The page is the asking frame's; a frame's navigation has none, and then it is the
// navigation's top frame (up to engine -10 such frames were never blocked).
bool BlockRequest(const GURL& url, const content::GlobalRenderFrameHostId& frame, const url::Origin* top_frame) {
  if (!lan_blocker::Enabled().load(std::memory_order_relaxed)) {
    return false;
  }
  std::string page;
  if (content::RenderFrameHost* host = content::RenderFrameHost::FromID(frame)) {
    page = lan_blocker::WebHost(host->GetOutermostMainFrame()->GetLastCommittedURL().spec());
  } else if (top_frame && !top_frame->opaque()) {
    page = lan_blocker::WebHost(top_frame->GetURL().spec());
  } else {
    return false;
  }
  return lan_blocker::ShouldBlock(lan_blocker::WebHost(url.spec()), page);
}

// The pop-ups Chrome's blocker holds back on a page, oldest first (patches/blocked-popups.patch), for Lan's
// toolbar button.
void BlockedPopupsChanged(content::WebContents* contents) {
  LanBrowser* browser = BrowserFor(contents);
  auto* blocker = blocked_content::PopupBlockerTabHelper::FromWebContents(contents);
  if (!browser || !blocker || ![browser.delegate respondsToSelector:@selector(browser:didChangeBlockedPopups:urls:)]) {
    return;
  }
  NSMutableArray<NSNumber*>* ids = [NSMutableArray array];
  NSMutableArray<NSString*>* urls = [NSMutableArray array];
  for (const auto& [id, url] : blocker->GetBlockedPopupRequests()) {
    [ids addObject:@(id)];
    [urls addObject:NS(url.spec())];
  }
  [browser.delegate browser:browser didChangeBlockedPopups:ids urls:urls];
}

// The camera or microphone in use, as Chrome's tab recording indicator counts it.
class CaptureWatcher : public MediaStreamCaptureIndicator::Observer {
 public:
  void OnIsCapturingVideoChanged(content::WebContents* contents, bool capturing) override { Changed(contents); }
  void OnIsCapturingAudioChanged(content::WebContents* contents, bool capturing) override { Changed(contents); }

 private:
  void Changed(content::WebContents* contents) { [BrowserFor(contents) pageCaptureChanged]; }
};

CaptureWatcher& Captures() {
  static auto* captures = new CaptureWatcher();
  return *captures;
}

// No separator first, last or twice in a row (among the visible items).
void TidySeparators(ui::SimpleMenuModel* model) {
  bool separator_after = true;  // walking back from the end, which counts as one
  for (size_t i = model->GetItemCount(); i-- > 0;) {
    if (model->GetTypeAt(i) != ui::MenuModel::TYPE_SEPARATOR) {
      if (model->IsVisibleAt(i)) {
        separator_after = false;
      }
    } else if (separator_after) {
      model->RemoveItemAt(i);
    } else {
      separator_after = true;
    }
  }
  for (size_t i = 0; i < model->GetItemCount();) {
    if (model->GetTypeAt(i) == ui::MenuModel::TYPE_SEPARATOR) {
      model->RemoveItemAt(i);
    } else if (model->IsVisibleAt(i)) {
      break;
    } else {
      i++;
    }
  }
}

// Arc's page menus are Chrome's with a few changes (Arc 1.172; the CEF bridge's MakeArcMenu says which).
void BuildArcMenu(content::WebContents* contents, const content::ContextMenuParams& params, ui::SimpleMenuModel* model) {
  LanBrowser* page = BrowserFor(contents);
  if (!page) {
    return;
  }
  if (std::optional<size_t> new_tab = model->GetIndexOfCommandId(IDC_CONTENT_CONTEXT_OPENLINKNEWTAB)) {
    model->RemoveItemAt(*new_tab);
    model->InsertItemAt(*new_tab, kMenuOpenLinkNewTab, base::SysNSStringToUTF16(g_link_menu_title));
  }
  // Under New Window: Split View, then Little Window (Arc's order, #276); no Little Window from incognito.
  if (std::optional<size_t> new_window = model->GetIndexOfCommandId(IDC_CONTENT_CONTEXT_OPENLINKNEWWINDOW)) {
    size_t at = *new_window;
    if ([page.delegate respondsToSelector:@selector(browser:requestsSplitPaneWithURL:)]) {
      model->InsertItemAt(++at, kMenuOpenLinkSplitView, u"Open Link in Split View");
    }
    if (!page.isIncognito) {
      model->InsertItemAt(at + 1, kMenuOpenLinkLittleWindow, u"Open Link in Little Window");
    }
  }
  // Arc has no reading mode rows; Chrome's open its side panel in the page's hidden Chrome window (#563).
  for (int id : {IDC_CONTENT_CONTEXT_GENERATE_QR_CODE, IDC_CONTENT_CONTEXT_OPENLINKINPROFILE,
                 IDC_CONTENT_CONTEXT_OPENLINKSPLITVIEW, IDC_CONTENT_CONTEXT_OPENLINKBOOKMARKAPP,
                 IDC_CONTENT_CONTEXT_SEARCHLENSFORVIDEOFRAME, IDC_CONTENT_CONTEXT_SEARCHWEBFORVIDEOFRAME,
                 IDC_CONTENT_CONTEXT_OPEN_IN_READING_MODE, IDC_CONTENT_CONTEXT_LISTEN_TO_THIS_PAGE}) {
    while (std::optional<size_t> at = model->GetIndexOfCommandId(id)) {
      model->RemoveItemAt(*at);
    }
  }
  TidySeparators(model);
  // Translate sits with Save As…, Print… and Cast…: no separator before it.
  if (std::optional<size_t> translate = model->GetIndexOfCommandId(IDC_CONTENT_CONTEXT_TRANSLATE); translate && *translate > 0) {
    size_t before = *translate - 1;
    while (before > 0 && model->GetTypeAt(before) != ui::MenuModel::TYPE_SEPARATOR && !model->IsVisibleAt(before)) {
      before--;
    }
    if (model->GetTypeAt(before) == ui::MenuModel::TYPE_SEPARATOR) {
      model->RemoveItemAt(before);
    }
  }
  // Selected text: Search <engine> for "…" before Copy (not with a link).
  std::optional<size_t> search = model->GetIndexOfCommandId(IDC_CONTENT_CONTEXT_SEARCHWEBFOR);
  std::optional<size_t> copy = model->GetIndexOfCommandId(IDC_CONTENT_CONTEXT_COPY);
  if (params.link_url.is_empty() && !params.is_editable && search && copy && *search > *copy) {
    std::u16string label = model->GetLabelAt(*search);
    model->RemoveItemAt(*search);
    model->InsertItemAt(*copy, IDC_CONTENT_CONTEXT_SEARCHWEBFOR, label);
  }
  // "Search Image with Google" becomes Chrome's own "Search <engine> for Image" (LanCore's PageMenuLabels).
  if (std::optional<size_t> lens = model->GetIndexOfCommandId(IDC_CONTENT_CONTEXT_SEARCHLENSFORIMAGE);
      lens && g_image_search_title) {
    if (NSString* title = g_image_search_title(base::SysUTF16ToNSString(model->GetLabelAt(*lens)))) {
      model->RemoveItemAt(*lens);
      model->InsertItemAt(*lens, IDC_CONTENT_CONTEXT_SEARCHWEBFORIMAGE, base::SysNSStringToUTF16(title));
    }
  }
  if (std::optional<size_t> save_image = model->GetIndexOfCommandId(IDC_CONTENT_CONTEXT_SAVEIMAGEAS);
      save_image && params.media_type == blink::mojom::ContextMenuDataMediaType::kImage &&
      [page.delegate respondsToSelector:@selector(browser:requestsCaptureOfImageAt:)]) {
    model->InsertItemAt(*save_image + 1, kMenuCaptureImage, u"Capture Image…");
  }
  TidySeparators(model);
}

// The page menu's commands Lan runs: its own items, and Chrome's that would open Chrome windows or tabs.
bool PageMenuCommand(content::WebContents* contents, const content::ContextMenuParams& params, int command) {
  LanBrowser* page = BrowserFor(contents);
  if (!page) {
    return false;
  }
  id<LanBrowserDelegate> delegate = page.delegate;
  NSString* link = NS(params.link_url.spec());
  switch (command) {
    case kMenuOpenLinkNewTab:
      [delegate browser:page requestsNewTabWithURL:link inBackground:g_link_menu_background];
      return true;
    case kMenuOpenLinkSplitView:
      if ([delegate respondsToSelector:@selector(browser:requestsSplitPaneWithURL:)]) {
        [delegate browser:page requestsSplitPaneWithURL:link];
      }
      return true;
    case IDC_CONTENT_CONTEXT_OPENLINKNEWWINDOW:
    case IDC_CONTENT_CONTEXT_OPENLINKOFFTHERECORD:
    case kMenuOpenLinkLittleWindow: {
      if (![delegate respondsToSelector:@selector(browser:requestsWindowWithURL:kind:)]) {
        [delegate browser:page requestsNewTabWithURL:link inBackground:NO];
        return true;
      }
      LanLinkWindow kind = command == kMenuOpenLinkLittleWindow                 ? LanLinkWindowLittle
                           : command == IDC_CONTENT_CONTEXT_OPENLINKOFFTHERECORD ? LanLinkWindowIncognito
                                                                                 : LanLinkWindowNew;
      [delegate browser:page requestsWindowWithURL:link kind:kind];
      return true;
    }
    case kMenuCaptureImage:
      if ([delegate respondsToSelector:@selector(browser:requestsCaptureOfImageAt:)]) {
        [delegate browser:page requestsCaptureOfImageAt:NSMakePoint(params.x, params.y)];
      }
      return true;
    // View Page Source and View Frame Source go where ⌥⌘U goes, a view-source: tab in front (#348).
    case IDC_VIEW_SOURCE:
    case IDC_CONTENT_CONTEXT_VIEWFRAMESOURCE:
      if (!g_view_source_handler) {
        return false;
      }
      g_view_source_handler(page, NS(command == IDC_VIEW_SOURCE ? params.page_url.spec() : params.frame_url.spec()));
      return true;
    // Inspect: Lan's DevTools, docked in the card, on that element.
    case IDC_CONTENT_CONTEXT_INSPECTELEMENT:
      [page showDevToolsInspectingPoint:NSMakePoint(params.x, params.y)];
      return true;
    default:
      // Chromium runs commands such as Reload on the active tab. A context
      // click in a Little Window can leave the main window focused.
      [page makeChromeActiveTab];
      return false;
  }
}

// A test's command runs instead of the menu; the legacy suppression flag shows none.
bool PageMenuShow(content::WebContents* contents, RenderViewContextMenuBase* menu) {
  LanBrowser* page = BrowserFor(contents);
  if (!page) {
    return true;
  }
  if (g_next_page_menu_command >= 0) {
    int command = g_next_page_menu_command;
    g_next_page_menu_command = -1;
    NSLog(@"Lan page menu runs command %d", command);
    menu->ExecuteCommand(command, 0);
    return false;
  }
  return !page.suppressesContextMenu;
}

constexpr char kCommandScheme[] = "lan";

// Preserve the original escaping when handing command-line URLs to the running app.
void Relaunch(const base::CommandLine& command_line) {
  NSMutableArray<NSString*>* urls = [NSMutableArray array];
  for (const auto& arg : command_line.GetArgs()) {
    size_t separator = arg.find("://");
    if (separator == std::string::npos) {
      continue;
    }
    std::string scheme = base::ToLowerASCII(std::string_view(arg).substr(0, separator));
    if (scheme == kCommandScheme) {
      [urls addObject:NS(kCommandScheme + arg.substr(separator))];
    } else if (scheme == "http" || scheme == "https" || scheme == "file") {
      [urls addObject:NS(arg)];
    }
  }
  if (g_relaunch_handler) {
    g_relaunch_handler(urls);
  }
}

bool IsLanPage(const content::WebContents* contents) {
  return BrowserFor(const_cast<content::WebContents*>(contents)) != nil;
}

// Lan's translate UI (patches/translate-ui.patch): false for a page that isn't Lan's.
bool TranslateState(content::WebContents* contents, const std::string& state) {
  LanBrowser* browser = BrowserFor(contents);
  if (!browser) {
    return false;
  }
  if ([browser.delegate respondsToSelector:@selector(browser:didChangeTranslateState:)]) {
    [browser.delegate browser:browser didChangeTranslateState:NS(state)];
  }
  return true;
}

// A host Browser that is closing (Chrome closing its windows, an extension's windows.remove) takes no more pages.
bool IsClosing(BrowserWindowInterface* browser) {
  return !browser || browser->IsDeleteScheduled() || UnloadController::From(browser)->is_attempting_to_close_browser();
}

// Return the profile's host, or nullptr during shutdown. Give new pages a new host if the old one is closing.
// In 0.1.44 a page added to a closing window remained in its tab strip after the window features were destroyed.
// ~Browser then called ExclusiveAccessManager::OnTabClosing on a null manager (engine-host-closes-page-added.scenario).
PageHost* HostFor(Profile* profile) {
  auto it = Hosts().find(profile);
  if (it != Hosts().end()) {
    if (!IsClosing(it->second->browser())) {
      return it->second;
    }
    Hosts().erase(it);
  }
  if (browser_shutdown::IsTryingToQuit() || browser_shutdown::HasShutdownStarted()) {
    return nullptr;
  }
  g_making_host = true;
  BrowserWindowInterface* browser = CreateBrowserWindow(BrowserWindowCreateParams(*profile, false));
  g_making_host = false;
  // Its WebViews attach no page (lan_hosted_page.h): a page Chrome puts in front here (a link opened in a new
  // tab) drew into this never-shown window from then on, and its Lan tab stayed blank (GitHub #469).
  if (views::Widget* widget = views::Widget::GetWidgetForNativeWindow(browser->GetWindow()->GetNativeWindow())) {
    widget->SetNativeWindowProperty(views::kLanPageHostWindow, widget);
  }
  auto* host = new PageHost(browser);
  Hosts()[profile] = host;
  return host;
}

// NativeWidgetMacNSWindow's switch for acting as a non-activating panel (Widget::SetActivationIndependence).
}  // namespace

@protocol LanActivationIndependentWindow
- (void)setActivationIndependence:(BOOL)independence;
@end

namespace {

// Chromium makes a Picture in Picture window (a video's, or Document PiP's) an ordinary window that
// joins every desktop Space, so it went missing over another app's full-screen Space (GitHub #206).
// Only a non-activating panel joins that Space (#186); Arc's PiP is one (an NSPanel, AXSystemDialog).
// This is Chromium's own recipe for such windows (Glic's floating panel, the screen-share picker):
// activation independence, which makes NativeWidgetMacNSWindow answer _isNonactivatingPanel, and
// SetCanAppearInExistingFullscreenSpaces' collection behaviour.
void FloatOverFullScreenSpaces(NSWindow* window) {
    if (!window) return;
    if ([window respondsToSelector:@selector(setActivationIndependence:)]) {
        [(id<LanActivationIndependentWindow>)window setActivationIndependence:YES];
        // It also turns canHide off; Chrome's PiP has always hidden with the app (⌘H), so it still does.
        window.canHide = YES;
    }
    // Chromium also makes every top-level window `.managed` (Document PiP is one), and a managed
    // window stays off another app's full-screen Space whatever else it says.
    NSWindowCollectionBehavior behavior = window.collectionBehavior;
    behavior &= ~(NSWindowCollectionBehaviorPrimary | NSWindowCollectionBehaviorFullScreenPrimary
                  | NSWindowCollectionBehaviorManaged);
    behavior |= NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorFullScreenAuxiliary;
    window.collectionBehavior = behavior;
    // Shown while a full-screen Space is in front (Document PiP, or a video's from a tab left for it),
    // the window only moves onto that Space once it is ordered again.
    if (window.isVisible) [window orderFrontRegardless];
}

bool IsHost(BrowserWindowInterface* browser) {
  for (auto& [profile, host] : Hosts()) {
    if (host->browser() == browser) {
      return true;
    }
  }
  return false;
}

// Chrome windows Lan didn't make (the CEF bridge's stray page handling): a normal one, which Chrome opens for an
// extension's windows.create or a welcome page after an extension loads, is never shown; its page becomes a
// Lan tab through the app's stray page handler and the window closes. One with only a blank page (an extension's
// windows.create({url: "about:blank"}), to fill later) has nothing to adopt and stays, unseen, so the extension's
// window id keeps working (GitHub #578). A popup one (windows.create type popup) stays Chrome's window, as in Arc.
class StrayWindows : public BrowserCollectionObserver, public TabStripModelObserver {
 public:
  void Start() { observation_.Observe(GlobalBrowserCollection::GetInstance()); }
  void Stop() { observation_.Reset(); }

  void OnBrowserCreated(BrowserWindowInterface* browser) override {
    if (g_making_host || IsHost(browser)) {
      return;
    }
    NSWindow* window = browser->GetWindow()->GetNativeWindow().GetNativeNSWindow();
    if (browser->GetType() == BrowserWindowInterface::TYPE_DEVTOOLS) {
      // A page of Lan's DevTools (patches/lan-devtools.patch): never shown; Lan takes its frontend once Chrome
      // has put it in. Never key either, as a page's host window: Chrome activates the frontend's window when the
      // frontend takes focus (a click in it), and Lan's window, where the frontend is, lost the keys. Chromium then
      // dropped mouse moves (no splitter cursor, no hover) and the next click only made Lan's window key again.
      MakeHostWindow(window);
      // Out of Mission Control and ⌘`: on screen, though never seen (Mission Control showed one empty window per page
      // that had DevTools, GitHub #778). Only DevTools': a profile's page host is the parent of extension popups,
      // which Lan finds by that chain, and keeps the collection behaviour it had.
      window.collectionBehavior |= NSWindowCollectionBehaviorTransient | NSWindowCollectionBehaviorIgnoresCycle;
      Later(base::BindOnce(&StrayWindows::TakeDevTools, base::Unretained(this), browser->GetWeakPtr()));
      return;
    }
    // Document Picture in Picture (a call's window, TYPE_FLOATING since Chrome 158): over full-screen Spaces too,
    // as Arc's (GitHub #206).
    if (browser->GetType() == BrowserWindowInterface::TYPE_FLOATING) {
      FloatOverFullScreenSpaces(window);
      return;
    }
    if (browser->GetType() != BrowserWindowInterface::TYPE_NORMAL) {
      if (window) {
        if (FullScreenWindowOnActiveSpace(window)) {
          JoinFullScreenSpace(window);
        }
        if (!g_extension_windows) {
          g_extension_windows = [NSHashTable weakObjectsHashTable];
        }
        [g_extension_windows addObject:window];
      }
      return;
    }
    // Never seen, and never a reason to leave a full-screen Space (GitHub #38).
    window.alphaValue = 0;
    window.ignoresMouseEvents = YES;
    window.collectionBehavior = (window.collectionBehavior & ~NSWindowCollectionBehaviorFullScreenPrimary) |
                                NSWindowCollectionBehaviorFullScreenAuxiliary | NSWindowCollectionBehaviorMoveToActiveSpace;
    // Nor key or main: windows.create shows it with makeKeyAndOrderFront, and one that stays (nothing to adopt)
    // would keep the keys from Lan's own window.
    NeverKeyOrMain(window);
    browser->GetTabStripModel()->AddObserver(this);
    Later(base::BindOnce(&StrayWindows::TakePages, base::Unretained(this), browser->GetWeakPtr()));
  }

  void OnTabStripModelChanged(TabStripModel* model,
                              const TabStripModelChange& change,
                              const TabStripSelectionChange& selection) override {}

  void OnBrowserClosed(BrowserWindowInterface* browser) override {
    auto it = devtools_.find(browser);
    if (it == devtools_.end()) {
      return;
    }
    LanBrowser* page = it->second;
    devtools_.erase(it);
    [page devToolsClosed:browser];
  }

 private:
  void TakeDevTools(base::WeakPtr<BrowserWindowInterface> browser) {
    if (!browser) {
      return;
    }
    DevToolsWindow* devtools = DevToolsWindow::AsDevToolsWindow(browser.get());
    LanBrowser* page = devtools ? BrowserFor(devtools->GetInspectedWebContents()) : nil;
    if (!page) {
      // Not a page of Lan's (an extension's background page, say): Chrome's own DevTools window.
      NSWindow* window = browser->GetWindow()->GetNativeWindow().GetNativeNSWindow();
      [g_host_windows removeObject:window];
      window.excludedFromWindowsMenu = NO;
      window.sharingType = NSWindowSharingReadOnly;
      window.alphaValue = 1;
      window.ignoresMouseEvents = NO;
      return;
    }
    devtools_[browser.get()] = page;
    [page devToolsOpened:browser.get()];
  }

  std::map<BrowserWindowInterface*, LanBrowser* __weak> devtools_;

  // Once Chrome has put the window's pages in (they start loading as they go in).
  void TakePages(base::WeakPtr<BrowserWindowInterface> browser) {
    if (!browser) {
      return;
    }
    TabStripModel* tabs = browser->GetTabStripModel();
    NSString* profile = ProfileFolder(browser->GetProfile());
    bool blank_only = true;
    for (int i = 0; i < tabs->count(); ++i) {
      std::string url = tabs->GetWebContentsAt(i)->GetVisibleURL().spec();
      // A blank page: what an extension's windows.create({url: "about:blank"}) starts with, to fill it later.
      if (url.empty() || url == url::kAboutBlankURL) {
        continue;
      }
      blank_only = false;
      // Chrome's own empty tab (after a Web Store install): nobody asked for it.
      if (base::StartsWith(url, "chrome://newtab") || base::StartsWith(url, "chrome://new-tab-page")) {
        continue;
      }
      if (g_stray_page_handler) {
        g_stray_page_handler(NS(url), profile);
      }
    }
    tabs->RemoveObserver(this);
    // Only blank pages: the window stays, unseen, for the extension that made it, as the CEF bridge kept it (GitHub
    // #578). Closed, the id windows.create gave back named no window: windows.get, tabs.query and tabs.create on it
    // all failed, and windows.getAll never listed it.
    if (blank_only && tabs->count() > 0) {
      return;
    }
    browser->GetWindow()->Close();
  }

  base::ScopedObservation<GlobalBrowserCollection, BrowserCollectionObserver> observation_{this};
};

StrayWindows& Strays() {
  static auto* strays = new StrayWindows();
  return *strays;
}

// Profiles asked for that haven't loaded yet.
std::set<base::FilePath>& LoadingProfiles() {
  static auto* loading = new std::set<base::FilePath>();
  return *loading;
}

base::FilePath ProfileDir(NSString* profilePath) {
  ProfileManager* profiles = g_browser_process->profile_manager();
  return profilePath.length ? base::FilePath(UTF8(profilePath)) : profiles->user_data_dir().AppendASCII("Default");
}

// LAN_AUTH_SERVER_ALLOWLIST takes precedence over the Chrome or Edge AuthServerAllowlist
// configured by a device management profile (e.g. "*.example.com").
NSString* ManagedAuthServerAllowlist() {
  NSString* env = NSProcessInfo.processInfo.environment[@"LAN_AUTH_SERVER_ALLOWLIST"];
  if (env.length) {
    return env;
  }
  for (NSString* domain in @[ @"com.google.Chrome", @"com.microsoft.Edge" ]) {
    for (NSString* key in @[ @"AuthServerAllowlist", @"AuthServerWhitelist" ]) {
      id value = CFBridgingRelease(CFPreferencesCopyAppValue((__bridge CFStringRef)key, (__bridge CFStringRef)domain));
      if ([value isKindOfClass:NSString.class] && [value length]) {
        return value;
      }
    }
  }
  return nil;
}

// MARK: Browser-level DevTools pipe
//
// With --remote-debugging-pipe Chrome reads protocol messages from fd 3 and writes replies to fd 4,
// NUL-terminated. Chrome runs in this process, so Lan holds the other ends: a trusted client with no port open
// to anyone else (the CEF bridge's, as it was).
int g_cdp_write_fd = -1;
dispatch_source_t g_cdp_read_source;
NSMutableData* g_cdp_buffer = nil;
NSMutableDictionary<NSNumber*, void (^)(NSString*, NSString*)>* g_cdp_pending = nil;
int g_cdp_next_id = 0;
void (^g_cdp_event_handler)(NSString*, NSString*, NSString*) = nil;

NSString* JSONString(id object) {
  return [[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:object ?: @{} options:0 error:nil]
                               encoding:NSUTF8StringEncoding];
}

void CDPDeliver(NSData* chunk) {
  NSDictionary* message = [NSJSONSerialization JSONObjectWithData:chunk options:0 error:nil];
  if (![message isKindOfClass:NSDictionary.class]) {
    return;
  }
  NSNumber* key = [message[@"id"] isKindOfClass:NSNumber.class] ? message[@"id"] : nil;
  if (!key) {
    if (g_cdp_event_handler && [message[@"method"] isKindOfClass:NSString.class]) {
      g_cdp_event_handler(message[@"method"], JSONString(message[@"params"]), message[@"sessionId"]);
    }
    return;
  }
  void (^done)(NSString*, NSString*) = g_cdp_pending[key];
  [g_cdp_pending removeObjectForKey:key];
  if (!done) {
    return;
  }
  NSString* json = JSONString(message[@"error"] ?: message[@"result"]);
  message[@"error"] ? done(nil, json) : done(json, nil);
}

// Makes the pipe pair on fds 3 and 4. False (and no pipe) when either is in use.
bool CDPPipeSetUp() {
  if (g_cdp_write_fd >= 0) {
    return true;
  }
  if (fcntl(3, F_GETFD) != -1 || fcntl(4, F_GETFD) != -1) {
    return false;
  }
  int to_chrome[2];
  int from_chrome[2];
  if (pipe(to_chrome) != 0) {
    return false;
  }
  if (pipe(from_chrome) != 0) {
    close(to_chrome[0]);
    close(to_chrome[1]);
    return false;
  }
  // Every end above 10 first: pipe() itself may have handed out 3 or 4.
  int our_write = fcntl(to_chrome[1], F_DUPFD_CLOEXEC, 10);
  int our_read = fcntl(from_chrome[0], F_DUPFD_CLOEXEC, 10);
  int chrome_read = fcntl(to_chrome[0], F_DUPFD, 10);
  int chrome_write = fcntl(from_chrome[1], F_DUPFD, 10);
  for (int fd : {to_chrome[0], to_chrome[1], from_chrome[0], from_chrome[1]}) {
    close(fd);
  }
  dup2(chrome_read, 3);
  dup2(chrome_write, 4);
  close(chrome_read);
  close(chrome_write);
  g_cdp_write_fd = our_write;
  g_cdp_buffer = [NSMutableData data];
  g_cdp_pending = [NSMutableDictionary dictionary];
  g_cdp_read_source = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, our_read, 0, dispatch_get_main_queue());
  dispatch_source_set_event_handler(g_cdp_read_source, ^{
    char buffer[65536];
    ssize_t n = read(our_read, buffer, sizeof buffer);
    if (n <= 0) {
      dispatch_source_cancel(g_cdp_read_source);
      return;
    }
    [g_cdp_buffer appendBytes:buffer length:static_cast<NSUInteger>(n)];
    for (;;) {
      NSRange nul = [g_cdp_buffer rangeOfData:[NSData dataWithBytes:"" length:1]
                                      options:0
                                        range:NSMakeRange(0, g_cdp_buffer.length)];
      if (nul.location == NSNotFound) {
        break;
      }
      CDPDeliver([g_cdp_buffer subdataWithRange:NSMakeRange(0, nul.location)]);
      [g_cdp_buffer replaceBytesInRange:NSMakeRange(0, nul.location + 1) withBytes:NULL length:0];
    }
  });
  dispatch_resume(g_cdp_read_source);
  return true;
}

}  // namespace

namespace lan {

// Chrome closes its windows at quit: the hidden ones leave Lan's windows first.
void DetachHostWindows() {
  for (auto& [profile, host] : Hosts()) {
    NSWindow* hidden = host->window();
    [hidden.parentWindow removeChildWindow:hidden];
  }
}

void DropSparePages() {
  for (LanBrowser* spare in SparePages().allObjects) {
    [spare dropSpareContents];
  }
  [SparePages() removeAllObjects];
}

// Called after Chromium's beforeunload checks, while the tab modal managers
// and their native views are still alive. Do not touch app-modal beforeunload
// dialogs: their responses belong to BrowserCloseManager.
void PrepareBrowserShutdown() {
  if (!g_quit.BeginBrowserShutdown()) {
    return;
  }
  NSLog(@"Lan: quit: closing browsers");
  std::vector<base::WeakPtr<content::WebContents>> pages;
  for (const auto& entry : PagesByContents()) {
    pages.push_back(entry.first->GetWeakPtr());
  }
  for (const auto& contents : pages) {
    if (!contents || contents->IsBeingDestroyed()) {
      continue;
    }
    auto* dialogs = javascript_dialogs::TabModalDialogManager::FromWebContents(
        contents.get());
    if (dialogs && dialogs->HasDialogOrPendingDialog()) {
      dialogs->CloseDialogWithReason(
          javascript_dialogs::TabModalDialogManager::DismissalCause::kCancelDialogsCalled);
    }
  }
}

void StopBrowserServices() {
  Strays().Stop();
  StopProfilePrefs();
  DropSparePages();
  DetachHostWindows();
}

// The last Browser has closed (or there were none). A cancelled quit must
// never get here, since these services cannot be recreated in this session.
void FinishBrowserShutdown() {
  if (!g_quit.Commit()) {
    return;
  }
  NSLog(@"Lan: quit: committed");
  StopBrowserServices();
  // Chrome stays alive while its browser-level DevTools pipe is connected.
  if (g_cdp_write_fd >= 0) {
    close(g_cdp_write_fd);
    g_cdp_write_fd = -1;
  }
  // Releasing this pin may synchronously begin ending Chrome's run loop.
  auto* keep_alive = g_keep_alive;
  g_keep_alive = nullptr;
  delete keep_alive;
}

void StopBridge() {
  if (g_ready) {
    // The normal terminating notification runs inside Chrome's main loop.
    // On another exit path the loop may already be gone here; releasing
    // its last keepalive then would try to quit a loop that is not running.
    if (g_quit.Commit()) {
      StopBrowserServices();
    }
    MediaCaptureDevicesDispatcher::GetInstance()->GetMediaStreamCaptureIndicator()->RemoveObserver(&Captures());
  }
}

// MARK: Links Lan opens its own way

// The last click (left mouse-up) or Return in any window, for the link Chromium opens a moment after it: where it
// landed and the keys held (the CEF bridge's LanNoteLastPress). Set in -[LanApplication sendEvent:].
NSWindow* __weak g_last_press_window = nil;
// The page that took the focus last (pageFocused).
LanBrowser* __weak g_last_focused_page = nil;
NSView* __weak g_last_press_view = nil;
NSEventModifierFlags g_last_press_modifiers = 0;
NSTimeInterval g_last_press_time = -1;
BOOL (^g_app_link_handler)(LanBrowser*, NSString*, BOOL) = nil;
// The app link the handler is asked about while it runs (GitHub #785): the origin that started it, whether Chrome may
// remember "Always allow" for that origin, and whether it already did for this scheme
// (protocol_handler.allowed_origin_protocol_pairs, as Chrome's ExternalProtocolDialog keeps it).
std::optional<url::Origin>& AppLinkOrigin() {
  static auto* origin = new std::optional<url::Origin>();
  return *origin;
}
bool g_app_link_rememberable = false;
bool g_app_link_allowed = false;

// Asks Lan's app about `url` from `page`, with what Chrome knows about the origin that started it.
bool AskAppLink(LanBrowser* page, content::WebContents* contents, const GURL& url, bool user_gesture,
                const std::optional<url::Origin>& origin) {
  if (!g_app_link_handler) {
    return false;
  }
  const url::Origin* initiator = origin && !origin->opaque() ? &*origin : nullptr;
  AppLinkOrigin() = initiator ? std::optional<url::Origin>(*initiator) : std::nullopt;
  g_app_link_rememberable = ExternalProtocolHandler::MayRememberAllowDecisionsForThisOrigin(initiator);
  Profile* profile = Profile::FromBrowserContext(contents->GetBrowserContext());
  g_app_link_allowed = g_app_link_rememberable && profile &&
                       ExternalProtocolHandler::GetBlockState(url.GetScheme(), initiator, profile) ==
                           ExternalProtocolHandler::DONT_BLOCK;
  bool handled = g_app_link_handler(page, NS(url.spec()), user_gesture);
  AppLinkOrigin().reset();
  g_app_link_rememberable = false;
  g_app_link_allowed = false;
  return handled;
}

void NoteLastPress(NSEvent* event) {
  BOOL click = event.type == NSEventTypeLeftMouseUp;
  BOOL enter = event.type == NSEventTypeKeyDown && (event.keyCode == 36 || event.keyCode == 76);  // Return, Enter
  if (!click && !enter) {
    return;
  }
  NSWindow* window = event.window;
  NSView* view = nil;
  if (click) {
    NSView* root = window.contentView.superview ?: window.contentView;
    view = [root hitTest:event.locationInWindow];
  } else if ([window.firstResponder isKindOfClass:[NSView class]]) {
    view = static_cast<NSView*>(window.firstResponder);
  }
  g_last_press_window = window;
  g_last_press_view = view;
  g_last_press_modifiers = event.modifierFlags;
  g_last_press_time = event.timestamp;
}

// The page's last click (or Return): the keys it was made with and its age in seconds, or -1 when the last one
// wasn't in this page. Split panes share a window; the first pane to ask takes the click.
NSTimeInterval LastPressInPage(LanBrowser* page, NSEventModifierFlags* modifiers) {
  NSView* view = g_last_press_view;
  BOOL in_page = view && [view isDescendantOf:page.containerView];
  *modifiers = in_page ? g_last_press_modifiers : 0;
  return in_page && g_last_press_time >= 0 ? NSProcessInfo.processInfo.systemUptime - g_last_press_time : -1;
}

// ⌥⌘-click opens the link in a Little Window (Arc's, Settings ▸ Links): Chromium reports it as its split view
// click (or a ⌘-click, a background tab), so the keys are the click's own (LittleWindowTrigger decides).
bool OpensLittleWindow(LanBrowser* page, NSString* url, WindowOpenDisposition disposition, bool user_gesture) {
  if (!user_gesture ||
      (disposition != WindowOpenDisposition::kNewSplitView &&
       disposition != WindowOpenDisposition::kNewBackgroundTab) ||
      ![page.delegate respondsToSelector:@selector(browser:opensLittleWindowForURL:clickModifiers:clickAge:)]) {
    return false;
  }
  NSEventModifierFlags modifiers = 0;
  NSTimeInterval age = LastPressInPage(page, &modifiers);
  if (![page.delegate browser:page opensLittleWindowForURL:url clickModifiers:modifiers clickAge:age]) {
    return false;
  }
  g_last_press_time = -1;  // one click, one window
  return true;
}

// Chromium's split view click: a pane beside this page, as an Option-click opens (#298).
bool OpensSplitPane(LanBrowser* page, NSString* url, WindowOpenDisposition disposition, bool user_gesture) {
  if (!user_gesture || disposition != WindowOpenDisposition::kNewSplitView ||
      ![page.delegate respondsToSelector:@selector(browser:requestsSplitPaneWithURL:)]) {
    return false;
  }
  NSString* scheme = [NSURL URLWithString:url].scheme.lowercaseString;
  if (![scheme isEqualToString:@"http"] && ![scheme isEqualToString:@"https"]) {
    return false;
  }
  __weak LanBrowser* weak = page;
  dispatch_async(dispatch_get_main_queue(), ^{
    LanBrowser* b = weak;
    if (b) {
      [b.delegate browser:b requestsSplitPaneWithURL:url];
    }
  });
  return true;
}

// patches/lan-links.patch: a link a page of Lan's opens elsewhere than its own tab, in the CEF bridge's order
// (OnBeforePopup): another app's address, a Little Window, a split pane, then a Peek for a clicked target=_blank
// link (Shift-click: Chrome's new window). window.open with features (a sign-in pop-up) stays a pop-up.
bool LinkOpen(content::WebContents* source, const GURL& gurl, WindowOpenDisposition disposition, bool user_gesture) {
  LanBrowser* page = BrowserFor(source);
  if (!page || g_quit.IsClosing()) {
    return false;
  }
  NSString* url = NS(gurl.spec());
  // A link or window.open: the page that asked is the origin that started it.
  if (AskAppLink(page, source, gurl, user_gesture, source->GetPrimaryMainFrame()->GetLastCommittedOrigin())) {
    return true;
  }
  if (OpensLittleWindow(page, url, disposition, user_gesture) || OpensSplitPane(page, url, disposition, user_gesture)) {
    return true;
  }
  bool peek_kind = disposition == WindowOpenDisposition::kNewForegroundTab ||
                   disposition == WindowOpenDisposition::kNewWindow;
  return user_gesture && peek_kind &&
         [page.delegate respondsToSelector:@selector(browser:opensPeekForURL:shiftClick:newTab:)] &&
         [page.delegate browser:page
                opensPeekForURL:url
                     shiftClick:disposition == WindowOpenDisposition::kNewWindow
                         newTab:disposition == WindowOpenDisposition::kNewForegroundTab];
}

// The host decides how to open external links. A web page cannot run Lan commands.
bool ExternalProtocol(content::WebContents* contents,
                      const GURL& url,
                      bool user_gesture,
                      const std::optional<url::Origin>& initiating_origin) {
  LanBrowser* page = BrowserFor(contents);
  if (!page) {
    return false;
  }
  if (url.SchemeIs(kCommandScheme)) {
    return true;
  }
  return AskAppLink(page, contents, url, user_gesture, initiating_origin);
}

// A page of Lan's own navigation, before its request goes out (the CEF bridge's OnBeforeBrowse): a clicked link
// that opens in a Peek, or a page Lan shows in its WebKit engine (ProtectedMediaSites: a sign-in's one-time code
// isn't spent here).
class LanNavigationThrottle : public content::NavigationThrottle {
 public:
  explicit LanNavigationThrottle(content::NavigationThrottleRegistry& registry)
      : content::NavigationThrottle(registry) {}

  ThrottleCheckResult WillStartRequest() override {
    content::NavigationHandle* handle = navigation_handle();
    if (!handle->IsInPrimaryMainFrame()) {
      return PROCEED;
    }
    LanBrowser* page = BrowserFor(handle->GetWebContents());
    if (!page) {
      return PROCEED;
    }
    NSString* url = NS(handle->GetURL().spec());
    ui::PageTransition transition = handle->GetPageTransition();
    // Not a new page's first load (a ⌘-clicked link's background tab, a pop-up): only a page's own link.
    if (handle->HasUserGesture() && handle->IsRendererInitiated() &&
        !handle->GetWebContents()->GetController().IsInitialNavigation() &&
        ui::PageTransitionCoreTypeIs(transition, ui::PAGE_TRANSITION_LINK) &&
        !(transition & ui::PAGE_TRANSITION_FORWARD_BACK) &&
        [page.delegate respondsToSelector:@selector(browser:opensPeekForURL:shiftClick:newTab:)] &&
        [page.delegate browser:page opensPeekForURL:url shiftClick:NO newTab:NO]) {
      return CANCEL_AND_IGNORE;
    }
    if ([page.delegate respondsToSelector:@selector(browser:handsOffNavigationToURL:method:)] &&
        [page.delegate browser:page handsOffNavigationToURL:url method:handle->IsPost() ? @"POST" : @"GET"]) {
      return CANCEL_AND_IGNORE;
    }
    return PROCEED;
  }

  const char* GetNameForLogging() override { return "LanNavigationThrottle"; }
};

void AddNavigationThrottles(content::NavigationThrottleRegistry& registry) {
  if (BrowserFor(registry.GetNavigationHandle().GetWebContents())) {
    registry.AddThrottle(std::make_unique<LanNavigationThrottle>(registry));
  }
}

// Chromium makes an Option-clicked link a download of it; Arc opens it in Split View (#298). The click that asked
// is the last one in this page, a moment ago.
bool DownloadIntercept(content::WebContents* contents, const GURL& url) {
  LanBrowser* page = BrowserFor(contents);
  if (!page || ![page.delegate respondsToSelector:@selector(browser:opensSplitForDownloadURL:clickModifiers:clickAge:)]) {
    return false;
  }
  NSEventModifierFlags modifiers = 0;
  NSTimeInterval age = LastPressInPage(page, &modifiers);
  if (![page.delegate browser:page opensSplitForDownloadURL:NS(url.spec()) clickModifiers:modifiers clickAge:age]) {
    return false;
  }
  g_last_press_time = -1;  // one click, one pane
  return true;
}

void RunReadyBlocks() {
  g_prepare_browser_shutdown = &PrepareBrowserShutdown;
  static base::NoDestructor<base::CallbackListSubscription> terminating_subscription(
      browser_shutdown::AddAppTerminatingCallback(
          base::BindOnce(&FinishBrowserShutdown)));
  g_page_activation = &PageActivation;
  g_translate_state = &TranslateState;
  g_key_event = &KeyEvent;
  g_download_path = &DownloadPath;
  g_permission_prompt = &MakeLanPrompt;
  g_password_prompt = &AskPasswordSave;
  g_password_prompt_close = &lan::ClosePasswordPrompt;
  g_page_fullscreen = &PageFullscreen;
  g_page_is_fullscreen = &PageIsFullscreen;
  g_target_url = &TargetURL;
  g_is_lan_page = &IsLanPage;
  g_page_window_active = &PageWindowActive;
  g_exclusive_access_notice = &ExclusiveAccessNotice;
  g_block_request = &BlockRequest;
  g_boost_tint = &BoostTint;
  g_page_menu_built = &BuildArcMenu;
  g_page_menu_command = &PageMenuCommand;
  g_page_menu_show = &PageMenuShow;
  g_relaunch = &Relaunch;
  g_link_open = &LinkOpen;
  g_external_protocol = &ExternalProtocol;
  g_navigation_throttles = &AddNavigationThrottles;
  g_download_intercept = &DownloadIntercept;
  g_closing_without_asking = &ClosingWithoutAsking;
  // Lan's app holds a request from a tab behind until its tab shows (BrowserManager, PermissionAsk), as on CEF.
  permissions::lan::g_asks_from_any_tab = [](content::WebContents* contents) { return BrowserFor(contents) != nil; };
  MediaCaptureDevicesDispatcher::GetInstance()->GetMediaStreamCaptureIndicator()->AddObserver(&Captures());
  blocked_content::PopupBlockerTabHelper::SetLanListChangedCallback(base::BindRepeating(&BlockedPopupsChanged));
  StartDownloads(&ReportDownload);
  Strays().Start();
  StartProfilePrefs();
  g_keep_alive = new ScopedKeepAlive(KeepAliveOrigin::APP_CONTROLLER, KeepAliveRestartOption::DISABLED);
  g_ready = true;
  NSArray<void (^)(void)>* blocks = g_ready_blocks;
  g_ready_blocks = nil;
  for (void (^block)(void) in blocks) {
    block();
  }
}

// Scenarios' way to what Chrome does to the bridge's hidden pieces (Tests/Scenarios/engine-*.scenario).
bool HandleDebugMethod(content::WebContents* contents,
                       const std::string& method,
                       const base::DictValue* params,
                       base::DictValue* result,
                       std::string* error) {
  Profile* profile = Profile::FromBrowserContext(contents->GetBrowserContext());
  if (method == "Lan.debugCloseHost") {
    // Chrome closes the hidden Browser that holds the profile's pages, as it does its other windows. With
    // addPage, a page goes to the profile's host the moment Chrome has closed that Browser and scheduled its
    // deletion, as the bridge's next page would.
    auto it = Hosts().find(profile);
    if (it == Hosts().end() || !it->second->browser()) {
      *error = "no host for this profile";
      return true;
    }
    BrowserWindowInterface* browser = it->second->browser();
    if (params && params->FindBool("addPage").value_or(false)) {
      static base::NoDestructor<std::vector<base::CallbackListSubscription>> subscriptions;
      subscriptions->push_back(browser->RegisterBrowserDidClose(base::BindRepeating(
          [](Profile* profile, BrowserWindowInterface* closed) {
            PageHost* host = HostFor(profile);
            if (!host) {
              LOG(WARNING) << "Lan: debug page after host closed: no host";
              return;
            }
            LOG(WARNING) << "Lan: debug page after host closed: "
                         << (host->browser() == closed ? "the closed host" : "a new host");
            g_adding_own_page = true;
            host->browser()->GetTabStripModel()->AppendWebContents(
                content::WebContents::Create(content::WebContents::CreateParams(profile)), /*foreground=*/false);
            g_adding_own_page = false;
          },
          profile)));
    }
    // On the next turn: closing takes the page this call came from with it, and its reply is still on the way.
    Later(base::BindOnce(
        [](base::WeakPtr<BrowserWindowInterface> browser) {
          if (browser) {
            chrome::CloseWindow(browser.get());
          }
        },
        browser->GetWeakPtr()));
    result->Set("closing", true);
    return true;
  }
  if (method == "Lan.debugSystemPermission") {
    // macOS's answer for camera, microphone or location, as Chrome reads it (denied: true or false; no denied:
    // macOS's own again). A page's <geolocation> or <usermedia> element then takes Chrome's System Settings step.
    const std::string* type = params ? params->FindString("type") : nullptr;
    ContentSettingsType types[2] = {ContentSettingsType::DEFAULT, ContentSettingsType::DEFAULT};
    if (type && *type == "geolocation") {
      types[0] = ContentSettingsType::GEOLOCATION;
      types[1] = ContentSettingsType::GEOLOCATION_WITH_OPTIONS;
    } else if (type && *type == "camera") {
      types[0] = ContentSettingsType::MEDIASTREAM_CAMERA;
    } else if (type && *type == "microphone") {
      types[0] = ContentSettingsType::MEDIASTREAM_MIC;
    } else {
      *error = "type is geolocation, camera or microphone";
      return true;
    }
    static base::NoDestructor<
        std::map<ContentSettingsType, std::unique_ptr<system_permission_settings::ScopedSettingsForTesting>>>
        overrides;
    std::optional<bool> denied = params->FindBool("denied");
    for (ContentSettingsType t : types) {
      if (t == ContentSettingsType::DEFAULT) {
        continue;
      }
      overrides->erase(t);
      if (denied) {
        (*overrides)[t] = std::make_unique<system_permission_settings::ScopedSettingsForTesting>(t, *denied);
      }
    }
    result->Set("denied", denied ? base::Value(*denied) : base::Value());
    return true;
  }
  if (method == "Lan.debugConnectClosedTabGroup") {
    // Session restore asks to connect a restored window's tab group (ProcessSavedGroup), and the window is
    // gone by then: Lan closes the Chrome windows it didn't make.
    tab_groups::TabGroupSyncService* service = tab_groups::TabGroupSyncServiceFactory::GetForProfile(profile);
    if (!service) {
      *error = "no tab group sync service";
      return true;
    }
    tab_groups::SavedTabGroup group(u"Lan scenario", tab_groups::TabGroupColorId::kBlue, {});
    group.AddTabLocally(tab_groups::SavedTabGroupTab(GURL("https://example.com/"), u"Example", group.saved_guid(),
                                                     /*position=*/0));
    base::Uuid sync_id = group.saved_guid();
    service->AddGroup(std::move(group));
    service->ConnectLocalTabGroup(sync_id, tab_groups::TabGroupId::GenerateNew(),
                                  tab_groups::OpeningSource::kConnectOnSessionRestore);
    result->Set("connected", true);
    return true;
  }
  return false;
}

}  // namespace lan

#pragma mark - Data classes

@implementation LanDownloadInfo
@end

@implementation LanSSLStatus
@end

#pragma mark - LanBrowser

// Check the target profile before asking Chrome to uninstall. A toolbar menu can refer to an extension in a
// different profile, and Chrome's uninstall CHECK rejects nonexistent extensions (extension-remove-other-profile.scenario).
static BOOL UninstallExtensionIn(content::BrowserContext* context, NSString* extensionID) {
  const std::string id = base::SysNSStringToUTF8(extensionID);
  if (!extensions::ExtensionRegistry::Get(context)->GetInstalledExtension(id)) {
    return NO;
  }
  std::u16string error;
  return extensions::ExtensionRegistrar::Get(context)->UninstallExtension(
      id, extensions::UNINSTALL_REASON_USER_INITIATED, &error);
}

@implementation LanBrowser {
  NSView* _container;
  // The page's empty document draws in Arc's canvas colour until it first draws something of its own (#712).
  BOOL _canvasBase;
  raw_ptr<content::WebContents> _contents;
  std::unique_ptr<PageObserver> _observer;
  std::unique_ptr<DevToolsFrontendObserver> _devToolsFrontend;
  // The page's media session is one Chrome's global media controls offer (#411).
  BOOL _mediaSessionControllable;
  // While a video of the page is in Picture in Picture: its time for the window's scrubber, twice a second.
  NSTimer* _pictureInPictureClock;
  // -loadURL: counted the navigation it starts; Chrome's start of it isn't counted again.
  BOOL _startCounted;
  // The page's DevTools protocol session, made on the first -sendDevToolsMethod:.
  std::unique_ptr<lan::PageSession> _session;
  NSString* _pendingURL;
  NSString* _filterWaitingURL;
  base::TimeTicks _filterWaitStarted;
  BOOL _waitingForPopup;
  BOOL _audioMuted;
  // A Boost's colorize, Arc's 6 comma-separated numbers; empty for none (#602).
  std::string _boostTint;
  // The app's find session (AskOnPage.FindRequest): every result Chrome reports is tagged with it. Nil
  // after -stopFinding:, so a late result of a stopped search reaches nobody.
  NSUUID* _findGeneration;
  BOOL _findQuote;
  BOOL _closeRequested;
  BOOL _pendingFocus;
  // The saved back and forward list the page opens with (GitHub #273), until it has gone in.
  NSDictionary<NSString*, id>* _pendingHistory;
  __weak LanBrowser* _duplicateSource;
  // An extension's side panel page (initWithFrame:extensionSidePanelURL:…).
  BOOL _sidePanel;
  // A spare page's contents, made ahead and kept out of the tab strip (so out of extensions' sight) until a tab
  // takes it.
  std::unique_ptr<content::WebContents> _spareContents;
  raw_ptr<Profile> _spareProfile;
  // The page's DevTools: Chrome's DevTools window (never shown) and the window Lan docks, which holds the
  // frontend's view.
  base::WeakPtr<BrowserWindowInterface> _devToolsBrowser;
  NSWindow* _devToolsHost;
  // The frontend's view, wherever the app put it (its window, or a card while docked).
  NSView* __weak _devToolsFrontendView;
  // A hidden page renders while never on screen, as the CEF bridge's windowless page did.
  base::ScopedClosureRunner _agentCapture;
  // The identifiers of the document-start scripts installed in the page, and the generation they're from (#845).
  NSMutableArray<NSString*>* _documentStartIdentifiers;
  NSUInteger _documentStartGeneration;
  // The download the agent asked for (startAgentDownload:…); anything else the site starts is cancelled.
  BOOL _agentDownloadActive;
  BOOL _agentDownloadCancelled;
  GURL _agentDownloadURL;
  base::FilePath _agentDownloadPath;
  uint32_t _agentDownloadID;
  std::set<uint32_t> _agentFinishedDownloads;
  void (^_agentDownloadUpdate)(LanDownloadInfo*);
}

- (instancetype)initWithFrame:(NSRect)frame url:(NSString*)url delegate:(id<LanBrowserDelegate>)delegate {
  return [self initWithFrame:frame url:url delegate:delegate incognito:NO profilePath:nil history:nil];
}

- (instancetype)initWithFrame:(NSRect)frame
                          url:(NSString*)url
                     delegate:(id<LanBrowserDelegate>)delegate
                    incognito:(BOOL)incognito {
  return [self initWithFrame:frame url:url delegate:delegate incognito:incognito profilePath:nil history:nil];
}

- (instancetype)initWithFrame:(NSRect)frame
                          url:(NSString*)url
                     delegate:(id<LanBrowserDelegate>)delegate
                    incognito:(BOOL)incognito
                  profilePath:(NSString*)profilePath {
  return [self initWithFrame:frame url:url delegate:delegate incognito:incognito profilePath:profilePath history:nil];
}

- (instancetype)initAgentWithURL:(NSString*)url profilePath:(NSString*)profilePath {
  self = [self initWithFrame:NSMakeRect(0, 0, 1280, 800) url:url delegate:nil incognito:NO profilePath:profilePath history:nil];
  _isAgent = YES;
  return self;
}

- (instancetype)initWithFrame:(NSRect)frame
        extensionSidePanelURL:(NSString*)url
                     delegate:(id<LanBrowserDelegate>)delegate
                  profilePath:(NSString*)profilePath {
  // Marked as a side panel before it loads, so it has no tab for extensions (GitHub #265).
  _sidePanel = YES;
  return [self initWithFrame:frame url:url delegate:delegate incognito:NO profilePath:profilePath history:nil];
}

- (instancetype)initSpareWithFrame:(NSRect)frame profilePath:(NSString*)profilePath {
  _isSpare = YES;
  return [self initWithFrame:frame url:@"" delegate:nil incognito:NO profilePath:profilePath history:nil];
}

- (instancetype)initWithFrame:(NSRect)frame
                          url:(NSString*)url
                     delegate:(id<LanBrowserDelegate>)delegate
                    incognito:(BOOL)incognito
                  profilePath:(NSString*)profilePath
                  duplicating:(LanBrowser*)source {
  // An already loaded profile creates the new contents inside the designated initializer.
  _duplicateSource = source;
  return [self initWithFrame:frame url:url delegate:delegate incognito:incognito profilePath:profilePath history:nil];
}

- (instancetype)initWithFrame:(NSRect)frame
                          url:(NSString*)url
                     delegate:(id<LanBrowserDelegate>)delegate
                    incognito:(BOOL)incognito
                  profilePath:(NSString*)profilePath
                      history:(NSDictionary<NSString*, id>*)history {
  self = [super init];
  if (!self) {
    return nil;
  }
  _delegate = delegate;
  _pendingHistory = url && !incognito && [history[@"history"] isKindOfClass:NSString.class] ? [history copy] : nil;
  _isIncognito = incognito;
  // An incognito page keeps its profile's folder: it loads in that profile's off-the-record one, as each
  // Chrome profile has its own incognito (GitHub #620). Without one it is Default's, as before.
  _profilePath = [profilePath copy];
  _container = [[LanPageContainerView alloc] initWithFrame:frame];
  _container.wantsLayer = YES;
  _container.autoresizesSubviews = YES;
  // The address it was asked for, until the page reports its own (as CEF does).
  _currentURL = url ?: @"";
  _currentTitle = @"";
  ++g_live_browsers;
  if (!url) {
    // A popup host: the next popup its opener's delegate hands it (adoptContents:).
    _waitingForPopup = YES;
    return self;
  }
  _pendingURL = [url copy];
  // Quitting: Chrome is tearing down (its profile manager may be gone); the page is never made, as with CEF.
  if (g_quit.IsClosing() || !g_browser_process || !g_browser_process->profile_manager()) {
    return self;
  }
  ProfileManager* profiles = g_browser_process->profile_manager();
  base::FilePath dir = ProfileDir(_profilePath);
  if (Profile* profile = profiles->GetProfileByPath(dir)) {
    [self createPageInProfile:profile];
  } else {
    LanBrowser* __weak weakSelf = self;
    LoadingProfiles().insert(dir);
    profiles->CreateProfileAsync(dir, base::BindOnce(^(Profile* loaded) {
                                   LoadingProfiles().erase(dir);
                                   if (loaded) {
                                     [weakSelf createPageInProfile:loaded];
                                   }
                                 }));
  }
  return self;
}

// Whether the app wants this page to start hidden: a tab opened behind the page in front (#552).
- (BOOL)startsHidden {
  return [_delegate respondsToSelector:@selector(browserStartsHidden:)] && [_delegate browserStartsHidden:self];
}

- (void)createPageInProfile:(Profile*)profile {
  // Quitting: Chrome is closing every Browser, and the app may still ask for a page as tabs lose theirs.
  if (_isClosed || g_quit.IsClosing()) {
    return;
  }
  if (_isIncognito) {
    profile = profile->GetPrimaryOTRProfile(/*create_if_needed=*/true);
  }
  // Until a page is first shown, Chromium keeps the visibility it was made with, whatever Lan's container
  // does. A tab opened behind the page in front starts hidden, so its video waits until it is shown (#552);
  // every other page starts shown. A spare is made shown: the tab that takes it asks (takeSpareWithURL:).
  content::WebContents::CreateParams params(profile);
  params.initially_hidden = !_isSpare && [self startsHidden];
  if (_isSpare) {
    // Made now, while nothing waits on it; it goes in a tab strip when a tab takes it (takeSpareWithURL:).
    _spareProfile = profile;
    _spareContents = content::WebContents::Create(params);
    [self applySpareCanvas];
    [SparePages() addObject:self];
    // Made: a tab can take it (SparePages.take), as the CEF bridge reports a spare once its browser exists.
    _isCreated = YES;
    return;
  }
  std::unique_ptr<content::WebContents> made = content::WebContents::Create(params);
  LanBrowser* source = _duplicateSource;
  _duplicateSource = nil;
  // Only copy a live page in the same profile (including its private browsing context).
  // During profile startup the original tab can close or navigate. In that case load the requested URL.
  if (source && source->_contents && source->_contents->GetBrowserContext() == profile &&
      source->_contents->GetLastCommittedURL() == GURL(UTF8(_pendingURL))) {
    // CopyStateFrom clones both navigation entries and the session storage namespaces.
    made->GetController().CopyStateFrom(&source->_contents->GetController(), /*needs_reload=*/true);
    _pendingURL = nil;
  }
  [self applyCanvasBaseTo:made.get()];
  if (_sidePanel) {
    extensions::SetViewType(made.get(), extensions::mojom::ViewType::kExtensionSidePanel);
  }
  [self insertContents:std::move(made) profile:profile];
}

// A page the bridge made itself goes in its profile's tab strip (Chrome's tab helpers attach there), then
// loads: its saved history (GitHub #273), else its address.
- (void)insertContents:(std::unique_ptr<content::WebContents>)made profile:(Profile*)profile {
  PageHost* host = HostFor(profile);
  if (!host) {
    return;  // Chrome is shutting down: the page goes with it.
  }
  content::WebContents* contents = made.get();
  g_adding_own_page = true;
  host->browser()->GetTabStripModel()->AppendWebContents(std::move(made), /*foreground=*/false);
  g_adding_own_page = false;
  [self contentsCreated:contents];
  if (!_pendingURL && contents->GetController().NeedsReload()) {
    contents->GetController().LoadIfNecessary();
    return;
  }
  if (_pendingHistory) {
    NSDictionary* history = _pendingHistory;
    _pendingHistory = nil;
    std::string error;
    int count = lan::RestorePageHistory(contents, UTF8(history[@"history"]), [history[@"index"] intValue], &error);
    // Told a moment later, as the CEF bridge does: this can run while the page is still being made, before the
    // app knows which tab it is.
    NSString* failure = count > 0 ? nil : (error.empty() ? @"nothing restored" : NS(error));
    __weak LanBrowser* weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
      LanBrowser* page = weakSelf;
      if (page && [page.delegate respondsToSelector:@selector(browser:didRestoreHistoryEntries:error:)]) {
        [page.delegate browser:page didRestoreHistoryEntries:count error:failure];
      }
    });
    if (count > 0) {
      _pendingURL = nil;
      return;
    }
  }
  NSString* url = _pendingURL;
  _pendingURL = nil;
  if (url.length) {
    [self loadURL:url];
  }
}

- (void)adoptContents:(content::WebContents*)contents {
  _waitingForPopup = NO;
  [self contentsCreated:contents];
  [self pageLoadingChanged];
  [self pageTitleChanged];
}

// Chrome's active tab follows the page Lan focuses, so extensions see the tab the user is on. A page Lan hosts
// is never attached to Chrome's window (lan_hosted_page.h), so this moves nothing.
- (void)makeChromeActiveTab {
  PageHost* host = _contents ? HostOf(_contents) : nullptr;
  if (!host) {
    return;
  }
  TabStripModel* tabs = host->browser()->GetTabStripModel();
  int index = tabs->GetIndexOfWebContents(_contents);
  if (index != TabStripModel::kNoTab && tabs->active_index() != index) {
    tabs->ActivateTabAt(index);
  }
  host->FollowWindow(_container.window);
  if (!_isAgent) {
    LastPages()[_contents->GetBrowserContext()] = self;
  }
}

// Lan's scripts in every frame before the page's own (PageScript.swift), as the CEF bridge installed them: the
// page agent runs new-document scripts only while its domain is enabled. Protocol messages run in order, so
// they are in before the page's first load.
- (void)installDocumentStartScripts {
  _documentStartGeneration = g_document_start_generation;
  if (!_documentStartIdentifiers) {
    _documentStartIdentifiers = [NSMutableArray array];
  }
  if (!g_document_start_params.count) {
    return;
  }
  [self sendDevToolsMethod:@"Page.enable" params:@"{}" completion:^(NSString*, NSString*) {}];
  NSUInteger generation = _documentStartGeneration;
  LanBrowser* __weak weakSelf = self;
  for (NSString* params in g_document_start_params) {
    [self sendDevToolsMethod:@"Page.addScriptToEvaluateOnNewDocument"
                      params:params
                  completion:^(NSString* result, NSString* error) {
                    if (error) {
                      NSLog(@"Lan: document start script not installed: %@", error);
                      return;
                    }
                    [weakSelf keepDocumentStartScript:result generation:generation];
                  }];
  }
}

// An installed script's identifier, kept to take it out again; one from an older generation goes at once.
- (void)keepDocumentStartScript:(NSString*)result generation:(NSUInteger)generation {
  NSData* data = [result dataUsingEncoding:NSUTF8StringEncoding];
  NSDictionary* json = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
  NSString* identifier = [json isKindOfClass:[NSDictionary class]] ? json[@"identifier"] : nil;
  if (![identifier isKindOfClass:[NSString class]]) {
    return;
  }
  if (generation != _documentStartGeneration) {
    [self removeDocumentStartScript:identifier];
    return;
  }
  [_documentStartIdentifiers addObject:identifier];
}

- (void)removeDocumentStartScript:(NSString*)identifier {
  NSString* params = JSONString(@{@"identifier" : identifier});
  [self sendDevToolsMethod:@"Page.removeScriptToEvaluateOnNewDocument"
                    params:params
                completion:^(NSString*, NSString*) {}];
}

// setDocumentStartScript: again (the filter lists' scriptlets changed, a site was paused; #845): the page's next
// document runs the new scripts instead of the ones it was made with.
- (void)refreshDocumentStartScripts {
  if (!_contents || _documentStartGeneration == g_document_start_generation) {
    return;
  }
  for (NSString* identifier in _documentStartIdentifiers) {
    [self removeDocumentStartScript:identifier];
  }
  [_documentStartIdentifiers removeAllObjects];
  [self installDocumentStartScripts];
}

- (void)contentsCreated:(content::WebContents*)contents {
  _contents = contents;
  contents->SetUserData(views::LanHostedPageKey(), std::make_unique<base::SupportsUserData::Data>());
  _observer = std::make_unique<PageObserver>(contents, self);
  // Before the entry: a page adopted again replaces its PageEntry, whose going erases what's there.
  contents->SetUserData(&kPageEntry, std::make_unique<PageEntry>(contents));
  PagesByContents()[contents] = self;
  _isCreated = YES;
  // Lan shows its own zoom toast, as Arc does (#856). Chrome's zoom bubble (its "110%  −  +  Reset") also came up
  // beside it on every zoom: its page host window has no location bar to hang it from (#964).
  if (auto* zoom = zoom::ZoomController::FromWebContents(contents)) {
    zoom->SetShowsNotificationBubble(false);
  }
  if (_audioMuted || _isAgent) {
    // As the user's mute (the tab's speaker): Chrome's sound setting leaves it on across navigations.
    SetTabAudioMuted(contents, true, TabMutedReason::kAudioIndicator, std::string());
  }
  if (_isAgent) {
    _agentCapture = contents->IncrementCapturerCount(gfx::Size(1280, 800), /*stay_hidden=*/false,
                                                     /*stay_awake=*/true, /*is_activity=*/false);
  }
  // What the page did before Lan watched it (its first load starts inside AddAndReturnTabAt).
  [self pageAddressChanged];
  [self pageLoadingChanged];
  NSView* page = contents->GetNativeView().GetNativeNSView();
  [page removeFromSuperview];
  page.frame = _container.bounds;
  page.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  [_container addSubview:page];
  // A page made hidden (a background tab: a ⌘-click, a restored tab) gets a hidden view from Chrome
  // (WebContentsViewMac::CreateView), and Chrome's view host unhides it when it attaches the page. Lan's
  // pages never attach there (lan_hosted_page.h), so Lan unhides it: the page is shown and hidden with
  // Lan's container. Left hidden, such a tab stayed black whenever it was shown (0.1.44).
  page.hidden = NO;
  [self applyPageCanvasTo:contents->GetRenderWidgetHostView()];
  [self installDocumentStartScripts];
  __weak LanBrowser* weakSelf = self;
  lan::WatchMediaSession(contents, ^(NSInteger state, bool controllable) {
    [weakSelf pageMediaSession:(LanMediaSessionState)state controllable:controllable];
  });
  if (_pendingFocus) {
    _pendingFocus = NO;
    [self setFocused:YES];
  }
}

- (NSView*)containerView {
  return _container;
}

- (NSWindow*)hostWindow {
  return nil;
}

#pragma mark Page events

- (void)pageStartedNavigation:(content::NavigationHandle*)handle {
  _hasCommittedLoad = NO;
  _navigatingURL = NS(handle->GetURL().spec());
  if (_startCounted) {
    _startCounted = NO;  // -loadURL: counted it before Chrome ended the load it replaces
  } else {
    ++_navigationStarts;
  }
  if ([_delegate respondsToSelector:@selector(browser:didChangeCommittedLoad:)]) {
    [_delegate browser:self didChangeCommittedLoad:NO];
  }
  [self pageAddressChanged];
  // A new page: its colour isn't known until it reports one (LanBrowser.pageCanvasColor shows meanwhile).
  if ([_delegate respondsToSelector:@selector(browser:didReportBackgroundColor:)]) {
    [_delegate browser:self didReportBackgroundColor:@""];
  }
}

// The address the page shows (Chrome's visible URL: a typed address as its load starts), as CEF's
// OnAddressChange reports it.
- (void)pageAddressChanged {
  if (!_contents) {
    return;
  }
  GURL visible = _contents->GetVisibleURL();
  if (visible.is_empty()) {
    return;
  }
  NSString* url = NS(visible.spec());
  if (![url isEqualToString:_currentURL]) {
    _currentURL = url;
    [_delegate browser:self didChangeURL:url];
  }
}

// During ~WebContentsImpl, FrameTree::Shutdown ends unfinished navigation after DetachDelegate disconnects the
// page's widget. Reporting a completed load then made the toolbar sample the page colour (#629), reaching
// VisibleTimeRequestTrigger::TakeRequest after the view was gone. Let browserDidClose be the next notification
// to the app (page-closes-while-loading.scenario).
- (void)pageFinishedNavigation:(content::NavigationHandle*)handle {
  if (_contents && _contents->IsBeingDestroyed()) {
    return;
  }
  if (handle->HasCommitted()) {
    if (!handle->IsSameDocument() && !_hasCommittedLoad) {
      _hasCommittedLoad = YES;
      if ([_delegate respondsToSelector:@selector(browser:didChangeCommittedLoad:)]) {
        [_delegate browser:self didChangeCommittedLoad:YES];
      }
    }
  }
  [self pageAddressChanged];
  int error = handle->GetNetErrorCode();
  if (error != net::OK && error != net::ERR_ABORTED) {
    [self pageProcessEvent:@"loadError" detail:[NSString stringWithFormat:@"%d", error] url:handle->GetURL()];
    if ([_delegate respondsToSelector:@selector(browser:didFailLoadingURL:errorCode:)]) {
      [_delegate browser:self didFailLoadingURL:NS(handle->GetURL().spec()) errorCode:error];
    }
  }
  [self pageLoadingChanged];
}

- (void)pageLoadingChanged {
  if (!_contents || _contents->IsBeingDestroyed()) {
    return;
  }
  content::NavigationController& history = _contents->GetController();
  // A load that starts here keeps the page committed: a new main-frame document clears it in -pageStartedNavigation:,
  // and anything else (a frame of the page, as signed-in Google pages load after theirs) is still the page that
  // committed. Clearing it here left hasCommittedLoad NO for good once that frame loaded, so Live Calendar's hidden page
  // never read Calendar and gave up after 25 s (#817).
  _isLoading = _contents->IsLoading();
  _canGoBack = history.CanGoBack();
  _canGoForward = history.CanGoForward();
  [_delegate browser:self didChangeLoading:_isLoading canGoBack:_canGoBack canGoForward:_canGoForward];
}

- (void)pageProgress:(double)progress {
  [_delegate browser:self didChangeProgress:progress];
}

- (void)pageFinishedLoad {
  content::NavigationEntry* entry = _contents->GetController().GetLastCommittedEntry();
  [_delegate browser:self
      didFinishLoadingURL:NS(_contents->GetLastCommittedURL().spec())
                    title:_currentTitle
               statusCode:entry ? entry->GetHttpStatusCode() : 0];
}

- (void)pageTitleChanged {
  if (!_contents) {
    return;
  }
  NSString* title = base::SysUTF16ToNSString(_contents->GetTitle());
  if (![title isEqualToString:_currentTitle]) {
    _currentTitle = title;
    [_delegate browser:self didChangeTitle:title];
  }
}

- (void)pageAudible:(BOOL)audible {
  _isAudible = audible;
  if ([_delegate respondsToSelector:@selector(browser:didChangeAudible:)]) {
    [_delegate browser:self didChangeAudible:audible];
  }
}

// The media session as Chrome's global media controls follow it (#411): the sidebar player's card does too.
- (void)pageMediaSession:(LanMediaSessionState)state controllable:(BOOL)controllable {
  _mediaSessionControllable = controllable;
  if ([_delegate respondsToSelector:@selector(browser:didChangeMediaSessionState:controllable:)]) {
    [_delegate browser:self didChangeMediaSessionState:state controllable:controllable];
  }
}

- (BOOL)reportsMediaSession {
  return YES;
}

// A sound with no controllable session behind it: a ding, or Web Audio, which never joins one.
- (BOOL)hasUncontrollableSound {
  return !_mediaSessionControllable;
}

- (void)pagePictureInPicture:(BOOL)active {
  if (_isInPictureInPicture == active) {
    return;
  }
  _isInPictureInPicture = active;
  if (!active) {
    _isPictureInPicturePlaying = NO;
  } else {
    _isPictureInPicturePlaying = _contents->IsCurrentlyAudible() || _isAudible;
  }
  [_pictureInPictureClock invalidate];
  _pictureInPictureClock = nil;
  if (active && [_delegate respondsToSelector:@selector(browser:didChangePictureInPictureTime:duration:)]) {
    __weak LanBrowser* weakSelf = self;
    _pictureInPictureClock = [NSTimer scheduledTimerWithTimeInterval:0.5
                                                             repeats:YES
                                                               block:^(NSTimer* timer) {
                                                                 [weakSelf pagePictureInPictureTime];
                                                               }];
    [self pagePictureInPictureTime];
  }
  if ([_delegate respondsToSelector:@selector(browser:didChangePictureInPicture:)]) {
    [_delegate browser:self didChangePictureInPicture:active];
  }
}

- (void)pageMediaPlaying:(BOOL)playing {
  if (!_isInPictureInPicture || _isPictureInPicturePlaying == playing) {
    return;
  }
  _isPictureInPicturePlaying = playing;
  if ([_delegate respondsToSelector:@selector(browser:didChangePictureInPicturePlayback:)]) {
    [_delegate browser:self didChangePictureInPicturePlayback:playing];
  }
}

// The Picture in Picture video's time, from the page's media session (the CEF bridge's script sent "time:").
- (void)pagePictureInPictureTime {
  double position = 0;
  double duration = 0;
  if (_contents && _isInPictureInPicture && lan::MediaPositionNow(_contents, &position, &duration) &&
      [_delegate respondsToSelector:@selector(browser:didChangePictureInPictureTime:duration:)]) {
    [_delegate browser:self didChangePictureInPictureTime:position duration:duration];
  }
}

// Chrome's bars changed: told once the manager is done changing (a bar's press removes it from inside the call).
// A call's tab sharing bars come and go with it, so the sharing state is told too.
- (void)pageInfoBarsChanged {
  __weak LanBrowser* weakSelf = self;
  dispatch_async(dispatch_get_main_queue(), ^{
    LanBrowser* page = weakSelf;
    if (page && [page.delegate respondsToSelector:@selector(browser:didChangeInfoBars:)]) {
      [page.delegate browser:page didChangeInfoBars:page.infoBars];
    }
  });
  [self pageTabSharingChanged];
}

// Told once Chrome is done changing: TabSharingUIViews swaps every tab's bar while it switches the shared tab.
- (void)pageTabSharingChanged {
  __weak LanBrowser* weakSelf = self;
  dispatch_async(dispatch_get_main_queue(), ^{
    LanBrowser* page = weakSelf;
    if (page && [page.delegate respondsToSelector:@selector(browserDidChangeTabSharing:)]) {
      [page.delegate browserDidChangeTabSharing:page];
    }
  });
}

- (BOOL)isBeingShared {
  auto* helper = _contents ? TabCaptureContentsBorderHelper::FromWebContents(_contents) : nullptr;
  return helper && helper->IsTabCapturing();
}

// The page's tab sharing bar, when its "Share this tab instead" button is there and enabled. TabSharingUIViews puts
// one on every tab a call could switch to (same profile, not the shared tab, not blocked by policy).
static TabSharingInfoBarDelegate* ShareInsteadBar(content::WebContents* contents) {
  auto* manager = contents ? infobars::ContentInfoBarManager::FromWebContents(contents) : nullptr;
  if (!manager) {
    return nullptr;
  }
  for (infobars::InfoBar* bar : manager->infobars()) {
    infobars::InfoBarDelegate* delegate = bar->delegate();
    if (!delegate || delegate->GetIdentifier() != infobars::InfoBarDelegate::TAB_SHARING_INFOBAR_DELEGATE) {
      continue;
    }
    auto* sharing = static_cast<TabSharingInfoBarDelegate*>(delegate);
    if ((sharing->GetButtons() & TabSharingInfoBarDelegate::kShareThisTabInstead) &&
        sharing->IsButtonEnabled(TabSharingInfoBarDelegate::kShareThisTabInstead)) {
      return sharing;
    }
  }
  return nullptr;
}

- (BOOL)canShareInstead {
  return ShareInsteadBar(_contents) != nullptr;
}

- (BOOL)shareInstead {
  TabSharingInfoBarDelegate* bar = ShareInsteadBar(_contents);
  if (!bar) {
    return NO;
  }
  bar->ShareThisTabInstead();  // Chrome's button: TabSharingUIViews::StartSharing, then new bars on every tab.
  return YES;
}

- (NSArray<NSDictionary<NSString*, id>*>*)infoBars {
  NSMutableArray<NSDictionary<NSString*, id>*>* out = [NSMutableArray array];
  auto* manager = _contents ? infobars::ContentInfoBarManager::FromWebContents(_contents) : nullptr;
  if (!manager) {
    return out;
  }
  for (infobars::InfoBar* bar : manager->infobars()) {
    infobars::InfoBarDelegate* delegate = bar->delegate();
    ConfirmInfoBarDelegate* confirm = delegate ? delegate->AsConfirmInfoBarDelegate() : nullptr;
    if (!confirm) {
      continue;  // Translate's bar and the like: Lan has its own UI for them.
    }
    NSMutableDictionary<NSString*, id>* entry = [@{
      @"id" : @(reinterpret_cast<intptr_t>(bar)),
      @"message" : base::SysUTF16ToNSString(confirm->GetMessageText()),
      @"closeable" : @(delegate->IsCloseable()),
    } mutableCopy];
    int buttons = confirm->GetButtons();
    if (buttons & ConfirmInfoBarDelegate::BUTTON_OK) {
      entry[@"ok"] = base::SysUTF16ToNSString(confirm->GetButtonLabel(ConfirmInfoBarDelegate::BUTTON_OK));
    }
    if (buttons & ConfirmInfoBarDelegate::BUTTON_CANCEL) {
      entry[@"cancel"] = base::SysUTF16ToNSString(confirm->GetButtonLabel(ConfirmInfoBarDelegate::BUTTON_CANCEL));
    }
    if (std::u16string link = delegate->GetLinkText(); !link.empty()) {
      entry[@"link"] = base::SysUTF16ToNSString(link);
    }
    [out addObject:entry];
  }
  return out;
}

- (void)infoBar:(NSInteger)identifier action:(NSString*)action {
  auto* manager = _contents ? infobars::ContentInfoBarManager::FromWebContents(_contents) : nullptr;
  if (!manager) {
    return;
  }
  for (infobars::InfoBar* bar : manager->infobars()) {
    if (reinterpret_cast<intptr_t>(bar) != identifier) {
      continue;
    }
    infobars::InfoBarDelegate* delegate = bar->delegate();
    ConfirmInfoBarDelegate* confirm = delegate ? delegate->AsConfirmInfoBarDelegate() : nullptr;
    bool remove = false;
    if ([action isEqualToString:@"ok"]) {
      remove = confirm && confirm->Accept();
    } else if ([action isEqualToString:@"cancel"]) {
      remove = confirm && confirm->Cancel();
    } else if ([action isEqualToString:@"link"]) {
      remove = delegate && delegate->LinkClicked(WindowOpenDisposition::kNewForegroundTab);
    } else if ([action isEqualToString:@"close"] && delegate) {
      delegate->InfoBarDismissed();
      remove = true;
    }
    if (remove) {
      bar->RemoveSelf();
    }
    return;
  }
}

- (void)devToolsFrontendWantsKeys {
  if (_hasDevTools && [_delegate respondsToSelector:@selector(browserDevToolsWantsKeys:)]) {
    [_delegate browserDevToolsWantsKeys:self];
  }
}

- (void)devToolsShowsPanel:(NSString*)panel {
  if ([_delegate respondsToSelector:@selector(browser:devToolsShowsPanel:)]) {
    [_delegate browser:self devToolsShowsPanel:panel];
  }
}

// Chrome quits: a spare page never taken goes before its profile does.
- (void)dropSpareContents {
  _spareContents.reset();
  _spareProfile = nullptr;
}

// Sound starting or stopping as it happens, before the 2 s Chrome's audible state holds (music notes).
- (void)pageSoundPlaying:(BOOL)playing {
  if ([_delegate respondsToSelector:@selector(browser:didChangeSoundPlaying:)]) {
    [_delegate browser:self didChangeSoundPlaying:playing];
  }
}

// Only the host, and none for incognito or Lan's own pages: the recorder's log can be shared.
- (void)pageProcessEvent:(NSString*)kind detail:(NSString*)detail url:(const GURL&)url {
  if (!g_process_event_handler) {
    return;
  }
  GURL page = url.is_empty() && _contents ? _contents->GetLastCommittedURL() : url;
  NSString* site = !_isIncognito && page.SchemeIsHTTPOrHTTPS() && !page.host().empty() ? NS(std::string(page.host()))
                                                                                       : nil;
  g_process_event_handler(kind, detail, site);
}

- (BOOL)isCapturingMedia {
  return _contents &&
         MediaCaptureDevicesDispatcher::GetInstance()->GetMediaStreamCaptureIndicator()->IsCapturingUserMedia(_contents);
}

- (void)pageCaptureChanged {
  if ([_delegate respondsToSelector:@selector(browser:didChangeMediaCapture:)]) {
    [_delegate browser:self didChangeMediaCapture:self.isCapturingMedia];
  }
}

- (void)pageBackgroundColor {
  if ([_delegate respondsToSelector:@selector(browser:didReportBackgroundColor:)]) {
    [_delegate browser:self didReportBackgroundColor:Hex(_contents->GetBackgroundColor())];
  }
}

- (void)pageFavicon:(NSImage*)image url:(NSString*)url {
  [_delegate browser:self didLoadFavicon:image forURL:url];
}

- (void)pageFindResult {
  auto* find = find_in_page::FindTabHelper::FromWebContents(_contents);
  SEL selector = @selector(browser:didFindMatches:activeMatch:generation:quote:identifier:finalUpdate:);
  // The session is read here, as the result arrives: a later search never lends it its tag. Chrome's
  // find helper drops replies to any request but its current one.
  NSUUID* generation = _findGeneration;
  if (!find || !generation || ![_delegate respondsToSelector:selector]) {
    return;
  }
  const find_in_page::FindNotificationDetails& result = find->find_result();
  [_delegate browser:self
      didFindMatches:result.number_of_matches()
         activeMatch:result.active_match_ordinal()
          generation:generation
               quote:_findQuote
          identifier:result.request_id()
         finalUpdate:result.final_update()];
}

// The page took focus: a click into it, or its window became key again. It becomes Chrome's active tab too, as
// Lan's own focusing makes it: Chrome opens a page's file picker only for its Browser's active tab
// (WebContentsImpl::RunFileChooser asks IsContentsActive) and closes one whose page stops being it. A click back
// into a page from a Little Window's, or from another window's, left Chrome's active tab on that other page, and
// every upload button (X's media button) did nothing. Only in the key window: the page the user is in.
// Once Chrome is done with what it was doing: focus also comes back in the middle of a tab strip change. An
// extension popup's Settings (#626, #631) opens the options page as a tab; Chrome closes the popup while that
// tab goes in, Lan's window becomes key again, its page takes focus, and activating it there hit TabStripModel's
// reentrancy CHECK. Only for the page focused last: an earlier one, made Chrome's active tab after another took the
// focus, takes it back, and that one's turn takes it back again (two pages traded focus hundreds of times a second).
// (Not the view's HasFocus: the window's key state reaches it later, and a page just focused read as not.)
- (void)pageFocused {
  lan::g_last_focused_page = self;
  LanBrowser* __weak weakSelf = self;
  Later(base::BindOnce(^{
    LanBrowser* page = weakSelf;
    if (!page || !page->_contents || page != lan::g_last_focused_page) {
      return;
    }
    if (page->_container.window.isKeyWindow) {
      [page makeChromeActiveTab];
    }
    [page->_delegate browserDidReceiveFocus:page];
  }));
}

- (void)pageDestroyed {
  _closedByPage = !_closeRequested && !g_quit.IsClosing();
  _session.reset();
  PagesByContents().erase(_contents.get());
  _observer.reset();
  _contents = nullptr;
  [self didClose];
}

- (void)didClose {
  if (_isClosed) {
    return;
  }
  _isClosed = YES;
  --g_live_browsers;
  [_pictureInPictureClock invalidate];
  _pictureInPictureClock = nil;
  [_delegate browserDidClose:self];
}

#pragma mark Navigation

// A new profile can create its first private page before its filter worker has
// installed any rules. Wait for Chromium’s actual matcher before sending that page.
- (BOOL)profileIsStartingFilters {
  if (!g_bundled_network_rules_expected.load() || !lan_blocker::Enabled().load()) {
    return NO;
  }
  [LanEngineRuntime synchronizeBundledNetworkFilter];
  constexpr char id[] = "nddccjlgchhhajchaphmkffkclfmcemb";
  Profile* profile = Profile::FromBrowserContext(_contents->GetBrowserContext())->GetOriginalProfile();
  auto* registry = extensions::ExtensionRegistry::Get(profile);
  auto* client = extensions::ExtensionsBrowserClient::Get();
  if (_isIncognito) {
    bool allowed = false;
    if (client->IsolatedModeReplacesIncognito(profile) ||
        (extensions::ExtensionPrefs::Get(profile)->ReadPrefAsBoolean(id, "incognito", &allowed) && !allowed)) {
      return NO;
    }
  }
  if (!registry->enabled_extensions().Contains(id)) {
    // A cold profile has no registry entry yet. Installation finishes asynchronously,
    // so releasing its first navigation here would send it before filtering starts.
    return !registry->GetInstalledExtension(id) &&
           (!extensions::ExtensionSystem::Get(profile)->is_ready() ||
            extensions::UnpackedInstaller::IsBundledLanFilterPending(profile));
  }
  namespace dnr = extensions::declarative_net_request;
  auto* service = dnr::RulesMonitorService::Get(profile);
  auto* matcher = service ? service->ruleset_manager()->GetMatcherForExtension(id) : nullptr;
  return !matcher || !matcher->GetMatcherWithID(dnr::kDynamicRulesetID);
}

- (void)resumeFilterNavigation {
  if (!_filterWaitingURL || !_contents || _isClosed || _closeRequested || g_quit.IsClosing()) {
    return;
  }
  if ([self profileIsStartingFilters]) {
    if (base::TimeTicks::Now() - _filterWaitStarted < base::Seconds(20)) {
      __weak LanBrowser* weakSelf = self;
      dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 50 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        [weakSelf resumeFilterNavigation];
      });
      return;
    }
    NSString* url = _filterWaitingURL;
    _filterWaitingURL = nil;
    if ([_delegate respondsToSelector:@selector(browser:didFailLoadingURL:errorCode:)]) {
      [_delegate browser:self didFailLoadingURL:url errorCode:net::ERR_BLOCKED_BY_CLIENT];
    }
    return;
  }
  NSString* url = _filterWaitingURL;
  _filterWaitingURL = nil;
  [self loadURL:url];
}

- (void)loadURL:(NSString*)url {
  if (!_contents) {
    _pendingURL = [url copy];
    return;
  }
  content::NavigationController::LoadURLParams params{GURL(UTF8(url))};
  if (params.url.SchemeIsHTTPOrHTTPS() && [self profileIsStartingFilters]) {
    bool already_waiting = _filterWaitingURL != nil;
    _filterWaitingURL = [url copy];
    if (!already_waiting) {
      _filterWaitStarted = base::TimeTicks::Now();
      [self resumeFilterNavigation];
    }
    return;
  }
  _filterWaitingURL = nil;
  params.transition_type = ui::PAGE_TRANSITION_TYPED;
  // A new navigation, counted before Chrome ends the load still under way (which tells the app the page stopped
  // loading) and then starts this one: the app sees the new navigation's number first, as the CEF bridge has it.
  ++_navigationStarts;
  _startCounted = YES;
  _contents->GetController().LoadURLWithParams(params);
  if (_startCounted) {
    // Chrome started nothing (or not yet): the count stays as it was.
    _startCounted = NO;
    --_navigationStarts;
  }
}

- (void)goBack {
  _filterWaitingURL = nil;
  if (_contents && _contents->GetController().CanGoBack()) {
    _contents->GetController().GoBack();
  }
}

- (void)goForward {
  _filterWaitingURL = nil;
  if (_contents && _contents->GetController().CanGoForward()) {
    _contents->GetController().GoForward();
  }
}

- (void)reload {
  _filterWaitingURL = nil;
  if (_contents) {
    _contents->GetController().Reload(content::ReloadType::NORMAL, true);
  }
}

- (void)reloadIgnoringCache {
  _filterWaitingURL = nil;
  if (_contents) {
    _contents->GetController().Reload(content::ReloadType::BYPASSING_CACHE, true);
  }
}

- (void)stopLoading {
  _filterWaitingURL = nil;
  if (_contents) {
    _contents->Stop();
  }
}

// As CEF's SetFocus: the page's window becomes key (so a command bar panel that was key closes), then the
// page takes the keys. A page not made yet takes them once it is.
- (void)setFocused:(BOOL)focused {
  if (!focused) {
    return;
  }
  if (!_contents) {
    _pendingFocus = YES;
    return;
  }
  NSWindow* window = _container.window;
  if (window && !window.isKeyWindow && window.canBecomeKeyWindow) {
    [window makeKeyWindow];
  }
  [self makeChromeActiveTab];
  _contents->Focus();
}

- (void)setBoostTint:(NSString*)tint {
  std::string value = base::SysNSStringToUTF8(tint ?: @"");
  if (value == _boostTint) {
    return;
  }
  _boostTint = value;
  // Chrome asks again (OverrideWebPreferences → g_boost_tint) and the page repaints; a page made later
  // gets it as it's made.
  if (_contents) {
    _contents->OnWebPreferencesChanged();
  }
}

- (std::string)boostTintForPrefs {
  return _boostTint;
}

- (void)setAudioMuted:(BOOL)muted {
  _audioMuted = muted;
  if (_contents) {
    // As the user's mute (the tab's speaker): Chrome's sound setting would otherwise undo it on the next
    // navigation (SoundContentSettingObserver).
    SetTabAudioMuted(_contents, muted, TabMutedReason::kAudioIndicator, std::string());
  }
}

- (BOOL)isAudioMuted {
  return _contents && _contents->IsAudioMuted();
}

- (void)executeJavaScript:(NSString*)script {
  // Not yet: Lan's own world for its scripts. ExecuteJavaScript only runs on chrome:// pages; this one has
  // no such limit (Chrome's name for it says tests).
  if (_contents) {
    _contents->GetPrimaryMainFrame()->ExecuteJavaScriptForTests(base::SysNSStringToUTF16(script), base::NullCallback(),
                                                                /*world_id=*/0);
  }
}

- (void)close {
  if (_isAgent) {
    [self cancelAgentDownload];
  }
  if (_isClosed) {
    return;
  }
  _closeRequested = YES;
  if (!_contents) {
    _spareContents.reset();
    [self didClose];
    return;
  }
  // Closed as Chrome's ⌘W closes a tab (TabStripModel::CloseWebContentsAt): the page's beforeunload, pagehide and
  // unload run first, then Chrome deletes it. Discord writes its sign-in back to localStorage on beforeunload
  // (it takes it out while it thinks DevTools are open, which Lan's sidebar makes it think), and the forced close
  // this replaced (no handlers, as CEF's CloseBrowser(true)) signed it out on every close (#705). It never asks
  // "Leave site?", as Arc's tabs never do: the page is marked, and patches/lan-close-without-asking.patch answers
  // Leave for it. Chrome's own timeouts end a page that hangs in its handlers; one still there after
  // kCloseGiveUp is deleted outright. Deleting the page closes its DevTools too. Start closing on the next turn,
  // as CEF did. A hidden page's owner can close it from a navigation callback. In 0.1.44 ~WebContentsImpl stopped
  // the process if deletion interrupted observer notification (hidden-page-closes-in-callback.scenario).
  _contents->SetUserData(&kClosingWithoutAsking, std::make_unique<base::SupportsUserData::Data>());
  // This page stays until its contents go (pageDestroyed): the observer holds it weakly, and a page nobody
  // sees (such as an Easel's live page) is let go by its owner as it
  // closes it, so the page was gone when Chrome deleted the contents and was never counted closed (#984).
  // Kept past the give-up below, by which time the contents are deleted either way.
  LanBrowser* closing = self;
  base::SingleThreadTaskRunner::GetCurrentDefault()->PostDelayedTask(
      FROM_HERE, base::BindOnce(^{
        (void)closing;
      }),
      kCloseGiveUp + base::Seconds(1));
  Later(base::BindOnce(
      [](base::WeakPtr<content::WebContents> contents) {
        if (!contents) {
          return;
        }
        if (PageHost* host = HostOf(contents.get())) {
          TabStripModel* tabs = host->browser()->GetTabStripModel();
          const int index = tabs->GetIndexOfWebContents(contents.get());
          if (index != TabStripModel::kNoTab) {
            tabs->CloseWebContentsAt(index, TabCloseTypes::CLOSE_USER_GESTURE);
          }
        }
        if (!contents) {
          return;
        }
        base::SingleThreadTaskRunner::GetCurrentDefault()->PostDelayedTask(
            FROM_HERE,
            base::BindOnce(
                [](base::WeakPtr<content::WebContents> contents) {
                  PageHost* host = contents ? HostOf(contents.get()) : nullptr;
                  if (!host) {
                    return;
                  }
                  TabStripModel* tabs = host->browser()->GetTabStripModel();
                  const int index = tabs->GetIndexOfWebContents(contents.get());
                  if (index != TabStripModel::kNoTab) {
                    tabs->DetachAndDeleteWebContentsAt(index);
                  }
                },
                contents),
            kCloseGiveUp);
      },
      _contents->GetWeakPtr()));
}

#pragma mark Not yet

- (void)takeSpareWithURL:(NSString*)url history:(NSDictionary<NSString*, id>*)history {
  if (!_isSpare) {
    return;
  }
  _isSpare = NO;
  _currentURL = [url copy];
  _pendingURL = [url copy];
  _pendingHistory = [history[@"history"] isKindOfClass:NSString.class] ? [history copy] : nil;
  if (_spareContents && _spareProfile && !g_quit.IsClosing()) {
    Profile* profile = _spareProfile;
    _spareProfile = nullptr;
    // A background tab's spare is hidden before it loads, as a page made hidden is (#552). Chromium ignores a
    // hidden container until a page is first shown, so it is told directly; showing the tab shows it.
    if ([self startsHidden]) {
      _spareContents->WasHidden();
    }
    [self insertContents:std::move(_spareContents) profile:profile];
  }
  // Taken before its profile loaded: createPageInProfile: makes it as a tab's page.
}
#pragma mark Agent downloads

- (BOOL)startAgentDownload:(NSString*)url path:(NSString*)path update:(void (^)(LanDownloadInfo*))update {
  GURL target(UTF8(url));
  if (!_isAgent || !_contents || _isClosed || _agentDownloadActive || !target.is_valid()) {
    return NO;
  }
  _agentDownloadActive = YES;
  _agentDownloadCancelled = NO;
  _agentDownloadURL = target;
  _agentDownloadPath = base::FilePath(UTF8(path));
  if (_agentDownloadID) {
    _agentFinishedDownloads.insert(_agentDownloadID);
  }
  _agentDownloadID = 0;
  _agentDownloadUpdate = [update copy];
  std::unique_ptr<download::DownloadUrlParameters> params = content::DownloadRequestUtils::CreateDownloadForWebContentsMainFrame(
      _contents, target, MISSING_TRAFFIC_ANNOTATION);
  params->set_file_path(_agentDownloadPath);
  params->set_prompt(false);
  _contents->GetBrowserContext()->GetDownloadManager()->DownloadUrl(std::move(params));
  return YES;
}

- (BOOL)agentDownloadReady {
  return !_agentDownloadActive;
}

- (void)cancelAgentDownload {
  if (_isClosed) {
    return;
  }
  _agentDownloadCancelled = YES;
  if (_agentDownloadID) {
    lan::ControlDownload(_agentDownloadID, lan::DownloadControl::kCancel);
  }
}

// Whether a download in a hidden page was explicitly requested (the rest are cancelled).
- (bool)agentDownloadTakes:(download::DownloadItem*)item {
  return !_agentFinishedDownloads.count(item->GetId()) && !_agentDownloadCancelled && _agentDownloadActive &&
         item->GetOriginalUrl() == _agentDownloadURL && (!_agentDownloadID || _agentDownloadID == item->GetId());
}

// Whether a download was explicitly requested for this hidden page, cancelled or not: a cancel that came before Chromium made
// the item (the server hadn't answered yet) leaves it this page's to cancel and report, or the page never became free
// to start the next one (#985).
- (bool)agentDownloadIsOurs:(download::DownloadItem*)item {
  return _agentDownloadActive && !_agentFinishedDownloads.count(item->GetId()) &&
         (_agentDownloadID ? _agentDownloadID == item->GetId() : item->GetOriginalUrl() == _agentDownloadURL);
}

- (void)agentDownloadItem:(download::DownloadItem*)item {
  if (_agentFinishedDownloads.count(item->GetId())) {
    return;
  }
  if (![self agentDownloadTakes:item] && ![self agentDownloadIsOurs:item]) {
    if (item->GetState() == download::DownloadItem::IN_PROGRESS) {
      item->Cancel(/*user_cancel=*/false);
    }
    return;
  }
  _agentDownloadID = item->GetId();
  constexpr int64_t kMax = 64 * 1024 * 1024;
  if (item->GetState() == download::DownloadItem::IN_PROGRESS &&
      (_agentDownloadCancelled || item->GetReceivedBytes() > kMax || item->GetTotalBytes() > kMax)) {
    _agentDownloadCancelled = YES;
    item->Cancel(/*user_cancel=*/false);
  }
  LanDownloadInfo* info = [[LanDownloadInfo alloc] init];
  info.identifier = item->GetId();
  info.url = NS(item->GetURL().spec());
  info.fullPath = NS(item->GetFullPath().value());
  info.suggestedName = NS(item->GetSuggestedFilename());
  info.receivedBytes = item->GetReceivedBytes();
  info.totalBytes = item->GetTotalBytes();
  info.percent = item->PercentComplete();
  if (item->GetState() == download::DownloadItem::COMPLETE && !_agentDownloadCancelled) {
    info.state = LanDownloadStateComplete;
  } else if (item->GetState() == download::DownloadItem::CANCELLED || _agentDownloadCancelled) {
    info.state = LanDownloadStateCancelled;
  } else if (item->GetState() == download::DownloadItem::INTERRUPTED) {
    info.state = LanDownloadStateInterrupted;
  } else {
    info.state = LanDownloadStateInProgress;
  }
  if (_agentDownloadUpdate) {
    _agentDownloadUpdate(info);
  }
  if (info.state != LanDownloadStateInProgress) {
    _agentDownloadActive = NO;
    _agentDownloadUpdate = nil;
  }
}
// Chrome keys the setting by the page that opens the pop-up.
- (BOOL)popupsAllowed {
  if (!_contents) {
    return NO;
  }
  GURL url = _contents->GetLastCommittedURL();
  auto* settings = HostContentSettingsMapFactory::GetForProfile(_contents->GetBrowserContext());
  return settings && settings->GetContentSetting(url, url, ContentSettingsType::POPUPS) == CONTENT_SETTING_ALLOW;
}

- (void)setPopupsAllowed:(BOOL)allowed {
  if (!_contents) {
    return;
  }
  GURL url = _contents->GetLastCommittedURL();
  auto* settings = HostContentSettingsMapFactory::GetForProfile(_contents->GetBrowserContext());
  if (settings && url.is_valid()) {
    settings->SetContentSettingDefaultScope(url, url, ContentSettingsType::POPUPS,
                                            allowed ? CONTENT_SETTING_ALLOW : CONTENT_SETTING_DEFAULT);
  }
}
- (void)exitFullscreen {
  if (_contents) {
    _contents->ExitFullscreen(/*will_cause_resize=*/true);
  }
}
// The page holds the keyboard with Esc in it: Chrome's KeyboardLockController of the Browser that holds the page.
- (BOOL)holdsEscapeKey {
  if (!_contents) {
    return NO;
  }
  auto it = Hosts().find(Profile::FromBrowserContext(_contents->GetBrowserContext()));
  if (it == Hosts().end() || IsClosing(it->second->browser())) {
    return NO;
  }
  ExclusiveAccessManager* manager = ExclusiveAccessManager::From(it->second->browser());
  KeyboardLockController* lock = manager ? manager->keyboard_lock_controller() : nullptr;
  return lock && lock->exclusive_access_tab() == _contents && lock->RequiresPressAndHoldEscToExit();
}
#pragma mark DevTools

// What Chrome's DevTools open on: the action the app set (DevToolsToggle), as Chrome's DevToolsToggleAction.
- (DevToolsToggleAction)toggleAction {
  NSString* action = self.devToolsAction;
  self.devToolsAction = nil;
  if ([action isEqualToString:@"console"]) {
    return DevToolsToggleAction::ShowConsolePanel();
  }
  if ([action isEqualToString:@"elements"]) {
    return DevToolsToggleAction::ShowElementsPanel();
  }
  if ([action isEqualToString:@"inspect"]) {
    return DevToolsToggleAction::Inspect();
  }
  return DevToolsToggleAction::Show();
}

- (void)showDevTools {
  if (!_contents) {
    return;
  }
  // The app gives the area DevTools dock in; Lan's window for them goes there once Chrome has made them.
  [_delegate devToolsHostViewForBrowser:self];
  DevToolsWindow::OpenDevToolsWindow(_contents, [self toggleAction], DevToolsOpenedByAction::kUnknown);
}

- (void)showDevToolsInspectingPoint:(NSPoint)point {
  if (!_contents) {
    return;
  }
  if (!DevToolsWindow::GetInstanceForInspectedWebContents(_contents)) {
    [_delegate devToolsHostViewForBrowser:self];
  }
  DevToolsWindow::InspectElement(_contents->GetPrimaryMainFrame(), static_cast<int>(point.x),
                                 static_cast<int>(point.y));
}

- (void)applyDevToolsAction {
  if (_contents && DevToolsWindow::GetInstanceForInspectedWebContents(_contents)) {
    DevToolsWindow::OpenDevToolsWindow(_contents, [self toggleAction], DevToolsOpenedByAction::kUnknown);
  }
}

- (void)closeDevTools {
  if (_devToolsBrowser) {
    _devToolsBrowser->GetWindow()->Close();
  }
}

// Chrome made the page's DevTools window: its frontend moves into a borderless window of Lan's, which the app
// docks in the page's card (as the CEF bridge's hidden window was).
- (void)devToolsOpened:(BrowserWindowInterface*)devtools {
  DevToolsWindow* window = DevToolsWindow::AsDevToolsWindow(devtools);
  content::WebContents* frontend = window ? window->GetDevToolsWebContents().get() : nullptr;
  if (!frontend) {
    return;
  }
  _devToolsBrowser = devtools->GetWeakPtr();
  _devToolsFrontend = std::make_unique<DevToolsFrontendObserver>(frontend, self);
  frontend->SetUserData(views::LanHostedPageKey(), std::make_unique<base::SupportsUserData::Data>());
  if (!_devToolsHost) {
    _devToolsHost = [[LanDevToolsHostWindow alloc] initWithContentRect:NSMakeRect(0, 0, 600, 400)
                                                             styleMask:NSWindowStyleMaskBorderless
                                                               backing:NSBackingStoreBuffered
                                                                 defer:NO];
    _devToolsHost.releasedWhenClosed = NO;
    static_cast<LanDevToolsHostWindow*>(_devToolsHost).page = self;
    _devToolsHost.contentView.autoresizesSubviews = YES;
  }
  NSView* view = frontend->GetNativeView().GetNativeNSView();
  [view removeFromSuperview];
  _devToolsFrontendView = view;
  view.frame = _devToolsHost.contentView.bounds;
  view.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  [_devToolsHost.contentView addSubview:view];
  _hasDevTools = YES;
  [_delegate browser:self didCreateDevToolsView:_devToolsHost.contentView];
  if ([_delegate respondsToSelector:@selector(browser:devToolsDocked:)]) {
    [_delegate browser:self devToolsDocked:YES];
  }
}

- (void)devToolsClosed:(BrowserWindowInterface*)devtools {
  _devToolsBrowser = nullptr;
  _devToolsFrontend.reset();
  _hasDevTools = NO;
  // Out of the card it was docked in, if the app had it there.
  [_devToolsFrontendView removeFromSuperview];
  _devToolsFrontendView = nil;
  [_devToolsHost.parentWindow removeChildWindow:_devToolsHost];
  [_devToolsHost orderOut:nil];
  [_delegate browserDidCloseDevTools:self];
}

- (NSWindow*)devToolsWindow {
  return _hasDevTools ? _devToolsHost : nil;
}

// The frontend's dock calls (kDevToolsDockScript): docked on a side, or undocked into a window of its own.
- (void)devToolsFrontendDocked:(BOOL)docked {
  if (_hasDevTools && [_delegate respondsToSelector:@selector(browser:devToolsDocked:)]) {
    [_delegate browser:self devToolsDocked:docked];
  }
}

// Where the docked frontend left room for the page, in points from its top left.
- (void)devToolsFrontendPageBounds:(NSRect)bounds {
  if (_hasDevTools && [_delegate respondsToSelector:@selector(browser:devToolsPageBounds:)]) {
    [_delegate browser:self devToolsPageBounds:bounds];
  }
}
- (double)zoomLevel {
  auto* zoom = _contents ? zoom::ZoomController::FromWebContents(_contents) : nullptr;
  return zoom ? zoom->GetZoomLevel() : 0;
}
- (void)setZoomLevel:(double)level {
  if (auto* zoom = _contents ? zoom::ZoomController::FromWebContents(_contents) : nullptr) {
    // Also here, for a page whose zoom controller came after contentsCreated: (#964).
    zoom->SetShowsNotificationBubble(false);
    zoom->SetZoomLevel(level);
  }
}
// Whether Chrome's own zoom bubble is up over this page's host window (#964), for lan://debug?zoomBubble=.
- (BOOL)chromeZoomBubbleShowing {
  PageHost* host = _contents ? HostOf(_contents) : nullptr;
  auto* coordinator = host ? ZoomBubbleCoordinator::From(host->browser()) : nullptr;
  return coordinator && coordinator->IsShowing();
}
- (void)findText:(NSString*)text
         forward:(BOOL)forward
       matchCase:(BOOL)matchCase
        findNext:(BOOL)findNext
      generation:(NSUUID*)generation
           quote:(BOOL)quote {
  auto* find = _contents ? find_in_page::FindTabHelper::FromWebContents(_contents) : nullptr;
  if (!find) {
    return;
  }
  // Within one session Chrome's find helper tells a new search from the next match itself. A new
  // session stops the old one first, so the same text again (A, B, A) is a fresh search with its own
  // request, and the old one's replies are dropped.
  if (![_findGeneration isEqual:generation] || _findQuote != quote) {
    _findGeneration = nil;
    find->StopFinding(find_in_page::SelectionAction::kKeep);
    _findGeneration = generation;
    _findQuote = quote;
  }
  find->StartFinding(base::SysNSStringToUTF16(text), forward, matchCase, /*find_match=*/true);
}
- (void)stopFinding:(BOOL)clearSelection {
  _findGeneration = nil;
  if (auto* find = _contents ? find_in_page::FindTabHelper::FromWebContents(_contents) : nullptr) {
    find->StopFinding(clearSelection ? find_in_page::SelectionAction::kClear : find_in_page::SelectionAction::kKeep);
  }
}
#pragma mark Picture in Picture

- (void)requestPictureInPictureAutomatic:(BOOL)automatic {
  if (!_contents) {
    return;
  }
  if (_isInPictureInPicture) {
    if (!automatic) {
      [self exitPictureInPicture];
    }
    return;
  }
  // Leaving a tab takes only a video that plays aloud: a quiet page gets nothing, not even the gesture, which
  // would let it open pop-ups for a few seconds (GitHub #357).
  if (automatic && !_isAudible) {
    return;
  }
  NSString* script = [NSString stringWithFormat:@"%@(function(){})", PictureInPictureScript(automatic, -1, -1)];
  RunInFrames(_contents, script, /*gesture=*/true);
}

- (void)exitPictureInPicture {
  if (_contents) {
    RunInFrames(_contents, @"if(document.pictureInPictureElement){document.exitPictureInPicture().catch(function(){});}",
                false);
  }
}

// The window's close button: the video pauses and goes back to the page, as in Arc and Chrome.
- (void)closePictureInPicture {
  if (_contents) {
    RunInFrames(_contents,
                @"(function(){var v=document.pictureInPictureElement;if(!v)return;v.pause();"
                @"document.exitPictureInPicture().catch(function(){});})();",
                false);
  }
}

- (void)togglePictureInPicturePlayback {
  if (_contents) {
    RunInFrames(_contents,
                @"(function(){var v=document.pictureInPictureElement;if(!v)return;"
                @"if(v.paused||v.ended){v.play().catch(function(){});}else{v.pause();}})();",
                true);
  }
}

- (void)skipPictureInPictureBy:(double)seconds {
  if (_contents) {
    RunInFrames(_contents,
                [NSString stringWithFormat:@"(function(){var v=document.pictureInPictureElement;if(!v)return;"
                                           @"var t=v.currentTime+(%f);if(isFinite(v.duration))t=Math.min(t,v.duration);"
                                           @"v.currentTime=Math.max(0,t);})();",
                                           seconds],
                false);
  }
}

- (void)seekPictureInPictureTo:(double)seconds {
  if (_contents) {
    RunInFrames(_contents,
                [NSString stringWithFormat:@"(function(){var v=document.pictureInPictureElement;"
                                           @"if(!v||!isFinite(v.duration))return;"
                                           @"v.currentTime=Math.max(0,Math.min(%f,v.duration));})();",
                                           seconds],
                false);
  }
}

// The system print dialog, as CEF's Print: Chrome's print preview would hang off its never-shown window.
- (void)print {
  if (_contents) {
    printing::StartPrint(_contents, /*print_preview_disabled=*/true, /*has_selection=*/false);
  }
}
// One of Chrome's commands by its IDC name, run for this page by its Browser (Chrome's active tab follows it).
- (BOOL)runChromeCommand:(NSString*)name {
  static NSDictionary<NSString*, NSNumber*>* const commands = @{
    @"IDC_TASK_MANAGER" : @(IDC_TASK_MANAGER),
    @"IDC_ROUTE_MEDIA" : @(IDC_ROUTE_MEDIA),
  };
  NSNumber* command = commands[name];
  PageHost* host = _contents ? HostOf(_contents) : nullptr;
  if (!command || !host || !chrome::IsCommandEnabled(host->browser(), command.intValue)) {
    return NO;
  }
  [self makeChromeActiveTab];
  return chrome::ExecuteCommand(host->browser(), command.intValue);
}
// An extension's command from its shortcut (#701): what Chrome's ExtensionKeybindingRegistry::CommandExecuted does
// for a named command (DispatchCommandEvent there), with this page as the active tab.
- (BOOL)runExtensionCommand:(NSString*)command extension:(NSString*)extensionID {
  if (!_contents) {
    return NO;
  }
  content::BrowserContext* context = _contents->GetBrowserContext();
  std::string extension_id = base::SysNSStringToUTF8(extensionID), name = base::SysNSStringToUTF8(command);
  const extensions::Extension* extension =
      extensions::ExtensionRegistry::Get(context)->enabled_extensions().GetByID(extension_id);
  if (!extension) {
    return NO;
  }
  auto dispatch = [](base::WeakPtr<content::WebContents> contents, std::string extension_id, std::string name) {
    if (!contents) {
      return;
    }
    content::BrowserContext* context = contents->GetBrowserContext();
    const extensions::Extension* extension =
        extensions::ExtensionRegistry::Get(context)->enabled_extensions().GetByID(extension_id);
    if (!extension) {
      return;
    }
    auto args = base::MakeRefCounted<extensions::EventArgs>();
    args->data.Append(name);
    extensions::ExtensionTabUtil::ScrubTabBehavior scrub = extensions::ExtensionTabUtil::GetScrubTabBehavior(
        extension, extensions::mojom::ContextType::kPrivilegedExtension, contents.get());
    args->data.Append(base::Value(extensions::ExtensionTabUtil::CreateTabObject(contents.get(), scrub, extension).ToValue()));
    auto event = std::make_unique<extensions::Event>(extensions::events::COMMANDS_ON_COMMAND, "commands.onCommand",
                                                     std::move(args), context);
    event->user_gesture = extensions::EventRouter::UserGestureState::kEnabled;
    extensions::EventRouter::Get(context)->DispatchEventToExtension(extension_id, std::move(event));
  };
  if (auto* granter = extensions::ActiveTabPermissionGranter::FromWebContents(_contents)) {
    granter->GrantIfRequested(extension, base::BindOnce(dispatch, _contents->GetWeakPtr(), extension_id, name));
  } else {
    dispatch(_contents->GetWeakPtr(), extension_id, name);
  }
  return YES;
}
// The extension's items for its action's menu (#695), as ExtensionContextMenuModel's MenuItemMatchesAction picks them.
static bool LanItemFitsAction(const extensions::Extension* extension, const extensions::MenuItem* item) {
  const extensions::ActionInfo* info = extensions::ActionInfo::GetExtensionActionInfo(extension);
  if (!info) {
    return false;
  }
  const extensions::MenuItem::ContextList& contexts = item->contexts();
  return contexts.Contains(extensions::MenuItem::ALL) ||
         (contexts.Contains(extensions::MenuItem::PAGE_ACTION) && info->type == extensions::ActionInfo::Type::kPage) ||
         (contexts.Contains(extensions::MenuItem::BROWSER_ACTION) && info->type == extensions::ActionInfo::Type::kBrowser) ||
         (contexts.Contains(extensions::MenuItem::ACTION) && info->type == extensions::ActionInfo::Type::kAction);
}
static NSString* LanMenuItemID(const extensions::MenuItem* item) {
  return item->id().string_uid.empty() ? [NSString stringWithFormat:@"#%d", item->id().uid] : NS(item->id().string_uid);
}
static NSDictionary* LanMenuRow(extensions::MenuItem* item);
static NSArray<NSDictionary*>* LanMenuRows(const extensions::MenuItem::OwnedList& items) {
  NSMutableArray* out = [NSMutableArray array];
  for (const auto& item : items) {
    if (item->visible()) {
      [out addObject:LanMenuRow(item.get())];
    }
  }
  return out;
}
static NSDictionary* LanMenuRow(extensions::MenuItem* item) {
  NSString* kind = item->type() == extensions::MenuItem::CHECKBOX    ? @"checkbox"
                   : item->type() == extensions::MenuItem::RADIO     ? @"radio"
                   : item->type() == extensions::MenuItem::SEPARATOR ? @"separator"
                                                                     : @"normal";
  return @{
    @"id" : LanMenuItemID(item),
    @"title" : base::SysUTF8ToNSString(item->title()),
    @"enabled" : @(item->enabled()),
    @"checked" : @(item->checked()),
    @"kind" : kind,
    @"children" : LanMenuRows(item->children()),
  };
}
static extensions::MenuItem* LanFindMenuItem(const extensions::MenuItem::OwnedList& items, NSString* itemID) {
  for (const auto& item : items) {
    if ([LanMenuItemID(item.get()) isEqualToString:itemID]) {
      return item.get();
    }
    if (extensions::MenuItem* child = LanFindMenuItem(item->children(), itemID)) {
      return child;
    }
  }
  return nullptr;
}
- (NSArray<NSDictionary<NSString*, id>*>*)extensionActionMenuItems:(NSString*)extensionID {
  if (!_contents) {
    return @[];
  }
  content::BrowserContext* context = _contents->GetBrowserContext();
  std::string extension_id = base::SysNSStringToUTF8(extensionID);
  const extensions::Extension* extension =
      extensions::ExtensionRegistry::Get(context)->enabled_extensions().GetByID(extension_id);
  const extensions::MenuItem::OwnedList* all =
      extension ? extensions::MenuManager::Get(context)->MenuItems(extensions::MenuItem::ExtensionKey(extension_id)) : nullptr;
  if (!all) {
    return @[];
  }
  // Only the top-level rows meant for the action's menu, as Chrome's ContextMenuMatcher keeps them.
  NSMutableArray* rows = [NSMutableArray array];
  for (const auto& item : *all) {
    if (item->visible() && LanItemFitsAction(extension, item.get())) {
      [rows addObject:LanMenuRow(item.get())];
    }
  }
  return rows;
}
- (BOOL)runExtensionMenuItem:(NSString*)itemID extension:(NSString*)extensionID {
  if (!_contents) {
    return NO;
  }
  content::BrowserContext* context = _contents->GetBrowserContext();
  std::string extension_id = base::SysNSStringToUTF8(extensionID);
  extensions::MenuManager* manager = extensions::MenuManager::Get(context);
  const extensions::MenuItem::OwnedList* all = manager->MenuItems(extensions::MenuItem::ExtensionKey(extension_id));
  extensions::MenuItem* item = all ? LanFindMenuItem(*all, itemID) : nullptr;
  if (!item || !item->enabled()) {
    return NO;
  }
  manager->ExecuteCommand(context, _contents, nullptr, content::ContextMenuParams(), item->id());
  return YES;
}
// "Always allow <origin> to open links of this type": kept in the page's profile as Chrome's external protocol dialog
// keeps it (protocol_handler.allowed_origin_protocol_pairs), so that origin opens the app without asking (#785).
- (void)allowAppLinkScheme:(NSString*)scheme fromOrigin:(NSString*)origin {
  url::Origin allowed = url::Origin::Create(GURL(base::SysNSStringToUTF8(origin)));
  if (!_contents || allowed.opaque() || !ExternalProtocolHandler::MayRememberAllowDecisionsForThisOrigin(&allowed)) {
    return;
  }
  ExternalProtocolHandler::SetBlockState(base::SysNSStringToUTF8(scheme), allowed, ExternalProtocolHandler::DONT_BLOCK,
                                         Profile::FromBrowserContext(_contents->GetBrowserContext()));
}
// Chrome's extension menu (ExtensionContextMenuModel::InitMenu and CreatePageAccessItems, which Arc's is): the line shows
// when the extension can be affected by runtime host permissions or has activeTab here; "Can't read or change site's
// data" when "on click" can't be picked; otherwise the three choices, each enabled as IsCommandIdEnabled has it (#695).
static NSString* LanSiteAccessName(extensions::PermissionsManager::UserSiteAccess access) {
  switch (access) {
    case extensions::PermissionsManager::UserSiteAccess::kOnClick:
      return @"onClick";
    case extensions::PermissionsManager::UserSiteAccess::kOnSite:
      return @"onSite";
    case extensions::PermissionsManager::UserSiteAccess::kOnAllSites:
      return @"onAllSites";
  }
  return @"";
}
- (NSDictionary<NSString*, id>*)extensionSiteAccess:(NSString*)extensionID {
  if (!_contents) {
    return nil;
  }
  content::BrowserContext* context = _contents->GetBrowserContext();
  const extensions::Extension* extension =
      extensions::ExtensionRegistry::Get(context)->enabled_extensions().GetByID(base::SysNSStringToUTF8(extensionID));
  if (!extension) {
    return nil;
  }
  using Access = extensions::PermissionsManager::UserSiteAccess;
  auto* permissions = extensions::PermissionsManager::Get(context);
  const GURL& url = _contents->GetLastCommittedURL();
  if (!permissions->CanAffectExtension(*extension) && !permissions->HasActiveTabAndCanAccess(*extension, url)) {
    return nil;
  }
  if (!permissions->CanUserSelectSiteAccess(*extension, url, Access::kOnClick)) {
    return @{@"cantAccess" : @YES};
  }
  NSMutableArray<NSString*>* enabled = [NSMutableArray array];
  for (Access access : {Access::kOnClick, Access::kOnSite, Access::kOnAllSites}) {
    if (permissions->CanUserSelectSiteAccess(*extension, url, access)) {
      [enabled addObject:LanSiteAccessName(access)];
    }
  }
  // "On click" can be picked, so the page isn't restricted and GetUserSiteAccess may be asked.
  std::u16string site = url_formatter::IDNToUnicode(url_formatter::StripWWW(url.GetHost()));
  return @{
    @"site" : base::SysUTF16ToNSString(site),
    @"current" : LanSiteAccessName(permissions->GetUserSiteAccess(*extension, url)),
    @"enabled" : enabled,
  };
}
- (BOOL)setExtensionSiteAccess:(NSString*)access extension:(NSString*)extensionID {
  if (!_contents) {
    return NO;
  }
  content::BrowserContext* context = _contents->GetBrowserContext();
  const extensions::Extension* extension =
      extensions::ExtensionRegistry::Get(context)->enabled_extensions().GetByID(base::SysNSStringToUTF8(extensionID));
  if (!extension) {
    return NO;
  }
  using Access = extensions::PermissionsManager::UserSiteAccess;
  std::optional<Access> wanted;
  for (Access a : {Access::kOnClick, Access::kOnSite, Access::kOnAllSites}) {
    if ([LanSiteAccessName(a) isEqualToString:access]) {
      wanted = a;
    }
  }
  auto* permissions = extensions::PermissionsManager::Get(context);
  const GURL& url = _contents->GetLastCommittedURL();
  // UpdateSiteAccess CHECKs both, as Chrome's menu guards its command (crbug.com/40068180).
  if (!wanted || !permissions->CanAffectExtension(*extension) ||
      !permissions->CanUserSelectSiteAccess(*extension, url, *wanted)) {
    return NO;
  }
  extensions::SitePermissionsHelper(context).UpdateSiteAccess(*extension, _contents, *wanted, url::Origin::Create(url));
  return YES;
}
- (BOOL)uninstallExtension:(NSString*)extensionID {
  if (!_contents) {
    return NO;
  }
  return UninstallExtensionIn(_contents->GetBrowserContext(), extensionID);
}
- (void)probeBackgroundColor {
  if (_contents) {
    [self pageBackgroundColor];
  }
}// Arc's black while websites are dark, white while they are light.
+ (NSColor*)pageCanvasColor {
  return PagesAreDark() ? NSColor.blackColor : NSColor.whiteColor;
}
// Until a page's renderer sends its first frame, Chromium's compositor fills the view with the view's own colour:
// white unless the browser sets one. Chrome sets its theme's (ContentsWebView, which leaves Lan's pages alone:
// lan-hosted-pages.patch); Lan sets Arc's canvas, so a Peek or a new tab of a dark site doesn't flash white (X,
// 22 Nov). Only the colour before a frame: a page that paints nothing still paints white, as in Arc.
- (void)applyPageCanvasTo:(content::RenderWidgetHostView*)view {
  if (view) {
    view->SetBackgroundColor(PagesAreDark() ? SK_ColorBLACK : SK_ColorWHITE);
  }
}
// A new page draws its empty document before its first page commits, and that frame stays on screen until the page
// paints: white for a second and more on a dark site that draws late (#712), for a tab woken from sleep whether it
// takes a spare page (drawn before any tab took it), makes a page and restores its history, or reloads in place
// after a discard (its renderer gone: PrimaryMainFrameRenderProcessGone). The empty document
// draws in Arc's canvas instead; the page goes back to Chromium's white base once it draws
// (pageFirstPaint), so a page with no background of its own still paints white, as in Arc.
- (void)applyCanvasBaseTo:(content::WebContents*)contents {
  if (!contents) {
    return;
  }
  contents->SetPageBaseBackgroundColor(PagesAreDark() ? SK_ColorBLACK : SK_ColorWHITE);
  [self applyPageCanvasTo:contents->GetRenderWidgetHostView()];
  _canvasBase = YES;
}
- (void)applySpareCanvas {
  [self applyCanvasBaseTo:_spareContents.get()];
}
// The page drew something of its own: Chromium's base again, so a page with no background of its own paints white,
// as in Arc. Not at commit: a page restored from its history (a tab woken without a spare) drew its first frame on
// the cleared base, white, before its own colours came (#712).
- (void)pageFirstPaint {
  if (_canvasBase && _contents && !_contents->IsBeingDestroyed()) {
    _canvasBase = NO;
    _contents->SetPageBaseBackgroundColor(std::nullopt);
    [self applyPageCanvasTo:_contents->GetRenderWidgetHostView()];
  }
}
// View ▸ Appearance while a page still waits for its first paint.
- (void)refreshCanvasBase:(content::WebContents*)contents {
  if (_canvasBase) {
    [self applyCanvasBaseTo:contents];
  }
}
- (void)executeJavaScript:(NSString*)script inDevTools:(BOOL)inDevTools {
  if (!inDevTools) {
    [self executeJavaScript:script];
  } else if (_devToolsFrontend) {
    // The frontend (lan://debug?devtoolsjs=, the undocked window's title bar inset).
    _devToolsFrontend->Execute(base::SysNSStringToUTF16(script));
  }
}
#pragma mark DevTools protocol

- (void)sendDevToolsMethod:(NSString*)method
                    params:(NSString*)params
                completion:(void (^)(NSString* _Nullable, NSString* _Nullable))completion {
  if (!_contents) {
    completion(nil, @"no browser");
    return;
  }
  // Page.captureScreenshot needs a live view. Reject DevTools commands once teardown starts
  // (page-closes-while-loading.scenario).
  if (_contents->IsBeingDestroyed()) {
    completion(nil, @"page closing");
    return;
  }
  if (!_session) {
    LanBrowser* __weak weakSelf = self;
    _session = std::make_unique<lan::PageSession>(_contents, ^(NSString* event, NSString* eventParams) {
      [weakSelf protocolEvent:event params:eventParams];
    });
  }
  _session->Send(UTF8(method), UTF8(params), completion);
}

// As the CEF bridge: a native drag's payload is kept for the drag; the caller's own
// events go to devToolsEventHandler while one is set.
- (void)protocolEvent:(NSString*)method params:(NSString*)params {
  if (![method isEqualToString:@"Input.dragIntercepted"]) {
    if (self.devToolsEventHandler && params.length <= 262144) {
      self.devToolsEventHandler(method, params);
    }
    return;
  }
  if (params.length > 65536) {
    self.interceptedDragData = @"{\"oversized\":true}";
    return;
  }
  NSDictionary* payload = [NSJSONSerialization JSONObjectWithData:[params dataUsingEncoding:NSUTF8StringEncoding]
                                                          options:0
                                                            error:nil];
  NSDictionary* drag = [payload isKindOfClass:NSDictionary.class] ? payload[@"data"] : nil;
  if (![drag isKindOfClass:NSDictionary.class]) {
    return;
  }
  NSData* encoded = [NSJSONSerialization dataWithJSONObject:drag options:0 error:nil];
  self.interceptedDragData = [[NSString alloc] initWithData:encoded encoding:NSUTF8StringEncoding];
}

// Runtime.evaluate in the main frame's isolated world `world`, as the CEF bridge does it.
- (void)evaluateInIsolatedWorld:(NSString*)world
                         params:(NSString*)params
                     completion:(void (^)(NSString* _Nullable, NSString* _Nullable))completion {
  [self evaluateInIsolatedWorld:world
                         params:params
                      ifCurrent:^BOOL {
                        return YES;
                      }
                     completion:completion];
}

// The caller's check runs again before each step and right before the script is sent, dropping
// stale evaluations whose page changed while the frame and world were looked up.
- (void)evaluateInIsolatedWorld:(NSString*)world
                         params:(NSString*)params
                      ifCurrent:(BOOL (^)(void))ifCurrent
                     completion:(void (^)(NSString* _Nullable, NSString* _Nullable))completion {
  if (!ifCurrent()) {
    completion(nil, @"retired evaluation");
    return;
  }
  LanBrowser* __weak weakSelf = self;
  id (^parse)(NSString*) = ^id(NSString* json) {
    return json ? [NSJSONSerialization JSONObjectWithData:[json dataUsingEncoding:NSUTF8StringEncoding]
                                                  options:0
                                                    error:nil]
                : nil;
  };
  [self sendDevToolsMethod:@"Page.getFrameTree"
                    params:@"{}"
                completion:^(NSString* tree, NSString* error) {
                  NSString* frameID = [parse(tree) valueForKeyPath:@"frameTree.frame.id"];
                  LanBrowser* strong = weakSelf;
                  if (!strong || !ifCurrent()) {
                    completion(nil, @"retired evaluation");
                    return;
                  }
                  if (![frameID isKindOfClass:NSString.class]) {
                    completion(nil, error ?: @"no frame");
                    return;
                  }
                  NSData* body = [NSJSONSerialization dataWithJSONObject:@{@"frameId" : frameID, @"worldName" : world}
                                                                 options:0
                                                                   error:nil];
                  [strong sendDevToolsMethod:@"Page.createIsolatedWorld"
                                      params:[[NSString alloc] initWithData:body encoding:NSUTF8StringEncoding]
                                  completion:^(NSString* made, NSString* madeError) {
                                    NSNumber* context = [parse(made) valueForKey:@"executionContextId"];
                                    NSMutableDictionary* evaluate = [parse(params) mutableCopy];
                                    LanBrowser* again = weakSelf;
                                    if (!again || !ifCurrent()) {
                                      completion(nil, @"retired evaluation");
                                      return;
                                    }
                                    if (![context isKindOfClass:NSNumber.class] ||
                                        ![evaluate isKindOfClass:NSMutableDictionary.class]) {
                                      completion(nil, madeError ?: @"no isolated world");
                                      return;
                                    }
                                    evaluate[@"contextId"] = context;
                                    NSData* json = [NSJSONSerialization dataWithJSONObject:evaluate options:0 error:nil];
                                    if (!ifCurrent()) {
                                      completion(nil, @"retired evaluation");
                                      return;
                                    }
                                    [again sendDevToolsMethod:@"Runtime.evaluate"
                                                       params:[[NSString alloc] initWithData:json
                                                                                    encoding:NSUTF8StringEncoding]
                                                   completion:completion];
                                  }];
                }];
}
- (LanSSLStatus*)sslStatus {
  content::NavigationEntry* entry = _contents ? _contents->GetController().GetLastCommittedEntry() : nullptr;
  if (!entry || entry->IsInitialEntry()) {
    return nil;
  }
  const content::SSLStatus& ssl = entry->GetSSL();
  LanSSLStatus* status = [[LanSSLStatus alloc] init];
  status.secureConnection = ssl.certificate != nullptr;
  status.certStatus = ssl.cert_status;
  status.contentStatus = static_cast<NSUInteger>(ssl.content_status);
  NSMutableArray<NSData*>* certificates = [NSMutableArray array];
  if (ssl.certificate) {
    auto add = [&](const CRYPTO_BUFFER* buffer) {
      base::span<const uint8_t> der = net::x509_util::CryptoBufferAsSpan(buffer);
      [certificates addObject:[NSData dataWithBytes:der.data() length:der.size()]];
    };
    add(ssl.certificate->cert_buffer());
    for (const auto& intermediate : ssl.certificate->intermediate_buffers()) {
      add(intermediate.get());
    }
  }
  status.certificates = certificates;
  return status;
}
- (void)notifyMoveOrResizeStarted {
}

@end

namespace {

// In extensions-renderer-reused-on-exit.scenario, a renderer host starts its next process from inside
// the notice that its last one ended, before the extensions system has heard of the end. Chrome's
// RendererStartupHelper then still holds the old process's entry when the new one is created (and so sends it
// nothing), drops the entry when its turn in the notice comes, and finds the new process untracked once it launches:
// CHECK(GetRenderer(host) != nullptr || ...) in OnRenderProcessLaunched.
// Chromium handles this on Android and ChromeOS only (renderer-startup-reused-process.patch does it on the Mac).
// The helper's observer goes in when it registers a process, so the first end (the helper first, then this) puts
// this one ahead of it for the second.
class RendererReuseOnExit : public content::RenderProcessHostObserver {
 public:
  // A hidden page of its own gives it a renderer host through the public API (SiteInstance's
  // GetOrCreateProcessForTesting is CHECK_IS_TEST in a shipping build).
  explicit RendererReuseOnExit(Profile* profile)
      : contents_(content::WebContents::Create(content::WebContents::CreateParams(
            profile, content::SiteInstance::CreateForURL(profile, GURL("http://renderer-reuse.invalid/"))))) {
    host_ = contents_->GetPrimaryMainFrame()->GetProcess();
    host_->IncrementPendingReuseRefCount();
    host_->AddObserver(this);
    if (!host_->IsInitializedAndNotDead()) {
      host_->Init();
    } else if (host_->IsReady()) {
      RenderProcessReady(host_);
    }
  }

  void RenderProcessReady(content::RenderProcessHost* host) override {
    if (step_ == 0 || step_ == 2) {
      LOG(WARNING) << "Lan: renderer reuse: ends process " << step_ / 2 + 1;
      ++step_;
      host->Shutdown(content::RESULT_CODE_KILLED);
    } else if (step_ == 4) {
      LOG(WARNING) << "Lan: renderer reuse: the process started in the exit notice is running";
      step_ = 5;
      Later(base::BindOnce(&RendererReuseOnExit::Finish, base::Unretained(this)));
    }
  }

  void RenderProcessExited(content::RenderProcessHost* host, const content::ChildProcessTerminationInfo&) override {
    if (step_ == 1) {
      // The extensions system heard first; its next registration comes after this observer.
      step_ = 2;
      Later(base::BindOnce([](content::RenderProcessHost* host) { host->Init(); }, base::Unretained(host)));
    } else if (step_ == 3) {
      LOG(WARNING) << "Lan: renderer reuse: starts the next process inside the exit notice";
      step_ = 4;
      host->Init();
    }
  }

  void RenderProcessHostDestroyed(content::RenderProcessHost* host) override {
    host_ = nullptr;
    if (step_ != 5) {  // otherwise Finish, already posted, deletes it
      // Not the page from inside its own process host's teardown.
      base::SingleThreadTaskRunner::GetCurrentDefault()->DeleteSoon(FROM_HERE, std::move(contents_));
      delete this;
    }
  }

 private:
  void Finish() {
    if (host_) {
      host_->RemoveObserver(this);
      host_->DecrementPendingReuseRefCount();
    }
    delete this;
  }

  std::unique_ptr<content::WebContents> contents_;
  raw_ptr<content::RenderProcessHost> host_ = nullptr;
  int step_ = 0;
};

}  // namespace

#pragma mark - LanEngineRuntime

@implementation LanEngineRuntime

+ (BOOL)initializeWithCachePath:(NSString*)cachePath
               userAgentProduct:(NSString*)product
                        logPath:(NSString*)logPath
                         locale:(NSString*)locale
                 useChromeStyle:(BOOL)useChromeStyle
                useMockKeychain:(BOOL)useMockKeychain {
  // Chrome starts inside runMessageLoop (ChromeMain runs from start to quit); this keeps what it needs.
  g_cache_path = [cachePath copy];
  g_log_path = [logPath copy];
  g_locale = [locale copy];
  g_mock_keychain = useMockKeychain;
  return YES;
}

+ (void)whenReady:(void (^)(void))block {
  if (g_ready) {
    block();
    return;
  }
  if (!g_ready_blocks) {
    g_ready_blocks = [NSMutableArray array];
  }
  [g_ready_blocks addObject:[block copy]];
}

+ (void)setEnabledFeatures:(NSArray<NSString*>*)features {
  g_start_features = [features copy];
}

+ (void)runMessageLoop {
  NSArray<NSString*>* given = NSProcessInfo.processInfo.arguments;
  std::vector<std::string> args;
  // Feature lists given on the command line (scripts/perf/bench.sh's BENCH_ARGS) join Lan's: Chromium reads
  // one --enable-features and one --disable-features, and a feature in both stays enabled.
  std::vector<std::string> givenEnabled, givenDisabled;
  auto takeList = [](const std::string& arg, const char* prefix, std::vector<std::string>* into) {
    if (arg.rfind(prefix, 0) != 0) {
      return false;
    }
    for (const std::string& name : base::SplitString(arg.substr(strlen(prefix)), ",", base::TRIM_WHITESPACE,
                                                     base::SPLIT_WANT_NONEMPTY)) {
      into->push_back(name);
    }
    return true;
  };
  for (NSString* arg in given) {
    std::string a = UTF8(arg);
    if (takeList(a, "--enable-features=", &givenEnabled) || takeList(a, "--disable-features=", &givenDisabled)) {
      continue;
    }
    args.push_back(a);
  }
  // The CEF bridge's switches (OnBeforeCommandLineProcessing), which say why each is there.
  args.push_back("--user-data-dir=" + UTF8(g_cache_path));
  args.push_back("--no-first-run");
  args.push_back("--no-default-browser-check");
  args.push_back("--no-startup-window");
  args.push_back("--hide-crash-restore-bubble");
  args.push_back("--profile-directory=Default");
  args.push_back("--autoplay-policy=document-user-activation-required");
  // --remote-debugging-pipe turns on navigator.webdriver in pages, and Google sign-in then refuses; Chrome
  // copies this switch to every renderer.
  args.push_back("--disable-blink-features=AutomationControlled");
  std::string disabled =
      "WebRtcHideLocalIpsWithMdns,WebUIOmniboxPopup,WebUIOmniboxAimPopup,AutofillAiWalletPrivatePasses,"
      "ScalableFrameEviction,OptimizationHints,PreloadingHeuristicsMLModel,HistoryEmbeddings,Glic,LensOverlay,"
      // Chrome 158 makes the "v10" key (the Keychain item's) unavailable outside Chrome's own data folder and
      // encrypts with a "v11" key instead. Every cookie and password Lan on CEF saved is v10, and a cookie that
      // won't decrypt takes its whole site down with it: everyone signed out at the first engine launch. The
      // item is Lan's own ("Lan Safe Storage"), so there is no other app's data to protect from.
      "KeychainKeyProviderUserDataDirProtection,"
      // Chrome unloads a profile once its last Chrome window closes. Lan's pages and spares live outside Chrome's
      // windows, so a profile whose hidden host closed went with pages still in it: ~WebContentsOfBrowserContext
      // from ProfileDestroyer::Timeout in 0.1.44. Keep the profiles loaded until Lan quits.
      "DestroyProfileOnBrowserClose,"
      // Chrome's code-sign clone starts a cleanup helper from Versions/<old>/Helpers at quit.
      // Sparkle replaces the bundle after Lan quits. The helper can lose its framework before it removes
      // the temporary clone.
      "MacAppCodeSignClone";
  // LanEngineMain adds AperitifHelpers to this one.
  std::vector<std::string> enabled = {"ForceWebRequestProxyForTest", "WebContentsDiscard", "InfiniteTabsFreezing",
                                      "VideoPipForceTrustedForMediaPlaybackForTesting", "HideDelegatedFrameHostMac"};
  for (NSString* name in g_start_features) {
    enabled.push_back(UTF8(name));
  }
  std::erase_if(enabled, [&](const std::string& name) { return std::ranges::contains(givenDisabled, name); });
  enabled.insert(enabled.end(), givenEnabled.begin(), givenEnabled.end());
  for (const std::string& name : givenDisabled) {
    disabled += "," + name;
  }
  args.push_back("--enable-features=" + base::JoinString(enabled, ","));
  if (NSString* allowlist = ManagedAuthServerAllowlist()) {
    args.push_back("--auth-server-allowlist=" + UTF8(allowlist));
  }
  // The browser-level DevTools protocol over a private pipe: the trusted client Chrome requires for
  // Extensions.triggerAction (toolbar extension buttons).
  if (CDPPipeSetUp()) {
    args.push_back("--remote-debugging-pipe");
    args.push_back("--enable-unsafe-extension-debugging");
  }
  if (g_locale.length) {
    args.push_back("--lang=" + UTF8(g_locale));
  }
  if (g_log_path.length) {
    args.push_back("--enable-logging");
    args.push_back("--log-file=" + UTF8(g_log_path));
    args.push_back("--log-level=1");
  }
  if (g_mock_keychain) {
    args.push_back("--use-mock-keychain");
  }
  if (g_extension_paths.count) {
    args.push_back("--load-extension=" + UTF8([g_extension_paths componentsJoinedByString:@","]));
    disabled += ",DisableLoadExtensionCommandLineSwitch";
    // Which profiles load each (extension-profiles.patch).
    if (g_extension_profiles.length) {
      args.push_back("--lan-load-extension-profiles=" + UTF8(g_extension_profiles));
    }
  }
  args.push_back("--disable-features=" + disabled);
  std::vector<const char*> argv;
  for (const std::string& arg : args) {
    argv.push_back(arg.c_str());
  }
  // Safe Browsing's list updates need a Google API key, which Chrome reads from the environment in an
  // unbranded build (google_apis); one already set there wins, for testing (docs/release.md).
  if (NSString* key = [NSBundle.mainBundle objectForInfoDictionaryKey:@"LanGoogleAPIKey"]; key.length) {
    setenv("GOOGLE_API_KEY", key.UTF8String, 0);
  }
  // Lan made NSApp, its delegate and its menus: Chrome keeps them (lan_engine_hooks.h).
  lan::g_embedder_owns_app = NSApp.delegate != nil;
  LanEngineMain(static_cast<int>(argv.size()), argv.data());
}

+ (void)quitMessageLoop {
  [self closeAllBrowsersAndQuit];
}

+ (void)shutdown {
  // ChromeMain shut Chromium down before runMessageLoop returned.
}

+ (void)closeAllBrowsersAndQuit {
  if (!g_quit.RequestBrowserQuit()) {
    return;
  }
  // Chromium can still ask a page whether to leave. Keep its services usable
  // until the app-terminating notification commits the quit.
  chrome::CloseAllBrowsersAndQuit();
}

+ (NSInteger)liveBrowserCount {
  return g_live_browsers;
}

+ (BOOL)anotherInstanceWasNotified {
  return lan::g_another_instance_was_notified;
}

+ (NSString*)chromiumVersion {
  return NS(std::string(version_info::GetVersionNumber()));
}

+ (NSString*)cefVersion {
  return @"";
}

+ (void)setExtensionPaths:(NSArray<NSString*>*)paths profiles:(NSString*)profiles {
  g_extension_paths = [paths copy];
  g_extension_profiles = [profiles copy];
}

+ (void)setChromeHosting:(BOOL)enabled {
  // Pages are always views Lan hosts (containerView); Chrome's windows never show.
}

+ (BOOL)chromeHosting {
  return NO;
}

+ (BOOL)supportsSparePages {
  return YES;
}

#pragma mark Not yet

+ (void)spikeChromeWindowWithURL:(NSString*)url handler:(void (^)(NSWindow*))handler {
}
+ (void)setLinkMenuTitle:(NSString*)title opensInBackground:(BOOL)background {
  g_link_menu_title = [title copy];
  g_link_menu_background = background;
}
// One of Chromium's strings in the language it runs in ($1 where a name goes, & before a mnemonic).
+ (NSString*)chromiumString:(LanChromiumString)string {
  if (!g_ready) {
    return nil;
  }
  if (string == LanChromiumStringSearchWebForImage) {
    // Chrome 159 dropped "Search $1 for Image" (IDS_CONTENT_CONTEXT_SEARCHWEBFORIMAGE) and its translations: Chrome
    // labels every image search with the Lens string now. Arc's English label stays; in another language Lan
    // keeps Chrome's own label (nil).
    return base::StartsWith(g_browser_process->GetApplicationLocale(), "en") ? @"&Search $1 for Image" : nil;
  }
  int ids = string == LanChromiumStringOpenLinkInNewTab ? IDS_CONTENT_CONTEXT_OPENLINKNEWTAB
                                                        : IDS_CONTENT_CONTEXT_SEARCHLENSFORIMAGE;
  return base::SysUTF16ToNSString(l10n_util::GetStringUTF16(ids));
}
+ (void)setImageSearchTitle:(NSString* _Nullable (^)(NSString*))block {
  g_image_search_title = [block copy];
}
+ (void)setDocumentStartScript:(NSString*)script isolatedScript:(NSString*)isolatedScript world:(NSString*)world {
  NSMutableArray<NSString*>* all = [NSMutableArray array];
  for (NSDictionary* params in @[
         @{@"source" : script ?: @"", @"runImmediately" : @YES},
         @{@"source" : isolatedScript ?: @"", @"worldName" : world ?: @"", @"runImmediately" : @YES}
       ]) {
    if (![params[@"source"] length]) {
      continue;
    }
    NSData* json = [NSJSONSerialization dataWithJSONObject:params options:0 error:nil];
    if (json) {
      [all addObject:[[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding]];
    }
  }
  if ([all isEqualToArray:g_document_start_params ?: @[]]) {
    return;
  }
  g_document_start_params = all;
  g_document_start_generation += 1;
  // Pages already open take the new scripts for their next document (#845).
  std::vector<LanBrowser*> pages;
  for (const auto& entry : PagesByContents()) {
    if (LanBrowser* page = entry.second) {
      pages.push_back(page);
    }
  }
  for (LanBrowser* page : pages) {
    [page refreshDocumentStartScripts];
  }
}
+ (void)setBundledNetworkRulesExpected:(BOOL)expected {
  if (g_bundled_network_rules_expected.exchange(expected) != expected) {
    dispatch_async(dispatch_get_main_queue(), ^{
      [self synchronizeBundledNetworkFilter];
    });
  }
}

+ (void)synchronizeBundledNetworkFilter {
  extensions::UnpackedInstaller::SetBundledLanFilterActive(
      g_bundled_network_rules_expected.load());
}
+ (void)setContentBlockingEnabled:(BOOL)enabled {
  lan_blocker::Enabled().store(enabled);
}
+ (BOOL)contentBlockingEnabled {
  return lan_blocker::Enabled().load();
}

+ (void)setContentBlockingPausedHosts:(NSArray<NSString*>*)hosts {
    lan_blocker::DomainSet paused;
    for (NSString* host in hosts) paused.insert(host.UTF8String ?: "");
    lan_blocker::SetPausedHosts(std::move(paused));
}

+ (void)setBlockedDomains:(NSArray<NSString*>*)domains {
  auto* set = new lan_blocker::DomainSet();
  for (NSString* domain in domains) {
    lan_blocker::AddListLine(*set, domain.UTF8String ?: "");
  }
  lan_blocker::Publish(set);
}
+ (void)loadBlockedDomainsFromFile:(NSString*)path completion:(void (^)(NSInteger))completion {
  void (^done)(NSInteger) = [completion copy];
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
    NSData* data = [NSData dataWithContentsOfFile:path];
    NSInteger count = 0;
    if (data) {
      lan_blocker::DomainSet* set =
          lan_blocker::ParseList(std::string_view(static_cast<const char*>(data.bytes), data.length));
      count = static_cast<NSInteger>(set->size());
      lan_blocker::Publish(set);
    }
    if (done) {
      dispatch_async(dispatch_get_main_queue(), ^{
        done(count);
      });
    }
  });
}
+ (NSInteger)blockedDomainCount {
  return static_cast<NSInteger>(lan_blocker::Count());
}
+ (BOOL)shouldBlockRequestURL:(NSString*)requestURL onPageURL:(NSString*)pageURL {
  return lan_blocker::ShouldBlock(lan_blocker::WebHost(requestURL.UTF8String ?: ""),
                                  lan_blocker::WebHost(pageURL.UTF8String ?: ""));
}
// The last incognito window closed: the off-the-record profile's Browser closes, so Chrome destroys the profile
// and the next incognito page starts a fresh one.
+ (void)endIncognitoSession {
  for (auto& [profile, host] : Hosts()) {
    if (profile->IsOffTheRecord() && host->browser()) {
      host->browser()->GetWindow()->Close();
    }
  }
}
+ (void)setRelaunchHandler:(void (^)(NSArray<NSString*>*))handler {
  g_relaunch_handler = [handler copy];
}
+ (void)setExtensionTabHandler:(LanBrowser* _Nullable (^)(NSString*, NSString* _Nullable, BOOL,
                                                          LanBrowser* _Nullable))handler {
  g_extension_tab_handler = [handler copy];
}
+ (void)setStrayPageHandler:(void (^)(NSString*, NSString* _Nullable))handler {
  g_stray_page_handler = [handler copy];
}
+ (void)setPageWindowStartHandler:(NSRect (^)(NSSize))handler {
  g_page_window_start = [handler copy];
}
+ (void)setAppLinkHandler:(BOOL (^)(LanBrowser*, NSString*, BOOL))handler {
  lan::g_app_link_handler = [handler copy];
}
+ (NSString*)appLinkInitiatingOrigin {
  return lan::AppLinkOrigin() ? NS(lan::AppLinkOrigin()->Serialize()) : nil;
}
+ (BOOL)appLinkOriginIsRememberable {
  return lan::g_app_link_rememberable;
}
+ (BOOL)appLinkAllowedWithoutAsking {
  return lan::g_app_link_allowed;
}
+ (void)setViewSourceHandler:(void (^)(LanBrowser*, NSString*))handler {
  g_view_source_handler = [handler copy];
}
// Test hook: the commands scenarios run by name.
+ (BOOL)runNextPageMenuCommand:(NSString*)name {
  static NSDictionary<NSString*, NSNumber*>* const commands = @{
    @"IDC_CONTENT_CONTEXT_OPENLINKNEWTAB" : @(kMenuOpenLinkNewTab),
    @"IDC_VIEW_SOURCE" : @(IDC_VIEW_SOURCE),
    @"IDC_CONTENT_CONTEXT_VIEWFRAMESOURCE" : @(IDC_CONTENT_CONTEXT_VIEWFRAMESOURCE),
    @"IDC_CONTENT_CONTEXT_INSPECTELEMENT" : @(IDC_CONTENT_CONTEXT_INSPECTELEMENT),
    @"IDC_CONTENT_CONTEXT_OPENLINKNEWWINDOW" : @(IDC_CONTENT_CONTEXT_OPENLINKNEWWINDOW),
    @"IDC_CONTENT_CONTEXT_OPENLINKOFFTHERECORD" : @(IDC_CONTENT_CONTEXT_OPENLINKOFFTHERECORD),
    @"IDC_CONTENT_CONTEXT_COPYLINKLOCATION" : @(IDC_CONTENT_CONTEXT_COPYLINKLOCATION),
    @"IDC_RELOAD" : @(IDC_RELOAD),
    @"IDC_BACK" : @(IDC_BACK),
    @"IDC_FORWARD" : @(IDC_FORWARD),
  };
  NSNumber* command = commands[name];
  g_next_page_menu_command = command ? command.intValue : -1;
  return command != nil;
}
+ (void)setDownloadDestinationHandler:(void (^)(NSString* _Nullable, NSString*, void (^)(NSString* _Nullable)))handler {
  g_download_destination_handler = [handler copy];
}
+ (BOOL)controlDownload:(uint32_t)identifier action:(LanDownloadControl)action {
  lan::DownloadControl control = action == LanDownloadControlPause    ? lan::DownloadControl::kPause
                                 : action == LanDownloadControlResume ? lan::DownloadControl::kResume
                                                                      : lan::DownloadControl::kCancel;
  return lan::ControlDownload(identifier, control);
}
+ (void)setProcessEventHandler:(void (^)(NSString*, NSString*, NSString* _Nullable))handler {
  g_process_event_handler = [handler copy];
}
+ (BOOL)isExtensionWindow:(NSWindow*)window {
  return [g_extension_windows containsObject:window];
}
// The hidden window of a profile's Browser (it hosts Chrome's bubbles for Lan's pages).
+ (BOOL)isPageWindow:(NSWindow*)window {
  for (auto& [profile, host] : Hosts()) {
    if (host->window() == window) {
      return YES;
    }
  }
  return NO;
}
+ (void)floatOverFullScreenSpaces:(NSWindow*)window {
  FloatOverFullScreenSpaces(window);
}
// A focused password field's lock on macOS Secure Input (secure-input-active-app.patch turns the
// system's on only while Lan is the active app).
+ (BOOL)holdsSecureInput {
  return ui::ScopedPasswordInputEnabler::IsPasswordInputEnabled();
}
+ (NSString*)pageWindowsReadout {
  return [NSString stringWithFormat:@"shown=%ld away=%ld animated=%ld chrome=%ld chrome-away=%ld last-away=%@",
                                    (long)g_page_windows_shown, (long)g_page_windows_away,
                                    (long)g_page_windows_animated, (long)g_chrome_windows_shown,
                                    (long)g_chrome_windows_away, g_chrome_window_away_last];
}
// The view Chrome's Settings find as the page's browser window (kBrowserViewElementId), in a profile's hidden Browser.
views::View* PageHostBrowserView(BrowserWindowInterface* browser) {
  views::Widget* widget =
      views::Widget::GetWidgetForNativeWindow(browser->GetWindow()->GetNativeWindow());
  std::vector<views::View*> queue = {widget ? widget->GetRootView() : nullptr};
  while (!queue.empty()) {
    views::View* view = queue.back();
    queue.pop_back();
    if (!view) {
      continue;
    }
    if (view->GetProperty(views::kElementIdentifierKey) == kBrowserViewElementId) {
      return view;
    }
    for (views::View* child : view->children()) {
      queue.push_back(child);
    }
  }
  return nullptr;
}
// lan://debug?hostBrowserView= reports "element=<0|1> shown=<0|1>" for each profile's hidden Browser.
// Cancelling Clear browsing data triggered a Settings CHECK when Chrome couldn't find that browser element.
+ (NSString*)pageHostBrowserViewReadout {
  NSMutableArray<NSString*>* hosts = [NSMutableArray array];
  for (auto& [profile, host] : Hosts()) {
    BrowserWindowInterface* browser = host->browser();
    if (!browser) {
      continue;
    }
    ui::TrackedElement* element = ui::ElementTracker::GetElementTracker()->GetUniqueElement(
        kBrowserViewElementId, BrowserElements::From(browser)->GetContext());
    views::View* view = PageHostBrowserView(browser);
    [hosts addObject:[NSString stringWithFormat:@"element=%d shown=%d", element ? 1 : 0,
                                                (view && view->GetVisible()) ? 1 : 0]];
  }
  return hosts.count ? [hosts componentsJoinedByString:@"; "] : @"no host";
}
// clear-browsing-data-cancel.scenario hides each host's view so Chrome can't find a browser element
// when the user cancels the Clear browsing data dialog.
+ (void)setPageHostBrowserViewsHidden:(BOOL)hidden {
  for (auto& [profile, host] : Hosts()) {
    if (views::View* view = host->browser() ? PageHostBrowserView(host->browser()) : nullptr) {
      view->SetVisible(!hidden);
    }
  }
}
// RendererReuseOnExit starts a renderer while observers are still handling its predecessor's exit.
// The test reads each step from Chrome's log.
+ (void)reuseRendererInsideExitNotice {
  if (Hosts().empty()) {
    LOG(WARNING) << "Lan: renderer reuse: no profile";
    return;
  }
  new RendererReuseOnExit(Hosts().begin()->first);
}
+ (BOOL)hasBrowserDevTools {
  return g_cdp_write_fd >= 0;
}
+ (void)sendBrowserDevToolsMethod:(NSString*)method
                           params:(NSString*)params
                       completion:(void (^)(NSString* _Nullable, NSString* _Nullable))completion {
  [self sendBrowserDevToolsMethod:method params:params sessionID:nil completion:completion];
}
+ (void)sendBrowserDevToolsMethod:(NSString*)method
                           params:(NSString*)params
                        sessionID:(NSString*)sessionID
                       completion:(void (^)(NSString* _Nullable, NSString* _Nullable))completion {
  if (g_cdp_write_fd < 0) {
    completion(nil, @"no DevTools pipe");
    return;
  }
  int message_id = ++g_cdp_next_id;
  g_cdp_pending[@(message_id)] = [completion copy];
  NSString* session = sessionID.length ? [NSString stringWithFormat:@",\"sessionId\":\"%@\"", sessionID] : @"";
  NSString* message = [NSString stringWithFormat:@"{\"id\":%d,\"method\":\"%@\",\"params\":%@%@}", message_id, method,
                                                 params.length ? params : @"{}", session];
  NSMutableData* data = [[message dataUsingEncoding:NSUTF8StringEncoding] mutableCopy];
  [data appendBytes:"" length:1];
  const char* bytes = static_cast<const char*>(data.bytes);
  for (size_t sent = 0; sent < data.length;) {
    ssize_t n = write(g_cdp_write_fd, bytes + sent, data.length - sent);
    if (n <= 0) {
      [g_cdp_pending removeObjectForKey:@(message_id)];
      completion(nil, @"pipe write failed");
      return;
    }
    sent += static_cast<size_t>(n);
  }
}
+ (void)setBrowserDevToolsEventHandler:(void (^)(NSString*, NSString*, NSString* _Nullable))handler {
  g_cdp_event_handler = [handler copy];
}
+ (void)fetchURL:(NSString*)url
         headers:(NSDictionary<NSString*, NSString*>*)headers
     profilePath:(NSString*)profilePath
      completion:(void (^)(NSInteger, NSString*, NSString*, NSString*))completion {
  [self fetchURL:url headers:headers profilePath:profilePath restricted:NO completion:completion];
}
+ (void)fetchPluginURL:(NSString*)url
               headers:(NSDictionary<NSString*, NSString*>*)headers
           profilePath:(NSString*)profilePath
            completion:(void (^)(NSInteger, NSString*, NSString*, NSString*))completion {
  [self fetchURL:url headers:headers profilePath:profilePath restricted:YES completion:completion];
}
// The profile loads first if it hasn't, as a page's does.
+ (void)fetchURL:(NSString*)url
         headers:(NSDictionary<NSString*, NSString*>*)headers
     profilePath:(NSString*)profilePath
      restricted:(BOOL)restricted
      completion:(void (^)(NSInteger, NSString*, NSString*, NSString*))completion {
  GURL target(UTF8(url));
  if (!g_ready || g_quit.IsClosing() || !target.is_valid()) {
    completion(0, url, @"", @"");
    return;
  }
  void (^done)(NSInteger, NSString*, NSString*, NSString*) = [completion copy];
  NSDictionary* sent = [headers copy];
  base::FilePath dir = ProfileDir(profilePath);
  ProfileManager* profiles = g_browser_process->profile_manager();
  if (Profile* profile = profiles->GetProfileByPath(dir)) {
    lan::Fetch(profile, target, sent, restricted, done);
    return;
  }
  LoadingProfiles().insert(dir);
  profiles->CreateProfileAsync(dir, base::BindOnce(^(Profile* loaded) {
                                 LoadingProfiles().erase(dir);
                                 if (!loaded || g_quit.IsClosing()) {
                                   done(0, url, @"", @"");
                                   return;
                                 }
                                 lan::Fetch(loaded, target, sent, restricted, done);
                               }));
}
+ (void)searchHistory:(NSString*)text
          profilePath:(NSString*)profilePath
             maxCount:(NSInteger)maxCount
           completion:(void (^)(NSArray<NSDictionary<NSString*, id>*>*))completion {
  Profile* profile = (!g_ready || g_quit.IsClosing())
                         ? nullptr
                         : g_browser_process->profile_manager()->GetProfileByPath(ProfileDir(profilePath));
  lan::SearchHistory(profile, text, maxCount, completion);
}
+ (void)importHistoryFrom:(NSString*)database
                    query:(NSString*)query
              profilePath:(NSString*)profilePath
               completion:(void (^)(NSInteger))completion {
  lan::HistoryImportDone done = [completion copy];
  // A transient failure leaves the app's import file queued for its next launch.
  if (!g_ready || g_quit.IsClosing() || !g_browser_process || !g_browser_process->profile_manager()) {
    done(-2);
    return;
  }
  base::FilePath dir = ProfileDir(profilePath);
  ProfileManager* profiles = g_browser_process->profile_manager();
  if (Profile* profile = profiles->GetProfileByPath(dir)) {
    lan::ImportHistory(profile, database, query, done);
    return;
  }
  LoadingProfiles().insert(dir);
  profiles->CreateProfileAsync(dir, base::BindOnce(^(Profile* loaded) {
                                 LoadingProfiles().erase(dir);
                                 if (!loaded || g_quit.IsClosing()) {
                                   done(g_quit.IsClosing() ? -2 : -1);
                                   return;
                                 }
                                 lan::ImportHistory(loaded, database, query, done);
                               }));
}
+ (BOOL)deleteHistoryURL:(NSString*)url profilePath:(NSString*)profilePath {
  Profile* profile = (!g_ready || g_quit.IsClosing())
                         ? nullptr
                         : g_browser_process->profile_manager()->GetProfileByPath(ProfileDir(profilePath));
  return lan::DeleteHistoryURL(profile, url);
}
+ (NSInteger)loadStateOfProfile:(NSString*)profilePath {
  if (!g_ready || g_quit.IsClosing()) {
    return 0;
  }
  base::FilePath dir = ProfileDir(profilePath);
  if (g_browser_process->profile_manager()->GetProfileByPath(dir)) {
    return 2;
  }
  return LoadingProfiles().count(dir) ? 1 : 0;
}

#pragma mark Preferences

// A loaded profile (nil path: Default), or nullptr: these never load one.
+ (Profile*)loadedProfile:(NSString*)profilePath {
  if (!g_ready || g_quit.IsClosing()) {
    return nullptr;
  }
  return g_browser_process->profile_manager()->GetProfileByPath(ProfileDir(profilePath));
}
+ (void)setHttpsOnlyModeEnabled:(BOOL)enabled {
  lan::SetHttpsOnly(enabled);
}
+ (void)setFingerprintingProtectionEnabled:(BOOL)enabled {
  lan::SetFingerprintingProtection(enabled);
}
+ (void)setWebsiteAppearance:(NSInteger)mode {
  lan::SetWebsiteAppearance(mode);
  for (const auto& [contents, page] : PagesByContents()) {
    if (!page) {
      continue;  // Let go by the app while its page closes.
    }
    [page applyPageCanvasTo:contents->GetRenderWidgetHostView()];
    [page refreshCanvasBase:contents];
  }
  for (LanBrowser* spare in SparePages().allObjects) {
    [spare applySpareCanvas];
  }
}
+ (NSInteger)websiteAppearance {
  return lan::WebsiteAppearance();
}
+ (void)setWebsiteAppearanceChangeHandler:(void (^)(NSInteger))handler {
  lan::SetWebsiteAppearanceHandler(handler);
}
+ (NSString*)secureDNSMode {
  return g_quit.IsClosing() ? nil : lan::SecureDNSPreference("dns_over_https.mode");
}
+ (NSString*)secureDNSTemplates {
  return g_quit.IsClosing() ? nil : lan::SecureDNSPreference("dns_over_https.templates");
}
+ (BOOL)setSecureDNSMode:(NSString*)mode templates:(NSString*)templates {
  return !g_quit.IsClosing() && lan::SetSecureDNS(mode, templates);
}
+ (BOOL)secureDNSIsManaged {
  return lan::SecureDNSIsManaged();
}
+ (void)setSecureDNSChangeHandler:(void (^)(void))handler {
  lan::SetSecureDNSHandler(handler);
}
// allocator-zone-swap-free.scenario frees a block while its system zone is absent from the zone table.
// This can happen on an AppKit thread while PartitionAlloc moves its own zone to the front at launch.
// Chrome's fallback used to fail its CHECK when it couldn't find the zone.
+ (NSString*)debugFreeWhileDefaultZoneMoves {
#if PA_BUILDFLAG(USE_PARTITION_ALLOC_AS_MALLOC)
  malloc_zone_t* zone = allocator_shim::LanReplacedDefaultZone();
  if (!zone) {
    return @"no replaced zone";
  }
  void* block = malloc_zone_malloc(zone, 64);
  allocator_shim::LanHideZonesForTesting(block);
  allocator_shim::TryFreeDefaultFallbackToFindZoneAndFree(block);
  return @"freed";
#else
  return @"not PartitionAlloc";
#endif
}
+ (NSInteger)pageHostTabAnimations {
  return lan::PageHostTabAnimations();
}
+ (NSString*)extensionSettingsForProfile:(NSString*)profilePath {
  return lan::PreferenceJSON([self loadedProfile:profilePath], @"extensions.settings");
}
+ (void)setManagedExtensionIDs:(NSDictionary<NSString*, NSArray<NSString*>*>*)idsByProfile {
  std::map<std::string, std::set<std::string>> ids;
  for (NSString* profile in idsByProfile) {
    std::set<std::string>& list = ids[base::SysNSStringToUTF8(profile)];
    for (NSString* extensionID in idsByProfile[profile]) {
      list.insert(base::SysNSStringToUTF8(extensionID));
    }
  }
  lan::SetManagedExtensions(std::move(ids));
}
+ (void)installWebStoreExtension:(NSString*)extensionID
                        manifest:(NSString*)manifestJSON
                     profilePath:(NSString*)profilePath
                      completion:(void (^)(NSString*))completion {
  void (^done)(NSString*) = [completion copy];
  Profile* profile = [self loadedProfile:profilePath];
  if (!profile) {
    done(@"the profile isn't loaded");
    return;
  }
  std::optional<base::DictValue> manifest =
      base::JSONReader::ReadDict(base::SysNSStringToUTF8(manifestJSON), base::JSON_PARSE_RFC);
  if (!manifest) {
    done(@"needs the extension's manifest");
    return;
  }
  lan::InstallFromWebStore(profile, base::SysNSStringToUTF8(extensionID), *manifest,
                           base::BindOnce(^(std::string error) {
                             done(error.empty() ? nil : base::SysUTF8ToNSString(error));
                           }));
}
+ (BOOL)uninstallExtension:(NSString*)extensionID profilePath:(NSString*)profilePath {
  Profile* profile = [self loadedProfile:profilePath];
  if (!profile) {
    return NO;
  }
  return UninstallExtensionIn(profile, extensionID);
}
+ (void)setSharedExtensionStorage:(NSDictionary<NSString*, NSDictionary<NSString*, id>*>*)homes {
  std::map<std::string, lan::SharedStorage> map;
  for (NSString* extensionID in homes) {
    NSDictionary* entry = homes[extensionID];
    NSString* home = [entry[@"home"] isKindOfClass:NSString.class] ? entry[@"home"] : nil;
    if (!home.length) {
      continue;
    }
    lan::SharedStorage& shared = map[base::SysNSStringToUTF8(extensionID)];
    shared.home = base::SysNSStringToUTF8(home);
    for (id profile in [entry[@"profiles"] isKindOfClass:NSArray.class] ? entry[@"profiles"] : @[]) {
      if ([profile isKindOfClass:NSString.class]) {
        shared.profiles.insert(base::SysNSStringToUTF8(profile));
      }
    }
  }
  lan::SetSharedExtensionStorage(std::move(map));
}
+ (BOOL)setExtensionEnabled:(NSString*)extensionID enabled:(BOOL)enabled profilePath:(NSString*)profilePath {
  Profile* profile = [self loadedProfile:profilePath];
  if (!profile) {
    return NO;
  }
  const std::string id = base::SysNSStringToUTF8(extensionID);
  extensions::ExtensionRegistry* registry = extensions::ExtensionRegistry::Get(profile);
  if (!registry || !registry->GetInstalledExtension(id)) {
    return NO;
  }
  extensions::ExtensionRegistrar* registrar = extensions::ExtensionRegistrar::Get(profile);
  if (enabled) {
    registrar->EnableExtension(id);
  } else {
    registrar->DisableExtension(id, {extensions::disable_reason::DISABLE_USER_ACTION});
  }
  return YES;
}
+ (NSString*)preference:(NSString*)name forProfile:(NSString*)profilePath {
  return lan::PreferenceJSON([self loadedProfile:profilePath], name);
}
+ (BOOL)setPreference:(NSString*)name json:(NSString*)json forProfile:(NSString*)profilePath {
  return lan::SetPreferenceJSON([self loadedProfile:profilePath], name, json);
}
+ (BOOL)resetPreference:(NSString*)name forProfile:(NSString*)profilePath {
  return lan::ResetPreference([self loadedProfile:profilePath], name);
}
+ (void)setProfileLoadedHandler:(void (^)(NSString*))handler {
  lan::SetProfileLoadedHandler(handler);
}
+ (void)setExtensionSettingsChangeHandler:(void (^)(void))handler {
  lan::SetExtensionSettingsHandler(handler);
}

@end

#pragma mark - LanApplication

namespace {

// LAN_TEST_BACKGROUND=1 keeps the test app in the background when Chrome shows a window.
BOOL IsBackgroundTest() {
  static BOOL background = [NSProcessInfo.processInfo.environment[@"LAN_TEST_BACKGROUND"] isEqualToString:@"1"];
  return background;
}
// Requests to come to the front made while Lan was in the background that went through, counted before a
// background test copy refuses them all (lan://debug?activations=).
NSInteger g_background_activations = 0;

// A page's view, wherever Lan shows it.
BOOL LanIsInPageView(NSView* view) {
  for (NSView* v = view; v; v = v.superview) {
    if ([NSStringFromClass([v class]) isEqualToString:@"WebContentsViewCocoa"]) {
      return YES;
    }
  }
  return NO;
}

// Whether a key is a shortcut that Chromium keeps from pages because it is enabled in System
// Settings ▸ Keyboard ▸ Shortcuts (EventIsReservedBySystem, content/browser/cocoa/
// system_hotkey_map.mm): ⌘Space set to switch input sources (#174), ⌘` for the next window.
// macOS acts on these inside -[NSApplication sendEvent:]. Same set as Chromium's map: the
// enabled "standard" entries of com.apple.symbolichotkeys, without 80 and 82, plus ⌘` and ⇧⌘`
// for 27 when the user hasn't changed it. Read live (a few µs) so a changed setting applies.
BOOL LanIsSystemHotKey(NSEvent* event) {
    const NSEventModifierFlags relevant =
        NSEventModifierFlagCommand | NSEventModifierFlagShift | NSEventModifierFlagOption | NSEventModifierFlagControl;
    NSEventModifierFlags mods = event.modifierFlags & relevant;
    NSDictionary* stored = CFBridgingRelease(
        CFPreferencesCopyAppValue(CFSTR("AppleSymbolicHotKeys"), CFSTR("com.apple.symbolichotkeys")));
    NSMutableDictionary* hotKeys = [@{@"27": @{@"enabled": @YES,
                                              @"value": @{@"type": @"standard", @"parameters": @[@96, @50, @(NSEventModifierFlagCommand)]}}}
                                       mutableCopy];
    if ([stored isKindOfClass:[NSDictionary class]]) [hotKeys addEntriesFromDictionary:stored];
    [hotKeys removeObjectsForKeys:@[@"80", @"82"]];
    for (NSString* identifier in hotKeys) {
        NSDictionary* hotKey = hotKeys[identifier];
        if (![hotKey isKindOfClass:[NSDictionary class]] || ![hotKey[@"enabled"] respondsToSelector:@selector(boolValue)] ||
            ![hotKey[@"enabled"] boolValue])
            continue;
        NSDictionary* value = hotKey[@"value"];
        if (![value isKindOfClass:[NSDictionary class]] || ![value[@"type"] isEqual:@"standard"]) continue;
        NSArray* parameters = value[@"parameters"];
        if (![parameters isKindOfClass:[NSArray class]] || parameters.count != 3 ||
            ![parameters[1] isKindOfClass:[NSNumber class]] || ![parameters[2] isKindOfClass:[NSNumber class]])
            continue;
        if ([parameters[1] unsignedShortValue] != event.keyCode) continue;
        NSEventModifierFlags hotKeyMods = [parameters[2] unsignedIntegerValue] & relevant;
        if (hotKeyMods == mods) return YES;
        if ([identifier isEqualToString:@"27"] && hotKeyMods == (mods & ~NSEventModifierFlagShift)) return YES;
    }
    return NO;
}

}  // namespace

namespace {

// AppKit raises "-_newFirstResponderAfterResigning is not a valid message outside of a responder's implementation
// of -resignFirstResponder" when a text field gives up focus as another window becomes key. Reports from 0.1.53
// involved the diagnostic report sheet, a page window and the space icon popover (appkit-first-responder-exception.scenario).
// Chrome configures AppKit to rethrow after -reportException: (content/app/mac_init.mm), which made Lan quit.
// Returning nil from this method lets AppKit finish the focus change without assigning a new first responder.
// Other exception names still reach Chrome's handler.
void DropFirstResponderAfterResigningException() {
  SEL sel = NSSelectorFromString(@"_newFirstResponderAfterResigning");
  Method method = class_getInstanceMethod([NSWindow class], sel);
  if (!method || strcmp(method_getTypeEncoding(method), "@16@0:8") != 0) {
    return;
  }
  auto original = reinterpret_cast<id (*)(id, SEL)>(method_getImplementation(method));
  method_setImplementation(method, imp_implementationWithBlock(^id(NSWindow* window) {
    @try {
      return original(window, sel);
    } @catch (NSException* exception) {
      if (![exception.name isEqualToString:NSInternalInconsistencyException]) {
        @throw;
      }
      NSLog(@"Lan: AppKit exception dropped: %@", exception.reason);
      return nil;
    }
  }));
}

}  // namespace

@implementation LanApplication {
  NSHashTable<NSEvent*>* _forwardedKeyEvents;
}

// Lan creates NSApp before ChromeMain. The superclass's +initialize reads the command line in
// cocoa_l10n_util::ApplyForcedRTL, so give it an empty one until LanEngineMain supplies the arguments.
// Each helper (--type=...) initializes its own command line in ChromeMain.
+ (void)load {
  for (NSString* arg in NSProcessInfo.processInfo.arguments) {
    if ([arg hasPrefix:@"--type="]) {
      return;
    }
  }
  if (!base::CommandLine::InitializedForCurrentProcess()) {
    base::CommandLine::Init(0, nullptr);
  }
  DropFirstResponderAfterResigningException();
  CountChromeWindowsShown();
}

+ (NSInteger)backgroundActivations {
  return g_background_activations;
}

- (BOOL)allowsActivation {
  if (!self.isActive) {
    g_background_activations++;
  }
  return !IsBackgroundTest();
}

- (void)activateIgnoringOtherApps:(BOOL)flag {
  if ([self allowsActivation]) {
    [super activateIgnoringOtherApps:flag];
  }
}

- (void)activate {
  if ([self allowsActivation]) {
    [super activate];
  }
}

// Chrome's rule: when a page has focus, ⌘-shortcuts go to the page first and reach the menu bar only if the page
// leaves them alone (⌘F in Google Docs, ⌘← in a text field). Lan's window isn't Chrome's, whose command
// dispatcher does this, so the key goes to the page's view here; the page's keys come back through Lan's key
// hook (KeyEvent). Enabled macOS shortcuts (LanIsSystemHotKey) take the normal path, as in Chrome and Arc.
- (void)sendEvent:(NSEvent*)event {
  lan::NoteLastPress(event);
  // Chrome sends JIS Eisu and Kana key-downs directly to the key window. A page view forwards them to the input
  // method itself. Lan's command bar, tab rename field and find bar need AppKit's sendEvent: to switch input
  // sources, including when Karabiner sends Kana on a ⌘ tap (#794).
  if (event.type == NSEventTypeKeyDown && (event.keyCode == 0x66 || event.keyCode == 0x68)) {  // kVK_JIS_Eisu, kVK_JIS_Kana
    NSResponder* responder = self.keyWindow.firstResponder;
    if (!([responder isKindOfClass:[NSView class]] && LanIsInPageView(static_cast<NSView*>(responder)))) {
      NSLog(@"Lan: %@ key to the input method", event.keyCode == 0x68 ? @"Kana" : @"Eisu");
      struct objc_super appKit = {self, [NSApplication class]};
      reinterpret_cast<void (*)(struct objc_super*, SEL, NSEvent*)>(objc_msgSendSuper)(&appKit, _cmd, event);
      return;
    }
  }
  if ([_forwardedKeyEvents containsObject:event]) {
    [_forwardedKeyEvents removeObject:event];
    [super sendEvent:event];
    return;
  }
  if (event.type == NSEventTypeKeyDown && (event.modifierFlags & NSEventModifierFlagCommand) &&
      !LanIsSystemHotKey(event)) {
    NSWindow* key = self.keyWindow;
    NSResponder* responder = key.firstResponder;
    if ([responder isKindOfClass:[NSView class]] && LanIsInPageView(static_cast<NSView*>(responder))) {
      if (!_forwardedKeyEvents) {
        _forwardedKeyEvents = [NSHashTable weakObjectsHashTable];
      }
      [_forwardedKeyEvents addObject:event];
      [key sendEvent:event];
      return;
    }
  }
  [super sendEvent:event];
}

// The embedder saves data before it allows a quit. AppKit's default termination
// implementation exits the process, so Chrome must own the closing and teardown.
- (void)terminate:(id)sender {
  if (!g_quit.BeginDelegateRequest()) {
    return;
  }
  id<NSApplicationDelegate> delegate = self.delegate;
  NSApplicationTerminateReply answer = NSTerminateNow;
  if ([delegate respondsToSelector:@selector(applicationShouldTerminate:)]) {
    answer = [delegate applicationShouldTerminate:self];
  }
  lan::QuitState::DelegateReply reply = lan::QuitState::DelegateReply::kCancel;
  switch (answer) {
    case NSTerminateCancel:
      break;
    case NSTerminateLater:
      reply = lan::QuitState::DelegateReply::kLater;
      break;
    case NSTerminateNow:
      reply = lan::QuitState::DelegateReply::kNow;
      break;
  }
  if (g_quit.AnswerDelegate(reply)) {
    [LanEngineRuntime closeAllBrowsersAndQuit];
  }
}

- (void)replyToApplicationShouldTerminate:(BOOL)shouldTerminate {
  if (g_quit.ReplyToDeferredRequest(shouldTerminate)) {
    [LanEngineRuntime closeAllBrowsersAndQuit];
  }
}

- (void)cancelTerminate:(id)sender {
  g_quit.Cancel();
}

@end

@implementation LanDevToolsHostWindow
// Undocked it is a titled window the frontend's keys go to; docked, the app takes its view into a card.
- (BOOL)canBecomeKeyWindow {
  return YES;
}
- (BOOL)canBecomeMainWindow {
  return (self.styleMask & NSWindowStyleMaskTitled) != 0;
}
// The close button and ⌘W on the undocked window close DevTools; the window stays for the next time.
- (void)performClose:(id)sender {
  [self.page closeDevTools];
}
@end

@implementation LanPageContainerView {
  BOOL _counted;
}
- (void)viewDidMoveToWindow {
  [super viewDidMoveToWindow];
  if (!_counted && self.window) {
    _counted = YES;
    g_page_windows_shown++;
  }
}
@end
