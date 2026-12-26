#include "LanSafeBrowsingUpdate.h"

#include <cassert>
#include <cstdint>

int main() {
  constexpr int64_t minute = 60000;
  constexpr int64_t hour = 60 * minute;
  constexpr int64_t now = 1797000000000;
  constexpr int64_t launch = 3 * minute;
  auto delay = [](int64_t last, bool missing = false) {
    return LanSafeBrowsingFirstUpdateDelayMs(launch, now, last, missing);
  };

  assert(delay(now) == 24 * hour);
  assert(delay(now - hour) == 23 * hour);
  assert(delay(now - 24 * hour + minute) == launch);
  assert(delay(now - 24 * hour) == launch);
  assert(delay(now - 30 * 24 * hour) == launch);
  assert(delay(0) == launch);
  assert(delay(-1) == launch);
  assert(delay(now + minute) == launch);
  assert(delay(now - hour, true) == launch);
}
