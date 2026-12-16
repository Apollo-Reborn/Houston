// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
@testable import Houston
import XCTest

/// The post renderer on its own, against legacy replies.
final class PostRendererTests: XCTestCase {
    private func renderer() -> PostRenderer {
        PostRenderer(store: Store(), account: "t2_account", now: 1_800_000_000)
    }

    /// Each `edge-*` scenario's post (the first listing of its
    /// `expected/comments-*.json`) rendered from its `PostInfoById` reply.
    func testEdgePosts() throws {
        var checked: [String] = []
        for name in Fixture.folders(prefix: "edge-") {
            let fixture = try Fixture(name)
            let nodes = fixture.postNodes("PostInfoById")
            for legacy in fixture.legacy where legacy.expectedFile.hasPrefix("expected/comments-") {
                let listings = try XCTUnwrap(legacy.expected as? [[String: Any]], legacy.expectedFile)
                let child = try XCTUnwrap(
                    ((listings.first?["data"] as? [String: Any])?["children"] as? [[String: Any]])?.first)
                let expected = try XCTUnwrap(child["data"] as? [String: Any])
                let id = "t3_" + (expected["id"] as! String)
                // Android scenarios have only PostComments, whose post node is partial.
                guard let node = nodes[id] else { continue }

                let rendered = try renderer().thing(node)
                XCTAssertEqual(rendered["kind"] as? String, "t3")
                var comparison = PostComparison(compareText: legacy.rawJSON, viewer: "houston_test_user")
                comparison.compare(try XCTUnwrap(rendered["data"] as? [String: Any]), expected,
                                   at: "\(name) \(legacy.expectedFile)")
                for mismatch in comparison.mismatches { XCTFail(mismatch) }
                checked.append(name)
            }
        }
        // Every iOS and replay edge scenario with a legacy thread has a post to check.
        XCTAssertGreaterThanOrEqual(Set(checked).count, 25, "checked: \(checked)")
    }

    /// A `ProfilePost` (`user-self/replay-desktop-web`, call 03) against the
    /// same post in the legacy submitted listing.
    func testProfilePost() throws {
        let fixture = try Fixture("user-self/replay-desktop-web")
        let nodes = fixture.postNodes("FeedPostDetailsByIds")
        let node = try XCTUnwrap(nodes.values.first { $0["__typename"] as? String == "ProfilePost" })
        let legacy = try XCTUnwrap(fixture.legacy.first { $0.expectedFile.hasSuffix("-submitted.json") })
        let children = try XCTUnwrap(((legacy.expected as? [String: Any])?["data"] as? [String: Any])?["children"]
            as? [[String: Any]])
        let id = String((node["id"] as! String).dropFirst(3))
        let expected = try XCTUnwrap(children.lazy.compactMap { $0["data"] as? [String: Any] }
            .first { $0["id"] as? String == id })

        let data = try XCTUnwrap(try renderer().thing(node)["data"] as? [String: Any])
        XCTAssertEqual(data["subreddit"] as? String, "u_houston_test_user")
        XCTAssertEqual(data["subreddit_type"] as? String, "user")
        XCTAssertEqual(data["subreddit_name_prefixed"] as? String, "u/houston_test_user")
        XCTAssertEqual(data["permalink"] as? String, "/r/u_houston_test_user/comments/\(id)/_/")
        XCTAssertEqual(data["url"] as? String, "https://www.reddit.com/r/u_houston_test_user/comments/\(id)/_/")
        var comparison = PostComparison(compareText: legacy.rawJSON, viewer: "houston_test_user")
        comparison.compare(data, expected, at: fixture.name)
        for mismatch in comparison.mismatches { XCTFail(mismatch) }
    }

