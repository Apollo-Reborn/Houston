// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
@testable import Houston
import XCTest

/// The comment renderer on its own, on nodes built here: a comment's inline
/// media (`spec/things.md` "Inline media in comments"). No fixture shows the
/// `body` rule (the scrubber replaces a comment's whole text) and none has an
/// uploaded GIF; the captured `media_metadata` pairs are compared with legacy
/// in `CommentsFixtureTests.testInlineMediaPairs`.
final class CommentRendererTests: XCTestCase {
    // MARK: - Nodes

    /// A `richtextMedia` entry with two sized renditions. `fields` replace
    /// or add fields.
    private func asset(_ typename: String, _ id: String, _ mimetype: String, url: Any,
                       _ fields: [String: Any] = [:]) -> [String: Any] {
        var asset: [String: Any] = [
            "__typename": typename, "id": id, "mimetype": mimetype, "status": "VALID", "width": 800, "height": 600,
            "url": url, "userId": NSNull(),
            "medium": ["url": "https://preview.redd.it/\(id)?width=216", "dimensions": ["width": 216, "height": 162]],
            "small": ["url": "https://preview.redd.it/\(id)?width=108", "dimensions": ["width": 108, "height": 81]],
            "large": NSNull(), "xlarge": NSNull(), "xxlarge": NSNull(), "xxxlarge": NSNull(),
        ]
        for (key, value) in fields { asset[key] = value }
        return asset
    }

    /// An uploaded still image.
    private var image: [String: Any] { asset("ImageAsset", "img1", "image/png", url: "https://i.redd.it/img1.png") }
    /// An uploaded GIF as Android's `PostComments` reports it: an `ImageAsset`.
    private var uploadedGIF: [String: Any] { asset("ImageAsset", "gif1", "image/gif", url: "https://i.redd.it/gif1.gif") }
    /// A Giphy GIF as Android's `PostComments` reports it.
    private var giphy: [String: Any] {
        asset("ImageAsset", "giphy|abc123", "image/gif", url: "https://external-preview.redd.it/giphy1.gif?s=sig")
    }
    /// A Giphy GIF as the iOS app's operation reports it, with an `mp4Url`.
    private var animatedGiphy: [String: Any] {
        asset("AnimatedImageAsset", "giphy|abc123", "image/gif", url: "https://external-preview.redd.it/giphy1.gif?s=sig",
              ["mp4Url": "https://external-preview.redd.it/giphy1.gif?format=mp4&s=sig"])
    }
    /// An uploaded video as GraphQL reports it: no `url`, only stream URLs.
    private var video: [String: Any] {
        var video = asset("VideoAsset", "vid1", "video/mp4", url: NSNull(),
                          ["dashUrl": "https://v.redd.it/vid1/DASHPlaylist.mpd",
                           "hlsUrl": "https://v.redd.it/vid1/HLSPlaylist.m3u8"])
        video["url"] = nil
        return video
    }
    /// What legacy writes for `video` in the comment `render` builds (`t1_c1`).
    private let videoURL = "https://reddit.com/link/c1/video/vid1/player"
    /// An asset type Houston doesn't render.
    private var other: [String: Any] { asset("SomeOtherAsset", "oth1", "image/png", url: "https://i.redd.it/oth1.png") }

    /// The `data` of a live comment with this text and media, rendered on
    /// its own as `/api/morechildren` would send it.
    private func render(_ markdown: String, _ media: Any) throws -> [String: Any] {
        let tree = CommentTrees.comment("t1_c1", depth: 0, [
            "content": ["__typename": "Content", "markdown": markdown, "richtextMedia": media] as [String: Any],
        ])
        let renderer = CommentRenderer(store: Store(), account: "t2_account", now: 1_800_000_000,
                                       post: CommentRenderer.PostContext(fullname: "t3_post1"), sort: "CONFIDENCE")
        let things = try renderer.flat(try CommentForest.parse([tree]))
        XCTAssertEqual(things.count, 1)
        return try XCTUnwrap(things.first?["data"] as? [String: Any])
    }

    private func body(_ markdown: String, _ media: [[String: Any]]) throws -> String {
        try XCTUnwrap(try render(markdown, media)["body"] as? String)
    }

    private func metadata(_ media: Any) throws -> [String: [String: Any]]? {
        try render("Some text.", media)["media_metadata"] as? [String: [String: Any]]
    }

    // MARK: - `body`

