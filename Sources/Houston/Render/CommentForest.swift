// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// The rules that turn `commentForest.trees`, GraphQL's flat depth-first list
/// of comments and `MoreComments` stubs, into the entries a legacy thread or
/// `/api/morechildren` reply shows (`spec/endpoints/comments.md` "Building
/// the tree", `spec/endpoints/morechildren.md` "Reply"):
///
/// 1. `parse`: reads each entry and recovers a `DeletedComment`'s missing ID
///    from its first child;
/// 2. `resolveDepths`: derives every depth from the parent chain, never from
///    the reply's own `depth`;
/// 3. `cropped` (single-thread reads only): keeps the focused comment, its
///    nearest ancestors and its replies, renumbered from 0;
/// 4. `pruned`: leaves out reply-less tombstones and folds everything at
///    depth 10 or more into deep-thread stubs.
///
/// `CommentRenderer` then renders the entries.
enum CommentForest {
    struct Failure: Error {
        var reason: String
    }

    enum Kind: String {
        /// A live `Comment`.
        case comment = "c"
        /// A `DeletedComment`, or a `Comment` with `isRemoved: true`.
        case tombstone = "t"
        /// A `MoreComments` stub.
        case more = "m"
        /// A deep-thread stub ("Continue thread…"), made by `pruned`.
        case deep = "d"
    }

    struct Entry {
        var kind: Kind
        /// The comment node, or the `more` object; empty for a deep stub.
        var payload: JSONObject
        /// A comment's fullname: its own, or the one recovered for a
        /// `DeletedComment` without one. Nil for stubs, and for a tombstone
        /// whose ID can't be recovered.
        var id: String?
        /// The entry's `parentId`; nil directly under the post.
        var parentID: String?
        /// The reply's own `depth`: a cross-check on first pages, and what ID
        /// recovery compares. Never rendered.
        var replyDepth: Int
        /// The depth derived from the parent chain; 0 until `resolveDepths`.
        var depth = 0

        /// For `state`, between the rounds of a single-thread read.
        var json: JSONObject {
            ["k": kind.rawValue, "n": payload, "i": JSON.orNull(id), "p": JSON.orNull(parentID), "r": replyDepth,
             "d": depth]
        }

        init(kind: Kind, payload: JSONObject, id: String?, parentID: String?, replyDepth: Int, depth: Int = 0) {
            self.kind = kind
            self.payload = payload
            self.id = id
            self.parentID = parentID
            self.replyDepth = replyDepth
            self.depth = depth
        }

        init?(json: Any?) {
            guard let object = JSON.object(json), let kind = JSON.string(object["k"]).flatMap(Kind.init),
                  let payload = JSON.object(object["n"]), let replyDepth = JSON.int(object["r"]),
                  let depth = JSON.int(object["d"])
            else { return nil }
            self.init(kind: kind, payload: payload, id: JSON.string(object["i"]), parentID: JSON.string(object["p"]),
                      replyDepth: replyDepth, depth: depth)
        }
    }

    /// Legacy shows comments down to depth 9; everything from this depth on
    /// is a deep-thread stub (`spec/things.md` "Deep-thread stubs").
    static let depthLimit = 10

    // MARK: - 1. Parse

    /// Reads a `trees` list. An entry that is neither a comment nor a stub, or
    /// a node of an unknown type, is a `Failure` (the API changed).
    static func parse(_ trees: [Any]) throws -> [Entry] {
        var entries: [Entry] = []
        entries.reserveCapacity(trees.count)
        for raw in trees {
            guard let tree = JSON.object(raw), let depth = JSON.int(tree["depth"]) else {
                throw Failure(reason: "a tree entry without a depth")
            }
            let parentID: String?
            if JSON.isNull(tree["parentId"]) {
                parentID = nil
            } else if let parent = JSON.string(tree["parentId"]) {
                parentID = parent
            } else {
                throw Failure(reason: "a tree entry's parentId isn't a string")
            }
            if let node = JSON.object(tree["node"]) {
                let id = JSON.string(node["id"])
                switch JSON.string(node["__typename"]) {
                case "Comment":
                    guard let id = id, id.hasPrefix("t1_") else { throw Failure(reason: "a comment without a t1_ id") }
                    let removed = JSON.bool(node["isRemoved"]) == true
                    entries.append(Entry(kind: removed ? .tombstone : .comment, payload: node, id: id,
                                         parentID: parentID, replyDepth: depth))
                case "DeletedComment":
                    // iOS sends its `id`; Android's is recovered below.
                    entries.append(Entry(kind: .tombstone, payload: node, id: id.flatMap { $0.hasPrefix("t1_") ? $0 : nil },
                                         parentID: parentID, replyDepth: depth))
                case let other:
                    throw Failure(reason: "a comment node of type \(other ?? "nil")")
                }
            } else if let more = JSON.object(tree["more"]) {
                entries.append(Entry(kind: .more, payload: more, id: nil, parentID: parentID, replyDepth: depth))
            } else {
                throw Failure(reason: "a tree entry with neither a node nor a more")
            }
        }

        // A tombstone without an ID takes it from the next entry when that is
        // one level deeper: its first child (a reply, or the reply stub),
        // whose `parentId` is the tombstone (`spec/things.md` "`DeletedComment`").
        // An ID another entry already has isn't the tombstone's.
        var known = Set(entries.compactMap(\.id))
        for index in entries.indices where entries[index].kind == .tombstone && entries[index].id == nil {
            guard index + 1 < entries.count else { continue }
            let next = entries[index + 1]
            if next.replyDepth == entries[index].replyDepth + 1, let parent = next.parentID, parent.hasPrefix("t1_"),
               known.insert(parent).inserted {
                entries[index].id = parent
            }
        }
        return entries
    }

