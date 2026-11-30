import XCTest
@testable import MacDownloaderCore

final class FilenameSanitizerTests: XCTestCase {
    func testPreservesVietnameseUnicodeAndCollapsesSpaces() {
        XCTAssertEqual(
            FilenameSanitizer.sanitizePrefix("Thỏ Tắm Nắng"),
            "Thỏ_Tắm_Nắng"
        )
        XCTAssertEqual(
            FilenameSanitizer.sanitizePrefix("  Joseph   Ople\tCanabuan  "),
            "Joseph_Ople_Canabuan"
        )
    }

    func testStripsIllegalCharacters() {
        XCTAssertEqual(
            FilenameSanitizer.sanitizePrefix(#"User:/\*?"<>|Name"#),
            "UserName"
        )
    }

    func testTruncatesTo80Characters() {
        let longName = String(repeating: "a", count: 120)
        XCTAssertEqual(FilenameSanitizer.sanitizePrefix(longName).count, 80)
    }

    func testFallbackOnEmptyOrOnlyIllegal() {
        XCTAssertEqual(FilenameSanitizer.sanitizePrefix(nil, fallback: "facebook"), "facebook")
        XCTAssertEqual(FilenameSanitizer.sanitizePrefix("   ///   ", fallback: "media"), "media")
    }
}