    func testUploadedImageEmbedBecomesItsURL() throws {
        XCTAssertEqual(try body("![img](img1)", [image]), "https://i.redd.it/img1.png")
        // A JPEG the same way.
        let jpeg = asset("ImageAsset", "img2", "image/jpeg", url: "https://i.redd.it/img2.jpeg")
        XCTAssertEqual(try body("![img](img2)", [jpeg]), "https://i.redd.it/img2.jpeg")
    }

    /// Legacy writes an uploaded GIF's `i.redd.it` URL where the embed was,
    /// whichever asset type reports the GIF.
    func testUploadedGIFEmbedBecomesItsURL() throws {
        XCTAssertEqual(try body("![gif](gif1)", [uploadedGIF]), "https://i.redd.it/gif1.gif")
        let animated = asset("AnimatedImageAsset", "gif1", "image/gif", url: "https://i.redd.it/gif1.gif",
                             ["mp4Url": "https://preview.redd.it/gif1.gif?format=mp4&s=sig"])
        XCTAssertEqual(try body("![gif](gif1)", [animated]), "https://i.redd.it/gif1.gif")
    }

    /// Legacy keeps a Giphy embed; Apollo draws it from `media_metadata`.
    func testGiphyEmbedIsKept() throws {
        for entry in [giphy, animatedGiphy] {
            let comment = try render("![gif](giphy|abc123)", [entry])
            XCTAssertEqual(comment["body"] as? String, "![gif](giphy|abc123)")
            XCTAssertNotNil((comment["media_metadata"] as? [String: Any])?["giphy|abc123"])
        }
        // Next to an uploaded image, only the image's embed changes.
        XCTAssertEqual(try body("![gif](giphy|abc123) ![img](img1)", [giphy, image]),
                       "![gif](giphy|abc123) https://i.redd.it/img1.png")
    }

    func testEmbedWithoutAMatchingEntryIsKept() throws {
        XCTAssertEqual(try body("![img](img9)", [image]), "![img](img9)")
        XCTAssertEqual(try body("![img](img9)", []), "![img](img9)")
        // The whole ID, exactly: not part of one, not one in another case.
        for other in ["![img](img)", "![img](img10)", "![img](IMG1)", "![img](ximg1)"] {
            XCTAssertEqual(try body(other, [image]), other)
        }
    }

    /// An entry of a kind Houston doesn't render gives no `media_metadata`,
    /// so its embed isn't replaced either.
    func testEmbedOfAnotherAssetTypeIsKept() throws {
        let comment = try render("![img](oth1)", [other])
        XCTAssertEqual(comment["body"] as? String, "![img](oth1)")
        XCTAssertNil(comment["media_metadata"])
        XCTAssertEqual(try body("![img](oth1) ![img](img1)", [other, image]), "![img](oth1) https://i.redd.it/img1.png")
    }

    /// A video becomes the `reddit.com/link/…/player` URL with the comment's
    /// ID, which Apollo plays from the asset ID; it gets no `media_metadata`
    /// entry, as legacy sends none.
    func testVideoEmbedBecomesItsPlayerURL() throws {
        let comment = try render("![video](vid1)", [video])
        XCTAssertEqual(comment["body"] as? String, videoURL)
        XCTAssertNil(comment["media_metadata"])
        // The URL doesn't need the entry's stream URLs, nor a `url`.
        let bare: [String: Any] = ["__typename": "VideoAsset", "id": "vid1"]
        XCTAssertEqual(try body("Watch: ![video](vid1)", [bare]), "Watch: " + videoURL)
        // A Giphy ID is kept whatever its type.
        let giphyVideo: [String: Any] = ["__typename": "VideoAsset", "id": "giphy|abc123"]
        XCTAssertEqual(try body("![video](giphy|abc123)", [giphyVideo]), "![video](giphy|abc123)")
    }

