// history.h says what this is.

#include "lan/history.h"

#include <algorithm>
#include <atomic>
#include <map>
#include <memory>
#include <set>
#include <string>
#include <utility>

#include "base/files/file_path.h"
#include "base/location.h"
#include "base/memory/raw_ptr.h"
#include "base/memory/ref_counted_delete_on_sequence.h"
#include "base/no_destructor.h"
#include "base/scoped_observation.h"
#include "base/strings/sys_string_conversions.h"
#include "base/task/cancelable_task_tracker.h"
#include "base/task/sequenced_task_runner.h"
#include "base/time/time.h"
#include "chrome/browser/browser_process.h"
#include "chrome/browser/history/history_service_factory.h"
#include "chrome/browser/profiles/profile.h"
#include "chrome/browser/profiles/profile_manager.h"
#include "chrome/browser/profiles/profile_manager_observer.h"
#include "components/history/core/browser/history_backend.h"
#include "components/history/core/browser/history_database.h"
#include "components/history/core/browser/history_db_task.h"
#include "components/history/core/browser/history_service.h"
#include "components/history/core/browser/history_service_observer.h"
#include "components/history/core/browser/history_types.h"
#include "components/history/core/browser/url_row.h"
#include "components/keyed_service/core/service_access_type.h"
#include "components/query_parser/query_parser.h"
#include "sql/database.h"
#include "sql/statement.h"
#include "ui/base/page_transition_types.h"
#include "url/gurl.h"

namespace lan {
namespace {

// Each keystroke starts a search; one that a newer search overtook before the history thread reached it skips
// the scan, so fast typing doesn't queue a scan of the whole history per letter.
std::atomic<uint64_t> g_latest_search{0};

base::CancelableTaskTracker& Tracker() {
  static base::NoDestructor<base::CancelableTaskTracker> tracker;
  return *tracker;
}

// Runs on the history thread: the matching URL rows only (QueryHistory also reads every visit of every match,
// which on a long history and a short word takes seconds).
class SearchTask : public history::HistoryDBTask {
 public:
  SearchTask(std::u16string text, size_t max_count, uint64_t search, HistorySearchDone done)
      : text_(std::move(text)), max_count_(max_count), search_(search), done_([done copy]) {}

  bool RunOnDBThread(history::HistoryBackend* backend, history::HistoryDatabase* db) override {
    if (!db || search_ != g_latest_search.load()) {
      return true;
    }
    history::URLRows rows =
        db->GetTextMatchesWithAlgorithm(text_, query_parser::MatchingAlgorithm::ALWAYS_PREFIX_SEARCH);
    std::sort(rows.begin(), rows.end(), [](const history::URLRow& a, const history::URLRow& b) {
      return a.last_visit() > b.last_visit();
    });
    for (history::URLRow& row : rows) {
      if (rows_.size() >= max_count_) {
        break;
      }
      if (!SendsOn(db, row.id())) {
        rows_.push_back(std::move(row));
      }
    }
    return true;
  }

  void DoneRunOnMainThread() override {
    NSMutableArray<NSDictionary<NSString*, id>*>* out = [NSMutableArray arrayWithCapacity:rows_.size()];
    for (const history::URLRow& row : rows_) {
      [out addObject:@{
        @"url" : base::SysUTF8ToNSString(row.url().spec()),
        @"title" : base::SysUTF16ToNSString(row.title()),
        @"visitCount" : @(row.visit_count()),
        @"typedCount" : @(row.typed_count()),
        @"lastVisit" : @(row.last_visit().InSecondsFSinceUnixEpoch()),
      }];
    }
    done_(out);
  }

