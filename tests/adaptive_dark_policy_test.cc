#include <cassert>
#include <string>
#include "adaptive_dark_policy.h"

using namespace lan::adaptive_dark;

int main() {
  // Scheme coverage.
  assert(CoversScheme("http"));
  assert(CoversScheme("https"));
  assert(CoversScheme("file"));
  assert(!CoversScheme("chrome"));
  assert(!CoversScheme("chrome-extension"));
  assert(!CoversScheme("lan"));
  assert(!CoversScheme("about"));

  // Host validation and caps.
  assert(IsValidHost("example.com"));
  assert(IsValidHost("[::1]"));
  assert(!IsValidHost(""));
  assert(!IsValidHost("bad host"));
  assert(!IsValidHost("bad/host"));
  assert(!IsValidHost(std::string(kMaxHostBytes + 1, 'a')));
  assert(IsValidHost(std::string(kMaxHostBytes, 'a')));

  // Default policy: never adapts.
  Policy p;
  assert(!Adapts(p, "https", "example.com"));

  // Dark + everywhere: adapts http/https/file, not internal schemes.
  p.dark = true;
  p.everywhere = true;
  assert(Adapts(p, "https", "example.com"));
  assert(Adapts(p, "http", "example.com"));
  assert(Adapts(p, "file", ""));
  assert(!Adapts(p, "chrome", "settings"));
  assert(!Adapts(p, "chrome-extension", "abcdef"));

  // Light mode disables everything regardless of everywhere or per-site true.
  p.sites["forced.example"] = true;
  p.dark = false;
  assert(!Adapts(p, "https", "example.com"));
  assert(!Adapts(p, "https", "forced.example"));

  // Exact site overrides beat everywhere both ways.
  p.dark = true;
  p.everywhere = true;
  p.sites["light.example"] = false;
  assert(!Adapts(p, "https", "light.example"));
  assert(Adapts(p, "https", "other.example"));

  p.everywhere = false;
  assert(Adapts(p, "https", "forced.example"));
  assert(!Adapts(p, "https", "other.example"));

  // Subdomain light hosts match domain and subdomains, not lookalikes.
  p.everywhere = true;
  p.light_subdomain_hosts.push_back("news.example");
  assert(!Adapts(p, "https", "news.example"));
  assert(!Adapts(p, "https", "sub.news.example"));
  assert(Adapts(p, "https", "notnews.example"));
  // Exact override beats subdomain light host.
  p.sites["sub.news.example"] = true;
  assert(Adapts(p, "https", "sub.news.example"));

  // Site cap enforcement.
  Policy full;
  for (size_t i = 0; i < kMaxSites; ++i) {
    std::string h = "s" + std::to_string(i) + ".example";
    assert(TakesSite(full, h));
    full.sites.emplace(h, true);
  }
  assert(!TakesSite(full, "overflow.example"));

  return 0;
}
