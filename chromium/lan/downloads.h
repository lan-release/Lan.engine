// Every profile's downloads, for the bridge: each change of each download, and pause, resume and cancel by id
// (LanEngine.h's browser:didUpdateDownload: and +controlDownload:action:).
#ifndef LAN_DOWNLOADS_H_
#define LAN_DOWNLOADS_H_

#include <cstdint>

namespace download {
class DownloadItem;
}

namespace lan {

// `removed`: Chrome is dropping the download from its list (an extension's chrome.downloads.erase, chrome://downloads'
// Remove); the item is deleted right after (GitHub #1382).
using DownloadUpdated = void (*)(download::DownloadItem* item, bool removed);

// Once Chrome is up: watches the downloads of every profile loaded now and later, off the record too.
void StartDownloads(DownloadUpdated updated);

enum class DownloadControl { kPause, kResume, kCancel };
// False when no download in progress has that id.
bool ControlDownload(uint32_t id, DownloadControl control);

}  // namespace lan

#endif  // LAN_DOWNLOADS_H_
