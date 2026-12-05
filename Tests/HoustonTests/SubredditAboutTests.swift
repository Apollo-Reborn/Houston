// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
@testable import Houston
import XCTest

/// Replays the fixtures' `SubredditsForNames` call through
/// `/r/<sub>/about.json` and compares the reply with legacy's `about.json`,
/// as `spec/endpoints/subreddit-about.md` "Test notes" and the test rules in
/// `spec/things.md` "Subreddit" say.
final class SubredditAboutFixtureTests: XCTestCase {
    /// Compared exactly.
    static let exactFields = [
        "id", "name", "created_utc", "display_name", "url", "title", "public_description", "description",
        "submit_text", "over18", "subreddit_type", "user_is_subscriber", "user_is_contributor", "user_is_banned",
        "user_is_moderator", "user_sr_flair_enabled", "can_assign_user_flair", "user_flair_template_id",
        "submission_type", "allow_images", "allow_videos", "allow_videogifs", "icon_img", "key_color",
        "primary_color", "public_traffic", "is_enrolled_in_new_modmail",
    ]
    /// Every key Apollo's subreddit model reads (`spec/apollo-notes.md` "Key
    /// paths per model"), minus the five legacy leaves out, plus `name`.
    static let renderedFields: Set<String> = Set(exactFields + [
        "subscribers", "accounts_active", "is_crosspostable_subreddit", "community_icon", "header_img",
        "header_title", "submit_link_label", "submit_text_label", "description_html", "submit_text_html",
    ])
    static let absentFields = ["whitelist_status", "community_rules", "spam_comments", "spam_links", "spam_selfposts"]

