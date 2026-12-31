// What Chromium holds a download for once it has all its bytes, and the two answers to it (GitHub #3051): Chromium keeps
// the file under its temporary name, in progress, until someone keeps or removes it. tests/test_download_hold.py.
#ifndef LAN_DOWNLOAD_HOLD_H_
#define LAN_DOWNLOAD_HOLD_H_

#include "components/download/public/common/download_danger_type.h"
#include "components/download/public/common/download_item.h"

namespace lan {

// LanEngine.h's LanDownloadHold, value for value.
enum class DownloadHold { kNone = 0, kInsecure = 1, kDangerous = 2, kBlocked = 3 };

// Dangerous goes before insecure when a file is both: the row says the worse one, and Keep answers only what it said.
inline DownloadHold HoldOn(const download::DownloadItem* item) {
  if (item->GetState() != download::DownloadItem::IN_PROGRESS || !item->AllDataSaved()) {
    return DownloadHold::kNone;
  }
  if (item->IsDangerous()) {
    switch (item->GetDangerType()) {
      // A policy's: Chrome's downloads page offers no Keep for these.
      case download::DOWNLOAD_DANGER_TYPE_BLOCKED_PASSWORD_PROTECTED:
      case download::DOWNLOAD_DANGER_TYPE_BLOCKED_TOO_LARGE:
      case download::DOWNLOAD_DANGER_TYPE_BLOCKED_SCAN_FAILED:
      case download::DOWNLOAD_DANGER_TYPE_SENSITIVE_CONTENT_BLOCK:
      case download::DOWNLOAD_DANGER_TYPE_FORCE_SAVE_TO_GDRIVE:
      case download::DOWNLOAD_DANGER_TYPE_FORCE_SAVE_TO_ONEDRIVE:
        return DownloadHold::kBlocked;
      default:
        return DownloadHold::kDangerous;
    }
  }
  return item->IsInsecure() ? DownloadHold::kInsecure : DownloadHold::kNone;
}

// Keep clears the one hold HoldOn names; another may remain. False when there is nothing to keep. The item may be
// finished, or gone, afterwards.
inline bool KeepHeld(download::DownloadItem* item) {
  switch (HoldOn(item)) {
    case DownloadHold::kInsecure:
      item->ValidateInsecureDownload();
      return true;
    case DownloadHold::kDangerous:
      item->ValidateDangerousDownload();
      return true;
    default:
      return false;
  }
}

// Remove, as Chrome's Discard does: the temporary file is deleted, and the item leaves Chrome's list and is gone.
inline bool DiscardHeld(download::DownloadItem* item) {
  if (HoldOn(item) == DownloadHold::kNone) {
    return false;
  }
  item->Remove();
  return true;
}

}  // namespace lan

#endif  // LAN_DOWNLOAD_HOLD_H_
