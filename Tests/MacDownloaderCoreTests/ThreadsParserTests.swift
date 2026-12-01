import XCTest
@testable import MacDownloaderCore

final class ThreadsParserTests: XCTestCase {
    func testExtractPostCodeAndHandle() {
        let url1 = "https://www.threads.com/@biris_/post/DgMFEU3EvBn?xmt=AQG0&slof=1"
        XCTAssertEqual(ThreadsExtractor.extractPostCode(from: url1), "DgMFEU3EvBn")
        XCTAssertEqual(ThreadsExtractor.extractHandle(from: url1), "biris_")

        let url2 = "https://www.threads.net/t/ABC_123-xyz"
        XCTAssertEqual(ThreadsExtractor.extractPostCode(from: url2), "ABC_123-xyz")
        XCTAssertNil(ThreadsExtractor.extractHandle(from: url2))
    }

    func testParseCarouselMixedMediaAndIgnoreReplyPosts() {
        let unrelatedReply: [String: Any] = [
            "code": "OTHER999",
            "user": ["username": "someone_else"],
            "image_versions2": [
                "candidates": [
                    ["url": "https://scontent.cdninstagram.com/wrong.jpg", "width": 500, "height": 500]
                ]
            ],
        ]

        let targetPost: [String: Any] = [
            "code": "DgMFEU3EvBn",
            "user": ["username": "biris_", "full_name": "Hồ Quốc Bảo"],
            "carousel_media": [
                [
                    "id": "1",
                    "image_versions2": [
                        "candidates": [
                            ["url": "https://instagram.fsgn2-3.fna.fbcdn.net/small1.jpg", "width": 640, "height": 960],
                            ["url": "https://instagram.fsgn2-3.fna.fbcdn.net/full1.jpg", "width": 1024, "height": 1544],
                        ]
                    ],
                ],
                [
                    "id": "2",
                    "image_versions2": [
                        "candidates": [
                            ["url": "https://instagram.fsgn2-6.fna.fbcdn.net/full2.jpg", "width": 2559, "height": 3910]
                        ]
                    ],
                ],
                [
                    "id": "3",
                    "video_versions": [
                        ["url": "https://video.fbcdn.net/sd.mp4", "width": 540, "height": 960],
                        ["url": "https://video.fbcdn.net/hd.mp4", "width": 1080, "height": 1920],
                    ],
                    "image_versions2": [
                        "candidates": [
                            ["url": "https://instagram.fsgn2-4.fna.fbcdn.net/thumb3.jpg", "width": 1080, "height": 1920]
                        ]
                    ],
                ],
            ],
        ]

        let parsed = ThreadsExtractor.parsePost(
            jsonScripts: [["items": [unrelatedReply, targetPost]]],
            targetCode: "DgMFEU3EvBn",
            fallbackHandle: "biris_"
        )

        XCTAssertEqual(parsed?.code, "DgMFEU3EvBn")
        XCTAssertEqual(parsed?.publisher, "biris_")
        XCTAssertEqual(parsed?.items.count, 3)
        XCTAssertEqual(parsed?.items[0], ThreadsMediaItem(kind: .image, url: "https://instagram.fsgn2-3.fna.fbcdn.net/full1.jpg", width: 1024, height: 1544))
        XCTAssertEqual(parsed?.items[1], ThreadsMediaItem(kind: .image, url: "https://instagram.fsgn2-6.fna.fbcdn.net/full2.jpg", width: 2559, height: 3910))
        XCTAssertEqual(parsed?.items[2], ThreadsMediaItem(kind: .mp4, url: "https://video.fbcdn.net/hd.mp4", width: 1080, height: 1920))
    }
}
