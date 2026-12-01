// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
@testable import Houston
import XCTest

/// The `/api/info.json` planner and the engine's round handling, with
/// hand-made replies built from fixture post nodes.
final class APIInfoPlannerTests: XCTestCase {
    /// Live post nodes from `api-info/replay-desktop-web`, by fullname.
    private var nodes: [String: [String: Any]] = [:]
    private var ids: [String] = []

    override func setUpWithError() throws {
        let fixture = try Fixture("api-info/replay-desktop-web")
        nodes = fixture.postNodes("FeedPostDetailsByIds")
        ids = (fixture.calls.first { $0.operation == "FeedPostDetailsByIds" }?.variables["ids"] as? [String]) ?? []
        XCTAssertEqual(ids.count, 10)
    }

    private func batchReply(_ ids: [String]) -> StepReply {
        .json(["data": ["postsInfoByIds": ids.map { nodes[$0] as Any? ?? NSNull() }]])
    }

    private func reply(for step: EmittedStep) -> StepReply {
        if step.operation == "FeedPostDetailsByIds" { return batchReply(step.variables["ids"] as! [String]) }
        let id = step.variables["id"] as! String
        return .json(["data": ["postInfoById": nodes[id] as Any? ?? NSNull()]])
    }

    private func childIDs(_ output: NSDictionary) -> [String] {
        let data = (output.replyBody as? [String: Any])?["data"] as? [String: Any]
        return ((data?["children"] as? [[String: Any]]) ?? []).map { "t3_" + (($0["data"] as! [String: Any])["id"] as! String) }
    }

    // MARK: - Request validation

    func testEmptyOrMissingIDRepliesWithEmptyListing() {
        for query in [[:], ["id": ""], ["raw_json": "1"], ["id": "", "raw_json": "1", "api_type": "json"]]
            as [[String: String]] {
            var driver = Driver()
            let output = driver.run(query: query) { _ in XCTFail("no call expected"); return .json([:]) }
            XCTAssertEqual(output.kind, "reply")
            XCTAssertEqual(childIDs(output), [])
            let data = (output.replyBody as? [String: Any])?["data"] as? [String: Any]
            XCTAssertEqual(data?["dist"] as? Int, 0)
            XCTAssertTrue(data?["after"] is NSNull)
        }
    }

    /// Subreddit and URL lookups decline, with or without `id`. Apollo sends
    /// `sr_name=<subreddit>&raw_json=1`, with no `id`, to look up a subreddit.
    func testSubredditAndURLLookupsAreUnsupported() {
        let queries: [[String: String]] = [
            ["sr_name": "pics", "raw_json": "1"],
            ["sr_name": "pics", "id": ids[0]],
            ["url": "https://example.com/a", "raw_json": "1"],
            ["url": "https://example.com/a", "id": ids[0], "raw_json": "1"],
        ]
        for query in queries {
            var driver = Driver()
            let output = driver.run(query: query) { _ in XCTFail("no call expected"); return .json([:]) }
            XCTAssertEqual(output.kind, "decline", "\(query)")
            XCTAssertEqual(output.code, "unsupported", "\(query)")
        }
    }

    /// Without IDs, any parameter besides `id`, `raw_json` and `api_type` may
    /// be another kind of lookup, so it declines rather than replying empty.
    func testOtherParameterWithoutIDsIsUnsupported() {
        for query in [["limit": "1"], ["id": "", "count": "1", "raw_json": "1"]] as [[String: String]] {
            var driver = Driver()
            let output = driver.run(query: query) { _ in XCTFail("no call expected"); return .json([:]) }
            XCTAssertEqual(output.code, "unsupported", "\(query)")
        }
    }

    /// Apollo sends `api_type=json` with its ID lookups.
    func testAPITypeWithIDsIsAccepted() {
        var driver = Driver()
        let output = driver.run(query: ["id": ids[0], "raw_json": "1", "api_type": "json"]) { self.reply(for: $0) }
        XCTAssertEqual(output.kind, "reply")
        XCTAssertEqual(childIDs(output), [ids[0]])
    }

