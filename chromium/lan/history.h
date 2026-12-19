// A profile's Chromium history searched for the command bar, as Arc's searchHistory asks the profile's
// HistoryService (GitHub #730): ⌘T finds every page the profile has, not only the newest few thousand.
#ifndef LAN_HISTORY_H_
#define LAN_HISTORY_H_

#import <Foundation/Foundation.h>

class Profile;

namespace lan {

// Every page of `profile`'s history whose title or address has a word starting with each word of `text`
// (Chrome's History page search, every word a prefix), the most recently visited first, at most `max_count`.
// Each row: url, title, visitCount, typedCount, lastVisit (seconds since 1970). On the main queue; empty when
// the profile has no history service, or when a newer search started before this one reached the database.
using HistorySearchDone = void (^)(NSArray<NSDictionary<NSString*, id>*>* rows);
void SearchHistory(Profile* profile, NSString* text, NSInteger max_count, HistorySearchDone done);

// Deletes the page at `url` from `profile`'s history, all its visits, as Arc's command bar does for Delete
// Suggestion (GitHub #779) and Chrome's omnibox for a deleted history row (HistoryService::DeleteURLs). NO when
// the profile has no history service or `url` isn't a valid address.
bool DeleteHistoryURL(Profile* profile, NSString* url);

// Read the app's SQLite copy in batches (#1726, #1761). The query returns URL, title, visit count,
// typed count and last visit (microseconds since 1601), newest first. Existing URLs stay untouched so
// a file left over at quit can be resumed. On the main queue, report the number added, -1 for an
// unreadable source or missing history, or -2 to keep the file for a later attempt.
using HistoryImportDone = void (^)(NSInteger added);
void ImportHistory(Profile* profile, NSString* database, NSString* query, HistoryImportDone done);

}  // namespace lan

#endif  // LAN_HISTORY_H_