    /// Animated images: `preview.images[0].variants.gif` and `.mp4` come from
    /// `media.animated` (`spec/things.md` "Media"). The only animated posts
    /// with a legacy reply are `t3_000007b` and `t3_000009a` in
    /// `search-android/replay-android-web`, and only as `SearchPosts` nodes,
    /// Android's post fragment (`spec/endpoints/search.md` "The post node"), so
    /// only `post_hint` (`"image"` for `typeHint: "GIFVIDEO"`), `media` and
    /// `preview` are compared, and the preview's `id`, which that fragment
    /// lacks, is left out.
    func testAnimatedImageVariants() throws {
        let fixture = try Fixture("search-android/replay-android-web")
        var nodes: [String: [String: Any]] = [:]
        func collect(_ value: Any) {
            if let object = value as? [String: Any] {
                if let id = object["id"] as? String, id.hasPrefix("t3_"), object["media"] != nil, nodes[id] == nil {
                    nodes[id] = object
                }
                object.values.forEach(collect)
            } else if let list = value as? [Any] {
                list.forEach(collect)
            }
        }
        for call in fixture.calls where call.operation == "SearchPosts" { collect(call.body) }
        let legacyPosts = fixture.legacy
            .compactMap { (($0.expected as? [String: Any])?["data"] as? [String: Any])?["children"] as? [[String: Any]] }
            .joined().compactMap { $0["data"] as? [String: Any] }

        for id in ["t3_000007b", "t3_000009a"] {
            let node = try XCTUnwrap(nodes[id], id)
            let expected = try XCTUnwrap(legacyPosts.first { "t3_" + ($0["id"] as? String ?? "") == id }, id)
            let data = try XCTUnwrap(try renderer().thing(node)["data"] as? [String: Any])

            let image = try XCTUnwrap(((data["preview"] as? [String: Any])?["images"] as? [[String: Any]])?.first)
            XCTAssertEqual(Set((image["variants"] as? [String: Any] ?? [:]).keys), ["gif", "mp4"], id)
            XCTAssertEqual(data["post_hint"] as? String, expected["post_hint"] as? String, id)
            XCTAssertEqual(data["post_hint"] as? String, "image", id)
            XCTAssertTrue(data["media"] is NSNull, id)
            XCTAssertTrue(expected["media"] is NSNull, id)
            var expectedPreview = try XCTUnwrap(expected["preview"] as? [String: Any])
            var expectedImages = try XCTUnwrap(expectedPreview["images"] as? [[String: Any]])
            expectedImages[0]["id"] = NSNull()
            expectedPreview["images"] = expectedImages
            var comparison = PostComparison(compareText: true, viewer: "houston_test_user")
            comparison.preview(data["preview"], expectedPreview, "\(fixture.name) \(id) preview")
            for mismatch in comparison.mismatches { XCTFail(mismatch) }
        }
    }

    /// Without `media.animated`, `variants` is `{}`, even when `media.obfuscated`
    /// is present (it isn't read).
    func testStillImageHasEmptyVariants() throws {
        let source: [String: Any] = ["url": "https://i.redd.it/a.jpg", "dimensions": ["width": 10, "height": 20]]
        for obfuscated in [NSNull(), ["source": source] as Any] {
            let media: [String: Any] = ["still": ["source": source], "animated": NSNull(), "obfuscated": obfuscated]
            let image = try XCTUnwrap((PostRenderer.preview(media)?["images"] as? [[String: Any]])?.first)
            XCTAssertEqual((image["variants"] as? [String: Any])?.count, 0)
        }
    }

    private func livePost(_ fields: [String: Any]) -> [String: Any] {
        var node: [String: Any] = [
            "__typename": "SubredditPost", "id": "t3_abc", "createdAt": "2026-11-24T04:47:09.150000+0000",
            "title": "t", "isSelfPost": false, "subreddit": ["id": "t5_x", "name": "x", "type": "PUBLIC"],
        ]
        node.merge(fields) { $1 }
        return node
    }

    private func still(_ name: String) -> [String: Any] {
        ["still": ["source": ["url": "https://i.redd.it/\(name).jpg", "dimensions": ["width": 10, "height": 20]]]]
    }

    /// `created`, `subreddit_name_prefixed`, the thumbnail's size, `is_video`,
    /// `is_gallery` and `crosspost_parent` (`spec/things.md` "Fields for the
    /// tweak's parsers").
    func testParserFields() throws {
        func render(_ fields: [String: Any]) throws -> [String: Any] {
            try XCTUnwrap(try renderer().thing(livePost(fields))["data"] as? [String: Any])
        }

        // A plain post: no thumbnail, no video, no gallery, no parent.
        let plain = try render(["media": NSNull()])
        XCTAssertEqual(plain["created"] as? Double, 1_795_495_629)
        XCTAssertEqual(plain["created"] as? Double, plain["created_utc"] as? Double)
        XCTAssertEqual(plain["subreddit_name_prefixed"] as? String, "r/x")
        XCTAssertTrue(plain["thumbnail_width"] is NSNull)
        XCTAssertTrue(plain["thumbnail_height"] is NSNull)
        XCTAssertEqual(plain["is_video"] as? Bool, false)
        XCTAssertNil(plain["is_gallery"])
        XCTAssertNil(plain["crosspost_parent"])

        // A thumbnail's size.
        let thumbnailed = try render(["thumbnail": ["url": "https://b.thumbs.redditmedia.com/t.jpg",
                                                    "dimensions": ["width": 140, "height": 78]]])
        XCTAssertEqual(thumbnailed["thumbnail_width"] as? Int, 140)
        XCTAssertEqual(thumbnailed["thumbnail_height"] as? Int, 78)

        // A stream makes a video; a still alone doesn't.
        XCTAssertEqual(try render(["media": ["streaming": ["hlsUrl": "https://v.redd.it/v/HLSPlaylist.m3u8"]]])["is_video"]
            as? Bool, true)
        XCTAssertEqual(try render(["media": still("s")])["is_video"] as? Bool, false)

        // A gallery, even an empty one.
        XCTAssertEqual(try render(["gallery": ["items": [Any]()]])["is_gallery"] as? Bool, true)
        XCTAssertNil(try render(["gallery": NSNull()])["is_gallery"])

        // A crosspost names its parent; the parent entry has no parent of its own.
        let parent = livePost(["id": "t3_parent", "media": NSNull()])
        let crosspost = try render(["media": NSNull(), "crosspostRoot": ["type": "POST", "post": parent]])
        XCTAssertEqual(crosspost["crosspost_parent"] as? String, "t3_parent")
        let entry = try XCTUnwrap((crosspost["crosspost_parent_list"] as? [[String: Any]])?.first)
        XCTAssertNil(entry["crosspost_parent"])
        XCTAssertEqual(entry["subreddit_name_prefixed"] as? String, "r/x")
    }

