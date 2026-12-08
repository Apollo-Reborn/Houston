// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
@testable import Houston
import XCTest

/// The feed page algorithm (`spec/endpoints/subreddit-listing.md` "Feed page
/// algorithm") on scripted feeds, for the rules no fixture shows: cursors and
/// the `after` round trip, what a page drops, the call budget, the walk's
/// returned IDs and navigation session, the same feed open in two views,
/// lifetimes and failures. Runs through `/r/pics/hot.json`; r/popular and
/// the front page share the code.
final class FeedPagePlannerTests: XCTestCase {
    private let path = "/r/pics/hot.json"

    /// `t3_<prefix>1` … `t3_<prefix><count>`.
    private func ids(_ prefix: String, _ count: Int) -> [String] {
        (1...count).map { "t3_\(prefix)\($0)" }
    }

    private func run(_ driver: inout Driver, _ feed: FakeFeed, _ query: [String: String] = [:],
                     path: String? = nil) -> NSDictionary {
        driver.run(path: path ?? self.path, query: query) { feed.respond($0) }
    }

    private func operations(_ driver: Driver) -> [String] {
        driver.rounds.flatMap { $0.map(\.operation) }
    }

    /// Runs a request, and returns its reply with the navigation session of
    /// each feed call it made, each checked to be one of Houston's own.
    private func page(_ driver: inout Driver, _ feed: FakeFeed, _ query: [String: String] = [:],
                      path: String? = nil) -> (output: NSDictionary, sessions: [String]) {
        let before = feed.feedCalls.count
        let output = run(&driver, feed, query, path: path)
        return (output, feed.feedCalls.dropFirst(before).map { FeedSession.check($0) })
    }

    /// One feed opened in two views, a first page of 3 each. Two posts
    /// arrived on top in between, so the views show different posts and hand
    /// out different `after`s (`t3_a3` and `t3_a1`):
    ///
    ///     first view:   a1 a2 a3 | b1 b2 b3 | c1 c2 c3
    ///     second view:  n1 n2 a1 | a2 a3 b1 | b2 b3 c1 | c2 c3
    ///
    /// Returns the session each view's first page went out under.
    private func openTwoViews(_ driver: inout Driver, _ feed: FakeFeed,
                              file: StaticString = #filePath, line: UInt = #line) -> (first: String, second: String) {
        feed.script(ids("a", 3), next: "t3_a3")
        feed.script(after: "t3_a3", ids("b", 3), next: "t3_b3")
        feed.script(after: "t3_b3", ids("c", 3))
        let first = page(&driver, feed, ["limit": "3"])
        XCTAssertEqual(first.output.feedIDs, ids("a", 3), file: file, line: line)
        XCTAssertEqual(first.output.feedAfter, "t3_a3", file: file, line: line)

        feed.script(["t3_n1", "t3_n2", "t3_a1"], next: "t3_a1")
        feed.script(after: "t3_a1", ["t3_a2", "t3_a3", "t3_b1"], next: "t3_b1")
        feed.script(after: "t3_b1", ["t3_b2", "t3_b3", "t3_c1"], next: "t3_c1")
        feed.script(after: "t3_c1", ["t3_c2", "t3_c3"])
        let second = page(&driver, feed, ["limit": "3"])
        XCTAssertEqual(second.output.feedIDs, ["t3_n1", "t3_n2", "t3_a1"], file: file, line: line)
        XCTAssertEqual(second.output.feedAfter, "t3_a1", file: file, line: line)

        XCTAssertEqual(first.sessions.count, 1, file: file, line: line)
        XCTAssertEqual(second.sessions.count, 1, file: file, line: line)
        XCTAssertNotEqual(first.sessions, second.sessions, "two walks, two sessions", file: file, line: line)
        return (first.sessions.first ?? "", second.sessions.first ?? "")
    }

    // MARK: - Pages, leftovers and cursors

    /// A first call's 6 posts aren't a page, so a second call follows from
    /// the first reply's cursor; 25 go out, 6 stay behind under `after` = the
    /// last returned post. The next page starts with those 6 and continues
    /// from the cursor stored with them.
    func testFirstPageTakesTwoCallsAndTheNextStartsWithTheLeftovers() throws {
        let a = ids("a", 6), b = ids("b", 25), c = ids("c", 25)
        let feed = try FakeFeed(pages: [a, b, c, ids("d", 3)])
        var driver = Driver()

        let first = run(&driver, feed, ["limit": "25"])
        XCTAssertEqual(operations(driver), ["SubredditFeedSdui", "SubredditFeedSdui", "FeedPostDetailsByIds"])
        XCTAssertEqual(driver.rounds.flatMap { $0.map(\.id) }, ["1-1", "2-1", "3-1"])
        XCTAssertEqual(feed.cursors, [nil, FeedFake.base64(a[5])])
        XCTAssertEqual(first.feedIDs, a + b.prefix(19))
        XCTAssertEqual(feed.detailCalls, [a + b.prefix(19)], "details for the page's posts only")
        XCTAssertEqual(first.feedAfter, b[18])

        let second = run(&driver, feed, ["limit": "25", "after": b[18]])
        // 6 leftovers, then one call from the cursor stored with them: the
        // second reply's, not one built from Apollo's `after`.
        XCTAssertEqual(feed.cursors.last!, FeedFake.base64(b[24]))
        XCTAssertEqual(feed.feedCalls.count, 3)
        XCTAssertEqual(second.feedIDs, b.suffix(6) + c.prefix(19))
        XCTAssertEqual(second.feedAfter, c[18])

        // The last pages: leftovers, the end of the feed, `after: null`.
        let third = run(&driver, feed, ["limit": "25", "after": c[18]])
        XCTAssertEqual(third.feedIDs, c.suffix(6) + ids("d", 3))
        XCTAssertNil(third.feedAfter)
        XCTAssertTrue(third.feedData?["after"] is NSNull)
    }

    /// Without leftovers and with more to come, `after` is the server's
    /// cursor decoded, even when that isn't the page's last post, and the
    /// next request encodes exactly it again.
    func testAfterWithoutLeftoversIsTheDecodedCursor() throws {
        let a = ids("a", 5), b = ids("b", 5)
        let feed = try FakeFeed()
        feed.pages[""] = .init(units: a.map(FeedFake.post), endCursor: FeedFake.base64("t3_zz9"), hasNextPage: true)
        feed.pages[FeedFake.base64("t3_zz9")] = .init(units: b.map(FeedFake.post), endCursor: "", hasNextPage: false)
        var driver = Driver()

        let first = run(&driver, feed, ["limit": "5"])
        XCTAssertEqual(first.feedIDs, a)
        XCTAssertEqual(first.feedAfter, "t3_zz9", "the decoded endCursor, not the last post")
        XCTAssertEqual(feed.feedCalls.count, 1)

        let second = run(&driver, feed, ["limit": "5", "after": "t3_zz9"])
        XCTAssertEqual(feed.cursors, [nil, FeedFake.base64("t3_zz9")])
        XCTAssertEqual(second.feedIDs, b)
        XCTAssertNil(second.feedAfter)
    }

    /// Houston never rebuilds a cursor from the last post it saw: between
    /// calls and after leftovers it sends back what the server sent, here
    /// cursors that name no post of their replies.
    func testServerCursorsAreSentBackAsTheyCame() throws {
        let a = ids("a", 3), b = ids("b", 4), c = ids("c", 4)
        let x = FeedFake.base64("t3_x0"), y = FeedFake.base64("t3_y0")
        let feed = try FakeFeed()
        feed.pages[""] = .init(units: a.map(FeedFake.post), endCursor: x, hasNextPage: true)
        feed.pages[x] = .init(units: b.map(FeedFake.post), endCursor: y, hasNextPage: true)
        feed.pages[y] = .init(units: c.map(FeedFake.post), endCursor: "", hasNextPage: false)
        var driver = Driver()

        let first = run(&driver, feed, ["limit": "5"])
        XCTAssertEqual(feed.cursors, [nil, x])
        XCTAssertEqual(first.feedIDs, a + b.prefix(2))
        XCTAssertEqual(first.feedAfter, b[1])

        let second = run(&driver, feed, ["limit": "5", "after": b[1]])
        XCTAssertEqual(feed.cursors, [nil, x, y])
        XCTAssertEqual(second.feedIDs, b.suffix(2) + c.prefix(3))
        XCTAssertEqual(second.feedAfter, c[2])

        let third = run(&driver, feed, ["limit": "5", "after": c[2]])
        XCTAssertEqual(feed.feedCalls.count, 3, "the feed had ended: the leftovers need no call")
        XCTAssertEqual(third.feedIDs, [c[3]])
        XCTAssertNil(third.feedAfter)
    }

    /// With leftovers the cursor is only stored and sent back, so one that
    /// isn't the base64 of a fullname still works. Without leftovers it would
    /// have to become Apollo's `after`, which it can't: decline.
    func testCursorThatIsNotAFullname() throws {
        let a = ids("a", 4), b = ids("b", 2)
        let feed = try FakeFeed()
        feed.pages[""] = .init(units: a.map(FeedFake.post), endCursor: "opaque-cursor", hasNextPage: true)
        feed.pages["opaque-cursor"] = .init(units: b.map(FeedFake.post), endCursor: "", hasNextPage: false)
        var driver = Driver()

        let first = run(&driver, feed, ["limit": "3"])
        XCTAssertEqual(first.feedAfter, a[2])
        let second = run(&driver, feed, ["limit": "3", "after": a[2]])
        XCTAssertEqual(feed.cursors, [nil, "opaque-cursor"])
        XCTAssertEqual(second.feedIDs, [a[3]] + b)

        var other = Driver()
        let exact = run(&other, feed, ["limit": "4"])
        XCTAssertEqual(exact.code, "failed", "\(exact)")

        // The base64 of something that isn't a post fullname is no better.
        for cursor in [FeedFake.base64("t1_abc"), FeedFake.base64("t3_ABC"), FeedFake.base64("t3_a-b"), "dDNfYQ"] {
            feed.pages[""] = .init(units: a.map(FeedFake.post), endCursor: cursor, hasNextPage: true)
            var driver = Driver()
            XCTAssertEqual(run(&driver, feed, ["limit": "4"]).code, "failed", cursor)
        }
    }

    func testCursorHelpers() {
        XCTAssertEqual(FeedPage.cursor(for: "t3_000000q"), "dDNfMDAwMDAwcQ==")
        XCTAssertEqual(FeedPage.fullname(fromCursor: "dDNfMDAwMDAwcQ=="), "t3_000000q")
        XCTAssertNil(FeedPage.fullname(fromCursor: ""))
        XCTAssertNil(FeedPage.fullname(fromCursor: "not base64"))
        XCTAssertNil(FeedPage.fullname(fromCursor: FeedFake.base64("sortcell")))
    }

    /// `limit`: 25 without one, at most 100, and never part of the key, so a
    /// later page may ask for another size.
    func testLimit() throws {
        let posts = ids("p", 120)
        let feed = try FakeFeed(pages: [posts])
        var driver = Driver()
        XCTAssertEqual(run(&driver, feed).feedIDs, Array(posts.prefix(25)))
        XCTAssertEqual(run(&driver, feed, ["limit": "1"]).feedIDs, [posts[0]])
        XCTAssertEqual(run(&driver, feed, ["limit": "100"]).feedIDs, Array(posts.prefix(100)))
        XCTAssertEqual(feed.detailCalls.last?.count, 75, "one batch; the first 25 are still fresh in the store")
        let capped = run(&driver, feed, ["limit": "250"])
        XCTAssertEqual(capped.feedIDs, Array(posts.prefix(100)))
        XCTAssertEqual(capped.feedAfter, posts[99])

        // 20 leftovers under that `after`; a page of 5, then a page of 25.
        let five = run(&driver, feed, ["limit": "5", "after": posts[99]])
        XCTAssertEqual(five.feedIDs, Array(posts[100..<105]))
        XCTAssertEqual(five.feedAfter, posts[104])
        let rest = run(&driver, feed, ["after": posts[104]])
        XCTAssertEqual(rest.feedIDs, Array(posts[105...]))
        XCTAssertNil(rest.feedAfter)
        XCTAssertEqual(feed.feedCalls.count, 4, "one per first page; the leftovers needed none")
    }