    /// Runs the fixture's legacy `about.json` request. Returns the rendered
    /// `data`, legacy's `data` (when the fixture has the reply) and the
    /// GraphQL node.
    private func replay(_ name: String, path fallbackPath: String? = nil,
                        file: StaticString = #filePath, line: UInt = #line) throws
        -> (actual: [String: Any], expected: [String: Any]?, node: [String: Any]) {
        let captured = try FeedReplay(name)
        let legacy = captured.fixture.legacy.first { $0.path.hasSuffix("/about.json") }
        let path = try XCTUnwrap(legacy?.path ?? fallbackPath, file: file, line: line)
        var driver = Driver()
        let output = try driver.run(path: path, query: legacy?.query ?? ["raw_json": "1"], respond: captured.respond)
        XCTAssertEqual(output.kind, "reply", "\(name): \(output)", file: file, line: line)
        XCTAssertEqual(output["status"] as? NSNumber, 200, file: file, line: line)
        XCTAssertEqual(driver.rounds.map { $0.map(\.operation) }, [["SubredditsForNames"]], file: file, line: line)

        let body = try XCTUnwrap(output.replyBody as? [String: Any], file: file, line: line)
        XCTAssertEqual(body["kind"] as? String, "t5", file: file, line: line)
        XCTAssertEqual(Set(body.keys), ["kind", "data"], file: file, line: line)
        let actual = try XCTUnwrap(body["data"] as? [String: Any], file: file, line: line)
        XCTAssertEqual(Set(actual.keys), SubredditAboutFixtureTests.renderedFields, file: file, line: line)

        let call = try XCTUnwrap(captured.calls("SubredditsForNames").first, file: file, line: line)
        let nodes = ((call.body as? [String: Any])?["data"] as? [String: Any])?["subredditsInfoByNames"] as? [[String: Any]]
        let node = try XCTUnwrap(nodes?.first, file: file, line: line)
        // What legacy leaves out or the node has no source for.
        XCTAssertTrue(actual["description_html"] is NSNull, file: file, line: line)
        XCTAssertTrue(actual["submit_text_html"] is NSNull, file: file, line: line)
        for field in ["header_title", "submit_link_label", "submit_text_label"] {
            XCTAssertEqual(actual[field] as? String, "", field, file: file, line: line)
        }
        XCTAssertTrue(PostComparison.same(actual["accounts_active"], node["activeCount"]), file: file, line: line)
        // The icon is GraphQL's URL, query and all.
        let icon = (node["styles"] as? [String: Any])?["icon"] as? String ?? ""
        XCTAssertEqual(actual["community_icon"] as? String, icon, file: file, line: line)
        return (actual, (legacy?.expected as? [String: Any])?["data"] as? [String: Any], node)
    }

    /// Field by field against legacy, with the spec's allowances.
    private func compare(_ actual: [String: Any], _ expected: [String: Any], at name: String,
                         file: StaticString = #filePath, line: UInt = #line) {
        for field in SubredditAboutFixtureTests.exactFields {
            XCTAssertTrue(PostComparison.same(actual[field], expected[field]),
                          "\(name) \(field): \(actual[field] ?? "<absent>") vs legacy \(expected[field] ?? "<absent>")",
                          file: file, line: line)
        }
        for field in SubredditAboutFixtureTests.absentFields {
            XCTAssertNil(expected[field], "\(name): legacy has \(field)", file: file, line: line)
            XCTAssertNil(actual[field], "\(name): \(field) rendered", file: file, line: line)
        }
        XCTAssertNil(expected["accounts_active"], "\(name): legacy leaves accounts_active out", file: file, line: line)

        // `subscribers` drifts between the two calls.
        let ours = (actual["subscribers"] as? NSNumber)?.doubleValue ?? -1
        let theirs = (expected["subscribers"] as? NSNumber)?.doubleValue ?? -2
        XCTAssertLessThanOrEqual(abs(ours - theirs), max(5, theirs * 0.01), "\(name) subscribers", file: file, line: line)
        XCTAssertTrue(actual["subscribers"] is Int, "\(name): subscribers is an integer", file: file, line: line)

        // Legacy's null counts as false.
        let crosspostable = expected["is_crosspostable_subreddit"] is NSNull ? false : expected["is_crosspostable_subreddit"]
        XCTAssertTrue(PostComparison.same(actual["is_crosspostable_subreddit"], crosspostable),
                      "\(name) is_crosspostable_subreddit", file: file, line: line)

        // The same image at another size: host and path.
        url(actual["community_icon"], expected["community_icon"], path: true, "\(name) community_icon", file, line)
        // `header_img` was another image in one pairing (the spec's test
        // note), so only its presence and host are compared.
        url(actual["header_img"], expected["header_img"], path: false, "\(name) header_img", file, line)
    }

    private func url(_ actual: Any?, _ expected: Any?, path: Bool, _ what: String, _ file: StaticString, _ line: UInt) {
        guard let e = expected as? String, let ec = URLComponents(string: e), ec.host != nil else {
            // Empty or null on legacy's side: the same on ours.
            XCTAssertTrue(PostComparison.same(actual, expected), "\(what): \(actual ?? "<absent>") vs legacy \(expected ?? "<absent>")",
                          file: file, line: line)
            return
        }
        let ac = (actual as? String).flatMap(URLComponents.init(string:))
        XCTAssertEqual(ac?.host, ec.host, what, file: file, line: line)
        if path { XCTAssertEqual(ac?.path, ec.path, what, file: file, line: line) }
    }

    /// The private test subreddit: a contributor with a flair template, no styles.
    func testSmallSubredditReplay() throws {
        let name = "subreddit-feed/replay-desktop-web"
        let (actual, expected, _) = try replay(name)
        compare(actual, try XCTUnwrap(expected), at: name)
        XCTAssertEqual(actual["subreddit_type"] as? String, "private")
        XCTAssertEqual(actual["user_is_contributor"] as? Bool, true)
        XCTAssertNotNil(actual["user_flair_template_id"] as? String)
        XCTAssertTrue(actual["header_img"] is NSNull, "no banner: null, as legacy")
        XCTAssertEqual(actual["allow_videos"] as? Bool, false)
        XCTAssertEqual(actual["allow_videogifs"] as? Bool, true, "GIFs follow images")
    }

    func testSmallSubredditIOS() throws {
        let name = "subreddit-feed/ios-2026.46.0-2026-11-24"
        let (actual, expected, _) = try replay(name)
        compare(actual, try XCTUnwrap(expected), at: name)
    }

    /// A large public subreddit with styles: icon, banner and colours.
    func testBusySubredditReplay() throws {
        let name = "subreddit-feed-sorts/replay-desktop-web"
        let (actual, expected, node) = try replay(name)
        compare(actual, try XCTUnwrap(expected), at: name)
        XCTAssertEqual(actual["submission_type"] as? String, "link")
        XCTAssertEqual(actual["key_color"] as? String, "#ff66ac")
        XCTAssertEqual(actual["primary_color"] as? String, "#00a6a5")
        // GraphQL's subscriber count is a float; legacy's an integer.
        XCTAssertNotNil(node["subscribersCount"] as? Double)
        XCTAssertTrue((actual["community_icon"] as? String)?.contains("?width=64&frame=1&auto=webp") ?? false)
    }

    /// The iOS capture of the busy subreddit has no legacy reply; it renders
    /// from its own node.
    func testBusySubredditIOS() throws {
        let (actual, expected, node) = try replay("subreddit-feed-sorts/ios-2026.46.0-2026-11-24",
                                                  path: "/r/oddlysatisfying/about.json")
        XCTAssertNil(expected)
        XCTAssertEqual(actual["display_name"] as? String, node["name"] as? String)
        XCTAssertEqual(actual["name"] as? String, node["id"] as? String)
        XCTAssertEqual(actual["subscribers"] as? Int, (node["subscribersCount"] as? NSNumber)?.intValue)
        XCTAssertEqual(actual["subreddit_type"] as? String, "public")
    }

    /// `SubredditsForNames` answers a profile's `u_<name>` with null
    /// (`subreddit-lookup-profile/replay-android-web`, call 03), where legacy
    /// has a `t5`: decline, so legacy answers.
    func testProfileSubredditDeclines() throws {
        let fixture = try Fixture("subreddit-lookup-profile/replay-android-web")
        let call = try XCTUnwrap(fixture.calls.first { $0.operation == "SubredditsForNames" })
        let names = try XCTUnwrap(call.variables["names"] as? [String])
        XCTAssertTrue(names.contains("u_houston_test_user"))
        var driver = Driver()
        let output = driver.run(path: "/r/u_houston_test_user/about.json", query: ["raw_json": "1"]) { step in
            XCTAssertEqual(step.variables["names"] as? [String], ["u_houston_test_user"])
            return StepReply(status: call.status, headers: call.headers, body: call.bodyData)
        }
        XCTAssertEqual(output.code, "failed", "\(output)")
        XCTAssertEqual(driver.rounds.count, 1)
    }

    /// A reply holding other subreddits too (`subreddit-lookup/replay-android-web`,
    /// call 03, three names): only the one asked for is rendered and stored.
    func testOtherSubredditsInTheReplyAreIgnored() throws {
        let fixture = try Fixture("subreddit-lookup/replay-android-web")
        let call = try XCTUnwrap(fixture.calls.first { $0.operation == "SubredditsForNames" })
        XCTAssertEqual((call.variables["names"] as? [String])?.count, 3)
        let store = Store()
        var driver = Driver(store: store)
        let output = driver.run(path: "/r/testsubreddit/about.json", query: [:]) { _ in
            StepReply(status: call.status, headers: call.headers, body: call.bodyData)
        }
        let data = (output.replyBody as? [String: Any])?["data"] as? [String: Any]
        XCTAssertEqual(data?["display_name"] as? String, "TestSubreddit", "Reddit's spelling, not the path's")
        XCTAssertEqual(store.count(.other), 1)
    }
}

/// The `/r/<sub>/about.json` planner: the store, request forms, and the
/// cases only legacy answers.
final class SubredditAboutPlannerTests: XCTestCase {
    private var node: [String: Any] = [:]