 private:
  // Whether `url` mostly sent its visitor on (a link wrapper, a server's 301 or 302, a script's location.replace):
  // Chromium keeps a row for every address of such a chain and marks the visit it ended on, the only one
  // chrome://history lists. A script's hop whose page sends no referrer has two visits, one of them marked (AddPage can't
  // tie them together), so half is enough. The latest visits say it, so a page visited thousands of times costs no more.
  // A row with no visits left stays: nothing says it was a redirect.
  static bool SendsOn(history::HistoryDatabase* db, history::URLID url) {
    constexpr int kLatestVisits = 20;
    history::VisitVector visits;
    if (!db->GetMostRecentVisitsForURL(url, kLatestVisits, history::VisitQuery404sPolicy::kInclude404s, &visits) ||
        visits.empty()) {
      return false;
    }
    const auto passed = std::ranges::count_if(visits, [](const history::VisitRow& visit) {
      return !(visit.transition & ui::PAGE_TRANSITION_CHAIN_END);
    });
    return passed * 2 >= static_cast<ptrdiff_t>(visits.size());
  }
  const std::u16string text_;
  const size_t max_count_;
  const uint64_t search_;
  HistorySearchDone done_;
  history::URLRows rows_;
};

// Chromium deletes HistoryDBTasks on their originating (UI) thread, even when canceled.
// Both the SQLite statement and its connection must be released on the history sequence.
class ImportSource : public base::RefCountedDeleteOnSequence<ImportSource> {
 public:
  ImportSource() : RefCountedDeleteOnSequence(base::SequencedTaskRunner::GetCurrentDefault()) {}

  sql::Database database{sql::DatabaseOptions().set_read_only(true).set_exclusive_locking(false),
                         sql::Database::Tag("FirefoxImporter")};
  sql::Statement rows;

 private:
  friend class base::RefCountedDeleteOnSequence<ImportSource>;
  friend class base::DeleteHelper<ImportSource>;
  ~ImportSource() = default;
};

class ImportTask : public history::HistoryDBTask {
 public:
  ImportTask(base::FilePath database, std::string query, HistoryImportDone done)
      : database_(std::move(database)), query_(std::move(query)), done_([done copy]) {}

  bool RunOnDBThread(history::HistoryBackend* backend, history::HistoryDatabase* db) override {
    auto finish = [&](NSInteger result) {
      source_.reset();
      if (db && added_ > 0) {
        // HistoryBackend owns the open transaction. An empty batch schedules its commit without
        // applying the normal importer's age cutoff or creating a second visit for each URL.
        backend->AddPagesWithDetails({}, history::SOURCE_FIREFOX_IMPORTED);
      }
      added_ = result;
      return true;
    };
    if (!db) {
      return finish(-1);
    }
    if (!source_) {
      source_ = base::MakeRefCounted<ImportSource>();
      if (!source_->database.Open(database_)) {
        return finish(-1);
      }
      source_->rows.Assign(source_->database.GetReadonlyStatement(query_));
      if (!source_->rows.is_valid() || source_->rows.ColumnCount() != 5) {
        return finish(-1);
      }
    }
    sql::Statement& rows = source_->rows;
    // Yield between batches so a command-bar search can run before a large import finishes.
    constexpr int kBatch = 500;
    for (int i = 0; i < kBatch; ++i) {
      if (!rows.Step()) {
        return finish(rows.Succeeded() ? added_ : -1);
      }
      GURL url(rows.ColumnStringView(0));
      int64_t last = rows.ColumnInt64(4);
      if (!url.is_valid() || !url.SchemeIsHTTPOrHTTPS() || last <= 0) {
        continue;
      }
      history::URLRow known;
      if (db->GetRowForURL(url, &known)) {
        continue;
      }
      base::Time visited = base::Time::FromDeltaSinceWindowsEpoch(base::Microseconds(last));
      history::URLRow row(url);
      row.set_title(rows.ColumnString16(1));
      row.set_visit_count(std::max(1, rows.ColumnInt(2)));
      row.set_typed_count(std::max(0, rows.ColumnInt(3)));
      row.set_last_visit(visited);
      history::URLID id = db->AddURL(row);
      if (!id) {
        return finish(-2);
      }
      // As in HistoryBackend::AddPagesWithDetails, make one visit at the last visit time.
      history::VisitRow visit(id, visited, /*arg_referring_visit=*/0,
                              ui::PageTransitionFromInt(ui::PAGE_TRANSITION_LINK | ui::PAGE_TRANSITION_CHAIN_START |
                                                        ui::PAGE_TRANSITION_CHAIN_END),
                              /*arg_segment_id=*/0, /*arg_incremented_omnibox_typed_score=*/false,
                              /*arg_opener_visit=*/0);
      visit.source = history::SOURCE_FIREFOX_IMPORTED;
      if (!db->AddVisit(&visit)) {
        // The visit may already exist if writing its source failed.
        if (visit.visit_id != history::kInvalidVisitID) {
          db->DeleteVisit(visit);
        }
        db->DeleteURLRow(id);
        return finish(-2);
      }
      ++added_;
    }
    return false;
  }