    // MARK: - Subreddit IDs

    private func subredditNode(_ id: String, name: String? = nil) -> [String: Any] {
        ["__typename": "Subreddit", "id": id, "name": name ?? "sub_" + id.dropFirst(3), "isSubscribed": false,
         "subscribersCount": 5, "styles": NSNull()]
    }

    private func subredditReply(_ step: EmittedStep) -> StepReply {
        let ids = step.variables["ids"] as! [String]
        return .json(["data": ["subredditsInfoByIds": ids.map { subredditNode($0) }]])
    }

    func testMixedKindsDecline() {
        for query in ["t3_abc,t5_abc", "t5_abc,t3_abc", "t5_abc,t1_abc"] {
            var driver = Driver()
            let output = driver.run(query: ["id": query]) { _ in XCTFail("no call expected"); return .json([:]) }
            XCTAssertEqual(output.code, "unsupported", query)
        }
    }

    /// Comment IDs decline, alone or with posts, until there's an HTML renderer.
    func testCommentIDsDecline() {
        for query in ["t1_abc", "t1_abc,t1_def", "t3_abc,t1_abc"] {
            var driver = Driver()
            let output = driver.run(query: ["id": query, "raw_json": "1", "api_type": "json"]) { _ in
                XCTFail("no call expected"); return .json([:])
            }
            XCTAssertEqual(output.code, "unsupported", query)
        }
    }

    func testSubredditIDsMustBePlain() {
        for bad in ["t5_ABC", "t5_", "t5_a,,t5_b", "t5_a,", " t5_a"] {
            var driver = Driver()
            let output = driver.run(query: ["id": bad]) { _ in XCTFail("no call expected"); return .json([:]) }
            XCTAssertEqual(output.code, "unsupported", bad)
        }
    }

    /// One `SubredditsInfoByIds` with the IDs once each, in request order; the
    /// reply follows the request, with duplicates at their first position.
    func testSubredditDuplicatesFetchedOnce() throws {
        var driver = Driver()
        let output = driver.run(query: ["id": "t5_b,t5_a,t5_b,t5_c,t5_a", "api_type": "json", "raw_json": "1"]) {
            self.subredditReply($0)
        }
        XCTAssertEqual(driver.rounds.map { $0.map(\.operation) }, [["SubredditsInfoByIds"]])
        XCTAssertEqual(driver.rounds[0].first?.variables["ids"] as? [String], ["t5_b", "t5_a", "t5_c"])
        let children = try XCTUnwrap((output.replyBody as? [String: Any]).flatMap { ($0["data"] as? [String: Any])?["children"] }
            as? [[String: Any]])
        XCTAssertEqual(children.map { $0["kind"] as? String }, ["t5", "t5", "t5"])
        XCTAssertEqual(children.map { ($0["data"] as? [String: Any])?["name"] as? String }, ["t5_b", "t5_a", "t5_c"])
    }

    func testOver100SubredditIDsDecline() {
        let many = (0..<101).map { "t5_s\($0)" }
        var driver = Driver()
        var output = driver.run(query: ["id": many.joined(separator: ",")]) { _ in XCTFail("no call expected"); return .json([:]) }
        XCTAssertEqual(output.code, "unsupported")

        // 100 after duplicates are removed is fine.
        let hundred = Array(many.prefix(100))
        output = driver.run(query: ["id": (hundred + hundred.prefix(5)).joined(separator: ",")]) { self.subredditReply($0) }
        XCTAssertEqual(output.kind, "reply")
        XCTAssertEqual((driver.rounds[0].first?.variables["ids"] as? [String])?.count, 100)
    }