    override func setUpWithError() throws {
        let fixture = try Fixture("subreddit-feed-sorts/replay-desktop-web")
        let call = try XCTUnwrap(fixture.calls.first { $0.operation == "SubredditsForNames" })
        let nodes = ((call.body as? [String: Any])?["data"] as? [String: Any])?["subredditsInfoByNames"] as? [[String: Any]]
        node = try XCTUnwrap(nodes?.first)
        XCTAssertEqual(node["name"] as? String, "oddlysatisfying")
    }

    private func reply(_ nodes: [Any]) -> StepReply {
        .json(["data": ["subredditsInfoByNames": nodes]])
    }

    private func changed(_ changes: [String: Any]) -> [String: Any] {
        node.merging(changes) { $1 }
    }

    private let path = "/r/oddlysatisfying/about.json"

    func testOneCallWithTheName() {
        var driver = Driver()
        let output = driver.run(path: "/r/OddlySatisfying/about.json", query: ["raw_json": "1", "api_type": "json"]) { step in
            XCTAssertEqual(step.operation, "SubredditsForNames")
            XCTAssertEqual(step.variables["names"] as? [String], ["OddlySatisfying"], "as Apollo sent it")
            XCTAssertEqual(step.id, "1-1")
            return self.reply([self.node])
        }
        XCTAssertEqual(output.kind, "reply")
        XCTAssertEqual(driver.rounds.count, 1)
        let body = output.replyBody as? [String: Any]
        XCTAssertEqual(body?["kind"] as? String, "t5")
        XCTAssertEqual((body?["data"] as? [String: Any])?["display_name"] as? String, "oddlysatisfying")
    }