  void DoneRunOnMainThread() override { done_(added_); }

 private:
  const base::FilePath database_;
  const std::string query_;
  HistoryImportDone done_;
  scoped_refptr<ImportSource> source_;
  NSInteger added_ = 0;
};

// Runs on the history thread after the deletion that was just told, whose last step writes it (HistoryBackend's Commit):
// the app reads the file to see what is left.
class WrittenTask : public history::HistoryDBTask {
 public:
  explicit WrittenTask(void (^written)(void)) : written_([written copy]) {}
  bool RunOnDBThread(history::HistoryBackend* backend, history::HistoryDatabase* db) override { return true; }
  void DoneRunOnMainThread() override { written_(); }

 private:
  void (^written_)(void);
};

// The pages DeleteHistoryURL is deleting. Lan has forgotten them already, and keeps their archived tabs, which it wouldn't
// if it were told as of anyone else's deletion.
std::multiset<std::pair<history::HistoryService*, GURL>>& OwnDeletions() {
  static base::NoDestructor<std::multiset<std::pair<history::HistoryService*, GURL>>> pages;
  return *pages;
}

class Deletions : public history::HistoryServiceObserver {
 public:
  Deletions(history::HistoryService* service, NSString* path, HistoryDeletionTold told) : path_([path copy]), told_(told) {
    watch_.Observe(service);
  }

  void OnHistoryDeletions(history::HistoryService* service, const history::DeletionInfo& info) override {
    if (info.is_from_expiration() || info.deletion_reason() == history::DeletionInfo::Reason::kDeleteAllForeignVisits) {
      return;
    }
    const bool timed = info.time_range().IsValid();
    if (!timed && info.deleted_rows().size() == 1 && OwnDeletions().contains({service, info.deleted_rows()[0].url()})) {
      return;
    }
    NSDate* begin = timed ? Date(info.time_range().begin()) : nil;
    NSDate* end = timed ? Date(info.time_range().end()) : nil;
    NSMutableArray<NSString*>* only = info.restrict_urls() ? [NSMutableArray array] : nil;
    if (info.restrict_urls()) {
      for (const GURL& url : *info.restrict_urls()) {
        [only addObject:base::SysUTF8ToNSString(url.spec())];
      }
    }
    NSMutableArray<NSString*>* deleted = [NSMutableArray array];
    // Undefined when all of it went.
    if (!info.IsAllHistory()) {
      for (const history::URLRow& row : info.deleted_rows()) {
        [deleted addObject:base::SysUTF8ToNSString(row.url().spec())];
      }
    }
    HistoryDeletionTold told = told_;
    NSString* path = path_;
    service->ScheduleDBTask(FROM_HERE, std::make_unique<WrittenTask>(^{
                              told(path, timed, begin, end, only, deleted);
                            }),
                            &Tracker());
  }
  void HistoryServiceBeingDeleted(history::HistoryService*) override { watch_.Reset(); }

 private:
  // Nil for no limit.
  static NSDate* Date(base::Time time) {
    return time.is_null() || time.is_min() || time.is_max() ? nil
                                                            : [NSDate dateWithTimeIntervalSince1970:time.InSecondsFSinceUnixEpoch()];
  }