    /// The listing of `spec/endpoints/subreddit-listing.md` "Reply".
    func testListingShape() throws {
        let feed = try FakeFeed(pages: [ids("a", 2)])
        var driver = Driver()
        let output = run(&driver, feed)
        XCTAssertEqual(output["status"] as? NSNumber, 200)
        let body = try XCTUnwrap(output.replyBody as? [String: Any])
        XCTAssertEqual(body["kind"] as? String, "Listing")
        XCTAssertEqual(Set(body.keys), ["kind", "data"])
        let data = try XCTUnwrap(body["data"] as? [String: Any])
        XCTAssertEqual(Set(data.keys), ["after", "before", "dist", "modhash", "geo_filter", "children"])
        XCTAssertTrue(data["after"] is NSNull)
        XCTAssertTrue(data["before"] is NSNull)
        XCTAssertEqual(data["dist"] as? Int, 2)
        XCTAssertEqual(data["modhash"] as? String, "")
        XCTAssertEqual(data["geo_filter"] as? String, "")
        let children = try XCTUnwrap(data["children"] as? [[String: Any]])
        XCTAssertEqual(children.map { $0["kind"] as? String }, ["t3", "t3"])
        XCTAssertEqual(children.map { ($0["data"] as? [String: Any])?["id"] as? String }, ["a1", "a2"])
    }

    // MARK: - What a page drops

    func testDropsAdsAndEveryUnitThatIsNotAPost() throws {
        var adByCellOnly = FeedFake.post("t3_ad2")
        adByCellOnly["cells"] = [["__typename": "AdMetadataCell"]]
        var adByIDOnly = FeedFake.ad("t3_ad3")
        adByIDOnly["cells"] = [["__typename": "MetadataCell"]]
        adByIDOnly["adPayload"] = NSNull()
        let units: [[String: Any]] = [
            FeedFake.sortHeader,
            FeedFake.post("t3_a"),
            FeedFake.ad("t3_ad1"),
            adByCellOnly,
            adByIDOnly,
            FeedFake.recommendations,
            FeedFake.preview("t3_pv"),
            ["__typename": "PostCarousel", "id": "carousel"],
            ["__typename": "ProfileVisibilityBannerUnit", "id": "banner"],
            ["__typename": "SomethingNew", "id": FeedFake.base64("t3_new"), "post": ["id": "t3_new"]],
            // A profile feed's sort header, and group IDs that aren't plain post fullnames.
            ["__typename": "CellGroup", "groupId": "sort_cell", "id": FeedFake.base64("sort_cell")],
            ["__typename": "CellGroup", "groupId": "t3_b-0f1e", "id": FeedFake.base64("t3_b-0f1e")],
            ["__typename": "CellGroup", "groupId": "t3_UPPER", "id": FeedFake.base64("t3_UPPER")],
            ["__typename": "CellGroup", "groupId": "t1_c", "id": FeedFake.base64("t1_c")],
            ["__typename": "CellGroup", "groupId": NSNull(), "id": "x"],
            FeedFake.post("t3_d"),
            // The same post twice in one reply is listed once.
            FeedFake.post("t3_a"),
        ]
        XCTAssertEqual(FeedPage.posts(inEdges: units.map { ["node": $0] }), ["t3_a", "t3_d"])
        let odd: [Any] = [NSNull(), ["node": NSNull()], [String: Any](), "x", ["node": FeedFake.post("t3_e")]]
        XCTAssertEqual(FeedPage.posts(inEdges: odd), ["t3_e"])
        XCTAssertTrue(FeedPage.isAd(FeedFake.ad("t3_x")))
        XCTAssertTrue(FeedPage.isAd(adByCellOnly))
        XCTAssertTrue(FeedPage.isAd(adByIDOnly))
        XCTAssertFalse(FeedPage.isAd(FeedFake.post("t3_x")))

        let feed = try FakeFeed()
        feed.pages[""] = .init(units: units, endCursor: "", hasNextPage: false)
        var driver = Driver()
        let output = run(&driver, feed)
        XCTAssertEqual(output.feedIDs, ["t3_a", "t3_d"])
        XCTAssertEqual(feed.detailCalls, [["t3_a", "t3_d"]], "only plain post IDs go in the batch")
    }

    /// A post an earlier page of the walk returned isn't returned again.
    func testDropsPostsAnEarlierPageReturned() throws {
        let a = ids("a", 3)
        let feed = try FakeFeed()
        feed.pages[""] = .init(units: a.map(FeedFake.post), endCursor: FeedFake.base64(a[2]), hasNextPage: true)
        feed.pages[FeedFake.base64(a[2])] = .init(
            units: [a[1], "t3_b1", a[0], "t3_b2"].map(FeedFake.post), endCursor: FeedFake.base64("t3_b2"),
            hasNextPage: true)
        feed.pages[FeedFake.base64("t3_b2")] = .init(
            units: ["t3_b1", "t3_c1", a[2]].map(FeedFake.post), endCursor: "", hasNextPage: false)
        var driver = Driver()
        XCTAssertEqual(run(&driver, feed, ["limit": "3"]).feedIDs, a)
        let second = run(&driver, feed, ["limit": "2", "after": a[2]])
        XCTAssertEqual(second.feedIDs, ["t3_b1", "t3_b2"])
        XCTAssertEqual(feed.detailCalls.last, ["t3_b1", "t3_b2"], "dropped posts aren't looked up")
        let third = run(&driver, feed, ["limit": "25", "after": "t3_b2"])
        XCTAssertEqual(third.feedIDs, ["t3_c1"], "pages 1 and 2 both count")
    }

    /// A request without `after` starts a walk: it reads no stored page, so
    /// the pages after it are checked against what that walk returned, not
    /// against the list the view showed before.
    func testRequestWithoutAfterStartsAWalk() throws {
        let feed = try FakeFeed()
        feed.pages[""] = .init(units: ids("a", 3).map(FeedFake.post), endCursor: FeedFake.base64("t3_a3"),
                               hasNextPage: true)
        feed.pages[FeedFake.base64("t3_a3")] = .init(units: ids("b", 3).map(FeedFake.post), endCursor: "",
                                                     hasNextPage: false)
        var driver = Driver()
        XCTAssertEqual(run(&driver, feed, ["limit": "3"]).feedIDs, ids("a", 3))
        XCTAssertEqual(run(&driver, feed, ["limit": "3", "after": "t3_a3"]).feedIDs, ids("b", 3))

        // Pull to refresh: the feed has moved. What the old walk returned on
        // its second page is on the new walk's second page, under another `after`.
        feed.pages[""] = .init(units: ["t3_n1", "t3_a1"].map(FeedFake.post), endCursor: FeedFake.base64("t3_a1"),
                               hasNextPage: true)
        feed.pages[FeedFake.base64("t3_a1")] = .init(units: ["t3_a2", "t3_b1", "t3_b2"].map(FeedFake.post),
                                                     endCursor: "", hasNextPage: false)
        XCTAssertEqual(run(&driver, feed, ["limit": "2"]).feedIDs, ["t3_n1", "t3_a1"])
        XCTAssertEqual(run(&driver, feed, ["limit": "25", "after": "t3_a1"]).feedIDs, ["t3_a2", "t3_b1", "t3_b2"])

        // The feed forgets which page it stored last when the first page is
        // asked for, even if that request then declines and `.json` answers
        // it: the next page, with legacy's `after`, isn't checked against
        // the list from before, and goes out under a session of its own.
        let failed = driver.run(path: path, query: ["limit": "2"]) { _ in StepReply(status: 503, body: Data()) }
        XCTAssertEqual(failed.code, "failed")
        feed.pages[FeedFake.base64("t3_q")] = .init(units: ["t3_n1", "t3_x1"].map(FeedFake.post), endCursor: "",
                                                    hasNextPage: false)
        let before = Set(feed.feedCalls.map { FeedSession.check($0) })
        let next = page(&driver, feed, ["limit": "25", "after": "t3_q"])
        XCTAssertEqual(next.output.feedIDs, ["t3_n1", "t3_x1"])
        XCTAssertEqual(next.sessions.count, 1)
        XCTAssertTrue(before.isDisjoint(with: next.sessions), "a session of its own")
    }

    /// Asking for the same page again (Apollo retrying, or two identical
    /// requests at once) gives the same page: its own posts aren't "already
    /// returned".
    func testAskingForAPageAgainGivesItAgain() throws {
        let a = ids("a", 5), b = ids("b", 4)
        let feed = try FakeFeed(pages: [a, b])
        var driver = Driver()
        let first = run(&driver, feed, ["limit": "3"])
        XCTAssertEqual(first.feedAfter, a[2])
        let second = run(&driver, feed, ["limit": "3", "after": a[2]])
        XCTAssertEqual(second.feedIDs, [a[3], a[4], b[0]])
        XCTAssertEqual(second.feedAfter, b[0])

        let again = run(&driver, feed, ["limit": "3", "after": a[2]])
        XCTAssertEqual(again.feedIDs, second.feedIDs)
        XCTAssertEqual(again.feedAfter, second.feedAfter)
        // And the walk goes on from there as before.
        let third = run(&driver, feed, ["limit": "3", "after": b[0]])
        XCTAssertEqual(third.feedIDs, Array(b.dropFirst()))
        let thirdAgain = run(&driver, feed, ["limit": "3", "after": b[0]])
        XCTAssertEqual(thirdAgain.feedIDs, third.feedIDs)
        // Asked again or not, every page of the walk went out under its session.
        let sessions = feed.feedCalls.map { FeedSession.check($0) }
        XCTAssertEqual(sessions.count, 3)
        XCTAssertEqual(Set(sessions).count, 1, "\(sessions)")

        // The first page again, with the same store, is the first page.
        XCTAssertEqual(run(&driver, feed, ["limit": "3"]).feedIDs, first.feedIDs)
    }