    /// A node is fresh for 10 minutes, per account, under the lowercased name.
    func testStore() {
        let store = Store()
        var driver = Driver(store: store)
        var calls = 0
        let respond: (EmittedStep) -> StepReply = { _ in calls += 1; return self.reply([self.node]) }
        _ = driver.run(path: path, query: [:], respond: respond)
        XCTAssertEqual(calls, 1)

        driver.now += 599
        let cached = driver.run(path: "/r/ODDLYSATISFYING/about.json", query: ["raw_json": "1"], respond: respond)
        XCTAssertEqual(cached.kind, "reply")
        XCTAssertEqual(driver.rounds.count, 0, "answered on round 1, with no steps")
        XCTAssertEqual(calls, 1)

        // Another account never reads this one's node.
        var other = Driver(store: store)
        other.account = "t2_other"
        other.now = driver.now
        _ = other.run(path: path, query: [:], respond: respond)
        XCTAssertEqual(calls, 2)

        driver.now += 2
        _ = driver.run(path: path, query: [:], respond: respond)
        XCTAssertEqual(calls, 3, "stale past 10 minutes")

        // Forgetting the subreddit by fullname fetches it again.
        store.forget([node["id"] as! String], account: driver.account)
        _ = driver.run(path: path, query: [:], respond: respond)
        XCTAssertEqual(calls, 4)
        store.clear(account: driver.account)
        _ = driver.run(path: path, query: [:], respond: respond)
        XCTAssertEqual(calls, 5)
    }

    /// The stored node is the one the post renderer reads for a deleted
    /// post's `subreddit_type`: after `about.json` for the private test
    /// subreddit, the deleted post of `api-info-deleted-removed-video` gets
    /// legacy's `"private"` instead of the `"public"` default.
    func testAboutFillsTheStoreForDeletedPosts() throws {
        let about = try FeedReplay("subreddit-feed/replay-desktop-web")
        let posts = try Fixture("api-info-deleted-removed-video/replay-desktop-web")
        let deleted = try XCTUnwrap(posts.postNodes("PostInfoById").values.first {
            $0["__typename"] as? String == "DeletedSubredditPost"
        })
        let id = try XCTUnwrap(deleted["id"] as? String)
        let legacy = try XCTUnwrap(posts.legacy.first)
        let expected = FeedComparison.legacyPosts(posts, files: [legacy.expectedFile])
        XCTAssertEqual(expected[id]?["subreddit_type"] as? String, "private")

        func subredditType(_ driver: inout Driver) -> String? {
            let output = driver.run(path: "/api/info.json", query: ["id": id]) { step in
                step.operation == "FeedPostDetailsByIds"
                    ? .json(["data": ["postsInfoByIds": []]]) : .json(["data": ["postInfoById": deleted]])
            }
            return output.feedPosts.first?["subreddit_type"] as? String
        }
        var before = Driver()
        XCTAssertEqual(subredditType(&before), "public")

        var driver = Driver()
        _ = try driver.run(path: "/r/TestSubreddit/about.json", query: [:], respond: about.respond)
        XCTAssertEqual(subredditType(&driver), "private")
    }