    /// A null node, or fewer nodes than IDs sent, declines the whole request:
    /// legacy may answer what GraphQL didn't (profile subreddits come back null).
    func testNullOrMissingSubredditsDecline() {
        let replies: [[Any]] = [
            [NSNull(), subredditNode("t5_b")],
            [subredditNode("t5_a"), NSNull()],
            [subredditNode("t5_a")],
            [],
            // As many nodes as IDs, but one is for an ID nobody asked for.
            [subredditNode("t5_a"), subredditNode("t5_z")],
        ]
        for nodes in replies {
            var driver = Driver()
            let output = driver.run(query: ["id": "t5_a,t5_b"]) { _ in .json(["data": ["subredditsInfoByIds": nodes]]) }
            XCTAssertEqual(output.code, "unsupported", "\(nodes)")
        }
    }

    /// Extra nodes for IDs nobody asked for are ignored once every ID has one.
    func testUnrequestedSubredditsAreIgnored() {
        var driver = Driver()
        let output = driver.run(query: ["id": "t5_b,t5_a"]) { _ in
            .json(["data": ["subredditsInfoByIds": [self.subredditNode("t5_a"), self.subredditNode("t5_z"),
                                                   self.subredditNode("t5_b")]]])
        }
        XCTAssertEqual(output.kind, "reply")
        let children = (((output.replyBody as? [String: Any])?["data"] as? [String: Any])?["children"] as? [[String: Any]]) ?? []
        XCTAssertEqual(children.map { ($0["data"] as? [String: Any])?["name"] as? String }, ["t5_b", "t5_a"])
    }

    func testUnknownSubredditTypeDeclines() {
        var driver = Driver()
        let output = driver.run(query: ["id": "t5_a"]) { _ in
            .json(["data": ["subredditsInfoByIds": [["__typename": "Redditor", "id": "t5_a"]]]])
        }
        XCTAssertEqual(output.code, "failed")
    }

    /// Subreddits aren't stored: every request makes the call.
    func testSubredditLookupsAlwaysCall() {
        var driver = Driver()
        for _ in 0..<2 {
            let output = driver.run(query: ["id": "t5_a"]) { self.subredditReply($0) }
            XCTAssertEqual(output.kind, "reply")
            XCTAssertEqual(driver.rounds.count, 1)
        }
    }

    /// The partial `t5`: GraphQL's values only, `""` for missing icons and
    /// colours, colours lowercased, the icon URL unchanged, and no
    /// `subscribers` or `user_is_subscriber` without a source.
    func testSubredditRendering() throws {
        let full = try SubredditInfoRenderer.thing([
            "__typename": "Subreddit", "id": "t5_abc", "name": "Pics", "isSubscribed": true, "subscribersCount": 12.0,
            "styles": ["icon": "https://styles.redditmedia.com/i.png?width=64&frame=1&auto=webp",
                       "legacyIcon": ["url": "https://b.thumbs.redditmedia.com/l.png"],
                       "primaryColor": "#00A6A5", "legacyPrimaryColor": "#FF66AC"],
        ])
        let data = try XCTUnwrap(full["data"] as? [String: Any])
        XCTAssertEqual(full["kind"] as? String, "t5")
        XCTAssertEqual(data["name"] as? String, "t5_abc")
        XCTAssertEqual(data["id"] as? String, "abc")
        XCTAssertEqual(data["display_name"] as? String, "Pics")
        XCTAssertEqual(data["display_name_prefixed"] as? String, "r/Pics")
        XCTAssertEqual(data["url"] as? String, "/r/Pics/")
        XCTAssertEqual(data["community_icon"] as? String, "https://styles.redditmedia.com/i.png?width=64&frame=1&auto=webp")
        XCTAssertEqual(data["icon_img"] as? String, "https://b.thumbs.redditmedia.com/l.png")
        XCTAssertEqual(data["primary_color"] as? String, "#00a6a5")
        XCTAssertEqual(data["key_color"] as? String, "#ff66ac")
        XCTAssertEqual(data["subscribers"] as? Int, 12)
        XCTAssertEqual(data["user_is_subscriber"] as? Bool, true)

        let bare = try XCTUnwrap(try SubredditInfoRenderer.thing(["__typename": "Subreddit", "id": "t5_abc", "name": "x",
                                                                  "styles": NSNull()])["data"] as? [String: Any])
        for key in ["community_icon", "icon_img", "primary_color", "key_color"] { XCTAssertEqual(bare[key] as? String, "", key) }
        XCTAssertNil(bare["subscribers"])
        XCTAssertNil(bare["user_is_subscriber"])
    }

