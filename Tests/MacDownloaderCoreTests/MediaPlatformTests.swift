import XCTest
@testable import MacDownloaderCore

final class MediaPlatformTests: XCTestCase {
    func testClassifiesUrlsFromConversation() {
        XCTAssertEqual(
            MediaPlatform.classify(urlString: "https://www.facebook.com/stories/1486053078082747/UzpfSVNDOjExMjQ1MjIwODM3NTg3NjY=/?view_single=1"),
            .facebookStory
        )
        XCTAssertEqual(
            MediaPlatform.classify(urlString: "https://www.facebook.com/share/r/1Th5XB9pEb/"),
            .facebookReel
        )
        XCTAssertEqual(
            MediaPlatform.classify(urlString: "https://www.facebook.com/share/p/1HgXYuwn49/"),
            .facebookPost
        )
        XCTAssertEqual(
            MediaPlatform.classify(urlString: "https://www.facebook.com/photo/?fbid=3391403857916673&set=pcb.3391403941249998"),
            .facebookPost
        )
        XCTAssertEqual(
            MediaPlatform.classify(urlString: "https://www.facebook.com/share/v/18CQi6q14Z/?mibextid=wwXIfr"),
            .facebookVideo
        )
        XCTAssertEqual(
            MediaPlatform.classify(urlString: "https://fb.watch/abc123/"),
            .facebookVideo
        )
        XCTAssertEqual(
            MediaPlatform.classify(urlString: "https://www.instagram.com/p/DgTwSgWmW7I/?img_index=4"),
            .instagramPost
        )
        XCTAssertEqual(
            MediaPlatform.classify(urlString: "https://www.instagram.com/reel/XYZ123/"),
            .instagramReel
        )
        XCTAssertEqual(
            MediaPlatform.classify(urlString: "https://www.threads.com/share/_tJ4oORQs"),
            .threads
        )
        XCTAssertEqual(
            MediaPlatform.classify(urlString: "https://www.threads.net/@biris_/post/DgMFEU3EvBn"),
            .threads
        )
        XCTAssertEqual(
            MediaPlatform.classify(urlString: "https://youtu.be/dQw4w9WgXcQ"),
            .youtube
        )
    }
}