    func testRepliesThatDecline() {
        let cases: [([Any], String)] = [
            // An unknown name.
            ([], "failed"),
            // What a profile's `u_<name>` gets, and maybe a banned subreddit.
            ([NSNull()], "failed"),
            // Only some other subreddit.
            ([changed(["name": "pics", "id": "t5_zzz"])], "failed"),
            ([changed(["isQuarantined": true])], "failed"),
            // Private, and the viewer isn't in it.
            ([changed(["type": "PRIVATE", "isContributor": false])], "failed"),
            ([changed(["type": "PRIVATE", "isContributor": NSNull()])], "failed"),
            // The API changed.
            ([changed(["__typename": "UnavailableSubreddit"])], "failed"),
            ([changed(["id": NSNull()])], "failed"),
            ([changed(["id": "t3_abc"])], "failed"),
        ]
        for (nodes, code) in cases {
            let store = Store()
            var driver = Driver(store: store)
            let output = driver.run(path: path, query: [:]) { _ in self.reply(nodes) }
            XCTAssertEqual(output.kind, "decline", "\(nodes)")
            XCTAssertEqual(output.code, code, "\(nodes)")
            XCTAssertEqual(store.count(.other), 0, "nothing is stored for a decline")
        }

        let bodies: [(StepReply, String)] = [
            (.json(["data": ["subredditsInfoByNames": NSNull()]]), "failed"),
            (.json(["data": ["subredditsInfoByNames": ["name": "oddlysatisfying"]]]), "failed"),
            (.json(["data": [:]]), "failed"),
            (.json(["data": ["subredditsInfoByNames": [node]], "errors": [["message": "boom"]]]), "failed"),
            (.json(["errors": [["message": "PersistedQueryNotFound"]]]), "stale-hash"),
            (StepReply(status: 429, body: Data()), "rate-limited"),
            (StepReply(status: 500, body: Data()), "failed"),
        ]
        for (reply, code) in bodies {
            var driver = Driver()
            XCTAssertEqual(driver.run(path: path, query: [:]) { _ in reply }.code, code)
        }
    }

    /// A private subreddit the viewer belongs to, as a contributor or a
    /// moderator, renders (the test subreddit is the captured case).
    func testPrivateSubredditTheViewerCanSee() {
        for change in [["type": "PRIVATE", "isContributor": true],
                       ["type": "PRIVATE", "isContributor": false, "modPermissions": ["isAllAllowed": true]]] as [[String: Any]] {
            var driver = Driver()
            let output = driver.run(path: path, query: [:]) { _ in self.reply([self.changed(change)]) }
            let data = (output.replyBody as? [String: Any])?["data"] as? [String: Any]
            XCTAssertEqual(data?["subreddit_type"] as? String, "private", "\(change)")
            XCTAssertEqual(data?["user_is_moderator"] as? Bool, change["modPermissions"] != nil)
        }
    }

    /// A stored node gets the same checks as a fetched one.
    func testStoredNodeIsCheckedToo() {
        let store = Store()
        var driver = Driver(store: store)
        store.put(.subreddits, account: driver.account, key: "oddlysatisfying", value: changed(["isQuarantined": true]),
                  now: driver.now)
        let output = driver.run(path: path, query: [:]) { _ in XCTFail("no call expected"); return .json([:]) }
        XCTAssertEqual(output.code, "failed")
    }

    func testNamesThatDecline() {
        for path in ["/r/all/about.json", "/r/ALL/about.json", "/r/popular/about.json", "/r/Popular/about.json",
                     "/r/pics+funny/about.json", "/r/u_some-user/about.json", "/r/pi cs/about.json"] {
            var driver = Driver()
            let output = driver.run(path: path, query: ["raw_json": "1"]) { _ in XCTFail("no call expected"); return .json([:]) }
            XCTAssertEqual(output.code, "unsupported", path)
        }
    }