    /// An `after` Houston didn't hand out (a `.json` page in between, or an
    /// app restart): the cursor is built from the fullname. Posts the walk
    /// it continues already returned are dropped; a reply made only of those
    /// declines.
    func testAfterHoustonDidNotHandOut() throws {
        let feed = try FakeFeed()
        feed.pages[""] = .init(units: ids("a", 3).map(FeedFake.post), endCursor: FeedFake.base64("t3_a3"),
                               hasNextPage: true)
        let foreign = FeedFake.base64("t3_q")
        feed.pages[foreign] = .init(units: ["t3_a2", "t3_x1", "t3_a3", "t3_x2"].map(FeedFake.post),
                                    endCursor: FeedFake.base64("t3_x2"), hasNextPage: true)
        var driver = Driver()
        XCTAssertEqual(run(&driver, feed, ["limit": "3"]).feedIDs, ids("a", 3))

        let mixed = run(&driver, feed, ["limit": "2", "after": "t3_q"])
        XCTAssertEqual(feed.cursors.last!, foreign, "the base64 of Apollo's fullname")
        XCTAssertEqual(mixed.feedIDs, ["t3_x1", "t3_x2"])
        XCTAssertEqual(mixed.feedAfter, "t3_x2")
        XCTAssertEqual(feed.feedCalls.last?.navigationSession, feed.feedCalls.first?.navigationSession,
                       "under the session of the walk it continues")

        // The server ignored the cursor and repeated the walk's posts.
        feed.pages[foreign] = .init(units: ["t3_a1", "t3_a2"].map(FeedFake.post), endCursor: FeedFake.base64("t3_a2"),
                                    hasNextPage: true)
        var repeated = Driver(store: Store())
        XCTAssertEqual(run(&repeated, feed, ["limit": "3"]).feedIDs, ids("a", 3))
        let declined = run(&repeated, feed, ["limit": "2", "after": "t3_q"])
        XCTAssertEqual(declined.code, "failed", "\(declined)")
        XCTAssertEqual(operations(repeated), ["SubredditFeedSdui"], "declined on the feed reply, before any lookup")

        // With no returned IDs stored (an app restart), nothing is dropped.
        var fresh = Driver(store: Store())
        XCTAssertEqual(run(&fresh, feed, ["limit": "2", "after": "t3_q"]).feedIDs, ["t3_a1", "t3_a2"])

        // A reply with no post units isn't a repeat: the walk goes on.
        feed.pages[foreign] = .init(units: [FeedFake.ad("t3_ad")], endCursor: FeedFake.base64("t3_w"), hasNextPage: true)
        feed.pages[FeedFake.base64("t3_w")] = .init(units: [FeedFake.post("t3_w1")], endCursor: "", hasNextPage: false)
        var adsFirst = Driver(store: Store())
        XCTAssertEqual(run(&adsFirst, feed, ["limit": "3"]).feedIDs, ids("a", 3))
        XCTAssertEqual(run(&adsFirst, feed, ["limit": "2", "after": "t3_q"]).feedIDs, ["t3_w1"])
    }

    // MARK: - The call budget

    /// At most 4 feed calls per request, then the page goes out with what
    /// there is; `after` is the last call's cursor, decoded.
    func testAtMostFourFeedCalls() throws {
        let pages = (1...6).map { ids("p\($0)x", 2) }
        let feed = try FakeFeed(pages: pages)
        var driver = Driver()
        let output = run(&driver, feed, ["limit": "25"])
        XCTAssertEqual(operations(driver), Array(repeating: "SubredditFeedSdui", count: 4) + ["FeedPostDetailsByIds"])
        XCTAssertEqual(driver.rounds.count, 5)
        XCTAssertEqual(output.feedIDs, Array(pages.prefix(4).joined()))
        XCTAssertEqual(output.feedAfter, pages[3][1])

        let next = run(&driver, feed, ["limit": "25", "after": pages[3][1]])
        XCTAssertEqual(next.feedIDs, Array(pages.suffix(2).joined()))
        XCTAssertNil(next.feedAfter)
    }

    /// A call that yields no posts while the feed has more is followed by
    /// another; these count toward the budget. With the budget spent and no
    /// post yet, the page is empty with `after: null`.
    func testCallsWithoutPostsCountTowardTheBudget() throws {
        let feed = try FakeFeed()
        var after = ""
        for index in 1...5 {
            let cursor = FeedFake.base64("t3_e\(index)")
            feed.pages[after] = .init(units: [FeedFake.sortHeader, FeedFake.ad("t3_ad\(index)"), FeedFake.recommendations],
                                      endCursor: cursor, hasNextPage: true)
            after = cursor
        }
        var driver = Driver()
        let output = run(&driver, feed, ["limit": "25"])
        XCTAssertEqual(operations(driver), Array(repeating: "SubredditFeedSdui", count: 4))
        XCTAssertEqual(output.kind, "reply")
        XCTAssertEqual(output.feedIDs, [])
        XCTAssertTrue(output.feedData?["after"] is NSNull)
        XCTAssertEqual(output.feedData?["dist"] as? Int, 0)

        // The third call has posts: the page isn't empty, and the walk goes on.
        let third = FeedFake.base64("t3_e2")
        feed.pages[third] = .init(units: [FeedFake.post("t3_z1")], endCursor: FeedFake.base64("t3_e3"), hasNextPage: true)
        var other = Driver()
        let found = run(&other, feed, ["limit": "25"])
        XCTAssertEqual(operations(other), Array(repeating: "SubredditFeedSdui", count: 4) + ["FeedPostDetailsByIds"])
        XCTAssertEqual(found.feedIDs, ["t3_z1"])
        XCTAssertEqual(found.feedAfter, "t3_e4")
    }

    /// The feed's end: no more calls, `after: null`. An empty feed is an
    /// empty listing after one round.
    func testEndOfFeed() throws {
        let feed = try FakeFeed(pages: [ids("a", 3)])
        var driver = Driver()
        let output = run(&driver, feed)
        XCTAssertEqual(operations(driver), ["SubredditFeedSdui", "FeedPostDetailsByIds"])
        XCTAssertEqual(output.feedIDs, ids("a", 3))
        XCTAssertNil(output.feedAfter)

        let empty = try FakeFeed(pages: [[]])
        var other = Driver()
        let nothing = run(&other, empty)
        XCTAssertEqual(operations(other), ["SubredditFeedSdui"])
        XCTAssertEqual(nothing.kind, "reply")
        XCTAssertEqual(nothing.feedIDs, [])
        XCTAssertTrue(nothing.feedData?["after"] is NSNull)
    }

    /// A page of 4 feed calls and the details call is 5 rounds. When every
    /// step first gets a 401, the retries take the feed calls to round 8, and
    /// the details call would be a ninth: declined, never emitted.
    func testRoundLimit() throws {
        let feed = try FakeFeed(pages: (1...6).map { ids("p\($0)x", 2) })
        var driver = Driver()
        let output = driver.run(path: path, query: ["limit": "25"]) { step in
            step.retry ? feed.respond(step) : StepReply(status: 401, body: Data())
        }
        XCTAssertEqual(output.code, "failed", "\(output)")
        XCTAssertTrue((output["reason"] as? String)?.contains("rounds") ?? false)
        XCTAssertEqual(driver.rounds.count, Engine.maxRounds)
        XCTAssertEqual(operations(driver), Array(repeating: "SubredditFeedSdui", count: 8))
        XCTAssertEqual(driver.rounds.map { $0[0].id }, ["1-1", "1-1", "3-1", "3-1", "5-1", "5-1", "7-1", "7-1"])

        // One 401 fewer and the page fits: 3 retried feed calls, the fourth, the details.
        var fits = Driver()
        var unauthorized = 0
        let reply = fits.run(path: path, query: ["limit": "25"]) { step in
            if step.operation == "SubredditFeedSdui", !step.retry, unauthorized < 3 {
                unauthorized += 1
                return StepReply(status: 401, body: Data())
            }
            return feed.respond(step)
        }
        XCTAssertEqual(fits.rounds.count, Engine.maxRounds)
        XCTAssertEqual(reply.feedIDs.count, 8)
    }

    // MARK: - Post details

    /// Posts fresh in the store (30 s) aren't looked up again.
    func testDetailsOnlyForPostsNotInTheStore() throws {
        let a = ids("a", 3)
        let feed = try FakeFeed(pages: [a])
        let store = Store()
        var driver = Driver(store: store)
        XCTAssertEqual(run(&driver, feed).feedIDs, a)
        XCTAssertEqual(feed.detailCalls, [a])

        driver.now += 29
        XCTAssertEqual(run(&driver, feed).feedIDs, a)
        XCTAssertEqual(operations(driver), ["SubredditFeedSdui"], "the feed call is always made; the lookup isn't")
        XCTAssertEqual(feed.detailCalls.count, 1)

        // One evicted: only that one is looked up, and the order is the feed's.
        store.forget([a[1]], account: driver.account)
        XCTAssertEqual(run(&driver, feed).feedIDs, a)
        XCTAssertEqual(feed.detailCalls.last, [a[1]])

        driver.now += 2
        XCTAssertEqual(run(&driver, feed).feedIDs, a)
        XCTAssertEqual(feed.detailCalls.last, [a[0], a[2]], "past 30 s from their fetch")

        // A feed page fills the store for `/api/info.json`, which Apollo calls next.
        let info = driver.run(path: "/api/info.json", query: ["id": a.joined(separator: ",")]) { _ in
            XCTFail("no call expected"); return .json([:])
        }
        XCTAssertEqual(info.feedIDs, a)
    }

    /// A post the details call leaves out, or answers with null, is left out
    /// of the page, with no second lookup. `after` is the last post that did
    /// go out.
    func testPostMissingFromDetailsIsLeftOut() throws {
        let a = ids("a", 6)
        let feed = try FakeFeed(pages: [a])
        feed.leftOut = [a[1]]
        feed.nulls = [a[3]]
        var driver = Driver()
        let output = run(&driver, feed, ["limit": "4"])
        XCTAssertEqual(operations(driver), ["SubredditFeedSdui", "FeedPostDetailsByIds"])
        XCTAssertEqual(output.feedIDs, [a[0], a[2]])
        XCTAssertEqual(output.feedData?["dist"] as? Int, 2)
        XCTAssertEqual(output.feedAfter, a[2])
        // The leftovers are under that `after`.
        XCTAssertEqual(run(&driver, feed, ["limit": "4", "after": a[2]]).feedIDs, [a[4], a[5]])
    }

    /// The feed listed posts and the lookup returned none: decline rather
    /// than give Apollo an empty page, which would end its feed.
    func testNoneOfThePagesPostsDeclines() throws {
        let a = ids("a", 3)
        let feed = try FakeFeed(pages: [a, ids("b", 2)])
        feed.leftOut = Set(a)
        var driver = Driver()
        XCTAssertEqual(run(&driver, feed, ["limit": "3"]).code, "failed")
    }

    func testDetailsRepliesThatDecline() throws {
        let a = ids("a", 2)
        let feed = try FakeFeed(pages: [a])
        let cases: [(Any, String)] = [
            (["data": ["postsInfoByIds": [["__typename": "AdPost", "id": a[0]]]]], "failed"),
            (["data": ["postsInfoByIds": [["__typename": "SubredditPost"]]]], "failed"),
            (["data": ["postsInfoByIds": NSNull()]], "failed"),
            (["data": ["postsInfoByIds": [feed.node(a[0])]], "errors": [["message": "boom"]]], "failed"),
            (["errors": [["message": "PersistedQueryNotFound"]]], "stale-hash"),
        ]
        for (body, code) in cases {
            var driver = Driver()
            let output = driver.run(path: path, query: [:]) { step in
                step.operation == "FeedPostDetailsByIds" ? .json(body) : feed.respond(step)
            }
            XCTAssertEqual(output.code, code, "\(body)")
        }
        var driver = Driver()
        let limited = driver.run(path: path, query: [:]) { step in
            step.operation == "FeedPostDetailsByIds" ? StepReply(status: 429, body: Data()) : feed.respond(step)
        }
        XCTAssertEqual(limited.code, "rate-limited")
    }

    /// Nodes for posts nobody asked for are ignored, whatever they are.
    func testUnrequestedDetailNodesAreIgnored() throws {
        let a = ids("a", 2)
        let feed = try FakeFeed(pages: [a])
        var driver = Driver()
        let output = driver.run(path: path, query: [:]) { step in
            guard step.operation == "FeedPostDetailsByIds" else { return feed.respond(step) }
            return .json(["data": ["postsInfoByIds": [
                feed.node(a[1]), ["__typename": "AdPost", "id": "t3_zz"], feed.node("t3_other"), feed.node(a[0]),
            ]]])
        }
        XCTAssertEqual(output.feedIDs, a, "in feed order, not the batch's")
    }

