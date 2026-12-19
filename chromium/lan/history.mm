// history.h says what this is.

#include "lan/history.h"

#include <algorithm>
#include <atomic>
#include <memory>
#include <string>

#include "base/files/file_path.h"
#include "base/location.h"
#include "base/memory/ref_counted_delete_on_sequence.h"
#include "base/no_destructor.h"
#include "base/strings/sys_string_conversions.h"
#include "base/task/cancelable_task_tracker.h"
#include "base/task/sequenced_task_runner.h"
#include "base/time/time.h"
#include "chrome/browser/history/history_service_factory.h"
#include "chrome/browser/profiles/profile.h"
#include "components/history/core/browser/history_backend.h"
#include "components/history/core/browser/history_database.h"
#include "components/history/core/browser/history_db_task.h"
#include "components/history/core/browser/history_service.h"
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
    if (rows.size() > max_count_) {
      rows.resize(max_count_);
    }
    rows_ = std::move(rows);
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

}  // namespace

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
  service->DeleteURLs({page});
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