    func testOtherPathsAndMethods() {
        for path in ["/r/pics/about", "/r/pics/about.json/", "/r/pics/about/rules.json", "/r/pics/about/moderators.json",
                     "/r//about.json", "/R/pics/about.json", "/r/pics/About.json", "/pics/about.json",
                     "/user/pics/about.json"] {
            XCTAssertFalse(SubredditAbout.handles(method: "GET", path: path), path)
            XCTAssertNil(SubredditAbout.subreddit(path), path)
        }
        XCTAssertEqual(SubredditAbout.subreddit("/r/pics/about.json"), "pics")
        XCTAssertFalse(SubredditAbout.handles(method: "POST", path: "/r/pics/about.json"))
        var driver = Driver()
        let output = driver.run(path: "/r/pics/about.json", query: [:], method: "POST") { _ in
            XCTFail("no call expected"); return .json([:])
        }
        XCTAssertEqual(output.code, "unsupported")
        XCTAssertEqual(driver.run(path: "/r/pics/about/rules.json", query: [:]) { _ in .json([:]) }.code, "unsupported")
    }

    func testRetriesOnceAfter401() {
        var driver = Driver()
        var calls = 0
        let output = driver.run(path: path, query: [:]) { _ in
            calls += 1
            return calls == 1 ? StepReply(status: 401, body: Data()) : self.reply([self.node])
        }
        XCTAssertEqual(output.kind, "reply")
        XCTAssertEqual(driver.rounds.map { $0[0].retry }, [false, true])
    }
}

/// `SubredditRenderer`: the whole `t5` of `spec/things.md` "Subreddit".
final class SubredditRendererTests: XCTestCase {
    private func data(_ node: [String: Any]) throws -> [String: Any] {
        let thing = try SubredditRenderer.thing(node)
        XCTAssertEqual(thing["kind"] as? String, "t5")
        return try XCTUnwrap(thing["data"] as? [String: Any])
    }

    private let bare: [String: Any] = ["__typename": "Subreddit", "id": "t5_abc", "name": "Pics"]

    func testFullNode() throws {
        let rendered = try data([
            "__typename": "Subreddit", "id": "t5_abc", "name": "Pics", "path": "/r/Pics/",
            "createdAt": "2013-05-15T05:25:28.584000+0000", "title": "Pictures", "publicDescriptionText": "short",
            "description": ["markdown": "# sidebar"], "submitText": "be nice", "subscribersCount": 12787227.0,
            "activeCount": 42, "isNsfw": true, "type": "RESTRICTED", "isSubscribed": true, "isContributor": true,
            "isUserBanned": true, "modPermissions": ["isAllAllowed": true],
            "authorFlairSettings": ["isEnabled": true, "isSelfAssignable": true],
            "authorFlair": ["template": ["id": "d704a90e"]], "isCrosspostDestination": true,
            "allowedPostTypes": ["LINK", "IMAGE", "TEXT", "VIDEO"],
            "styles": ["icon": "https://styles.redditmedia.com/i.png?width=64&frame=1&auto=webp&s=abc",
                       "legacyIcon": ["url": "https://b.thumbs.redditmedia.com/l.png"],
                       "legacyBannerBackgroundImage": "https://b.thumbs.redditmedia.com/b.png",
                       "primaryColor": "#00A6A5", "legacyPrimaryColor": "#FF66AC"],
        ])
        let expected: [String: Any] = [
            "id": "abc", "name": "t5_abc", "display_name": "Pics", "url": "/r/Pics/", "created_utc": 1_368_595_528.0,
            "title": "Pictures", "public_description": "short", "description": "# sidebar", "submit_text": "be nice",
            "description_html": NSNull(), "submit_text_html": NSNull(), "subscribers": 12_787_227,
            "accounts_active": 42, "over18": true, "subreddit_type": "restricted", "user_is_subscriber": true,
            "user_is_contributor": true, "user_is_banned": true, "user_is_moderator": true,
            "user_sr_flair_enabled": true, "can_assign_user_flair": true, "user_flair_template_id": "d704a90e",
            "is_crosspostable_subreddit": true, "submission_type": "any", "allow_images": true, "allow_videos": true,
            "allow_videogifs": true, "icon_img": "https://b.thumbs.redditmedia.com/l.png",
            "community_icon": "https://styles.redditmedia.com/i.png?width=64&frame=1&auto=webp&s=abc",
            "header_img": "https://b.thumbs.redditmedia.com/b.png", "key_color": "#ff66ac", "primary_color": "#00a6a5",
            "header_title": "", "submit_link_label": "", "submit_text_label": "", "public_traffic": false,
            "is_enrolled_in_new_modmail": NSNull(),
        ]
        XCTAssertEqual(Set(rendered.keys), Set(expected.keys))
        for (key, value) in expected {
            XCTAssertTrue(PostComparison.same(rendered[key], value), "\(key): \(rendered[key] ?? "nil")")
        }
        XCTAssertTrue(rendered["subscribers"] is Int)
    }

