#!/usr/bin/env python3
"""Test download_hold.h (#3051) with a stand-in DownloadItem.

Lan.app's download-held scenarios exercise real downloads with the built engine.
"""
import os
import pathlib
import re
import subprocess
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]
ENGINE = ROOT / "chromium/lan"
HEADER = ENGINE / "LanEngine.h"

DANGER = r'''
#pragma once
namespace download {
enum DownloadDangerType {
  DOWNLOAD_DANGER_TYPE_NOT_DANGEROUS,
  DOWNLOAD_DANGER_TYPE_DANGEROUS_FILE,
  DOWNLOAD_DANGER_TYPE_USER_VALIDATED,
  DOWNLOAD_DANGER_TYPE_BLOCKED_PASSWORD_PROTECTED,
  DOWNLOAD_DANGER_TYPE_BLOCKED_TOO_LARGE,
  DOWNLOAD_DANGER_TYPE_SENSITIVE_CONTENT_BLOCK,
  DOWNLOAD_DANGER_TYPE_BLOCKED_SCAN_FAILED,
  DOWNLOAD_DANGER_TYPE_FORCE_SAVE_TO_GDRIVE,
  DOWNLOAD_DANGER_TYPE_FORCE_SAVE_TO_ONEDRIVE,
};
}
'''

# As download_item_impl.cc has them: each Validate clears its own hold only, and fails a DCHECK without one.
ITEM = r'''
#pragma once
#include <cassert>
#include "download_danger_type.h"
namespace download {
struct DownloadItem {
  enum DownloadState { IN_PROGRESS, COMPLETE, CANCELLED, INTERRUPTED };
  DownloadState state = IN_PROGRESS;
  bool saved = true, insecure = false, removed = false;
  DownloadDangerType danger = DOWNLOAD_DANGER_TYPE_NOT_DANGEROUS;
  DownloadState GetState() const { return state; }
  bool AllDataSaved() const { return saved; }
  bool IsInsecure() const { return insecure; }
  bool IsDangerous() const {
    return danger != DOWNLOAD_DANGER_TYPE_NOT_DANGEROUS && danger != DOWNLOAD_DANGER_TYPE_USER_VALIDATED;
  }
  DownloadDangerType GetDangerType() const { return danger; }
  void ValidateInsecureDownload() { assert(IsInsecure()); insecure = false; Finish(); }
  void ValidateDangerousDownload() { assert(IsDangerous()); danger = DOWNLOAD_DANGER_TYPE_USER_VALIDATED; Finish(); }
  void Remove() { state = CANCELLED; removed = true; }
  void Finish() { if (!IsInsecure() && !IsDangerous()) state = COMPLETE; }
};
}
'''

MAIN = r'''
#include "download_hold.h"
#undef NDEBUG
#include <cassert>
using namespace lan;
using download::DownloadItem;

int main() {
  DownloadItem plain;
  assert(HoldOn(&plain) == DownloadHold::kNone);
  assert(!KeepHeld(&plain) && !DiscardHeld(&plain) && !plain.removed);

  DownloadItem insecure;
  insecure.insecure = true;
  insecure.saved = false;  // its bytes still arrive: it runs
  assert(HoldOn(&insecure) == DownloadHold::kNone && !KeepHeld(&insecure));
  insecure.saved = true;
  assert(HoldOn(&insecure) == DownloadHold::kInsecure);
  assert(KeepHeld(&insecure) && insecure.state == DownloadItem::COMPLETE);
  assert(HoldOn(&insecure) == DownloadHold::kNone);

  // Both: the dangerous one is said and kept first, and the insecure one still holds the file.
  DownloadItem both;
  both.insecure = true;
  both.danger = download::DOWNLOAD_DANGER_TYPE_DANGEROUS_FILE;
  assert(HoldOn(&both) == DownloadHold::kDangerous);
  assert(KeepHeld(&both) && both.state == DownloadItem::IN_PROGRESS);
  assert(HoldOn(&both) == DownloadHold::kInsecure);
  assert(KeepHeld(&both) && both.state == DownloadItem::COMPLETE);

  for (int t = download::DOWNLOAD_DANGER_TYPE_BLOCKED_PASSWORD_PROTECTED;
       t <= download::DOWNLOAD_DANGER_TYPE_FORCE_SAVE_TO_ONEDRIVE; ++t) {
    DownloadItem blocked;
    blocked.danger = static_cast<download::DownloadDangerType>(t);
    assert(HoldOn(&blocked) == DownloadHold::kBlocked);
    assert(!KeepHeld(&blocked) && blocked.state == DownloadItem::IN_PROGRESS);
    assert(DiscardHeld(&blocked) && blocked.removed);
  }

  DownloadItem over;
  over.insecure = true;
  over.state = DownloadItem::CANCELLED;
  assert(HoldOn(&over) == DownloadHold::kNone && !DiscardHeld(&over));
}
'''


class DownloadHoldTests(unittest.TestCase):
    def test_holds_and_answers(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = pathlib.Path(tmp)
            public = tmp / "components/download/public/common"
            public.mkdir(parents=True)
            (public / "download_danger_type.h").write_text(DANGER)
            (public / "download_item.h").write_text(ITEM)
            (tmp / "main.cc").write_text(MAIN)
            subprocess.run([
                os.environ.get("CXX", "c++"), "-std=c++20", "-Wall", "-Wextra", "-Werror",
                "-I", str(tmp), "-I", str(ENGINE), str(tmp / "main.cc"), "-o", str(tmp / "main"),
            ], check=True)
            subprocess.run([str(tmp / "main")], check=True, timeout=30)

    def test_values_match_the_header(self):
        """bridge.mm casts one enum to the other."""
        ours = re.search(r"enum class DownloadHold \{(.*?)\}", (ENGINE / "download_hold.h").read_text()).group(1)
        theirs = re.search(r"typedef NS_ENUM\(NSInteger, LanDownloadHold\) \{(.*?)\};", HEADER.read_text(), re.S).group(1)
        self.assertEqual(dict(re.findall(r"k(\w+) = (\d)", ours)), dict(re.findall(r"LanDownloadHold(\w+) = (\d)", theirs)))


if __name__ == "__main__":
    unittest.main()
