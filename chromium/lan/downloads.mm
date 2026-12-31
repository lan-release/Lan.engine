// downloads.h says what this is.

#include "lan/downloads.h"

#include <map>
#include <memory>

#include "base/memory/raw_ptr.h"
#include "base/scoped_multi_source_observation.h"
#include "base/supports_user_data.h"
#include "chrome/browser/browser_process.h"
#include "chrome/browser/profiles/profile.h"
#include "chrome/browser/profiles/profile_manager.h"
#include "chrome/browser/profiles/profile_manager_observer.h"
#include "chrome/browser/profiles/profile_observer.h"
#include "components/download/public/common/download_item.h"
#include "content/public/browser/download_manager.h"
#include "lan/download_hold.h"

namespace lan {
namespace {

// On a download that was already over when Chrome made its item (one from the profile's history).
const char kFromHistory[] = "lan.download_from_history";

// A download's id in Lan (DownloadId), on its item until Chrome deletes it: after OnDownloadRemoved.
const char kDownloadId[] = "lan.download_id";
struct DownloadIdData : base::SupportsUserData::Data {
  explicit DownloadIdData(uint32_t id) : id(id) {}
  const uint32_t id;
};

class Downloads : public ProfileManagerObserver,
                  public ProfileObserver,
                  public content::DownloadManager::Observer,
                  public download::DownloadItem::Observer {
 public:
  void Start(DownloadUpdated updated) {
    updated_ = updated;
    manager_ = g_browser_process->profile_manager();
    manager_->AddObserver(this);
    for (Profile* profile : manager_->GetLoadedProfiles()) {
      Watch(profile);
      for (Profile* off_the_record : profile->GetAllOffTheRecordProfiles()) {
        WatchManager(off_the_record);
      }
    }
  }

  bool Control(uint32_t id, DownloadControl control) {
    for (auto& [manager, profile] : managers_) {
      download::DownloadItem* item = Find(manager, id);
      if (!item || item->GetState() != download::DownloadItem::IN_PROGRESS) {
        continue;
      }
      switch (control) {
        case DownloadControl::kPause:
          item->Pause();
          break;
        case DownloadControl::kResume:
          item->Resume(/*user_resume=*/true);
          break;
        case DownloadControl::kCancel:
          item->Cancel(/*user_cancel=*/true);
          break;
        case DownloadControl::kKeep:
          return KeepHeld(item);
        case DownloadControl::kDiscard:
          return DiscardHeld(item);
      }
      return true;
    }
    return false;
  }

  // ProfileManagerObserver:
  void OnProfileAdded(Profile* profile) override { Watch(profile); }
  void OnProfileManagerDestroying() override {
    profiles_.RemoveAllObservations();
    // The manager being destroyed: g_browser_process no longer returns it.
    manager_->RemoveObserver(this);
    manager_ = nullptr;
  }

  // ProfileObserver:
  void OnOffTheRecordProfileCreated(Profile* off_the_record) override { WatchManager(off_the_record); }
  void OnProfileWillBeDestroyed(Profile* profile) override {
    if (profiles_.IsObservingSource(profile)) {
      profiles_.RemoveObservation(profile);
    }
  }

  // content::DownloadManager::Observer:
  void OnDownloadCreated(content::DownloadManager* manager, download::DownloadItem* item) override {
    // A transient download is Chrome's own (the download service's model and component fetches), never
    // the user's: Chrome's download UI skips it (DownloadItemModel::ShouldNotifyUI), and Lan listed it with
    // the profile's last page, a row that may never finish (#491). Transient is set when the item is made.
    if (item->IsTransient()) {
      return;
    }
    item->AddObserver(this);
    // Chrome makes an item for every download in the profile's history as it starts, already finished: they
    // aren't downloads of this session, and every one ran Lan's download flight (a profile with a hundred of them
    // hung the app at launch). A new download starts in progress; an old one stays quiet until it runs again
    // (resumed), and then reports through OnDownloadUpdated.
    if (item->GetState() == download::DownloadItem::IN_PROGRESS) {
      updated_(item, /*removed=*/false);
    } else {
      item->SetUserData(kFromHistory, std::make_unique<base::SupportsUserData::Data>());
    }
  }
  void ManagerGoingDown(content::DownloadManager* manager) override {
    manager->RemoveObserver(this);
    managers_.erase(manager);
  }

  // download::DownloadItem::Observer:
  // An old download changes without running again when Chrome finds its file gone (an extension's
  // chrome.downloads.search or chrome://downloads makes it check every finished file): Lan took that for a
  // download that had just finished, and added the file to its own list again at every launch (GitHub #519).
  void OnDownloadUpdated(download::DownloadItem* item) override {
    if (item->GetUserData(kFromHistory)) {
      if (item->GetState() != download::DownloadItem::IN_PROGRESS) {
        return;
      }
      item->RemoveUserData(kFromHistory);
    }
    updated_(item, /*removed=*/false);
  }
  // A download leaves Chrome's list when an extension erases it (chrome.downloads.erase: Free Download Manager's
  // cancels and erases each download it takes over) or chrome://downloads' Remove takes it out. Lan heard only the
  // cancel, and kept a "Cancelled" row for the rest of the session (GitHub #1382). Chrome deletes the item right
  // after its observers hear this. One from the profile's history was never reported, so its removal isn't either.
  void OnDownloadRemoved(download::DownloadItem* item) override {
    if (item->GetUserData(kFromHistory)) {
      return;
    }
    updated_(item, /*removed=*/true);
  }
  void OnDownloadDestroyed(download::DownloadItem* item) override { item->RemoveObserver(this); }

 private:
  // The manager's download with that DownloadId.
  static download::DownloadItem* Find(content::DownloadManager* manager, uint32_t id) {
    content::DownloadManager::DownloadVector items;
    manager->GetAllDownloads(&items);
    for (download::DownloadItem* item : items) {
      auto* data = static_cast<DownloadIdData*>(item->GetUserData(kDownloadId));
      if (data && data->id == id) {
        return item;
      }
    }
    return nullptr;
  }

  void Watch(Profile* profile) {
    if (!profiles_.IsObservingSource(profile)) {
      profiles_.AddObservation(profile);
    }
    WatchManager(profile);
  }

  void WatchManager(Profile* profile) {
    // The System profile (Chrome's profile picker loads it) has no download service, and its manager can't be made:
    // BrowserContext::GetDownloadManager asks the missing service for its delegate and crashed Lan (0.1.64,
    // crash-system-profile-downloads). Nothing downloads there, as in Chrome, whose download code never asks it.
    if (profile->IsSystemProfile()) {
      return;
    }
    content::DownloadManager* manager = profile->GetDownloadManager();
    if (!manager || managers_.count(manager)) {
      return;
    }
    managers_[manager] = profile;
    manager->AddObserver(this);
  }

  DownloadUpdated updated_ = nullptr;
  raw_ptr<ProfileManager> manager_ = nullptr;
  base::ScopedMultiSourceObservation<Profile, ProfileObserver> profiles_{this};
  std::map<content::DownloadManager*, Profile*> managers_;
};

Downloads& TheDownloads() {
  static auto* downloads = new Downloads();
  return *downloads;
}

}  // namespace

void StartDownloads(DownloadUpdated updated) {
  TheDownloads().Start(updated);
}

uint32_t DownloadId(download::DownloadItem* item) {
  // From 1: 0 is no download. WebKit's downloads count from 0x70000000 (WebKitBrowser.swift).
  static uint32_t last_id = 0;
  auto* data = static_cast<DownloadIdData*>(item->GetUserData(kDownloadId));
  if (!data) {
    auto made = std::make_unique<DownloadIdData>(++last_id);
    data = made.get();
    item->SetUserData(kDownloadId, std::move(made));
  }
  return data->id;
}

bool ControlDownload(uint32_t id, DownloadControl control) {
  return TheDownloads().Control(id, control);
}

}  // namespace lan