    // MARK: - Feed replies that decline

    func testFeedRepliesThatDecline() throws {
        let good: [String: Any] = ["edges": [["node": FeedFake.post("t3_a")]],
                                   "pageInfo": ["endCursor": "", "hasNextPage": false]]
        var noPageInfo = good
        noPageInfo["pageInfo"] = NSNull()
        var noEdges = good
        noEdges["edges"] = NSNull()
        var noFlag = good
        noFlag["pageInfo"] = ["endCursor": ""]
        let cases: [(Any, String)] = [
            // An unknown, banned or private subreddit.
            (["data": ["subredditV3": NSNull()]], "not-found"),
            (["data": ["subredditV3": ["elements": NSNull()]]], "failed"),
            (["data": ["subredditV3": ["elements": noPageInfo]]], "failed"),
            (["data": ["subredditV3": ["elements": noEdges]]], "failed"),
            (["data": ["subredditV3": ["elements": noFlag]]], "failed"),
            (["data": ["subredditV3": "x"]], "failed"),
            (["data": ["homeV3": ["elements": good]]], "failed"),
            (["data": NSNull()], "failed"),
            (["data": ["subredditV3": ["elements": good]], "errors": [["message": "boom"]]], "failed"),
            (["errors": [["message": "x", "extensions": ["code": "PERSISTED_QUERY_NOT_FOUND"]]]], "stale-hash"),
            // More to come, and no cursor to ask for it with.
            (["data": ["subredditV3": ["elements": ["edges": [["node": FeedFake.post("t3_a")]],
                                                    "pageInfo": ["endCursor": "", "hasNextPage": true]]]]], "failed"),
            (["data": ["subredditV3": ["elements": ["edges": [["node": FeedFake.post("t3_a")]],
                                                    "pageInfo": ["endCursor": NSNull(), "hasNextPage": true]]]]], "failed"),
        ]
        for (body, code) in cases {
            var driver = Driver()
            let output = driver.run(path: path, query: [:]) { _ in .json(body) }
            XCTAssertEqual(output.code, code, "\(body)")
            XCTAssertEqual(driver.rounds.count, 1)
        }
        for (status, code) in [(429, "rate-limited"), (403, "failed"), (500, "failed"), (0, "failed")] {
            var driver = Driver()
            XCTAssertEqual(driver.run(path: path, query: [:]) { _ in StepReply(status: status, body: Data()) }.code, code)
        }
        var driver = Driver()
        let stale = driver.run(path: path, query: [:]) { _ in .json(["errors": [["message": "PersistedQueryNotFound"]]]) }
        XCTAssertTrue((stale["reason"] as? String)?.contains("SubredditFeedSdui") ?? false)
    }

    /// A null root on a later call declines too: nothing partial goes out.
    func testNullRootOnALaterCall() throws {
        let feed = try FakeFeed(pages: [ids("a", 3), ids("b", 3)])
        var driver = Driver()
        var calls = 0
        let output = driver.run(path: path, query: [:]) { step in
            calls += 1
            return calls == 2 ? .json(["data": ["subredditV3": NSNull()]]) : feed.respond(step)
        }
        XCTAssertEqual(output.code, "not-found")
    }

    /// A 401 on a feed call is retried once with a new token, and the walk goes on.
    func testFeedCallRetriedAfter401() throws {
        let feed = try FakeFeed(pages: [ids("a", 3), ids("b", 30)])
        var driver = Driver()
        var failed = false
        let output = driver.run(path: path, query: [:]) { step in
            if feed.feedCalls.count == 1, !failed {
                failed = true
                return StepReply(status: 401, body: Data())
            }
            return feed.respond(step)
        }
        XCTAssertEqual(output.feedIDs.count, 25)
        XCTAssertEqual(driver.rounds.map { $0[0].id }, ["1-1", "2-1", "2-1", "4-1"])
        XCTAssertEqual(driver.rounds.map { $0[0].retry }, [false, false, true, false])
    }

    // MARK: - The navigation session

    /// A first page's feed call carries a session made up for the walk: a
    /// UUID in capitals, never the fixtures' placeholder. Nothing else in
    /// `feedContextInput` changes, and the details call has none.
    func testFirstPageCarriesANewSession() throws {
        let feed = try FakeFeed(pages: [ids("a", 3)])
        var driver = Driver()
        XCTAssertEqual(run(&driver, feed).feedIDs, ids("a", 3))
        XCTAssertEqual(operations(driver), ["SubredditFeedSdui", "FeedPostDetailsByIds"])
        let call = try XCTUnwrap(feed.feedCalls.first)
        let session = FeedSession.check(call)

        var context = try XCTUnwrap(call.variables["feedContextInput"] as? [String: Any])
        XCTAssertEqual(context.removeValue(forKey: "navigationSessionId") as? String, session)
        var fixed = try XCTUnwrap(Operations.subredditFeedSdui.baseVariables["feedContextInput"] as? [String: Any])
        fixed.removeValue(forKey: "navigationSessionId")
        XCTAssertFalse(fixed.isEmpty)
        XCTAssertTrue(PostComparison.same(context, fixed), "\(context)")
        XCTAssertNil(driver.rounds.last?.first?.navigationSession)

        XCTAssertTrue(FeedSession.isCapitalUUID(FeedPage.newSession()))
        XCTAssertNotEqual(FeedPage.newSession(), FeedPage.newSession())
        XCTAssertFalse(FeedSession.isCapitalUUID("abcdef00-0000-4000-8000-000000000000"))
    }

    /// Every feed call of one request carries the same session. It travels
    /// in the request's state: emptying the store between rounds changes
    /// nothing.
    func testEveryFeedCallOfARequestCarriesTheSameSession() throws {
        let feed = try FakeFeed(pages: (1...6).map { ids("p\($0)x", 2) })
        let store = Store()
        var driver = Driver(store: store)
        let output = driver.run(path: path, query: ["limit": "25"]) { step in
            store.clearAll()
            return feed.respond(step)
        }
        XCTAssertEqual(output.feedIDs.count, 8)
        XCTAssertEqual(feed.feedCalls.count, FeedPage.maxFeedCalls)
        let sessions = feed.feedCalls.map { FeedSession.check($0) }
        XCTAssertEqual(Set(sessions).count, 1, "\(sessions)")
    }

    /// A walk's later pages carry the session of its first: a page that
    /// starts with leftovers and goes on from the cursor stored with them,
    /// and a page whose cursor is the `after` Houston decoded from the
    /// server's.
    func testLaterPagesCarryTheWalksSession() throws {
        let a = ids("a", 6), b = ids("b", 25), c = ids("c", 25)
        let feed = try FakeFeed(pages: [a, b, c, ids("d", 3)])
        var driver = Driver()
        XCTAssertEqual(run(&driver, feed, ["limit": "25"]).feedAfter, b[18])
        XCTAssertEqual(run(&driver, feed, ["limit": "25", "after": b[18]]).feedAfter, c[18])
        XCTAssertNil(run(&driver, feed, ["limit": "25", "after": c[18]]).feedAfter)
        XCTAssertEqual(feed.cursors, [nil, FeedFake.base64(a[5]), FeedFake.base64(b[24]), FeedFake.base64(c[24])])
        let withLeftovers = feed.feedCalls.map { FeedSession.check($0) }
        XCTAssertEqual(Set(withLeftovers).count, 1, "\(withLeftovers)")

        // No leftovers: each `after` is the decoded cursor of the page before.
        let exact = try FakeFeed(pages: [ids("e", 5), ids("f", 5), ids("g", 5)])
        var other = Driver()
        XCTAssertEqual(run(&other, exact, ["limit": "5"]).feedAfter, "t3_e5")
        XCTAssertEqual(run(&other, exact, ["limit": "5", "after": "t3_e5"]).feedAfter, "t3_f5")
        XCTAssertEqual(run(&other, exact, ["limit": "5", "after": "t3_f5"]).feedIDs, ids("g", 5))
        XCTAssertEqual(exact.cursors, [nil, FeedFake.base64("t3_e5"), FeedFake.base64("t3_f5")])
        let decoded = exact.feedCalls.map { FeedSession.check($0) }
        XCTAssertEqual(Set(decoded).count, 1, "\(decoded)")
    }

    /// A refresh that returns the same first page: the request without
    /// `after` starts a walk under a new session and hands out the `after`
    /// the old walk did. The page stored under it is now the refreshed one,
    /// so page two carries the refreshed page's session, not the old walk's.
    func testRefreshRenewsTheSession() throws {
        let feed = try FakeFeed(pages: [ids("a", 3), ids("b", 3)])
        var driver = Driver()
        for _ in 1...2 {
            XCTAssertEqual(run(&driver, feed, ["limit": "3"]).feedAfter, "t3_a3")
            XCTAssertEqual(run(&driver, feed, ["limit": "3", "after": "t3_a3"]).feedIDs, ids("b", 3))
        }
        let sessions = feed.feedCalls.map { FeedSession.check($0) }
        XCTAssertEqual(sessions.count, 4)
        XCTAssertEqual(sessions[1], sessions[0])
        XCTAssertNotEqual(sessions[2], sessions[0], "the refresh started a walk")
        XCTAssertEqual(sessions[3], sessions[2], "and its next page is asked under the new session")
    }

    /// A refresh that returns another first page hands out another `after`:
    /// page two carries the refreshed page's session and drops nothing the
    /// list before the refresh returned. That list's pages are still stored
    /// under their own `after`s, with their session.
    func testRefreshWithANewFirstPage() throws {
        let feed = try FakeFeed()
        feed.script(ids("a", 3), next: "t3_a3")
        feed.script(after: "t3_a3", ids("b", 3), next: "t3_b3")
        var driver = Driver()
        let before = page(&driver, feed, ["limit": "3"])
        XCTAssertEqual(before.output.feedAfter, "t3_a3")
        let beforeNext = page(&driver, feed, ["limit": "3", "after": "t3_a3"])
        XCTAssertEqual(beforeNext.output.feedAfter, "t3_b3")
        XCTAssertEqual(beforeNext.sessions, before.sessions)

        // Pull to refresh: three new posts, then posts the old list showed.
        feed.script(ids("n", 3), next: "t3_n3")
        feed.script(after: "t3_n3", ["t3_a1", "t3_a2", "t3_b1"])
        let refreshed = page(&driver, feed, ["limit": "3"])
        XCTAssertEqual(refreshed.output.feedAfter, "t3_n3")
        XCTAssertNotEqual(refreshed.sessions, before.sessions)
        let next = page(&driver, feed, ["limit": "3", "after": "t3_n3"])
        XCTAssertEqual(next.sessions, refreshed.sessions, "the refreshed page's session")
        XCTAssertEqual(next.output.feedIDs, ["t3_a1", "t3_a2", "t3_b1"], "the refreshed list hasn't shown them")

        // The request without `after` removed none of the old list's pages.
        feed.script(after: "t3_b3", ["t3_a1", "t3_b2", "t3_c1"])
        let old = page(&driver, feed, ["limit": "3", "after": "t3_b3"])
        XCTAssertEqual(old.sessions, before.sessions)
        XCTAssertEqual(old.output.feedIDs, ["t3_c1"])
    }

