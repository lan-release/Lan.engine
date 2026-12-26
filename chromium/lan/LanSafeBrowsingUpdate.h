// Delay a relaunch update only when the Safe Browsing lists are present and fresh.
// Chromium calls this from safe-browsing-launch-update.patch.
#pragma once

#include <stdint.h>

// How long apart updates are, and how fresh lists must be for a launch to skip its own update.
static const int64_t kLanSafeBrowsingUpdateEveryMs = 24LL * 60 * 60 * 1000;

// The wait before the first update after a launch, in milliseconds. `launchDelayMs` is Chrome's own (1-5 minutes),
// `nowMs` and `lastUpdateMs` are milliseconds since 1970; `lastUpdateMs` is 0 when no update is known. An unknown
// update, or one after `nowMs` (the clock went back), can't be trusted, so the launch updates as Chrome does. So does
// a launch with a list that has nothing to check against (`listMissing`: a store just reset after a bad checksum, or
// one that never updated), as the time says nothing about it.
static inline int64_t LanSafeBrowsingFirstUpdateDelayMs(int64_t launchDelayMs, int64_t nowMs, int64_t lastUpdateMs,
                                                        int listMissing) {
  if (listMissing || lastUpdateMs <= 0 || lastUpdateMs > nowMs) {
    return launchDelayMs;
  }
  int64_t rest = kLanSafeBrowsingUpdateEveryMs - (nowMs - lastUpdateMs);
  return rest > launchDelayMs ? rest : launchDelayMs;
}
