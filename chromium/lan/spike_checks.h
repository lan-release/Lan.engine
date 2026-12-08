// With --lan-spike, the browser runs the embedding checks after startup.
// Each check prints "LAN-SPIKE PASS|FAIL <check>". The process quits after the last check.
#ifndef LAN_SPIKE_CHECKS_H_
#define LAN_SPIKE_CHECKS_H_

#include <memory>

class ChromeBrowserMainExtraParts;

namespace lan {

std::unique_ptr<ChromeBrowserMainExtraParts> MakeSpikeParts();

}  // namespace lan

#endif  // LAN_SPIKE_CHECKS_H_