    func testRejectsIDsThatArentPlainPosts() {
        for bad in ["t1_abc", "t2_abc", "t3_ABC", "t3_", "abc", "t3_abc-0f1e", "t3_a,,t3_b", "t3_a,", " t3_a"] {
            var driver = Driver()
            let output = driver.run(query: ["id": bad]) { _ in XCTFail("no call expected"); return .json([:]) }
            XCTAssertEqual(output.kind, "decline", bad)
            XCTAssertEqual(output.code, "unsupported", bad)
        }
    }

    func testOver100IDsDeclines() {
        let many = (0..<101).map { "t3_\(String($0, radix: 36))a" }
        var driver = Driver()
        let output = driver.run(query: ["id": many.joined(separator: ",")]) { _ in .json([:]) }
        XCTAssertEqual(output.code, "unsupported")

        // Exactly 100 is one batch.
        var exact = Driver()
        let ok = exact.run(query: ["id": many.prefix(100).joined(separator: ",")]) { step in
            step.operation == "FeedPostDetailsByIds"
                ? .json(["data": ["postsInfoByIds": []]]) : .json(["data": ["postInfoById": NSNull()]])
        }
        XCTAssertEqual(exact.rounds.first?.first?.variables["ids"] as? [String], Array(many.prefix(100)))
        // None came back, so 5 lookups, then the rest are left out.
        XCTAssertEqual(exact.rounds.count, 2)
        XCTAssertEqual(exact.rounds[1].count, APIInfo.maxLookups)
        XCTAssertEqual(ok.kind, "reply")
        XCTAssertEqual(childIDs(ok), [])
    }

    func testDuplicatesFetchedOnceAndRenderedAtFirstPosition() {
        let query = [ids[2], ids[0], ids[2], ids[1], ids[0]].joined(separator: ",")
        var driver = Driver()
        let output = driver.run(query: ["id": query], respond: reply)
        XCTAssertEqual(driver.rounds.first?.first?.variables["ids"] as? [String], [ids[2], ids[0], ids[1]])
        XCTAssertEqual(childIDs(output), [ids[2], ids[0], ids[1]])
    }

    func testOtherPathsAndMethodsAreUnsupported() {
        var driver = Driver()
        XCTAssertEqual(driver.run(path: "/api/info.json", query: ["id": ids[0]], method: "POST") { _ in .json([:]) }.code,
                       "unsupported")
        XCTAssertEqual(driver.run(path: "/r/pics/wiki/index.json", query: [:]) { _ in .json([:]) }.code, "unsupported")
        XCTAssertEqual(driver.run(path: "/API/info.json", query: [:]) { _ in .json([:]) }.code, "unsupported")
    }

    // MARK: - Steps

    func testStepShape() throws {
        let engine = Engine(store: Store())
        let output = engine.run(Driver().input(path: "/api/info.json", query: ["id": ids[0]]) as NSDictionary).dictionary
        XCTAssertEqual(output.kind, "steps")
        let step = try XCTUnwrap((output["steps"] as? [NSDictionary])?.first)
        XCTAssertEqual(step["id"] as? String, "1-1")
        XCTAssertEqual(step["host"] as? String, "gql-fed.reddit.com")
        XCTAssertEqual(step["path"] as? String, "/")
        XCTAssertEqual(step["method"] as? String, "POST")
        XCTAssertEqual(step["headers"] as? [String: String],
                       ["content-type": "application/json", "accept": "application/json"])
        XCTAssertNil(step["retry"])
        XCTAssertNotNil(output["state"] as? Data)
    }

    // MARK: - Order, store, fallback