    /// A node with none of the sources takes the partial-node defaults.
    func testDefaultsWhenTheNodeIsPartial() throws {
        let rendered = try data(bare)
        let expected: [String: Any] = [
            "id": "abc", "name": "t5_abc", "display_name": "Pics", "url": "/r/Pics/", "created_utc": 0,
            "title": "", "public_description": "", "description": "", "submit_text": "",
            "description_html": NSNull(), "submit_text_html": NSNull(), "subscribers": 0,
            "accounts_active": NSNull(), "over18": false, "subreddit_type": "public", "user_is_subscriber": false,
            "user_is_contributor": false, "user_is_banned": false, "user_is_moderator": false,
            "user_sr_flair_enabled": false, "can_assign_user_flair": false, "user_flair_template_id": NSNull(),
            "is_crosspostable_subreddit": NSNull(), "submission_type": "any", "allow_images": true,
            "allow_videos": true, "allow_videogifs": true, "icon_img": "", "community_icon": "", "header_img": "",
            "key_color": "", "primary_color": "", "header_title": "", "submit_link_label": "",
            "submit_text_label": "", "public_traffic": false, "is_enrolled_in_new_modmail": NSNull(),
        ]
        XCTAssertEqual(Set(rendered.keys), Set(expected.keys))
        for (key, value) in expected {
            XCTAssertTrue(PostComparison.same(rendered[key], value), "\(key): \(rendered[key] ?? "nil")")
        }
    }

    func testSubmissionAndMediaTypes() throws {
        let cases: [([String], String, Bool, Bool)] = [
            (["LINK", "TEXT"], "any", false, false),
            (["LINK", "IMAGE", "VIDEO"], "link", true, true),
            (["TEXT", "IMAGE"], "self", true, false),
            (["IMAGE"], "any", true, false),
            ([], "any", false, false),
        ]
        for (types, submission, images, videos) in cases {
            let rendered = try data(bare.merging(["allowedPostTypes": types]) { $1 })
            XCTAssertEqual(rendered["submission_type"] as? String, submission, "\(types)")
            XCTAssertEqual(rendered["allow_images"] as? Bool, images, "\(types)")
            XCTAssertEqual(rendered["allow_videogifs"] as? Bool, images, "\(types)")
            XCTAssertEqual(rendered["allow_videos"] as? Bool, videos, "\(types)")
        }
    }

    /// Null styles give `""` for the icons and colours, and null for the
    /// banner, as legacy does for a subreddit that has none.
    func testNullStyles() throws {
        let styles: [String: Any] = ["icon": NSNull(), "legacyIcon": NSNull(), "legacyBannerBackgroundImage": NSNull(),
                                     "primaryColor": NSNull(), "legacyPrimaryColor": NSNull()]
        let rendered = try data(bare.merging(["styles": styles]) { $1 })
        for key in ["icon_img", "community_icon", "key_color", "primary_color"] {
            XCTAssertEqual(rendered[key] as? String, "", key)
        }
        XCTAssertTrue(rendered["header_img"] is NSNull)
        XCTAssertEqual(try data(bare.merging(["styles": NSNull()]) { $1 })["header_img"] as? String, "")
    }

    func testNodesThatFail() {
        for node in [bare.merging(["__typename": "Redditor"]) { $1 }, bare.merging(["id": "t2_abc"]) { $1 },
                     bare.merging(["id": NSNull()]) { $1 }, bare.merging(["name": NSNull()]) { $1 },
                     ["id": "t5_abc", "name": "Pics"]] as [[String: Any]] {
            XCTAssertThrowsError(try SubredditRenderer.thing(node), "\(node)") { XCTAssertTrue($0 is SubredditRenderer.Failure) }
        }
    }
}