    /// A request whose `after` leads to no stored page (here an app restart:
    /// an empty store) gets a new session, never the placeholder, and the
    /// page after it carries that one.
    func testAfterWithNoSessionStoredGetsANewOne() throws {
        let feed = try FakeFeed(pages: [ids("a", 3), ids("b", 3), ids("c", 3)])
        var driver = Driver()
        XCTAssertEqual(run(&driver, feed, ["limit": "3", "after": "t3_a3"]).feedAfter, "t3_b3")
        XCTAssertEqual(run(&driver, feed, ["limit": "3", "after": "t3_b3"]).feedIDs, ids("c", 3))
        let sessions = feed.feedCalls.map { FeedSession.check($0) }
        XCTAssertEqual(sessions.count, 2)
        XCTAssertEqual(sessions[1], sessions[0])

        // Another restart: the same `after` is asked under another session.
        var restarted = Driver()
        XCTAssertEqual(run(&restarted, feed, ["limit": "3", "after": "t3_a3"]).feedAfter, "t3_b3")
        XCTAssertNotEqual(FeedSession.check(try XCTUnwrap(feed.feedCalls.last)), sessions[0])
    }

    /// The session is stored with each page, and a page lasts 10 minutes
    /// from when it went out. Every page that goes out stores the session
    /// again under its own `after`, so a walk scrolled at that pace keeps
    /// it; a page asked for later than that gets a new one.
    func testSessionExpiresWithItsPage() throws {
        let feed = try FakeFeed(pages: (1...6).map { ids("p\($0)x", 3) })
        var driver = Driver()
        XCTAssertEqual(run(&driver, feed, ["limit": "3"]).feedAfter, "t3_p1x3")
        driver.now += 9 * 60
        XCTAssertEqual(run(&driver, feed, ["limit": "3", "after": "t3_p1x3"]).feedAfter, "t3_p2x3")
        // 9 more minutes: 18 from the first page, 9 from the last.
        driver.now += 9 * 60
        XCTAssertEqual(run(&driver, feed, ["limit": "3", "after": "t3_p2x3"]).feedAfter, "t3_p3x3")
        driver.now += 10 * 60 + 1
        XCTAssertEqual(run(&driver, feed, ["limit": "3", "after": "t3_p3x3"]).feedAfter, "t3_p4x3")
        XCTAssertEqual(run(&driver, feed, ["limit": "3", "after": "t3_p4x3"]).feedAfter, "t3_p5x3")

        let sessions = feed.feedCalls.map { FeedSession.check($0) }
        XCTAssertEqual(sessions.count, 5)
        XCTAssertEqual(Set(sessions.prefix(3)).count, 1, "\(sessions)")
        XCTAssertNotEqual(sessions[3], sessions[0], "the page expired, and the session with it")
        XCTAssertEqual(sessions[4], sessions[3])
    }

    // MARK: - Walks

    /// The same feed open in two views is two walks. The second view's first
    /// page doesn't take the first view's walk over: page two asked with the
    /// first view's `after` carries the first view's session on every feed
    /// call, and page two asked with the second view's carries the second's.
    func testTwoViewsOfAFeedCarryTheirOwnSessions() throws {
        let feed = try FakeFeed()
        var driver = Driver()
        let views = openTwoViews(&driver, feed)

        let first = page(&driver, feed, ["limit": "4", "after": "t3_a3"])
        XCTAssertEqual(feed.cursors.suffix(2), [FeedFake.base64("t3_a3"), FeedFake.base64("t3_b3")])
        XCTAssertEqual(first.sessions, [views.first, views.first], "the first view's, though the second view came after")

        let second = page(&driver, feed, ["limit": "4", "after": "t3_a1"])
        XCTAssertEqual(feed.cursors.suffix(2), [FeedFake.base64("t3_a1"), FeedFake.base64("t3_b1")])
        XCTAssertEqual(second.sessions, [views.second, views.second])

        // And so on down each list: a page with leftovers and a call from
        // the cursor stored with them, and the first view's page again.
        let third = page(&driver, feed, ["limit": "4", "after": try XCTUnwrap(second.output.feedAfter)])
        XCTAssertEqual(third.sessions, [views.second])
        let again = page(&driver, feed, ["limit": "4", "after": "t3_a3"])
        XCTAssertEqual(again.sessions, [views.first, views.first])
        XCTAssertEqual(again.output.feedIDs, first.output.feedIDs)
    }

    /// Two views don't share returned IDs. Each walks its own list to the
    /// end and gets every post of it once: the second view's pages aren't
    /// short of the posts the first view's pages returned, nor the first
    /// view's of the second's.
    func testTwoViewsDoNotShareReturnedIDs() throws {
        let feed = try FakeFeed()
        var driver = Driver()
        _ = openTwoViews(&driver, feed)

        let firstTwo = run(&driver, feed, ["limit": "4", "after": "t3_a3"])
        XCTAssertEqual(firstTwo.feedIDs, ids("b", 3) + ["t3_c1"])
        XCTAssertEqual(firstTwo.feedAfter, "t3_c1")

        // a2 and a3 were on the first view's page one, b1 and b2 on its page two.
        let secondTwo = run(&driver, feed, ["limit": "4", "after": "t3_a1"])
        XCTAssertEqual(secondTwo.feedIDs, ["t3_a2", "t3_a3", "t3_b1", "t3_b2"])
        XCTAssertEqual(secondTwo.feedAfter, "t3_b2")
        let secondThree = run(&driver, feed, ["limit": "4", "after": "t3_b2"])
        XCTAssertEqual(secondThree.feedIDs, ["t3_b3", "t3_c1", "t3_c2", "t3_c3"])
        XCTAssertNil(secondThree.feedAfter)

        // c2 and c3 were on the second view's page three.
        let firstThree = run(&driver, feed, ["limit": "4", "after": "t3_c1"])
        XCTAssertEqual(firstThree.feedIDs, ["t3_c2", "t3_c3"])
        XCTAssertNil(firstThree.feedAfter)
    }

    /// A request without `after` reads no stored page and removes none.
    /// After the second view's first page, the first view's page two still
    /// drops what the first view's page one returned, and doesn't drop what
    /// only the second view returned.
    func testRequestWithoutAfterLeavesOtherWalksPagesAlone() throws {
        let feed = try FakeFeed()
        let store = Store()
        var driver = Driver(store: store)
        _ = openTwoViews(&driver, feed)
        XCTAssertEqual(store.count(.keys), 3, "a page per view, and the `after` of the page the feed stored last")

        // A first page that declines removes no page either: only the
        // feed's note of the page it stored last.
        let failed = driver.run(path: path, query: ["limit": "3"]) { _ in StepReply(status: 503, body: Data()) }
        XCTAssertEqual(failed.code, "failed")
        XCTAssertEqual(store.count(.keys), 2)

        // The server answers the first view's `after` with a post of that
        // view's page one, a post of the second view's, and a new one.
        feed.script(after: "t3_a3", ["t3_a2", "t3_n1", "t3_b1"])
        XCTAssertEqual(run(&driver, feed, ["limit": "25", "after": "t3_a3"]).feedIDs, ["t3_n1", "t3_b1"])
    }

    /// Two walks that hand out the same `after` (two views loaded close
    /// together, whose first pages end on the same post): the request that
    /// sends it back can't say which it continues, so it continues the one
    /// whose page was stored last, with that page's session and IDs.
    func testTwoWalksThatHandOutTheSameAfter() throws {
        let feed = try FakeFeed()
        var driver = Driver()
        feed.script(ids("a", 3), next: "t3_a3")
        let first = page(&driver, feed, ["limit": "3"])
        feed.script(["t3_n1", "t3_a2", "t3_a3"], next: "t3_a3")
        let second = page(&driver, feed, ["limit": "3"])
        XCTAssertEqual(first.output.feedAfter, "t3_a3")
        XCTAssertEqual(second.output.feedAfter, "t3_a3")
        XCTAssertNotEqual(first.sessions, second.sessions)

        feed.script(after: "t3_a3", ["t3_a1", "t3_n1", "t3_b1"])
        let next = page(&driver, feed, ["limit": "25", "after": "t3_a3"])
        XCTAssertEqual(next.sessions, second.sessions, "the page stored last")
        XCTAssertEqual(next.output.feedIDs, ["t3_a1", "t3_b1"], "n1 was on that page; a1 was on the page it replaced")
    }

    /// Two requests that each start a walk, in flight at once, with first
    /// pages that end on the same post: each stores its own page, and the
    /// page of whichever finishes second is the one kept under the `after`.
    func testTwoFirstPagesInFlightAtOnce() throws {
        let feed = try FakeFeed()
        feed.script(ids("a", 3), next: "t3_a3")
        feed.script(after: "t3_a3", ["t3_a1", "t3_n1", "t3_b1"])
        let store = Store()
        var driver = Driver(store: store), other = Driver(store: store)

        // The first request has its feed reply and still needs its details
        // when the second starts, with another first page, and finishes.
        var inner: (output: NSDictionary, sessions: [String])?
        let outer = driver.run(path: path, query: ["limit": "3"]) { step in
            let reply = feed.respond(step)
            if inner == nil {
                feed.script(["t3_n1", "t3_a2", "t3_a3"], next: "t3_a3")
                inner = self.page(&other, feed, ["limit": "3"])
            }
            return reply
        }
        XCTAssertEqual(outer.feedIDs, ids("a", 3))
        XCTAssertEqual(inner?.output.feedIDs, ["t3_n1", "t3_a2", "t3_a3"])
        let sessions = feed.sessions(after: nil)
        XCTAssertEqual(sessions.count, 2)
        XCTAssertEqual(sessions[1], inner?.sessions.first)
        XCTAssertNotEqual(sessions[0], sessions[1], "two walks")

        let next = page(&driver, feed, ["limit": "25", "after": "t3_a3"])
        XCTAssertEqual(next.sessions, [sessions[0]].compactMap { $0 }, "the request that finished second")
        XCTAssertEqual(next.output.feedIDs, ["t3_n1", "t3_b1"], "and its page's IDs")
    }

    /// Requests for two views can be in flight at once. Each page goes into
    /// the store as an entry of its own, written once, so a request that
    /// finishes while another is between rounds keeps its page, and the
    /// other still stores its own walk's session and earlier pages.
    func testPagesOfTwoViewsInFlightAtOnce() throws {
        let feed = try FakeFeed()
        let store = Store()
        var driver = Driver(store: store), other = Driver(store: store)
        let views = openTwoViews(&driver, feed)

        // The first view's page two has sent its feed call when the second
        // view's page two starts and finishes.
        var secondTwo: NSDictionary?
        let firstTwo = driver.run(path: path, query: ["limit": "3", "after": "t3_a3"]) { step in
            if secondTwo == nil {
                secondTwo = other.run(path: self.path, query: ["limit": "4", "after": "t3_a1"]) { feed.respond($0) }
            }
            return feed.respond(step)
        }
        XCTAssertEqual(firstTwo.feedIDs, ids("b", 3))
        XCTAssertEqual(firstTwo.feedAfter, "t3_b3")
        XCTAssertEqual(secondTwo?.feedIDs, ["t3_a2", "t3_a3", "t3_b1", "t3_b2"])
        XCTAssertEqual(secondTwo?.feedAfter, "t3_b2")
        XCTAssertEqual(feed.sessions(after: "t3_a3"), [views.first])
        XCTAssertEqual(feed.sessions(after: "t3_a1") + feed.sessions(after: "t3_b1"), [views.second, views.second])

        // The second view's page three: its own session, its own leftovers,
        // and nothing dropped that only the first view returned.
        let secondThree = page(&driver, feed, ["limit": "4", "after": "t3_b2"])
        XCTAssertEqual(secondThree.sessions, [views.second])
        XCTAssertEqual(secondThree.output.feedIDs, ["t3_b3", "t3_c1", "t3_c2", "t3_c3"])

        // The first view's page three: its own session, and the posts of its
        // pages one and two dropped, though the second view's page went into
        // the store while its page two was on the way.
        feed.script(after: "t3_b3", ["t3_a1", "t3_b2", "t3_n1", "t3_c1"])
        let firstThree = page(&driver, feed, ["limit": "4", "after": "t3_b3"])
        XCTAssertEqual(firstThree.sessions, [views.first])
        XCTAssertEqual(firstThree.output.feedIDs, ["t3_n1", "t3_c1"])
    }

