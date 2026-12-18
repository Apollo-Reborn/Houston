// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Houston's in-memory store of GraphQL data that later legacy requests may
/// reuse (`spec/README.md` "Store and cache").
///
/// - Every entry belongs to one account (the request's `account` string) and
///   never answers another account's request.
/// - Each table has a lifetime; an entry is fresh until `fetchedAt + lifetime`.
/// - Tables share size caps by group (posts, comments, keys), counted across
///   all accounts; past a cap the least recently used entries go first.
/// - Nothing is written to disk.
///
/// Thread-safe: the tweak may call Houston from any thread.
final class Store {
    /// A kind of stored entry. Later endpoints add cases here.
    enum Table: String, CaseIterable {
        /// Post nodes from `FeedPostDetailsByIds` and `PostInfoById`, keyed by fullname.
        case posts
        /// Subreddit nodes from `SubredditsForNames`, keyed by lowercased name.
        /// `/r/<sub>/about.json` fills and reads it; the post renderer reads
        /// it for a deleted post's `subreddit_type`.
        case subreddits
        /// Subreddits' 256 px icons from `FetchStructuredStyleAndWidgets`,
        /// keyed by lowercased name, each as `{"id": "t5_…", "icon": "…"}`.
        /// `/r/<sub>/about.json` fills and reads it. Kept apart from
        /// `subreddits` because a node there may come without one
        /// (`spec/README.md` "Store and cache").
        case subredditIcons
        /// Comments from `PostComments` pages (thread, load-more and focused),
        /// as rendered legacy `data` objects on their own (`replies: ""`, no
        /// `depth`), keyed by fullname. No thread is ever built from them
        /// (`spec/README.md` "Store and cache").
        case comments
        /// What a rendered `more` stub's load-more needs, keyed by the stub's
        /// `id` (`hz-<key>`); `spec/endpoints/morechildren.md` "The stub's key".
        /// Its 30 minutes run from the key's creation or last use: a use
        /// stores the key again.
        case commentStubKeys
        /// A feed's posts fetched past a legacy page, with the cursor that
        /// continues after them, keyed by the feed and the page's `after`
        /// (`spec/endpoints/subreddit-listing.md` step 5).
        case feedLeftovers
        /// Feed walks' pages, each keyed by the feed and the `after` the page
        /// handed out, as its leftovers are: the post IDs the page returned,
        /// its walk's navigation session, the `after` it was asked with and
        /// the `after` of the stored page it continued. Beside them, one
        /// entry per feed: the `after` of the page that feed stored last,
        /// which a request with no `after` removes
        /// (`spec/endpoints/subreddit-listing.md` "The walk's returned IDs").
        /// A walk's IDs and session are found by `after`, never by the feed
        /// alone, so the same feed open in two views is two walks that
        /// share nothing. A page's lifetime runs from when it went out, and
        /// reading it doesn't extend it.
        case feedWalks

        var lifetime: TimeInterval {
            switch self {
            case .posts: return 30
            case .subreddits: return 10 * 60
            case .subredditIcons: return 10 * 60
            case .comments: return 5 * 60
            case .commentStubKeys: return 30 * 60
            case .feedLeftovers: return 2 * 60
            case .feedWalks: return 10 * 60
            }
        }

        /// The fullname prefix of the entities this table holds, for
        /// `forget(_:account:)`; nil for a table of keys, pages or tokens.
        var entityPrefix: String? {
            switch self {
            case .posts: return "t3_"
            case .subreddits, .subredditIcons: return "t5_"
            case .comments: return "t1_"
            case .commentStubKeys: return nil
            case .feedLeftovers, .feedWalks: return nil
            }
        }

        /// Whether entries are keyed by fullname. Otherwise `forget` finds an
        /// entity by its stored node's `id` (subreddits are keyed by name).
        var keyedByFullname: Bool {
            switch self {
            case .posts: return true
            case .subreddits, .subredditIcons: return false
            case .comments: return true
            case .commentStubKeys: return false
            case .feedLeftovers, .feedWalks: return false
            }
        }

        var capGroup: CapGroup {
            switch self {
            case .posts: return .posts
            case .subreddits, .subredditIcons: return .other
            case .comments: return .comments
            case .commentStubKeys: return .keys
            case .feedLeftovers, .feedWalks: return .keys
            }
        }
    }

    /// Tables that share a size cap.
    enum CapGroup: CaseIterable {
        case posts
        case comments
        /// Stub keys, feed walks' stored pages and listing tokens.
        case keys
        /// Small tables (subreddits, users, accounts) that the spec gives no cap.
        case other