    /// Flair colours, type and template ID (`spec/things.md` "Flair colours"),
    /// for link and author flair alike, and their defaults without flair.
    func testFlairColours() throws {
        func flair(_ template: Any, textColor: String = "DARK", type: String = "richtext") -> [String: Any] {
            ["text": "f", "type": type, "textColor": textColor, "template": template]
        }
        func render(_ flair: Any) throws -> [String: Any] {
            try XCTUnwrap(try renderer().thing(livePost(["flair": flair, "authorFlair": flair]))["data"]
                as? [String: Any])
        }
        func field(_ data: [String: Any], _ side: String, _ name: String) -> Any? { data["\(side)_flair_\(name)"] }

        // Opaque: the first 7 characters, lowercased; the template's text colour wins.
        let opaque = try render(flair(["id": "tmpl", "backgroundRGBA": "#742DD2FF", "textColor": "LIGHT"]))
        for side in ["link", "author"] {
            XCTAssertEqual(field(opaque, side, "background_color") as? String, "#742dd2", side)
            XCTAssertEqual(field(opaque, side, "text_color") as? String, "light", side)
            XCTAssertEqual(field(opaque, side, "type") as? String, "richtext", side)
            XCTAssertEqual(field(opaque, side, "template_id") as? String, "tmpl", side)
        }

        // Fully transparent.
        let clear = try render(flair(["id": "tmpl", "backgroundRGBA": "#00000000"]))
        for side in ["link", "author"] {
            XCTAssertEqual(field(clear, side, "background_color") as? String, "transparent", side)
        }

        // Another alpha: the first 7 characters, as for FF.
        let halfway = try render(flair(["id": "tmpl", "backgroundRGBA": "#AABBCC80"]))
        XCTAssertEqual(halfway["link_flair_background_color"] as? String, "#aabbcc")

        // No colour, and no template at all: "", the flair's own text colour;
        // without a template ID, link leaves the key out and author sends null.
        for template in [["id": NSNull(), "backgroundRGBA": NSNull()] as Any, NSNull()] {
            let plain = try render(flair(template, type: "text"))
            for side in ["link", "author"] {
                XCTAssertEqual(field(plain, side, "background_color") as? String, "", side)
                XCTAssertEqual(field(plain, side, "text_color") as? String, "dark", side)
                XCTAssertEqual(field(plain, side, "type") as? String, "text", side)
            }
            XCTAssertNil(plain["link_flair_template_id"])
            XCTAssertTrue(plain["author_flair_template_id"] is NSNull)
        }

        // No flair: link `""`, `"dark"`; author null, null; both `"text"`.
        let none = try render(NSNull())
        XCTAssertEqual(none["link_flair_background_color"] as? String, "")
        XCTAssertEqual(none["link_flair_text_color"] as? String, "dark")
        XCTAssertEqual(none["link_flair_type"] as? String, "text")
        XCTAssertNil(none["link_flair_template_id"])
        XCTAssertTrue(none["author_flair_background_color"] is NSNull)
        XCTAssertTrue(none["author_flair_text_color"] is NSNull)
        XCTAssertEqual(none["author_flair_type"] as? String, "text")
        XCTAssertTrue(none["author_flair_template_id"] is NSNull)
        XCTAssertTrue(none.keys.contains("author_flair_template_id"))
    }

    /// A crosspost with no media of its own: the parent's still as `preview`,
    /// `post_hint: "link"` (self post or not) and `media: null`; with a text
    /// parent, no `preview` or `post_hint`.
    func testCrosspostWithoutOwnMedia() throws {
        let imageParent = livePost(["id": "t3_parent", "media": still("p").merging(["typeHint": "IMAGE"]) { $1 }])
        for isSelf in [false, true] {
            let node = livePost(["isSelfPost": isSelf, "media": NSNull(),
                                 "crosspostRoot": ["type": "POST", "post": imageParent]])
            let data = try XCTUnwrap(try renderer().thing(node)["data"] as? [String: Any])
            XCTAssertEqual(data["post_hint"] as? String, "link")
            XCTAssertNotNil(data["preview"])
            XCTAssertTrue(data["media"] is NSNull)
            let parents = try XCTUnwrap(data["crosspost_parent_list"] as? [[String: Any]])
            XCTAssertEqual(parents.count, 1)
            XCTAssertEqual(parents.first?["name"] as? String, "t3_parent")
            XCTAssertEqual(parents.first?["id"] as? String, "parent")
        }

        let textParent = livePost(["id": "t3_parent", "isSelfPost": true, "media": NSNull()])
        let node = livePost(["media": NSNull(), "crosspostRoot": ["type": "POST", "post": textParent]])
        let data = try XCTUnwrap(try renderer().thing(node)["data"] as? [String: Any])
        XCTAssertNil(data["post_hint"])
        XCTAssertNil(data["preview"])
        XCTAssertTrue(data["media"] is NSNull)
    }

