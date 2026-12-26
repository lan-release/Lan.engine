// Shared extensions (GitHub discussion #595): an extension Lan's Settings ▸ Extensions keeps in every profile, or
// every one the person left it in. Lan decides which; Chrome keeps it installed there (a ManagementPolicy provider:
// chrome://extensions has no Remove for it, chrome.management.uninstall and the Web Store's "Remove from Chrome"
// are refused) and chrome://extensions says it is managed by Lan (patches/extension-managed-by-lan.patch).
#ifndef LAN_MANAGED_EXTENSIONS_H_
#define LAN_MANAGED_EXTENSIONS_H_

#include <map>
#include <set>
#include <string>

class Profile;

namespace lan {

// Profile folder name ("Default", "Profile <id>") → the extension IDs Lan manages there. Replaces the whole map;
// profiles that load later take theirs as they load.
void SetManagedExtensions(std::map<std::string, std::set<std::string>> ids_by_profile);

// A profile loaded (lan/profile_prefs.mm): its management policy asks Lan from now on.
void WatchManagedExtensions(Profile* profile);

// Whether Lan manages `extension_id` in `profile`.
bool IsManagedExtension(const Profile* profile, const std::string& extension_id);

// A shared extension whose data is one profile's (discussion #595's follow-up): `home`, the profile folder it was set
// up in, and the folders that use its chrome.storage (home among them).
struct SharedStorage {
  std::string home;
  std::set<std::string> profiles;
};

// Extension ID → its shared storage. Replaces the whole map. Sets the storage hooks (patches/extension-shared-storage.patch).
void SetSharedExtensionStorage(std::map<std::string, SharedStorage> by_extension);

// The source and the disabled Remove button on chrome://extensions (#2608).
void SetManagedExtensionText(std::string title, std::string hint);

}  // namespace lan

#endif  // LAN_MANAGED_EXTENSIONS_H_