  NSString* const path_;
  HistoryDeletionTold told_;
  base::ScopedObservation<history::HistoryService, history::HistoryServiceObserver> watch_{this};
};

class DeletionsWatch : public ProfileManagerObserver {
 public:
  void Start(HistoryDeletionTold told) {
    told_ = [told copy];
    profiles_.clear();
    if (!manager_) {
      manager_ = g_browser_process->profile_manager();
      manager_->AddObserver(this);
    }
    for (Profile* profile : manager_->GetLoadedProfiles()) {
      Watch(profile);
    }
  }

  // ProfileManagerObserver:
  void OnProfileAdded(Profile* profile) override { Watch(profile); }
  void OnProfileManagerDestroying() override {
    manager_->RemoveObserver(this);
    manager_ = nullptr;
    profiles_.clear();
  }

 private:
  void Watch(Profile* profile) {
    if (!profile || !profile->IsRegularProfile()) {
      return;
    }
    if (history::HistoryService* service = HistoryServiceFactory::GetForProfile(profile, ServiceAccessType::EXPLICIT_ACCESS)) {
      NSString* path = profile->GetBaseName().value() == "Default" ? nil : base::SysUTF8ToNSString(profile->GetPath().value());
      profiles_[profile->GetPath()] = std::make_unique<Deletions>(service, path, told_);
    }
  }

  HistoryDeletionTold told_ = nil;
  // Set from Start() until the manager goes.
  raw_ptr<ProfileManager> manager_ = nullptr;
  std::map<base::FilePath, std::unique_ptr<Deletions>> profiles_;
};

}  // namespace

void WatchHistoryDeletions(HistoryDeletionTold told) {
  static base::NoDestructor<DeletionsWatch> watch;
  watch->Start(told);
}

void SearchHistory(Profile* profile, NSString* text, NSInteger max_count, HistorySearchDone done) {
  HistorySearchDone answer = [done copy];
  history::HistoryService* service =
      profile ? HistoryServiceFactory::GetForProfile(profile, ServiceAccessType::EXPLICIT_ACCESS) : nullptr;
  std::u16string query = base::SysNSStringToUTF16(text ?: @"");
  if (!service || query.empty() || max_count <= 0) {
    answer(@[]);
    return;
  }
  uint64_t search = ++g_latest_search;
  service->ScheduleDBTask(FROM_HERE,
                          std::make_unique<SearchTask>(std::move(query), static_cast<size_t>(max_count), search, answer),
                          &Tracker());
}

bool DeleteHistoryURL(Profile* profile, NSString* url) {
  history::HistoryService* service =
      profile ? HistoryServiceFactory::GetForProfile(profile, ServiceAccessType::EXPLICIT_ACCESS) : nullptr;
  GURL page(base::SysNSStringToUTF8(url ?: @""));
  if (!service || !page.is_valid()) {
    return false;
  }
  // Told of before the task that follows it on the history thread is done.
  const auto own = OwnDeletions().emplace(service, page);
  service->DeleteURLs({page});
  service->ScheduleDBTask(FROM_HERE, std::make_unique<WrittenTask>(^{
                            OwnDeletions().erase(own);
                          }),
                          &Tracker());
  return true;
}

void ImportHistory(Profile* profile, NSString* database, NSString* query, HistoryImportDone done) {
  history::HistoryService* service =
      profile ? HistoryServiceFactory::GetForProfile(profile, ServiceAccessType::EXPLICIT_ACCESS) : nullptr;
  if (!service || database.length == 0 || query.length == 0) {
    done(-1);
    return;
  }
  service->ScheduleDBTask(
      FROM_HERE,
      std::make_unique<ImportTask>(base::FilePath(base::SysNSStringToUTF8(database)), base::SysNSStringToUTF8(query), done),
      &Tracker());
}

}  // namespace lan