    /// `selftext_html` (`spec/things.md` "Self text"): the fixed stand-in
    /// whenever `selftext` isn't empty, for every row of that table, and
    /// `null` (the key still sent) when it is.
    func testSelftextHTML() throws {
        func render(_ node: [String: Any]) throws -> [String: Any] {
            try XCTUnwrap(try renderer().thing(node)["data"] as? [String: Any])
        }
        let standIn = PostRenderer.selftextHTMLStandIn
        let body = "Some **text**"
        let text: [String: Any] = ["markdown": body]
        let image = still("i").merging(["typeHint": "IMAGE"]) { $1 }
        let video: [String: Any] = ["streaming": ["hlsUrl": "https://v.redd.it/v/HLSPlaylist.m3u8"]]
        let gallery: [String: Any] = ["items": [Any]()]
        let poll: [String: Any] = ["options": [Any](), "totalVoteCount": 0]
        let pollLink = "\n\n[View Poll](https://www.reddit.com/poll/abc)"
        let deleted: [String: Any] = ["__typename": "DeletedSubredditPost", "id": "t3_abc",
                                      "createdAt": "2026-11-24T04:47:09Z", "title": "t"]
        let profile: [String: Any] = ["__typename": "ProfilePost", "subreddit": NSNull(),
                                      "profile": ["id": "t5_p", "name": "u_someone"]]

        // Posts with text, and the text each renders.
        let withText: [(String, [String: Any], String)] = [
            ("text post", livePost(["isSelfPost": true, "content": text]), body),
            ("image with text", livePost(["media": image, "content": text]), body),
            ("video with text", livePost(["media": video, "content": text]), body),
            ("gallery with text", livePost(["gallery": gallery, "content": text]), body),
            ("profile post", livePost(profile.merging(["isSelfPost": true, "content": text]) { $1 }), body),
            ("poll without text", livePost(["isSelfPost": true, "poll": poll, "content": NSNull()]), pollLink),
            ("poll with text", livePost(["isSelfPost": true, "poll": poll, "content": text]), body + pollLink),
            ("deleted by its author", livePost(["removedByCategory": "DELETED", "content": NSNull()]), "[deleted]"),
            ("removed", livePost(["removedByCategory": "MODERATOR", "content": NSNull()]), "[removed]"),
            ("removed, text still shown", livePost(["removedByCategory": "MODERATOR", "content": text]), body),
            ("DeletedSubredditPost", deleted, "[deleted]"),
        ]
        for (name, node, selftext) in withText {
            let data = try render(node)
            XCTAssertEqual(data["selftext"] as? String, selftext, name)
            XCTAssertEqual(data["selftext_html"] as? String, standIn, name)
        }

        // Posts without text.
        let withoutText: [(String, [String: Any])] = [
            ("link post, no content", livePost([:])),
            ("null content", livePost(["isSelfPost": true, "content": NSNull()])),
            ("empty markdown", livePost(["isSelfPost": true, "content": ["markdown": ""]])),
            ("image", livePost(["media": image, "content": NSNull()])),
            ("video", livePost(["media": video, "content": NSNull()])),
            ("gallery", livePost(["gallery": gallery, "content": NSNull()])),
            ("profile post", livePost(profile.merging(["isSelfPost": true, "content": NSNull()]) { $1 })),
        ]
        for (name, node) in withoutText {
            let data = try render(node)
            XCTAssertEqual(data["selftext"] as? String, "", name)
            XCTAssertTrue(data["selftext_html"] is NSNull, name)
        }

        // A crosspost and its parent each go by their own text.
        func crosspost(_ fields: [String: Any], parent: [String: Any]) throws -> ([String: Any], [String: Any]) {
            let data = try render(livePost(fields.merging(["media": NSNull(),
                                                           "crosspostRoot": ["type": "POST", "post": parent]]) { $1 }))
            return (data, try XCTUnwrap((data["crosspost_parent_list"] as? [[String: Any]])?.first))
        }
        let textParent = livePost(["id": "t3_parent", "isSelfPost": true, "media": NSNull(), "content": text])
        let (bare, parentWithText) = try crosspost([:], parent: textParent)
        XCTAssertTrue(bare["selftext_html"] is NSNull)
        XCTAssertEqual(parentWithText["selftext"] as? String, body)
        XCTAssertEqual(parentWithText["selftext_html"] as? String, standIn)

        let (withOwnText, bareParent) = try crosspost(["content": text], parent: livePost(["id": "t3_parent"]))
        XCTAssertEqual(withOwnText["selftext_html"] as? String, standIn)
        XCTAssertEqual(bareParent["selftext"] as? String, "")
        XCTAssertTrue(bareParent["selftext_html"] is NSNull)

        let (_, deletedParent) = try crosspost([:], parent: deleted.merging(["id": "t3_parent"]) { $1 })
        XCTAssertEqual(deletedParent["selftext"] as? String, "[deleted]")
        XCTAssertEqual(deletedParent["selftext_html"] as? String, standIn)
    }