    func testReplyFollowsRequestOrderWhateverTheBatchOrder() {
        let wanted = [ids[3], ids[0], ids[7]]
        var driver = Driver()
        let output = driver.run(query: ["id": wanted.joined(separator: ",")]) { _ in
            self.batchReply(wanted.reversed())
        }
        XCTAssertEqual(childIDs(output), wanted)
    }

    func testStoreHitsSkipTheCallAndExpireAfter30Seconds() {
        let store = Store()
        var driver = Driver(store: store)
        _ = driver.run(query: ["id": [ids[0], ids[1]].joined(separator: ",")], respond: reply)

        // Both fresh: reply on round 1, no steps.
        driver.now += 29
        let cached = driver.run(query: ["id": [ids[1], ids[0]].joined(separator: ",")]) { _ in
            XCTFail("no call expected"); return .json([:])
        }
        XCTAssertEqual(cached.kind, "reply")
        XCTAssertEqual(childIDs(cached), [ids[1], ids[0]])

        // One fresh, one not: only the missing one is fetched, order kept.
        let mixed = driver.run(query: ["id": [ids[2], ids[0]].joined(separator: ",")], respond: reply)
        XCTAssertEqual(driver.rounds.first?.first?.variables["ids"] as? [String], [ids[2]])
        XCTAssertEqual(childIDs(mixed), [ids[2], ids[0]])

        // Past 30 s from the fetch, the entry is stale.
        driver.now += 2
        _ = driver.run(query: ["id": ids[1]], respond: reply)
        XCTAssertEqual(driver.rounds.first?.first?.variables["ids"] as? [String], [ids[1]])

        // Another account never sees this one's entries.
        var other = Driver(store: store)
        other.account = "t2_other"
        other.now = driver.now
        _ = other.run(query: ["id": ids[2]], respond: reply)
        XCTAssertEqual(other.rounds.count, 1)
    }

    func testClearStoreForAccount() {
        let store = Store()
        var driver = Driver(store: store)
        _ = driver.run(query: ["id": ids[0]], respond: reply)
        store.clear(account: driver.account)
        _ = driver.run(query: ["id": ids[0]], respond: reply)
        XCTAssertEqual(driver.rounds.count, 1, "cleared entries are fetched again")
    }

    /// The tweak's video-post hold: after a lookup fills the store,
    /// forgetting the post makes the next identical lookup fetch it again,
    /// and that fetch is stored for the next reader.
    func testForgetPostRefetchesIt() {
        let store = Store()
        var driver = Driver(store: store)
        _ = driver.run(query: ["id": ids[0]], respond: reply)
        XCTAssertEqual(driver.rounds.count, 1)

        driver.now += 1.5
        store.forget([ids[0]], account: driver.account)
        let again = driver.run(query: ["id": ids[0]], respond: reply)
        XCTAssertEqual(driver.rounds.first?.first?.variables["ids"] as? [String], [ids[0]])
        XCTAssertEqual(childIDs(again), [ids[0]])

        _ = driver.run(query: ["id": ids[0]]) { _ in XCTFail("no call expected"); return .json([:]) }
    }

    /// Forgetting leaves other fullnames and other accounts' copies stored,
    /// and ignores fullnames that aren't stored or aren't entities.
    func testForgetTouchesOnlyTheNamedEntitiesOfOneAccount() {
        let store = Store()
        var driver = Driver(store: store)
        var other = Driver(store: store)
        other.account = "t2_other"
        let both = [ids[0], ids[1]].joined(separator: ",")
        _ = driver.run(query: ["id": both], respond: reply)
        _ = other.run(query: ["id": both], respond: reply)
        store.put(.subreddits, account: driver.account, key: "pics", value: ["id": "t5_aaaa", "type": "PUBLIC"],
                  now: driver.now)
        store.put(.subreddits, account: driver.account, key: "funny", value: ["id": "t5_bbbb", "type": "PUBLIC"],
                  now: driver.now)

        store.forget([ids[0], ids[5], "t5_aaaa", "t1_cccc", "t1_hz-1a2b", "t2_dddd", "", "garbage"],
                     account: driver.account)

        let mine = driver.run(query: ["id": both], respond: reply)
        XCTAssertEqual(driver.rounds.first?.first?.variables["ids"] as? [String], [ids[0]])
        XCTAssertEqual(childIDs(mine), [ids[0], ids[1]])
        _ = other.run(query: ["id": both]) { _ in XCTFail("other account untouched"); return .json([:]) }
        XCTAssertNil(store.fresh(.subreddits, account: driver.account, key: "pics", now: driver.now))
        XCTAssertNotNil(store.fresh(.subreddits, account: driver.account, key: "funny", now: driver.now))
    }