    /// An `after` nothing is stored under, with a page of the feed stored:
    /// the request continues the page the feed stored last. It carries that
    /// page's session and drops what that walk returned, and the page it
    /// stores names the one it continued, so the page after it still drops
    /// the walk's earlier pages. A reply made only of returned posts declines.
    func testAfterNothingIsStoredUnderContinuesTheFeedsLastPage() throws {
        let feed = try FakeFeed()
        feed.script(ids("a", 3), next: "t3_a3")
        feed.script(after: "t3_a3", ids("b", 3), next: "t3_b3")
        feed.script(after: "t3_q", ["t3_a2", "t3_x1", "t3_b3", "t3_x2"], next: "t3_x2")
        feed.script(after: "t3_x2", ["t3_a1", "t3_b2", "t3_x1", "t3_y1"])
        let store = Store()
        var driver = Driver(store: store)
        let first = page(&driver, feed, ["limit": "3"])
        let second = page(&driver, feed, ["limit": "3", "after": "t3_a3"])
        XCTAssertEqual(second.output.feedAfter, "t3_b3")
        XCTAssertEqual(second.sessions, first.sessions)

        // A `.json` page in between: its `after` is one Houston never saw.
        let foreign = page(&driver, feed, ["limit": "2", "after": "t3_q"])
        XCTAssertEqual(feed.cursors.last!, FeedFake.base64("t3_q"), "the base64 of Apollo's fullname")
        XCTAssertEqual(foreign.sessions, first.sessions, "the session of the page the feed stored last")
        XCTAssertEqual(foreign.output.feedIDs, ["t3_x1", "t3_x2"], "a2 was on the walk's page one, b3 on its page two")
        XCTAssertEqual(foreign.output.feedAfter, "t3_x2")

        // The page after it: through the page just stored to the two before.
        let next = page(&driver, feed, ["limit": "25", "after": "t3_x2"])
        XCTAssertEqual(next.sessions, first.sessions)
        XCTAssertEqual(next.output.feedIDs, ["t3_y1"])

        // The server ignored the cursor and repeated the walk's posts.
        let keys = store.count(.keys)
        feed.script(after: "t3_r", ["t3_b1", "t3_a3", "t3_x2"], next: "t3_x2")
        let declined = run(&driver, feed, ["limit": "2", "after": "t3_r"])
        XCTAssertEqual(declined.code, "failed", "\(declined)")
        XCTAssertEqual(operations(driver), ["SubredditFeedSdui"], "declined on the feed reply, before any lookup")
        XCTAssertEqual(store.count(.keys), keys, "and it stored nothing")
    }

    /// An `after` nothing is stored under and no page of the feed stored:
    /// the session is new and nothing is dropped as a duplicate.
    func testAfterNothingIsStoredUnderAndNoPageOfTheFeedStored() throws {
        let feed = try FakeFeed()
        feed.script(after: "t3_q", ["t3_a1", "t3_x1"])

        // The feed's only page went out with `after: null`, which stores nothing.
        feed.script(ids("a", 2))
        var ended = Driver()
        let only = page(&ended, feed, ["limit": "25"])
        XCTAssertNil(only.output.feedAfter)
        let afterEnd = page(&ended, feed, ["limit": "25", "after": "t3_q"])
        XCTAssertEqual(afterEnd.output.feedIDs, ["t3_a1", "t3_x1"])
        XCTAssertNotEqual(afterEnd.sessions, only.sessions)

        // The feed's page expired, and the feed's note of it with it.
        feed.script(ids("a", 2), next: "t3_a2")
        var expired = Driver()
        let old = page(&expired, feed, ["limit": "2"])
        XCTAssertEqual(old.output.feedAfter, "t3_a2")
        expired.now += 10 * 60 + 1
        let late = page(&expired, feed, ["limit": "25", "after": "t3_q"])
        XCTAssertEqual(late.output.feedIDs, ["t3_a1", "t3_x1"])
        XCTAssertNotEqual(late.sessions, old.sessions)

        // Only another feed has a page stored: the subreddit's other sort.
        var otherFeed = Driver()
        let new = page(&otherFeed, feed, ["limit": "2"], path: "/r/pics/new.json")
        XCTAssertEqual(new.output.feedAfter, "t3_a2")
        let hot = page(&otherFeed, feed, ["limit": "25", "after": "t3_q"])
        XCTAssertEqual(hot.output.feedIDs, ["t3_a1", "t3_x1"])
        XCTAssertNotEqual(hot.sessions, new.sessions)

        // The page is still stored, a minute before its 10: the same `after` continues it.
        var stored = Driver()
        let fresh = page(&stored, feed, ["limit": "2"])
        stored.now += 9 * 60
        let soon = page(&stored, feed, ["limit": "25", "after": "t3_q"])
        XCTAssertEqual(soon.output.feedIDs, ["t3_x1"])
        XCTAssertEqual(soon.sessions, fresh.sessions)
    }

    /// A refresh that `.json` answers: the request without `after` declines,
    /// and the next page comes with `.json`'s `after`, which nothing is
    /// stored under. The feed forgot which page it stored last when the
    /// refresh started, so that page goes out under a new session and drops
    /// none of the posts the list before the refresh returned. That list's
    /// pages are still stored: its own `after` continues it as before.
    func testRefreshAnsweredByJSONDoesNotContinueTheListBefore() throws {
        let feed = try FakeFeed()
        feed.script(ids("a", 3), next: "t3_a3")
        feed.script(after: "t3_a3", ids("b", 3), next: "t3_b3")
        let store = Store()
        var driver = Driver(store: store)
        let first = page(&driver, feed, ["limit": "3"])
        let second = page(&driver, feed, ["limit": "3", "after": "t3_a3"])
        XCTAssertEqual(second.output.feedAfter, "t3_b3")
        XCTAssertEqual(second.sessions, first.sessions)
        XCTAssertEqual(store.count(.keys), 3, "two pages, and the `after` of the one the feed stored last")

        // Pull to refresh. The first page declines, and `.json` answers it.
        let refresh = driver.run(path: path, query: ["limit": "3"]) { _ in StepReply(status: 503, body: Data()) }
        XCTAssertEqual(refresh.code, "failed")
        XCTAssertEqual(store.count(.keys), 2, "both pages stay")

        // The next page, asked with `.json`'s `after`. The refreshed list
        // has posts the list before returned on its pages one and two.
        feed.script(after: "t3_q", ["t3_a1", "t3_b2", "t3_x1"], next: "t3_x1")
        let next = page(&driver, feed, ["limit": "3", "after": "t3_q"])
        XCTAssertEqual(next.output.feedIDs, ["t3_a1", "t3_b2", "t3_x1"], "none dropped: the refreshed list hasn't shown them")
        XCTAssertEqual(next.output.feedAfter, "t3_x1")
        XCTAssertEqual(next.sessions.count, 1)
        XCTAssertNotEqual(next.sessions, first.sessions, "a new session")

        // The refreshed list goes on from the page it stored: under its
        // session, and without that page's posts only.
        feed.script(after: "t3_x1", ["t3_a1", "t3_a2", "t3_y1"])
        let after = page(&driver, feed, ["limit": "3", "after": "t3_x1"])
        XCTAssertEqual(after.sessions, next.sessions)
        XCTAssertEqual(after.output.feedIDs, ["t3_a2", "t3_y1"], "a1 was on the refreshed list; a2 only on the list before")

        // The list before the refresh: its own `after` still continues it,
        // with its session and its returned IDs.
        feed.script(after: "t3_b3", ["t3_a2", "t3_b1", "t3_x1", "t3_c1"])
        let old = page(&driver, feed, ["limit": "25", "after": "t3_b3"])
        XCTAssertEqual(old.sessions, first.sessions)
        XCTAssertEqual(old.output.feedIDs, ["t3_x1", "t3_c1"], "x1 was only on the refreshed list")
    }

    /// The same feed opened in a second view while the first has pages
    /// stored. From the moment the second view's request without `after`
    /// starts, the feed has no last page: an `after` nothing is stored under
    /// continues nothing. The first view's own `after` still finds its page,
    /// with its session and returned IDs, then and afterwards. Once the
    /// second view's page is stored, it is the feed's last.
    func testSecondViewsFirstPageMakesTheFeedForgetItsLastPage() throws {
        let feed = try FakeFeed()
        feed.script(ids("a", 3), next: "t3_a3")
        feed.script(after: "t3_a3", ids("b", 3), next: "t3_b3")
        feed.script(after: "t3_b3", ["t3_a2", "t3_b1", "t3_c1"])
        feed.script(after: "t3_q", ["t3_a1", "t3_b2", "t3_x1"])
        let store = Store()
        var driver = Driver(store: store), other = Driver(store: store)
        let first = page(&driver, feed, ["limit": "3"])
        let firstTwo = page(&driver, feed, ["limit": "3", "after": "t3_a3"])
        XCTAssertEqual(firstTwo.output.feedAfter, "t3_b3")
        XCTAssertEqual(firstTwo.sessions, first.sessions)

        // The second view's first page has sent its feed call, and stored
        // nothing yet, when the two other requests come.
        feed.script(["t3_n1", "t3_n2", "t3_a1"], next: "t3_a1")
        var foreign: (output: NSDictionary, sessions: [String])?
        var known: (output: NSDictionary, sessions: [String])?
        let second = driver.run(path: path, query: ["limit": "3"]) { step in
            if foreign == nil {
                XCTAssertEqual(store.count(.keys), 2, "the first view's two pages; the feed's note of the last is gone")
                foreign = self.page(&other, feed, ["limit": "25", "after": "t3_q"])
                known = self.page(&other, feed, ["limit": "25", "after": "t3_b3"])
            }
            return feed.respond(step)
        }
        XCTAssertEqual(second.feedIDs, ["t3_n1", "t3_n2", "t3_a1"])
        XCTAssertEqual(second.feedAfter, "t3_a1")
        let secondSession = try XCTUnwrap(feed.sessions(after: nil).last ?? nil)
        XCTAssertNotEqual([secondSession], first.sessions)

        XCTAssertEqual(foreign?.output.feedIDs, ["t3_a1", "t3_b2", "t3_x1"], "nothing of the first view's dropped")
        XCTAssertEqual(foreign?.sessions.count, 1)
        XCTAssertNotEqual(foreign?.sessions, first.sessions, "a session of its own")
        XCTAssertNotEqual(foreign?.sessions, [secondSession])
        XCTAssertEqual(known?.output.feedIDs, ["t3_c1"], "a2 and b1 were on the first view's pages")
        XCTAssertEqual(known?.sessions, first.sessions)

        // The second view's page is stored, and is the feed's last: an
        // `after` nothing is stored under continues it.
        feed.script(after: "t3_r", ["t3_n1", "t3_b1", "t3_z1"])
        let late = page(&driver, feed, ["limit": "25", "after": "t3_r"])
        XCTAssertEqual(late.sessions, [secondSession])
        XCTAssertEqual(late.output.feedIDs, ["t3_b1", "t3_z1"], "n1 was on the second view's page; b1 only on the first view's")

        // And the first view's `after` still continues the first view's walk.
        feed.script(after: "t3_b3", ["t3_a2", "t3_n1", "t3_b1", "t3_c1"])
        let knownLate = page(&driver, feed, ["limit": "25", "after": "t3_b3"])
        XCTAssertEqual(knownLate.sessions, first.sessions)
        XCTAssertEqual(knownLate.output.feedIDs, ["t3_n1", "t3_c1"], "n1 was only on the second view's page")
    }