    // MARK: - Inline media in self text

    /// A `richtextMedia` entry. `fields` replace or add fields.
    private func asset(_ typename: String, _ id: String, _ mimetype: String, url: Any,
                       _ fields: [String: Any] = [:]) -> [String: Any] {
        var asset: [String: Any] = [
            "__typename": typename, "id": id, "mimetype": mimetype, "status": "VALID", "width": 800, "height": 600,
            "url": url, "userId": NSNull(),
            "small": ["url": "https://preview.redd.it/\(id)?width=108", "dimensions": ["width": 108, "height": 81]],
        ]
        for (key, value) in fields { asset[key] = value }
        return asset
    }

    private var image: [String: Any] { asset("ImageAsset", "img1", "image/jpeg", url: "https://i.redd.it/img1.jpeg") }
    /// An uploaded GIF as the iOS app and the desktop-web token report it.
    private var animatedGIF: [String: Any] {
        asset("AnimatedImageAsset", "gif1", "image/gif", url: "https://i.redd.it/gif1.gif",
              ["mp4Url": "https://preview.redd.it/gif1.gif?format=mp4&s=sig"])
    }
    /// An uploaded GIF as Android's operations report it: an `ImageAsset`.
    private var imageAssetGIF: [String: Any] {
        asset("ImageAsset", "gif2", "image/gif", url: "https://i.redd.it/gif2.gif")
    }
    private var giphy: [String: Any] {
        asset("ImageAsset", "giphy|abc123", "image/gif", url: "https://external-preview.redd.it/giphy1.gif?s=sig")
    }

    /// A live self post with this text and media, rendered.
    private func selfPost(_ markdown: String, _ media: Any, _ fields: [String: Any] = [:]) throws -> [String: Any] {
        let content: [String: Any] = ["markdown": markdown, "richtextMedia": media]
        let node = livePost(["isSelfPost": true, "content": content].merging(fields) { $1 })
        return try XCTUnwrap(try renderer().thing(node)["data"] as? [String: Any])
    }

    private func selftext(_ markdown: String, _ media: [[String: Any]]) throws -> String {
        try XCTUnwrap(try selfPost(markdown, media)["selftext"] as? String)
    }

    /// An uploaded still image: its `url` where the embed was, and its
    /// `media_metadata` entry still sent.
    func testSelftextStillImageEmbedBecomesItsURL() throws {
        let data = try selfPost("Look:\n\n![img](img1)\n\nNice.", [image])
        XCTAssertEqual(data["selftext"] as? String, "Look:\n\nhttps://i.redd.it/img1.jpeg\n\nNice.")
        XCTAssertEqual(data["selftext_html"] as? String, PostRenderer.selftextHTMLStandIn)
        let entry = try XCTUnwrap((data["media_metadata"] as? [String: [String: Any]])?["img1"])
        XCTAssertEqual(entry["e"] as? String, "Image")
        XCTAssertEqual((entry["s"] as? [String: Any])?["u"] as? String, "https://i.redd.it/img1.jpeg")
    }

    /// An uploaded GIF, whichever asset type reports it.
    func testSelftextGIFEmbedBecomesItsURL() throws {
        let data = try selfPost("![img](gif1)", [animatedGIF])
        XCTAssertEqual(data["selftext"] as? String, "https://i.redd.it/gif1.gif")
        let entry = try XCTUnwrap((data["media_metadata"] as? [String: [String: Any]])?["gif1"])
        XCTAssertEqual(entry["e"] as? String, "AnimatedImage")
        XCTAssertEqual(try selftext("![gif](gif2)", [imageAssetGIF]), "https://i.redd.it/gif2.gif")
    }

    /// A Giphy embed stays as it is, as in a comment.
    func testSelftextGiphyEmbedIsKept() throws {
        XCTAssertEqual(try selftext("![gif](giphy|abc123)", [giphy]), "![gif](giphy|abc123)")
        XCTAssertEqual(try selftext("![gif](giphy|abc123) ![img](img1)", [giphy, image]),
                       "![gif](giphy|abc123) https://i.redd.it/img1.jpeg")
    }