    /// A caption makes the URL a link with the caption as its text, for each
    /// kind.
    func testCaptionedEmbedsBecomeLinks() throws {
        XCTAssertEqual(try body(#"![img](img1 "A cat")"#, [image]), "[A cat](https://i.redd.it/img1.png)")
        XCTAssertEqual(try body(#"![gif](gif1 "It moves")"#, [uploadedGIF]), "[It moves](https://i.redd.it/gif1.gif)")
        XCTAssertEqual(try body(#"![video](vid1 "Watch this")"#, [video]), "[Watch this](\(videoURL))")
        // Anything else is allowed in a caption: parentheses, quotes of
        // other kinds, other scripts, and spaces at either end.
        let caption = " caf\u{E9} (1) 'q' \u{1F600} !x) "
        XCTAssertEqual(try body("![img](img1 \"\(caption)\")", [image]), "[\(caption)](https://i.redd.it/img1.png)")
        // A Giphy embed or one without an entry is kept with its caption.
        for kept in [#"![gif](giphy|abc123 "Hi")"#, #"![img](img9 "Hi")"#] {
            XCTAssertEqual(try body(kept, [giphy, image]), kept)
        }
    }

    /// An empty caption counts as none: the bare URL, not a link with no
    /// text.
    func testEmptyCaptionGivesTheBareURL() throws {
        XCTAssertEqual(try body(#"![img](img1 "")"#, [image]), "https://i.redd.it/img1.png")
        XCTAssertEqual(try body(#"![video](vid1 "")"#, [video]), videoURL)
        // A caption of only a space is a caption.
        XCTAssertEqual(try body(#"![img](img1 " ")"#, [image]), "[ ](https://i.redd.it/img1.png)")
    }

    /// A caption with `"`, `[`, `]` or a line break isn't one: the embed is
    /// kept.
    func testCaptionWithAForbiddenCharacterIsKept() throws {
        for caption in [#"a "b" c"#, "a [b", "a ]b", "two\nlines", "two\r\nlines"] {
            let markdown = "![img](img1 \"\(caption)\")"
            XCTAssertEqual(try body(markdown, [image]), markdown, caption.debugDescription)
            let videoMarkdown = "![video](vid1 \"\(caption)\")"
            XCTAssertEqual(try body(videoMarkdown, [video]), videoMarkdown, caption.debugDescription)
        }
    }

    func testEmbedOfAnEntryWithoutAURLIsKept() throws {
        let null = asset("ImageAsset", "img1", "image/png", url: NSNull())
        XCTAssertEqual(try body("![img](img1)", [null]), "![img](img1)")
        var absent = null
        absent["url"] = nil
        XCTAssertEqual(try body("![img](img1)", [absent]), "![img](img1)")
        let gif = asset("ImageAsset", "gif1", "image/gif", url: NSNull())
        XCTAssertEqual(try body("![gif](gif1)", [gif]), "![gif](gif1)")
    }

    /// An embed with anything more between the parentheses, such as a title,
    /// isn't the form legacy replaces.
    func testEmbedWithMoreInsideTheParenthesesIsKept() throws {
        for other in ["![img](img1 )", "![img]( img1)", "![img](img1#x)", "![img](https://example.com/img1)",
                      "![img](img1", #"![img](img1 'A title')"#, #"![img](img1  "A title")"#,
                      #"![img](img1 "A title" )"#, #"![img](img1 "A title"x)"#, #"![img](img1 "A title""#,
                      #"![img](img1 "A title"#, #"![img](img1"A title")"#, #"![img](img1 A title)"#,
                      #"![img](img1 "a" "b")"#, "![img](img1\t\"A title\")"] {
            XCTAssertEqual(try body(other, [image]), other)
            let videoMarkdown = other.replacingOccurrences(of: "img1", with: "vid1")
            XCTAssertEqual(try body(videoMarkdown, [video]), videoMarkdown)
        }
    }

    /// Captioned and bare embeds of each kind together, among kept ones.
    func testMixedEmbedsInOneBody() throws {
        let markdown = #"![img](img1 "One") ![video](vid1)"# + "\n\n"
            + #"![gif](gif1) ![gif](giphy|abc123 "G") ![video](vid1 "Two") ![img](img1 "a [b") ![img](img1)"#
        XCTAssertEqual(try body(markdown, [image, uploadedGIF, giphy, video]),
                       "[One](https://i.redd.it/img1.png) \(videoURL)\n\nhttps://i.redd.it/gif1.gif "
                           + #"![gif](giphy|abc123 "G") [Two](\#(videoURL)) ![img](img1 "a [b") https://i.redd.it/img1.png"#)
    }

    func testSeveralEmbedsInOneBody() throws {
        let markdown = "![img](img1)\n\n![gif](gif1) then ![gif](giphy|abc123), ![img](img9) and ![img](img1) again"
        XCTAssertEqual(try body(markdown, [image, uploadedGIF, giphy]),
                       "https://i.redd.it/img1.png\n\nhttps://i.redd.it/gif1.gif then ![gif](giphy|abc123), "
                           + "![img](img9) and https://i.redd.it/img1.png again")
        // Back to back, with nothing between them.
        XCTAssertEqual(try body("![img](img1)![gif](gif1)", [image, uploadedGIF]),
                       "https://i.redd.it/img1.pnghttps://i.redd.it/gif1.gif")
    }

    func testTextAroundAnEmbedIsUntouched() throws {
        let before = "Caf\u{E9} \u{1F600} **bold** [link](https://example.com/a_(b)) and [img1](img1)!\r\n\r\n> quote !"
        let after = "!\n\n    code ![not an embed] (img1)\n* item \\[x\\] (img1) ![img1]"
        XCTAssertEqual(try body(before + "![img](img1)" + after, [image]), before + "https://i.redd.it/img1.png" + after)
        // Without an embed the text is the markdown as it is.
        XCTAssertEqual(try body(before + after, [image]), before + after)
        XCTAssertEqual(try body("", [image]), "")
    }

    /// The text between `![` and `]` can be anything; GraphQL was seen
    /// writing `img` and `gif`.
    func testAlternativeTextOtherThanImgOrGif() throws {
        for alternative in ["a photo of a cat", "IMG", "gif", "x", "img 1 (large) [draft", "caf\u{E9} \u{1F600}"] {
            XCTAssertEqual(try body("![\(alternative)](img1)", [image]), "https://i.redd.it/img1.png", alternative)
        }
    }

    /// An embed's text has no line break and no `]`.
    func testAlternativeTextWithALineBreakIsNotAnEmbed() throws {
        for other in ["![two\nlines](img1)", "![two\r\nlines](img1)", "![two\rlines](img1)", "![\n](img1)",
                      "![a]b](img1)", "![img]\n(img1)"] {
            XCTAssertEqual(try body(other, [image]), other, other.debugDescription)
        }
        // A real embed after a broken one is still replaced.
        XCTAssertEqual(try body("![broken\n![img](img1)", [image]), "![broken\nhttps://i.redd.it/img1.png")
    }

    // MARK: - `media_metadata`

    private let renditions: [[String: Any]] = [
        ["x": 108, "y": 81, "u": "https://preview.redd.it/img1?width=108"],
        ["x": 216, "y": 162, "u": "https://preview.redd.it/img1?width=216"],
    ]

    func testStillImageMetadata() throws {
        let media = try XCTUnwrap(try metadata([image]))
        XCTAssertEqual(Array(media.keys), ["img1"])
        XCTAssertTrue(PostComparison.same(media["img1"], [
            "status": "valid", "e": "Image", "m": "image/png", "id": "img1",
            "s": ["x": 800, "y": 600, "u": "https://i.redd.it/img1.png"] as [String: Any],
            // The sized renditions GraphQL has, in ascending width.
            "p": renditions,
        ] as [String: Any]), "\(media)")

        let jpeg = asset("ImageAsset", "img2", "image/jpeg", url: "https://i.redd.it/img2.jpeg", ["width": 1200, "height": 900])
        let entry = try XCTUnwrap(try metadata([jpeg])?["img2"])
        XCTAssertEqual(entry["e"] as? String, "Image")
        XCTAssertEqual(entry["m"] as? String, "image/jpeg")
        XCTAssertTrue(PostComparison.same(entry["s"], ["x": 1200, "y": 900, "u": "https://i.redd.it/img2.jpeg"] as [String: Any]))
    }

    /// Android's `PostComments` reports every GIF as an `ImageAsset` with
    /// `mimetype: "image/gif"` and no `mp4Url`: an `AnimatedImage` with
    /// `s.gif` and no `s.mp4`, and without legacy's `t` and `ext`.
    func testGIFAsImageAssetMetadata() throws {
        let media = try XCTUnwrap(try metadata([uploadedGIF, giphy]))
        XCTAssertEqual(Set(media.keys), ["gif1", "giphy|abc123"])
        XCTAssertTrue(PostComparison.same(media["gif1"], [
            "status": "valid", "e": "AnimatedImage", "m": "image/gif", "id": "gif1",
            "s": ["x": 800, "y": 600, "gif": "https://i.redd.it/gif1.gif"] as [String: Any],
            "p": [["x": 108, "y": 81, "u": "https://preview.redd.it/gif1?width=108"],
                  ["x": 216, "y": 162, "u": "https://preview.redd.it/gif1?width=216"]],
        ] as [String: Any]), "\(media)")
        let entry = try XCTUnwrap(media["giphy|abc123"])
        XCTAssertEqual(Set(entry.keys), ["status", "e", "m", "s", "p", "id"])
        XCTAssertEqual(entry["e"] as? String, "AnimatedImage")
        XCTAssertEqual(entry["m"] as? String, "image/gif")
        XCTAssertEqual(entry["status"] as? String, "valid")
        XCTAssertEqual(entry["id"] as? String, "giphy|abc123")
        XCTAssertTrue(PostComparison.same(entry["s"], [
            "x": 800, "y": 600, "gif": "https://external-preview.redd.it/giphy1.gif?s=sig",
        ] as [String: Any]), "\(entry)")
    }

    /// The iOS app's operation sends an `AnimatedImageAsset`, which has an
    /// `mp4Url`: `s.mp4`, next to `s.gif`.
    func testGIFAsAnimatedImageAssetMetadata() throws {
        let entry = try XCTUnwrap(try metadata([animatedGiphy])?["giphy|abc123"])
        XCTAssertEqual(Set(entry.keys), ["status", "e", "m", "s", "p", "id"])
        XCTAssertEqual(entry["e"] as? String, "AnimatedImage")
        XCTAssertEqual(entry["m"] as? String, "image/gif")
        XCTAssertEqual(entry["status"] as? String, "valid")
        XCTAssertTrue(PostComparison.same(entry["s"], [
            "x": 800, "y": 600, "gif": "https://external-preview.redd.it/giphy1.gif?s=sig",
            "mp4": "https://external-preview.redd.it/giphy1.gif?format=mp4&s=sig",
        ] as [String: Any]), "\(entry)")
        XCTAssertEqual((entry["p"] as? [[String: Any]])?.map { $0["x"] as? Int }, [108, 216])

        // `s.mp4` only when the entry has an `mp4Url`.
        var without = animatedGiphy
        without["mp4Url"] = NSNull()
        XCTAssertTrue(PostComparison.same(try metadata([without])?["giphy|abc123"]?["s"], [
            "x": 800, "y": 600, "gif": "https://external-preview.redd.it/giphy1.gif?s=sig",
        ] as [String: Any]))
    }

    /// `mimetype` is compared case-insensitively, and sent as it came.
    func testMimetypeInAnotherLetterCase() throws {
        for mimetype in ["IMAGE/GIF", "Image/Gif", "image/GIF"] {
            let gif = asset("ImageAsset", "gif1", mimetype, url: "https://i.redd.it/gif1.gif")
            let entry = try XCTUnwrap(try metadata([gif])?["gif1"], mimetype)
            XCTAssertEqual(entry["e"] as? String, "AnimatedImage", mimetype)
            XCTAssertEqual(entry["m"] as? String, mimetype)
            XCTAssertTrue(PostComparison.same(entry["s"], ["x": 800, "y": 600, "gif": "https://i.redd.it/gif1.gif"] as [String: Any]),
                          mimetype)
        }
        let png = asset("ImageAsset", "img1", "IMAGE/PNG", url: "https://i.redd.it/img1.png")
        let entry = try XCTUnwrap(try metadata([png])?["img1"])
        XCTAssertEqual(entry["e"] as? String, "Image")
        XCTAssertEqual(entry["m"] as? String, "IMAGE/PNG")
        XCTAssertTrue(PostComparison.same(entry["s"], ["x": 800, "y": 600, "u": "https://i.redd.it/img1.png"] as [String: Any]))
    }

    func testOtherAssetTypesAreLeftOut() throws {
        // Whatever its `mimetype`: only the two image asset types are rendered.
        let other = asset("SomeOtherAsset", "other1", "image/gif", url: "https://i.redd.it/other1.gif")
        let media = try XCTUnwrap(try metadata([video, image, other]))
        XCTAssertEqual(Array(media.keys), ["img1"])
    }

    /// No `media_metadata` key at all when `richtextMedia` is empty or holds
    /// nothing Houston renders.
    func testNoMediaMetadataWhenNothingRenders() throws {
        XCTAssertNil(try render("Some text.", [Any]())["media_metadata"])
        XCTAssertNil(try render("Some text.", [video])["media_metadata"])
        XCTAssertNil(try render("Some text.", NSNull())["media_metadata"])
        // The text is still the markdown.
        XCTAssertEqual(try render("![img](img1)", [video])["body"] as? String, "![img](img1)")
        XCTAssertEqual(try render("![img](img1)", NSNull())["body"] as? String, "![img](img1)")
    }
}
