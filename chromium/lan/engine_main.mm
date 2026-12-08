// LanEngineMain installs the embedder's startup hooks and calls Chromium's ChromeMain.

#include <memory>
#include <string>
#include <vector>

#include "base/command_line.h"
#include "chrome/browser/chrome_browser_main_extra_parts.h"
#include "chrome/browser/lan_engine_hooks.h"
#include "lan/bridge.h"
#include "lan/spike_checks.h"

extern "C" int ChromeMain(int argc, const char** argv);

namespace {

// Lan's part of the browser process's start-up: the app's ready blocks once Chrome is up, and the engine
// test's checks when it runs (--lan-spike).
class LanParts : public ChromeBrowserMainExtraParts {
 public:
  void PostBrowserStart() override {
    lan::RunReadyBlocks();
    spike_->PostBrowserStart();
  }
  void PostMainMessageLoopRun() override { lan::StopBridge(); }

 private:
  std::unique_ptr<ChromeBrowserMainExtraParts> spike_ = lan::MakeSpikeParts();
};

std::unique_ptr<ChromeBrowserMainExtraParts> MakeLanParts() {
  return std::make_unique<LanParts>();
}

// Features Lan always runs with, added to the browser's --enable-features (Chromium reads only one).
// AperitifHelpers: the helper apps that link the framework at launch, so its 12 MB __DATA_CONST stays
// clean in every page, GPU and utility process. Off by default in Chromium 156.
constexpr char kLanFeatures[] = "AperitifHelpers";

}  // namespace

extern "C" __attribute__((visibility("default"))) int LanEngineMain(int argc, const char** argv) {
  lan::g_extra_parts_factory = &MakeLanParts;
  // Live for the whole process (Chromium keeps argv); never freed.
  auto& args = *new std::vector<std::string>(argv, argv + argc);
  const std::string prefix = "--enable-features=";
  bool merged = false;
  for (std::string& arg : args) {
    if (arg.rfind(prefix, 0) == 0) {
      arg += std::string(arg.size() > prefix.size() ? "," : "") + kLanFeatures;
      merged = true;
    }
  }
  if (!merged) {
    args.push_back(prefix + kLanFeatures);
  }
  auto& pointers = *new std::vector<const char*>();
  for (const std::string& arg : args) {
    pointers.push_back(arg.c_str());
  }
  // The placeholder +[LanApplication load] made goes; Chrome reads this one.
  if (base::CommandLine::InitializedForCurrentProcess()) {
    base::CommandLine::Reset();
  }
  return ChromeMain(static_cast<int>(pointers.size()), pointers.data());
}