    func testForgetSubredditOfAnotherAccountIsUntouched() {
        let store = Store()
        let now: TimeInterval = 1_800_000_000
        store.put(.subreddits, account: "t2_a", key: "pics", value: ["id": "t5_aaaa"], now: now)
        store.put(.subreddits, account: "t2_b", key: "pics", value: ["id": "t5_aaaa"], now: now)
        store.forget(["t5_aaaa"], account: "t2_a")
        XCTAssertNil(store.fresh(.subreddits, account: "t2_a", key: "pics", now: now))
        XCTAssertNotNil(store.fresh(.subreddits, account: "t2_b", key: "pics", now: now))
        XCTAssertEqual(store.count(.other), 1)
    }

    func testMissingFromBatchFallsBackToPostInfoById() {
        // The batch leaves out ids[1] and answers ids[2] with null; ids[2]
        // then comes back null from PostInfoById too, so it's left out.
        let wanted = [ids[0], ids[1], ids[2]]
        var driver = Driver()
        let output = driver.run(query: ["id": wanted.joined(separator: ",")]) { step in
            if step.operation == "FeedPostDetailsByIds" {
                return .json(["data": ["postsInfoByIds": [self.nodes[self.ids[0]]!, NSNull()]]])
            }
            let id = step.variables["id"] as! String
            return .json(["data": ["postInfoById": id == self.ids[1] ? self.nodes[id]! as Any : NSNull()]])
        }
        XCTAssertEqual(driver.rounds.count, 2)
        XCTAssertEqual(driver.rounds[1].map { $0.variables["id"] as? String }, [ids[1], ids[2]])
        XCTAssertEqual(driver.rounds[1].map(\.id), ["2-1", "2-2"])
        XCTAssertEqual(childIDs(output), [ids[0], ids[1]])
    }

    func testAtMostFiveLookups() {
        var driver = Driver()
        let output = driver.run(query: ["id": ids.joined(separator: ",")]) { step in
            step.operation == "FeedPostDetailsByIds" ? .json(["data": ["postsInfoByIds": []]]) : self.reply(for: step)
        }
        XCTAssertEqual(driver.rounds[1].map { $0.variables["id"] as? String }, Array(ids.prefix(5)))
        XCTAssertEqual(childIDs(output), Array(ids.prefix(5)))
    }

    func testUnknownTypeDeclines() {
        var driver = Driver()
        let output = driver.run(query: ["id": ids[0]]) { _ in
            .json(["data": ["postsInfoByIds": [["__typename": "AdPost", "id": self.ids[0]]]]])
        }
        XCTAssertEqual(output.code, "failed")
    }

    // MARK: - Failures

    func testRetriesOnceAfter401() {
        var driver = Driver()
        var calls = 0
        let output = driver.run(query: ["id": ids[0]]) { step in
            calls += 1
            return calls == 1 ? StepReply(status: 401, body: Data()) : self.reply(for: step)
        }
        XCTAssertEqual(output.kind, "reply")
        XCTAssertEqual(driver.rounds.count, 2)
        XCTAssertEqual(driver.rounds[1].map(\.id), ["1-1"], "a retried step keeps its id")
        XCTAssertEqual(driver.rounds[1].map(\.retry), [true])
        XCTAssertEqual(driver.rounds[0].first?.retry, false)
        XCTAssertEqual(try? JSONSerialization.jsonObject(with: driver.rounds[1][0].raw["body"] as! Data) as? NSDictionary,
                       try? JSONSerialization.jsonObject(with: driver.rounds[0][0].raw["body"] as! Data) as? NSDictionary)
        XCTAssertEqual(childIDs(output), [ids[0]])
    }