    // MARK: - 2. Depths

    /// Where a load-more reply hangs: the stub's parent (a comment's fullname,
    /// or the post's for a top-level stub) and the stub's own depth, which is
    /// the depth of the entries directly under that parent.
    struct Base {
        var parent: String
        var depth: Int
    }

    /// Sets every entry's `depth` from its parent: 0 under the post,
    /// otherwise the parent's depth + 1, where the parent is an earlier entry
    /// of this list or, in a load-more reply, the stub's parent. An entry
    /// whose parent is neither is a `Failure`.
    static func resolveDepths(_ entries: inout [Entry], post: String, base: Base? = nil) throws {
        var depths: [String: Int] = [:]
        for index in entries.indices {
            let depth: Int
            if let parent = entries[index].parentID, parent != post {
                if let parentDepth = depths[parent] {
                    depth = parentDepth + 1
                } else if let base = base, base.parent == parent {
                    depth = base.depth
                } else {
                    throw Failure(reason: "a tree entry's parent \(parent) isn't in the reply")
                }
            } else {
                depth = 0
            }
            entries[index].depth = depth
            if let id = entries[index].id { depths[id] = depth }
        }
    }

    // MARK: - 3. Single thread

    /// The index of the focused comment (`spec/endpoints/comments.md` "Single
    /// thread", step 1): the entry whose ID, its own or recovered, is
    /// `comment`. Failing that, a `DeletedComment` that is entry 0, at depth 0
    /// and without a recoverable ID is the focus, and takes `comment` as its
    /// ID. Nil when no entry is the focus.
    static func focus(_ entries: inout [Entry], comment: String) -> Int? {
        if let index = entries.firstIndex(where: { $0.id == comment && $0.kind != .more }) { return index }
        if let first = entries.first, first.kind == .tombstone, first.id == nil, first.replyDepth == 0,
           first.parentID == nil, JSON.string(first.payload["__typename"]) == "DeletedComment" {
            entries[0].id = comment
            return 0
        }
        return nil
    }

    /// Step 2 and 3: the focus's `context` nearest ancestors, the focus, and
    /// every entry whose parent chain reaches the focus, with depths
    /// renumbered so the top ancestor kept is at 0. Returns the kept entries
    /// and the focus's index among them.
    static func cropped(_ entries: [Entry], focus: Int, context: Int) -> (entries: [Entry], focus: Int) {
        var indexByID: [String: Int] = [:]
        for (index, entry) in entries.enumerated() {
            if let id = entry.id, entry.kind != .more { indexByID[id] = index }
        }
        // The ancestors, nearest first.
        var keep: Set<Int> = [focus]
        var top = focus
        var remaining = context
        while remaining > 0, let parent = entries[top].parentID.flatMap({ indexByID[$0] }), !keep.contains(parent) {
            keep.insert(parent)
            top = parent
            remaining -= 1
        }
        // The focus's subtree: parents come before their children in the list.
        var subtree: Set<String> = []
        if let id = entries[focus].id { subtree.insert(id) }
        for (index, entry) in entries.enumerated() where index != focus {
            guard let parent = entry.parentID, subtree.contains(parent) else { continue }
            keep.insert(index)
            if let id = entry.id, entry.kind != .more { subtree.insert(id) }
        }

        let shift = entries[top].depth
        var kept: [Entry] = []
        var focusIndex = 0
        for (index, entry) in entries.enumerated() where keep.contains(index) {
            if index == focus { focusIndex = kept.count }
            var entry = entry
            entry.depth -= shift
            kept.append(entry)
        }
        return (kept, focusIndex)
    }

    // MARK: - 4. Prune

    /// Applies the tombstone rule and the depth limit:
    ///
    /// - a tombstone with no reply left under it is dropped, as is one whose
    ///   ID couldn't be recovered (`spec/README.md` "Deleted and removed
    ///   content"); the entry at `focus`, a focused tombstone, is kept;
    /// - every entry at depth 10 or more is dropped, and its depth-9 ancestor
    ///   gets one deep-thread stub where the first of them was
    ///   (`spec/things.md` "Deep-thread stubs").
    static func pruned(_ entries: [Entry], focus: Int? = nil) -> [Entry] {
        // Children follow their parents, so walking backwards sees every
        // reply before the comment it's under.
        var keep = [Bool](repeating: true, count: entries.count)
        var hasReply: Set<String> = []
        for index in entries.indices.reversed() {
            let entry = entries[index]
            if entry.kind == .tombstone, index != focus {
                guard let id = entry.id, hasReply.contains(id) else {
                    keep[index] = false
                    continue
                }
            }
            if let parent = entry.parentID { hasReply.insert(parent) }
        }

        var result: [Entry] = []
        var deepParents: Set<String> = []
        for (index, entry) in entries.enumerated() where keep[index] {
            guard entry.depth >= depthLimit else {
                result.append(entry)
                continue
            }
            // Entries deeper than the limit are under one at the limit, whose
            // parent already has its stub.
            guard entry.depth == depthLimit, let parent = entry.parentID, deepParents.insert(parent).inserted
            else { continue }
            result.append(Entry(kind: .deep, payload: [:], id: nil, parentID: parent, replyDepth: entry.replyDepth,
                                depth: depthLimit))
        }
        return result
    }
}