    /// An embed whose ID isn't a rendered entry's stays as it is: no entry,
    /// an entry of another kind, an entry with no `url`.
    func testSelftextEmbedWithoutAMatchingEntryIsKept() throws {
        XCTAssertEqual(try selftext("![img](img9)", [image]), "![img](img9)")
        XCTAssertEqual(try selftext("![img](img1)", []), "![img](img1)")
        XCTAssertEqual(try selfPost("![img](img1)", NSNull())["selftext"] as? String, "![img](img1)")
        let other = asset("SomeOtherAsset", "oth1", "image/png", url: "https://i.redd.it/oth1.png")
        XCTAssertEqual(try selftext("![img](oth1)", [other]), "![img](oth1)")
        let noURL = asset("ImageAsset", "img1", "image/jpeg", url: NSNull())
        XCTAssertEqual(try selftext("![img](img1)", [noURL]), "![img](img1)")
        // Without `richtextMedia` at all.
        let node = livePost(["isSelfPost": true, "content": ["markdown": "![img](img1)"]])
        let data = try XCTUnwrap(try renderer().thing(node)["data"] as? [String: Any])
        XCTAssertEqual(data["selftext"] as? String, "![img](img1)")
    }

    /// A video becomes the `reddit.com/link/…/player` URL with the post's
    /// ID (`livePost`'s is `t3_abc`), and gets no `media_metadata` entry.
    func testSelftextVideoEmbedBecomesItsPlayerURL() throws {
        let video: [String: Any] = ["__typename": "VideoAsset", "id": "vid1", "mimetype": "video/mp4",
                                    "dashUrl": "https://v.redd.it/vid1/DASHPlaylist.mpd",
                                    "hlsUrl": "https://v.redd.it/vid1/HLSPlaylist.m3u8", "width": 640, "height": 360]
        let data = try selfPost("Look:\n\n![video](vid1)", [video])
        XCTAssertEqual(data["selftext"] as? String, "Look:\n\nhttps://reddit.com/link/abc/video/vid1/player")
        XCTAssertNil(data["media_metadata"])
        // Next to an image, only the image has an entry.
        let mixed = try selfPost(#"![video](vid1 "") ![img](img1)"#, [video, image])
        XCTAssertEqual(mixed["selftext"] as? String,
                       "https://reddit.com/link/abc/video/vid1/player https://i.redd.it/img1.jpeg")
        XCTAssertEqual((mixed["media_metadata"] as? [String: Any]).map { Array($0.keys) }, ["img1"])
        // Another post's ID gives another URL.
        let other = try selfPost("![video](vid1)", [video], ["id": "t3_xyz"])
        XCTAssertEqual(other["selftext"] as? String, "https://reddit.com/link/xyz/video/vid1/player")
    }

    /// Captioned GIFs, as legacy writes them: the caption as a link's text.
    func testSelftextCaptionedEmbedsBecomeLinks() throws {
        let markdown = #"![gif](gif1 "First")"# + "\n\n" + #"![gif](gif2 "Second") ![img](img1 "No [b")"#
        XCTAssertEqual(try selftext(markdown, [animatedGIF, imageAssetGIF, image]),
                       "[First](https://i.redd.it/gif1.gif)\n\n"
                           + #"[Second](https://i.redd.it/gif2.gif) ![img](img1 "No [b")"#)
    }

    func testSelftextWithSeveralEmbeds() throws {
        let markdown = "![img](img1)\n\n![img](gif1) then ![gif](giphy|abc123), ![img](img9), "
            + "![gif](gif2) and ![img](img1) again"
        XCTAssertEqual(try selftext(markdown, [image, animatedGIF, imageAssetGIF, giphy]),
                       "https://i.redd.it/img1.jpeg\n\nhttps://i.redd.it/gif1.gif then ![gif](giphy|abc123), "
                           + "![img](img9), https://i.redd.it/gif2.gif and https://i.redd.it/img1.jpeg again")
    }

    /// The same text everywhere a post's `selftext` is rendered: a removed
    /// post whose text is still shown, a crosspost's parent, and a poll's
    /// text before its link. The placeholder of a deleted post doesn't
    /// change.
    func testSelftextEmbedsInOtherRows() throws {
        let removed = try selfPost("![img](img1)", [image], ["removedByCategory": "MODERATOR"])
        XCTAssertEqual(removed["selftext"] as? String, "https://i.redd.it/img1.jpeg")

        let parent = livePost(["id": "t3_parent", "isSelfPost": true, "media": NSNull(),
                               "content": ["markdown": "![img](img1)", "richtextMedia": [image]]])
        let crosspost = try XCTUnwrap(try renderer().thing(livePost([
            "media": NSNull(), "crosspostRoot": ["type": "POST", "post": parent],
        ]))["data"] as? [String: Any])
        let parentData = try XCTUnwrap((crosspost["crosspost_parent_list"] as? [[String: Any]])?.first)
        XCTAssertEqual(parentData["selftext"] as? String, "https://i.redd.it/img1.jpeg")
        XCTAssertEqual(crosspost["selftext"] as? String, "")

        let poll: [String: Any] = ["options": [Any](), "totalVoteCount": 0]
        XCTAssertEqual(try selfPost("![img](img1)", [image], ["poll": poll])["selftext"] as? String,
                       "https://i.redd.it/img1.jpeg\n\n[View Poll](https://www.reddit.com/poll/abc)")

        let deleted = try selfPost("![img](img1)", [image], ["removedByCategory": "DELETED", "content": NSNull()])
        XCTAssertEqual(deleted["selftext"] as? String, "[deleted]")
    }

    /// The stand-in is the string `spec/things.md` gives under "Self text",
    /// "`selftext_html`" (the fenced block right after that paragraph opens),
    /// character for character.
    func testSelftextHTMLStandInIsTheSpecs() throws {
        XCTAssertEqual(PostRenderer.selftextHTMLStandIn,
                       #"<!-- SC_OFF --><div class="md"><span></span></div><!-- SC_ON -->"#)

        let file = Fixture.root.deletingLastPathComponent().appendingPathComponent("spec/things.md")
        let lines = try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n")
        let paragraph = try XCTUnwrap(lines.firstIndex { $0.hasPrefix("**`selftext_html`.**") },
                                      "spec/things.md has no `selftext_html` paragraph")
        let open = try XCTUnwrap(lines[(paragraph + 1)...].firstIndex { $0.hasPrefix("```") })
        let close = try XCTUnwrap(lines[(open + 1)...].firstIndex { $0.hasPrefix("```") })
        XCTAssertTrue(lines[(paragraph + 1)..<open].allSatisfy { $0.isEmpty }, "the block isn't that paragraph's")
        XCTAssertEqual(Array(lines[(open + 1)..<close]), [PostRenderer.selftextHTMLStandIn])
    }

    /// `approved`, `removed`, `spam` and `ignore_reports` are left out unless
    /// the viewer can moderate the post; then they're `false` and
    /// `num_reports` is `0`. The same for deleted posts.
    func testModeratorFields() throws {
        let flags = ["approved", "removed", "spam", "ignore_reports"]
        let deleted: [String: Any] = ["__typename": "DeletedSubredditPost", "id": "t3_abc",
                                      "createdAt": "2026-11-24T04:47:09Z", "title": "t"]
        for node in [livePost([:]), deleted] {
            let data = try XCTUnwrap(try renderer().thing(node)["data"] as? [String: Any])
            for flag in flags { XCTAssertNil(data[flag], flag) }
            XCTAssertTrue(data["num_reports"] is NSNull)
        }

        let moderated = [
            livePost(["subreddit": ["id": "t5_x", "name": "x", "modPermissions": ["isAllAllowed": true]]]),
            deleted.merging(["subreddit": ["id": "t5_x", "name": "x", "modPermissions": [String: Any]()]]) { $1 },
        ]
        for node in moderated {
            let data = try XCTUnwrap(try renderer().thing(node)["data"] as? [String: Any])
            XCTAssertEqual(data["can_mod_post"] as? Bool, true)
            for flag in flags { XCTAssertEqual(data[flag] as? Bool, false, flag) }
            XCTAssertEqual(data["num_reports"] as? Int, 0)
        }
    }

    /// `author` falls back from `displayName` to `name`; with neither it's
    /// `[deleted]` and `author_fullname` is left out.
    func testAuthorFallback() throws {
        let cases: [([String: Any], String, String?)] = [
            (["id": "t2_a", "displayName": "shown", "name": "other"], "shown", "t2_a"),
            (["id": "t2_a", "name": "android"], "android", "t2_a"),
            (["id": "t2_a"], "[deleted]", nil),
        ]
        for (author, name, fullname) in cases {
            let data = try XCTUnwrap(try renderer().thing(livePost(["authorInfo": author]))["data"] as? [String: Any])
            XCTAssertEqual(data["author"] as? String, name)
            XCTAssertEqual(data["author_fullname"] as? String, fullname)
        }
        let data = try XCTUnwrap(try renderer().thing(livePost(["authorInfo": NSNull()]))["data"] as? [String: Any])
        XCTAssertEqual(data["author"] as? String, "[deleted]")
        XCTAssertNil(data["author_fullname"])
    }

    func testUnknownTypeFails() {
        XCTAssertThrowsError(try renderer().thing(["__typename": "AdPost", "id": "t3_abc"]))
    }

    func testDeletedPostTakesStoredSubredditType() throws {
        let store = Store()
        store.put(.subreddits, account: "t2_account", key: "testsubreddit", value: ["type": "PRIVATE"],
                  now: 1_800_000_000)
        let node: [String: Any] = [
            "__typename": "DeletedSubredditPost", "id": "t3_abc", "title": "t", "permalink": NSNull(),
            "url": "https://www.reddit.com/r/TestSubreddit/comments/abc/t/", "createdAt": "2026-11-24T04:52:41.351000+0000",
            "editedAt": NSNull(), "commentCount": 0, "isSelfPost": true, "suggestedCommentSort": "BLANK",
            "subreddit": ["id": "t5_x", "name": "TestSubreddit", "modPermissions": NSNull()],
        ]
        let data = try XCTUnwrap(
            try PostRenderer(store: store, account: "t2_account", now: 1_800_000_010).thing(node)["data"] as? [String: Any])
        XCTAssertEqual(data["subreddit_type"] as? String, "private")
        XCTAssertEqual(data["id"] as? String, "abc")
        XCTAssertEqual(data["name"] as? String, "t3_abc")
        XCTAssertEqual(data["created"] as? Double, data["created_utc"] as? Double)
        XCTAssertEqual(data["subreddit_name_prefixed"] as? String, "r/TestSubreddit")
        XCTAssertEqual(data["is_video"] as? Bool, false)
        XCTAssertTrue(data["thumbnail_width"] is NSNull)
        XCTAssertTrue(data["thumbnail_height"] is NSNull)
        XCTAssertNil(data["is_gallery"])
        XCTAssertNil(data["crosspost_parent"])
        XCTAssertEqual(data["link_flair_background_color"] as? String, "")
        XCTAssertEqual(data["link_flair_text_color"] as? String, "dark")
        XCTAssertEqual(data["link_flair_type"] as? String, "text")
        XCTAssertNil(data["link_flair_template_id"])
        XCTAssertEqual(data["author_flair_background_color"] as? String, "")
        XCTAssertEqual(data["author_flair_text_color"] as? String, "dark")
        XCTAssertTrue(data["author_flair_template_id"] is NSNull)
        XCTAssertNil(data["author_flair_type"])
        // A null permalink falls back to the path of the URL.
        XCTAssertEqual(data["permalink"] as? String, "/r/TestSubreddit/comments/abc/t/")
        XCTAssertTrue(data["suggested_sort"] is NSNull)
        XCTAssertEqual(data["url"] as? String, "")
        XCTAssertEqual(data["created_utc"] as? Double, 1_795_495_961)

        // Another account's store doesn't answer.
        let other = try XCTUnwrap(
            try PostRenderer(store: store, account: "t2_other", now: 1_800_000_010).thing(node)["data"] as? [String: Any])
        XCTAssertEqual(other["subreddit_type"] as? String, "public")
    }

    func testFlairRichtextForms() {
        let list = #"[{"e":"emoji","a":":x:","u":"https://e/x"},{"e":"text","t":"hi"}]"#
        XCTAssertTrue(PostComparison.same(PostRenderer.flairRichtext(list),
                                          [["e": "emoji", "a": ":x:", "u": "https://e/x"], ["e": "text", "t": "hi"]]))
        let document = #"{"document":[{"c":[{"e":"text","t":"a","f":[[1,0,1]]}],"e":"par"}]}"#
        XCTAssertTrue(PostComparison.same(PostRenderer.flairRichtext(document), [["e": "text", "t": "a"]]))
        XCTAssertTrue(PostRenderer.flairRichtext(NSNull()).isEmpty)
        XCTAssertTrue(PostRenderer.flairRichtext("not json").isEmpty)
    }

    /// The comparison itself notices a wrong field.
    func testComparisonCatchesDifferences() throws {
        let fixture = try Fixture("edge-poll/replay-desktop-web")
        let node = try XCTUnwrap(fixture.postNodes("PostInfoById").values.first)
        let legacy = try XCTUnwrap(fixture.legacy.first { $0.expectedFile.hasPrefix("expected/comments-") })
        let expected = try XCTUnwrap(
            (((legacy.expected as? [[String: Any]])?.first?["data"] as? [String: Any])?["children"]
                as? [[String: Any]])?.first?["data"] as? [String: Any])
        var data = try XCTUnwrap(try renderer().thing(node)["data"] as? [String: Any])
        data["title"] = "something else"
        data["locked"] = 1
        // Legacy has HTML for the poll link; its content isn't compared, its absence is.
        data["selftext_html"] = NSNull()
        var comparison = PostComparison(compareText: true, viewer: "houston_test_user")
        comparison.compare(data, expected, at: "")
        XCTAssertEqual(comparison.mismatches.count, 3, "\(comparison.mismatches)")
    }
}

final class TimestampTests: XCTestCase {
    func testParsesGraphQLTimestamps() {
        XCTAssertEqual(Timestamp.legacySeconds("2026-11-24T04:47:09.150000+0000"), 1_795_495_629)
        XCTAssertEqual(Timestamp.milliseconds("2026-11-27T04:44:04.568000+0000"), 1_795_754_644_568)
        XCTAssertEqual(Timestamp.epochSeconds("1970-01-01T00:00:00Z"), 0)
        XCTAssertEqual(Timestamp.epochSeconds("1970-01-01T01:00:00+01:00"), 0)
        XCTAssertEqual(Timestamp.epochSeconds("2000-02-29T00:00:00-0100"), 951_786_000)
        XCTAssertNil(Timestamp.epochSeconds("2026-11-24"))
        XCTAssertNil(Timestamp.epochSeconds("2026-11-24T04:47:09.+0000"))
    }
}