    /// An `after` nothing is stored under, asked twice in a row, gives the
    /// same page both times under the same session. Here the first request
    /// continued the page the feed stored last. The second finds the page
    /// the first stored, the feed's last now, asked with the same `after`,
    /// and continues what that page continued: the page's own posts aren't
    /// dropped as returned. The page after it still drops the whole walk's.
    func testAfterNothingIsStoredUnderAskedAgainGivesTheSamePage() throws {
        let feed = try FakeFeed()
        feed.script(ids("a", 3), next: "t3_a3")
        feed.script(after: "t3_q", ["t3_a2", "t3_x1", "t3_x2", "t3_x3"], next: "t3_x3")
        feed.script(after: "t3_x3", ["t3_a1", "t3_x2", "t3_y1"], next: "t3_y1")
        let store = Store()
        var driver = Driver(store: store)
        let first = page(&driver, feed, ["limit": "3"])
        XCTAssertEqual(first.output.feedAfter, "t3_a3")

        let foreign = page(&driver, feed, ["limit": "2", "after": "t3_q"])
        XCTAssertEqual(foreign.output.feedIDs, ["t3_x1", "t3_x2"], "a2 was on the page it continues")
        XCTAssertEqual(foreign.output.feedAfter, "t3_x2")
        XCTAssertEqual(foreign.sessions, first.sessions)
        let keys = store.count(.keys)

        let again = page(&driver, feed, ["limit": "2", "after": "t3_q"])
        XCTAssertEqual(feed.cursors.last!, FeedFake.base64("t3_q"))
        XCTAssertEqual(again.output.feedIDs, foreign.output.feedIDs, "the same page, not what is left after it")
        XCTAssertEqual(again.output.feedAfter, foreign.output.feedAfter)
        XCTAssertEqual(again.sessions, foreign.sessions)
        XCTAssertEqual(store.count(.keys), keys, "stored where the first one was")

        // The page after it, asked with the `after` it handed out: its
        // leftover, then a reply that repeats a post of page one and a post
        // of the page asked twice.
        let next = page(&driver, feed, ["limit": "2", "after": "t3_x2"])
        XCTAssertEqual(feed.cursors.last!, FeedFake.base64("t3_x3"), "from the cursor stored with the leftover")
        XCTAssertEqual(next.output.feedIDs, ["t3_x3", "t3_y1"])
        XCTAssertEqual(next.output.feedAfter, "t3_y1")
        XCTAssertEqual(next.sessions, first.sessions)

        // Asked a third time, with a later page of the walk stored since:
        // the page asked with this `after` is the one before the feed's last.
        let third = page(&driver, feed, ["limit": "2", "after": "t3_q"])
        XCTAssertEqual(third.output.feedIDs, foreign.output.feedIDs)
        XCTAssertEqual(third.output.feedAfter, foreign.output.feedAfter)
        XCTAssertEqual(third.sessions, first.sessions)
        // And the walk goes on from it as it did.
        let nextAgain = page(&driver, feed, ["limit": "2", "after": "t3_x2"])
        XCTAssertEqual(nextAgain.output.feedIDs, next.output.feedIDs)
        XCTAssertEqual(nextAgain.sessions, first.sessions)
    }

    /// The same, when the first request had nothing to continue (an app
    /// restart: an empty store). It went out under a new session with
    /// nothing dropped, and so does the second, under the same session:
    /// the page the first stored isn't one to drop posts by, nor a reason
    /// for another session. The page after it drops what the page returned.
    func testAfterNothingIsStoredUnderAskedAgainWithNothingToContinue() throws {
        let feed = try FakeFeed()
        feed.script(after: "t3_q", ids("a", 4), next: "t3_a4")
        feed.script(after: "t3_a4", ["t3_a1", "t3_a3", "t3_b1"])
        var driver = Driver()

        let foreign = page(&driver, feed, ["limit": "2", "after": "t3_q"])
        XCTAssertEqual(foreign.output.feedIDs, ["t3_a1", "t3_a2"])
        XCTAssertEqual(foreign.output.feedAfter, "t3_a2")
        XCTAssertEqual(foreign.sessions.count, 1)

        let again = page(&driver, feed, ["limit": "2", "after": "t3_q"])
        XCTAssertEqual(again.output.feedIDs, foreign.output.feedIDs, "the same page, not what is left after it")
        XCTAssertEqual(again.output.feedAfter, foreign.output.feedAfter)
        XCTAssertEqual(again.sessions, foreign.sessions)

        let next = page(&driver, feed, ["limit": "25", "after": "t3_a2"])
        XCTAssertEqual(next.output.feedIDs, ["t3_a3", "t3_a4", "t3_b1"], "a1 was on the page asked twice")
        XCTAssertNil(next.output.feedAfter)
        XCTAssertEqual(next.sessions, foreign.sessions)
    }

    /// An `after` Houston did hand out, asked again after its page expired:
    /// nothing is stored under it any more, and the page that was asked
    /// with it is the feed's last. The request is that page asked again,
    /// under its session, not a page that continues it and drops its posts.
    func testPageAskedAgainAfterThePageBeforeItExpired() throws {
        let feed = try FakeFeed()
        feed.script(ids("a", 2), next: "t3_a2")
        feed.script(after: "t3_a2", ids("b", 2), next: "t3_b2")
        var driver = Driver()
        let first = page(&driver, feed, ["limit": "2"])
        XCTAssertEqual(first.output.feedAfter, "t3_a2")
        driver.now += 9 * 60
        let second = page(&driver, feed, ["limit": "2", "after": "t3_a2"])
        XCTAssertEqual(second.output.feedIDs, ids("b", 2))
        XCTAssertEqual(second.output.feedAfter, "t3_b2")

        // 10 minutes and a second from page one, a minute from page two.
        driver.now += 61
        let again = page(&driver, feed, ["limit": "2", "after": "t3_a2"])
        XCTAssertEqual(again.output.feedIDs, second.output.feedIDs)
        XCTAssertEqual(again.output.feedAfter, second.output.feedAfter)
        XCTAssertEqual(again.sessions, first.sessions)
    }

    // MARK: - The store

    /// Leftovers live 2 minutes. Past that the `after` is one Houston has
    /// nothing under, and its cursor is built from the fullname.
    func testLeftoversExpireAfterTwoMinutes() throws {
        let a = ids("a", 5)
        let feed = try FakeFeed(pages: [a, ids("b", 2)])
        feed.pages[FeedFake.base64(a[2])] = .init(units: ids("c", 2).map(FeedFake.post), endCursor: "", hasNextPage: false)
        var driver = Driver()
        XCTAssertEqual(run(&driver, feed, ["limit": "3"]).feedAfter, a[2])

        driver.now += 119
        XCTAssertEqual(run(&driver, feed, ["limit": "3", "after": a[2]]).feedIDs, [a[3], a[4], "t3_b1"])

        driver.now += 2
        let late = run(&driver, feed, ["limit": "3", "after": a[2]])
        XCTAssertEqual(feed.cursors.last!, FeedFake.base64(a[2]))
        XCTAssertEqual(late.feedIDs, ids("c", 2))
    }

    /// Each stored page lasts 10 minutes from when it went out, whatever
    /// the walk did since: the walk back stops at a page that expired, and
    /// the pages stored after it are still read. Reading a page doesn't
    /// extend its lifetime.
    func testStoredPagesExpireTenMinutesAfterTheyWentOut() throws {
        let a = ids("a", 2)
        let feed = try FakeFeed()
        feed.script(a, next: a[1])
        feed.script(after: a[1], [a[0], "t3_b1"], next: "t3_b1")
        feed.script(after: "t3_b1", [a[1], "t3_b1", "t3_c1"])
        var driver = Driver()
        let first = page(&driver, feed, ["limit": "2"])
        XCTAssertEqual(first.output.feedIDs, a)
        driver.now += 9 * 60
        let second = page(&driver, feed, ["limit": "1", "after": a[1]])
        XCTAssertEqual(second.output.feedIDs, ["t3_b1"], "a1 was returned")
        XCTAssertEqual(second.output.feedAfter, "t3_b1")

        // 10 minutes and a second from page one, a minute from page two.
        driver.now += 61
        let third = page(&driver, feed, ["limit": "5", "after": "t3_b1"])
        XCTAssertEqual(third.output.feedIDs, [a[1], "t3_c1"],
                       "page one expired, so a2 is no duplicate; page two didn't, so b1 still is")
        XCTAssertEqual(third.sessions, first.sessions, "page two carried the session on")

        // 10 minutes and a second from page two. The request above read it
        // 9 minutes ago, and it expired all the same.
        driver.now += 9 * 60
        let late = page(&driver, feed, ["limit": "5", "after": "t3_b1"])
        XCTAssertEqual(late.output.feedIDs, [a[1], "t3_b1", "t3_c1"], "nothing is dropped as a duplicate")
        XCTAssertNotEqual(late.sessions, first.sessions)
    }

    /// A request reads back at most 1,000 returned IDs, newest pages first.
    /// Of the page that crosses the 1,000, the last IDs are the ones read.
    func testReturnedIDsAreCappedAtOneThousand() throws {
        // Twelve pages that each hand out an `after`: 11 of 100 posts and
        // one of 50, 1,150 IDs in all.
        let pages = (1...11).map { ids("p\($0)x", 100) } + [ids("p12x", 50)]
        let feed = try FakeFeed(pages: pages + [["t3_end1"]])
        var driver = Driver()
        var after: String?
        for page in pages {
            var query = ["limit": "\(page.count)"]
            query["after"] = after
            let output = run(&driver, feed, query)
            XCTAssertEqual(output.feedIDs, page)
            after = output.feedAfter
            XCTAssertEqual(after, page.last)
        }
        // Newest first, the 1,000 are page 12 (50), pages 11 to 3 (900) and
        // the last 50 of page 2. A reply repeating a post of page 1, the
        // 50th and 51st of page 2, one of page 3 and one of page 12, with
        // something new:
        let reply = FakeFeed.Page(
            units: [pages[0][0], pages[1][49], pages[1][50], pages[2][0], pages[11][5], "t3_new1"].map(FeedFake.post),
            endCursor: "", hasNextPage: false)
        feed.pages[FeedFake.base64("t3_p12x50")] = reply
        let output = run(&driver, feed, ["limit": "100", "after": "t3_p12x50"])
        XCTAssertEqual(output.feedIDs, [pages[0][0], pages[1][49], "t3_new1"])

        // An `after` nothing is stored under continues the same page, the
        // feed's last, and reads the same 1,000.
        feed.pages[FeedFake.base64("t3_far")] = reply
        XCTAssertEqual(run(&driver, feed, ["limit": "100", "after": "t3_far"]).feedIDs, output.feedIDs)
    }

