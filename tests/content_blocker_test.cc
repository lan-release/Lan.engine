// Edge-case equivalence and multi-threaded sanitizer stress tests for chromium/lan/LanContentBlocker.h.
#include <atomic>
#include <cassert>
#include <cstdio>
#include <cstdlib>
#include <string>
#include <string_view>
#include <thread>
#include <vector>

#include "LanContentBlocker.h"

namespace {

void Expect(bool cond, const char* msg) {
    if (!cond) {
        std::fprintf(stderr, "FAIL: %s\n", msg);
        std::exit(1);
    }
}

void TestEdgeCases() {
    lan_blocker::Enabled().store(false);
    lan_blocker::Publish(new lan_blocker::DomainSet());
    lan_blocker::SetPausedHosts({});
    Expect(!lan_blocker::IsActive(), "disabled and empty is inactive");
    Expect(lan_blocker::Count() == 0, "empty list has count 0");
    Expect(!lan_blocker::ShouldBlockHosts("ads.doubleclick.net", "news.example.com"),
           "disabled blocker never blocks");

    lan_blocker::Enabled().store(true);
    Expect(!lan_blocker::IsActive(), "enabled with 0 domains stays inactive");

    const char* list =
        "# comment line\n"
        "   \n"
        "0.0.0.0 doubleclick.net\n"
        "127.0.0.1 TRACKER.EXAMPLE.ORG. # inline comment\n"
        "events.reddit.com\n"
        "metrics.bbc.co.uk\n"
        "localhost\n"
        "com\n";
    lan_blocker::Publish(lan_blocker::ParseList(list));
    Expect(lan_blocker::IsActive(), "enabled with domains is active");
    Expect(lan_blocker::Count() == 4, "localhost and bare TLD are ignored");

    // Exact host, subdomains, unrelated suffix, bare TLD, trailing dot, uppercase.
    Expect(lan_blocker::ShouldBlockHosts("doubleclick.net", "news.example.com"), "exact host blocks");
    Expect(lan_blocker::ShouldBlockHosts("a.b.doubleclick.net", "news.example.com"), "deep subdomain blocks");
    Expect(!lan_blocker::ShouldBlockHosts("notdoubleclick.net", "news.example.com"), "partial suffix does not block");
    Expect(!lan_blocker::ShouldBlockHosts("com", "news.example.com"), "bare TLD never blocks");
    Expect(lan_blocker::ShouldBlockHosts("SUB.TRACKER.EXAMPLE.ORG.", "NEWS.SITE.COM."),
           "uppercase and trailing dots normalize");

    // First-party matching including co.uk second-level domains.
    Expect(!lan_blocker::ShouldBlockHosts("events.reddit.com", "www.reddit.com"), "same site is first-party");
    Expect(lan_blocker::ShouldBlockHosts("events.reddit.com", "news.example.com"), "cross site blocks");
    Expect(!lan_blocker::ShouldBlockHosts("metrics.bbc.co.uk", "www.bbc.co.uk"), "co.uk same site is first-party");
    Expect(lan_blocker::ShouldBlockHosts("metrics.bbc.co.uk", "www.other.co.uk"), "co.uk other site blocks");

    // Empty hosts, IP literals, IPv6 page host.
    Expect(!lan_blocker::ShouldBlockHosts("", "news.example.com"), "empty request never blocks");
    Expect(!lan_blocker::ShouldBlockHosts("doubleclick.net", ""), "empty page never blocks");
    Expect(!lan_blocker::ShouldBlockHosts("1.2.3.4", "news.example.com"), "IPv4 request never blocks");
    Expect(!lan_blocker::ShouldBlockHosts("[::1]", "news.example.com"), "IPv6 request never blocks");
    Expect(lan_blocker::ShouldBlockHosts("doubleclick.net", "[::1]"), "IPv6 page still blocks listed host");

    // WebHost parsing: scheme, port, userinfo, IPv6, non-web schemes.
    Expect(lan_blocker::WebHost("HTTPS://User:Pass@Ads.DoubleClick.Net:443/p?q=1#f") == "ads.doubleclick.net",
           "WebHost strips userinfo, port, path and lowercases");
    Expect(lan_blocker::WebHost("WSS://Tracker.Example.Org:8443/ws") == "tracker.example.org",
           "WebHost accepts wss");
    Expect(lan_blocker::WebHost("http://[::1]:8080/test") == "[::1]", "WebHost preserves IPv6 literal");
    Expect(lan_blocker::WebHost("chrome-extension://abcdef/page.html").empty(), "WebHost rejects extension scheme");
    Expect(lan_blocker::WebHost("file:///tmp/index.html").empty(), "WebHost rejects file scheme");
    Expect(lan_blocker::WebHost("data:text/html,hi").empty(), "WebHost rejects data scheme");

    // Paused hosts preserve domains and allow paused page only.
    lan_blocker::SetPausedHosts({"news.example.com"});
    Expect(lan_blocker::Count() == 4, "SetPausedHosts keeps domain count");
    Expect(!lan_blocker::ShouldBlockHosts("ads.doubleclick.net", "news.example.com"), "paused page is not blocked");
    Expect(lan_blocker::ShouldBlockHosts("ads.doubleclick.net", "other.example.com"), "unpaused page still blocks");

    // Live swap to empty and back to populated.
    lan_blocker::Publish(new lan_blocker::DomainSet());
    Expect(!lan_blocker::IsActive() && lan_blocker::Count() == 0, "empty swap deactivates blocker");
    Expect(!lan_blocker::ShouldBlockHosts("ads.doubleclick.net", "other.example.com"), "empty swap stops blocking");
    lan_blocker::Publish(lan_blocker::ParseList("doubleclick.net\n"));
    Expect(lan_blocker::IsActive() && lan_blocker::Count() == 1, "re-publish reactivates blocker");
    Expect(lan_blocker::ShouldBlockHosts("ads.doubleclick.net", "other.example.com"), "re-publish blocks again");
}

void TestConcurrentSwapAndReads() {
    lan_blocker::Enabled().store(true);
    lan_blocker::SetPausedHosts({});
    lan_blocker::Publish(lan_blocker::ParseList("doubleclick.net\ntracker.example.org\n"));

    std::atomic<bool> stop{false};
    std::vector<std::thread> readers;
    readers.reserve(4);
    for (int t = 0; t < 4; ++t) {
        readers.emplace_back([&, t] {
            while (!stop.load(std::memory_order_relaxed)) {
                bool a = lan_blocker::ShouldBlockHosts("sub.doubleclick.net", "news.example.com");
                bool b = lan_blocker::ShouldBlockHosts("SAFE.EXAMPLE.COM.", "news.example.com");
                bool c = lan_blocker::ShouldBlock("tracker.example.org", "other.site.com");
                Expect(!b, "unlisted host must never block during concurrent swap");
                (void)a;
                (void)c;
                if ((t & 1) == 0) {
                    (void)lan_blocker::Count();
                    (void)lan_blocker::IsActive();
                }
            }
        });
    }

    for (int i = 0; i < 200; ++i) {
        if (i % 5 == 0) {
            lan_blocker::Publish(new lan_blocker::DomainSet());
        } else {
            lan_blocker::Publish(lan_blocker::ParseList(
                "doubleclick.net\ntracker.example.org\nads.partner.net\n"));
        }
        if (i % 7 == 0) {
            lan_blocker::SetPausedHosts({"news.example.com"});
        } else if (i % 7 == 3) {
            lan_blocker::SetPausedHosts({});
        }
    }

    stop.store(true, std::memory_order_relaxed);
    for (auto& r : readers) r.join();
}

}  // namespace

int main() {
    TestEdgeCases();
    TestConcurrentSwapAndReads();
    std::printf("Content blocker stress and edge-case tests passed\n");
    return 0;
}