    func testSecond401Declines() {
        var driver = Driver()
        let output = driver.run(query: ["id": ids[0]]) { _ in StepReply(status: 401, body: Data()) }
        XCTAssertEqual(output.code, "failed")
        XCTAssertEqual(driver.rounds.count, 2)
    }

    func testOnly401StepsAreRetriedAndOthersKept() {
        // Lookups for two IDs; the first gets a 401, the second succeeds.
        var driver = Driver()
        var retried = false
        let output = driver.run(query: ["id": [ids[0], ids[1]].joined(separator: ",")]) { step in
            if step.operation == "FeedPostDetailsByIds" { return .json(["data": ["postsInfoByIds": []]]) }
            if step.variables["id"] as? String == self.ids[0] && !step.retry {
                return StepReply(status: 401, body: Data())
            }
            if step.retry { retried = true }
            return self.reply(for: step)
        }
        XCTAssertTrue(retried)
        XCTAssertEqual(driver.rounds.count, 3)
        XCTAssertEqual(driver.rounds[2].map(\.id), ["2-1"])
        XCTAssertEqual(childIDs(output), [ids[0], ids[1]])
    }

    func testStaleHash() {
        for errors in [[["message": "PersistedQueryNotFound"]],
                       [["message": "x", "extensions": ["code": "PERSISTED_QUERY_NOT_FOUND"]]],
                       [["message": "PERSISTED_QUERY_NOT_FOUND"]],
                       [["message": "x", "extensions": ["code": "PersistedQueryNotFound"]]],
                       [["message": "Persisted query not found"]]] {
            var driver = Driver()
            let output = driver.run(query: ["id": ids[0]]) { _ in .json(["errors": errors]) }
            XCTAssertEqual(output.code, "stale-hash")
            XCTAssertTrue((output["reason"] as? String)?.contains("FeedPostDetailsByIds") ?? false)
        }
    }

    func testFailureReplies() {
        let cases: [(StepReply, String)] = [
            (StepReply(status: 429, body: Data()), "rate-limited"),
            (StepReply(status: 403, body: Data()), "failed"),
            (StepReply(status: 503, body: Data()), "failed"),
            (StepReply(status: 0, body: Data()), "failed"),
            (.json(["errors": [["message": "boom"]], "data": ["postsInfoByIds": []]]), "failed"),
            (.json(["errors": [["message": "boom"]]]), "failed"),
            (.json(["data": NSNull()]), "failed"),
            (.json(["data": [:]]), "failed"),
            (.json(["data": ["postsInfoByIds": NSNull()]]), "failed"),
            (StepReply(status: 200, body: Data("not json".utf8)), "failed"),
            (StepReply(status: 200, headers: ["content-type": "multipart/mixed; boundary=x"],
                       body: Data("{}".utf8)), "failed"),
        ]
        for (reply, code) in cases {
            var driver = Driver()
            let output = driver.run(query: ["id": ids[0]]) { _ in reply }
            XCTAssertEqual(output.code, code, "\(reply.status) \(String(decoding: reply.body, as: UTF8.self))")
        }
    }

    func testRateLimitWinsOverOtherFailuresInOneRound() {
        var driver = Driver()
        let output = driver.run(query: ["id": [ids[0], ids[1]].joined(separator: ",")]) { step in
            if step.operation == "FeedPostDetailsByIds" { return .json(["data": ["postsInfoByIds": []]]) }
            return step.variables["id"] as? String == self.ids[0]
                ? StepReply(status: 500, body: Data()) : StepReply(status: 429, body: Data())
        }
        XCTAssertEqual(output.code, "rate-limited")
    }

    // MARK: - Rounds and state