        var defaultCap: Int {
            switch self {
            case .posts: return 2_000
            case .comments: return 5_000
            case .keys: return 5_000
            case .other: return 2_000
            }
        }
    }

    struct Entry {
        var value: Any
        var fetchedAt: TimeInterval
        var lastUse: UInt64
    }

    private struct Key: Hashable {
        var table: Table
        var account: String
        var key: String
    }

    /// The store the public entry points use.
    static let shared = Store()

    private let lock = NSLock()
    private var entries: [Key: Entry] = [:]
    private var counts: [CapGroup: Int] = [:]
    private var useCounter: UInt64 = 0
    private let caps: [CapGroup: Int]

    init(caps: [CapGroup: Int] = [:]) {
        var all: [CapGroup: Int] = [:]
        for group in CapGroup.allCases { all[group] = caps[group] ?? group.defaultCap }
        self.caps = all
    }

    /// The value stored under `key`, if it's still fresh at `now`. A hit
    /// counts as a use for the size cap. A stale entry is removed.
    func fresh(_ table: Table, account: String, key: String, now: TimeInterval) -> Any? {
        lock.lock()
        defer { lock.unlock() }
        let storeKey = Key(table: table, account: account, key: key)
        guard var entry = entries[storeKey] else { return nil }
        guard now < entry.fetchedAt + table.lifetime else {
            remove(storeKey)
            return nil
        }
        useCounter += 1
        entry.lastUse = useCounter
        entries[storeKey] = entry
        return entry.value
    }

    /// Stores `value`, replacing any earlier entry, fetched at `now`.
    func put(_ table: Table, account: String, key: String, value: Any, now: TimeInterval) {
        lock.lock()
        defer { lock.unlock() }
        let storeKey = Key(table: table, account: account, key: key)
        useCounter += 1
        if entries[storeKey] == nil { counts[table.capGroup, default: 0] += 1 }
        entries[storeKey] = Entry(value: value, fetchedAt: now, lastUse: useCounter)
        evictIfNeeded(table.capGroup)
    }

    /// Removes one entry.
    func remove(_ table: Table, account: String, key: String) {
        lock.lock()
        defer { lock.unlock() }
        remove(Key(table: table, account: account, key: key))
    }

    /// Removes everything stored for `account`.
    func clear(account: String) {
        lock.lock()
        defer { lock.unlock() }
        for key in entries.keys where key.account == account { remove(key) }
    }

    /// Removes the entities `fullnames` name from `account`'s store: posts
    /// (`t3_`), comments (`t1_`, once a table holds them) and subreddits
    /// (`t5_`), with their stored icons. Fullnames that aren't stored or
    /// have another prefix are ignored, and tables of keys, pages and tokens
    /// are never touched.
    func forget(_ fullnames: [String], account: String) {
        lock.lock()
        defer { lock.unlock() }
        var byID: [Table: Set<String>] = [:]
        for name in fullnames {
            for table in Table.allCases where table.entityPrefix.map(name.hasPrefix) ?? false {
                if table.keyedByFullname {
                    remove(Key(table: table, account: account, key: name))
                } else {
                    byID[table, default: []].insert(name)
                }
            }
        }
        guard !byID.isEmpty else { return }
        for (key, entry) in entries where key.account == account {
            guard let wanted = byID[key.table], let id = JSON.string(JSON.path(entry.value, "id")),
                  wanted.contains(id) else { continue }
            remove(key)
        }
    }

    /// Removes everything.
    func clearAll() {
        lock.lock()
        defer { lock.unlock() }
        entries.removeAll()
        counts.removeAll()
    }

    /// The number of entries in a cap group, for tests.
    func count(_ group: CapGroup) -> Int {
        lock.lock()
        defer { lock.unlock() }
        return counts[group] ?? 0
    }

    // MARK: - Private (called with the lock held)

    private func remove(_ key: Key) {
        if entries.removeValue(forKey: key) != nil {
            counts[key.table.capGroup, default: 1] -= 1
        }
    }

    private func evictIfNeeded(_ group: CapGroup) {
        let cap = caps[group] ?? group.defaultCap
        let count = counts[group] ?? 0
        guard count > cap else { return }
        // Evict down to 90% of the cap at once, so a run of inserts past the
        // cap doesn't sort the table every time.
        let target = max(cap - cap / 10, 0)
        let victims = entries
            .filter { $0.key.table.capGroup == group }
            .sorted { $0.value.lastUse < $1.value.lastUse }
            .prefix(count - target)
        for victim in victims { remove(victim.key) }
    }
}