    /// The walk back through a walk's pages stops when an `after` comes up a
    /// second time. Two pages name each other once the server hands a cursor
    /// out twice, and a page names itself when the server answers a cursor
    /// with the same cursor.
    func testWalkBackStopsOnARepeatedAfter() throws {
        let feed = try FakeFeed()
        feed.script(ids("a", 2), next: "t3_x")
        feed.script(after: "t3_x", ids("b", 2), next: "t3_y")
        // The third page ends on the cursor the first did.
        feed.script(after: "t3_y", ids("c", 2), next: "t3_x")
        var driver = Driver()
        XCTAssertEqual(run(&driver, feed, ["limit": "2"]).feedAfter, "t3_x")
        XCTAssertEqual(run(&driver, feed, ["limit": "2", "after": "t3_x"]).feedAfter, "t3_y")
        let third = run(&driver, feed, ["limit": "2", "after": "t3_y"])
        XCTAssertEqual(third.feedIDs, ids("c", 2))
        XCTAssertEqual(third.feedAfter, "t3_x")

        // The page under x continued the page under y, which continued the
        // page under x: each is read once. The first page, replaced under x,
        // isn't read at all.
        feed.script(after: "t3_x", ["t3_a1", "t3_b1", "t3_c1", "t3_d1"])
        XCTAssertEqual(run(&driver, feed, ["limit": "25", "after": "t3_x"]).feedIDs, ["t3_a1", "t3_d1"])

        // A page that hands out the `after` it was asked with continues itself.
        feed.script(after: "t3_y", ids("e", 2), next: "t3_y")
        let same = run(&driver, feed, ["limit": "2", "after": "t3_y"])
        XCTAssertEqual(same.feedIDs, ids("e", 2))
        XCTAssertEqual(same.feedAfter, "t3_y")
        feed.script(after: "t3_y", ["t3_e1", "t3_b1", "t3_f1"])
        XCTAssertEqual(run(&driver, feed, ["limit": "25", "after": "t3_y"]).feedIDs, ["t3_b1", "t3_f1"])
    }

    /// A page is stored when it goes out with an `after`: under that
    /// `after`, with the feed's note of it. A page that goes out with
    /// `after: null` stores nothing, since nothing continues it, and
    /// neither does a request that declines. A request without `after`
    /// takes the feed's note of its last page away, whatever comes of it,
    /// and no page.
    func testPagesWithoutAfterAndDeclinedRequestsStoreNothing() throws {
        let feed = try FakeFeed()
        let store = Store()
        var driver = Driver(store: store)

        // The whole feed in one page.
        feed.script(ids("a", 2))
        let only = run(&driver, feed, ["limit": "25"])
        XCTAssertEqual(only.feedIDs, ids("a", 2))
        XCTAssertNil(only.feedAfter)
        XCTAssertEqual(store.count(.keys), 0)

        // A page with more to come: the page, and the feed's last `after`.
        feed.script(ids("a", 2), next: "t3_a2")
        let first = page(&driver, feed, ["limit": "2"])
        XCTAssertEqual(first.output.feedAfter, "t3_a2")
        XCTAssertEqual(store.count(.keys), 2)

        // Later pages that decline: a failed feed call, and a details call
        // that returns none of the page's posts.
        let failed = driver.run(path: path, query: ["limit": "2", "after": "t3_a2"]) { _ in
            StepReply(status: 503, body: Data())
        }
        XCTAssertEqual(failed.code, "failed")
        feed.script(after: "t3_a2", ids("b", 2), next: "t3_b2")
        feed.leftOut = Set(ids("b", 2))
        XCTAssertEqual(run(&driver, feed, ["limit": "2", "after": "t3_a2"]).code, "failed")
        XCTAssertEqual(operations(driver), ["SubredditFeedSdui", "FeedPostDetailsByIds"])
        feed.leftOut = []
        XCTAssertEqual(store.count(.keys), 2)

        // The walk's last page: nothing more is stored, and what was stored
        // is as it was.
        feed.script(after: "t3_a2", ["t3_a1", "t3_b1"])
        let last = page(&driver, feed, ["limit": "25", "after": "t3_a2"])
        XCTAssertEqual(last.output.feedIDs, ["t3_b1"])
        XCTAssertNil(last.output.feedAfter)
        XCTAssertEqual(last.sessions, first.sessions)
        XCTAssertEqual(store.count(.keys), 2)

        // A first page that declines stores nothing, and one that goes out
        // with `after: null` stores nothing. The feed's note of its last
        // page went when the first of them started; the page stays.
        let refresh = driver.run(path: path, query: ["limit": "2"]) { _ in StepReply(status: 503, body: Data()) }
        XCTAssertEqual(refresh.code, "failed")
        XCTAssertEqual(store.count(.keys), 1)
        feed.script(ids("a", 2))
        XCTAssertNil(run(&driver, feed, ["limit": "25"]).feedAfter)
        XCTAssertEqual(store.count(.keys), 1)

        // And its `after` still continues it.
        let again = page(&driver, feed, ["limit": "25", "after": "t3_a2"])
        XCTAssertEqual(again.output.feedIDs, ["t3_b1"])
        XCTAssertEqual(again.sessions, first.sessions)
        XCTAssertEqual(store.count(.keys), 1)
    }

    /// One account's leftovers, stored pages and sessions never serve
    /// another's request: not under the same `after`, and not as the page
    /// the feed stored last.
    func testAccountsShareNothing() throws {
        let a = ids("a", 5)
        let feed = try FakeFeed(pages: [a])
        feed.script(after: a[2], [a[0], "t3_o1"])
        feed.script(after: "t3_q", [a[1], "t3_q1"])
        let store = Store()
        var driver = Driver(store: store)
        let first = page(&driver, feed, ["limit": "3"])
        XCTAssertEqual(first.output.feedAfter, a[2])

        var other = Driver(store: store)
        other.account = "t2_other"
        let same = page(&other, feed, ["limit": "3", "after": a[2]])
        XCTAssertEqual(feed.cursors.last!, FeedFake.base64(a[2]), "no leftovers for this account")
        XCTAssertEqual(same.output.feedIDs, [a[0], "t3_o1"], "and nothing returned to it yet")
        XCTAssertEqual(feed.detailCalls.last, [a[0], "t3_o1"], "nor the other account's posts")
        XCTAssertNotEqual(same.sessions, first.sessions, "nor the other account's session")
        // An `after` nothing is stored under doesn't lead to the other
        // account's last page either.
        let foreign = page(&other, feed, ["limit": "3", "after": "t3_q"])
        XCTAssertEqual(foreign.output.feedIDs, [a[1], "t3_q1"])
        XCTAssertNotEqual(foreign.sessions, first.sessions)
        XCTAssertNotEqual(foreign.sessions, same.sessions)
        // While the account that stored the page reads it both ways.
        var owner = Driver(store: store)
        XCTAssertEqual(page(&owner, feed, ["limit": "3", "after": "t3_q"]).sessions, first.sessions)

        store.clear(account: driver.account)
        let cleared = page(&driver, feed, ["limit": "3", "after": a[2]])
        XCTAssertEqual(cleared.output.feedIDs, [a[0], "t3_o1"])
        XCTAssertNotEqual(cleared.sessions, first.sessions, "the cleared account's session went with its pages")
    }

    /// Nothing a request needs between rounds comes from the store: with the
    /// store emptied after every round, the page is the same.
    func testStateCarriesTheRequestBetweenRounds() throws {
        let a = ids("a", 5), b = ids("b", 4)
        let feed = try FakeFeed(pages: [a, b])
        let store = Store()
        var driver = Driver(store: store)
        XCTAssertEqual(run(&driver, feed, ["limit": "3"]).feedAfter, a[2])
        let output = driver.run(path: path, query: ["limit": "4", "after": a[2]]) { step in
            store.clearAll()
            return feed.respond(step)
        }
        XCTAssertEqual(output.feedIDs, [a[3], a[4], b[0], b[1]])
        XCTAssertEqual(output.feedAfter, b[1])
    }

    /// Entries are counted against the keys' cap, not the posts'.
    func testStoreTables() {
        XCTAssertEqual(Store.Table.feedLeftovers.lifetime, 120)
        XCTAssertEqual(Store.Table.feedWalks.lifetime, 600)
        for table in [Store.Table.feedLeftovers, .feedWalks] {
            XCTAssertEqual(table.capGroup, .keys)
            XCTAssertNil(table.entityPrefix)
        }
    }

    /// Forgetting a post evicts the post, never a feed's leftovers or a
    /// walk's stored page.
    func testForgetLeavesFeedEntries() throws {
        let a = ids("a", 5)
        let feed = try FakeFeed(pages: [a])
        let store = Store()
        var driver = Driver(store: store)
        XCTAssertEqual(run(&driver, feed, ["limit": "3"]).feedAfter, a[2])
        // The leftovers, the page, and the `after` of the page the feed stored last.
        XCTAssertEqual(store.count(.keys), 3)
        store.forget(a, account: driver.account)
        XCTAssertEqual(store.count(.keys), 3)
        XCTAssertEqual(store.count(.posts), 0)
        XCTAssertEqual(run(&driver, feed, ["limit": "3", "after": a[2]]).feedIDs, [a[3], a[4]])
    }

    // MARK: - State

    /// What round 1 reads from the store travels in the request's state: the
    /// session, the returned IDs, and the `after` of the stored page the
    /// request continues, beside the `after` the request was asked with,
    /// which the page going out is stored with. State that lacks one of
    /// them, or holds something else in its place, declines.
    func testStateHoldsTheWalkAndMalformedStateDeclines() throws {
        let feed = try FakeFeed()
        feed.script(ids("a", 3), next: "t3_a3")
        feed.script(after: "t3_a3", ids("b", 3), next: "t3_b3")
        var driver = Driver()
        let first = page(&driver, feed, ["limit": "3"])
        XCTAssertEqual(first.output.feedAfter, "t3_a3")

        // Round 1 of page two, and the reply to its feed call.
        var input = driver.input(path: path, query: ["limit": "3", "after": "t3_a3"])
        let round = driver.engine.run(input as NSDictionary).dictionary
        XCTAssertEqual(round.kind, "steps")
        let state = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(round["state"] as? Data))
            as? [String: Any])
        let own = try XCTUnwrap(state["endpointState"] as? [String: Any])
        XCTAssertEqual(own["session"] as? String, first.sessions.first)
        XCTAssertEqual(own["after"] as? String, "t3_a3")
        XCTAssertEqual(own["previous"] as? String, "t3_a3")
        XCTAssertEqual(own["seen"] as? [String], ids("a", 3))
        input["responses"] = try XCTUnwrap(round["steps"] as? [NSDictionary]).map(Driver.parse).map { step -> NSDictionary in
            let reply = feed.respond(step)
            return ["id": step.id, "status": NSNumber(value: reply.status), "headers": reply.headers, "body": reply.body]
        }

        /// Round 2 with `change` applied to the endpoint's state.
        func resume(_ change: (inout [String: Any]) -> Void) throws -> NSDictionary {
            var changed = own
            change(&changed)
            var whole = state
            whole["endpointState"] = changed
            input["state"] = try JSONSerialization.data(withJSONObject: whole)
            return driver.engine.run(input as NSDictionary).dictionary
        }
        XCTAssertEqual(try resume { _ in }.kind, "steps", "as round 1 wrote it, the request goes on")
        // A first page's state: null where the `after`s would be.
        XCTAssertEqual(try resume { $0["previous"] = NSNull(); $0["after"] = NSNull() }.kind, "steps")

        for key in ["session", "after", "previous", "seen", "picked", "phase", "limit"] {
            let missing = try resume { $0.removeValue(forKey: key) }
            XCTAssertEqual(missing.code, "failed", key)
            XCTAssertTrue((missing["reason"] as? String)?.contains("malformed state") ?? false, "\(key): \(missing)")
        }
        let garbled: [(String, Any)] = [
            ("session", 5), ("session", NSNull()), ("previous", 5), ("previous", ["t3_a3"]), ("previous", true),
            ("after", 5), ("after", ["t3_a3"]), ("seen", "t3_a1"), ("seen", [1, 2]), ("phase", "walk"),
        ]
        for (key, value) in garbled {
            XCTAssertEqual(try resume { $0[key] = value }.code, "failed", "\(key): \(value)")
        }
    }
}