    func testRoundCap() throws {
        // A request whose state says 8 rounds have gone out can't send a 9th,
        // even for a 401 retry.
        let engine = Engine(store: Store())
        var input = Driver().input(path: "/api/info.json", query: ["id": ids[0]])
        let first = engine.run(input as NSDictionary).dictionary
        var state = try XCTUnwrap(JSONSerialization.jsonObject(with: first["state"] as! Data) as? [String: Any])
        state["round"] = Engine.maxRounds
        input["state"] = try JSONSerialization.data(withJSONObject: state)
        input["responses"] = [["id": "1-1", "status": 401, "headers": [:], "body": Data()] as NSDictionary]
        let capped = engine.run(input as NSDictionary).dictionary
        XCTAssertEqual(capped.code, "failed")
        XCTAssertTrue((capped["reason"] as? String)?.contains("rounds") ?? false)

        // At 7, the retry still goes out, as round 8.
        state["round"] = Engine.maxRounds - 1
        input["state"] = try JSONSerialization.data(withJSONObject: state)
        let retry = engine.run(input as NSDictionary).dictionary
        XCTAssertEqual(retry.kind, "steps")
    }

    func testBadStateOrMissingResponsesFail() throws {
        let engine = Engine(store: Store())
        var input = Driver().input(path: "/api/info.json", query: ["id": ids[0]])
        input["state"] = Data("nonsense".utf8)
        input["responses"] = [NSDictionary]()
        XCTAssertEqual(engine.run(input as NSDictionary).dictionary.code, "failed")

        let first = engine.run(Driver().input(path: "/api/info.json", query: ["id": ids[0]]) as NSDictionary).dictionary
        input["state"] = first["state"]
        input["responses"] = [["id": "9-9", "status": 200, "headers": [:], "body": Data()] as NSDictionary]
        XCTAssertEqual(engine.run(input as NSDictionary).dictionary.code, "failed")
        input.removeValue(forKey: "responses")
        XCTAssertEqual(engine.run(input as NSDictionary).dictionary.code, "failed")
    }

    func testMissingAccountFails() {
        let engine = Engine(store: Store())
        var input = Driver().input(path: "/api/info.json", query: ["id": ids[0]])
        input.removeValue(forKey: "account")
        XCTAssertEqual(engine.run(input as NSDictionary).dictionary.code, "failed")
    }

    /// A response value of the wrong Foundation type is a tweak bug.
    func testResponseOfWrongTypeFails() throws {
        let engine = Engine(store: Store())
        let first = engine.run(Driver().input(path: "/api/info.json", query: ["id": ids[0]]) as NSDictionary).dictionary
        let stepID = try XCTUnwrap(((first["steps"] as? [NSDictionary])?.first)?["id"] as? String)
        let good: [String: Any] = ["id": stepID, "status": 200, "headers": [String: String](),
                                   "body": Data(#"{"data":{"postsInfoByIds":[]}}"#.utf8)]
        for (key, bad) in [("status", "200" as Any), ("headers", ["x": 1] as Any), ("body", "{}" as Any)] {
            var input = Driver().input(path: "/api/info.json", query: ["id": ids[0]])
            input["state"] = first["state"]
            var response = good
            response[key] = bad
            input["responses"] = [response as NSDictionary]
            XCTAssertEqual(engine.run(input as NSDictionary).dictionary.code, "failed", key)
        }
        var input = Driver().input(path: "/api/info.json", query: ["id": ids[0]])
        input["username"] = 7
        XCTAssertEqual(engine.run(input as NSDictionary).dictionary.code, "failed")
    }

    func testPublicEntryPoints() {
        Store.shared.clearAll()
        let output = HoustonEntry.handleRound(Driver().input(path: "/api/info.json", query: ["id": ""]) as NSDictionary)
        XCTAssertEqual(output["kind"] as? String, "reply")
        HoustonEntry.forget(fullnames: ["t3_aaaa", 7, "t5_bbbb"] as NSArray, forAccount: "t2_account")
        HoustonEntry.clearStore(forAccount: "t2_account")
    }
}
