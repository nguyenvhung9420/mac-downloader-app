import XCTest
@testable import MacDownloaderCore

final class MagicByteValidatorTests: XCTestCase {
    func testValidatesMP4Header() {
        let data = Data([0x00, 0x00, 0x00, 0x18]) + Data("ftypisom".utf8)
        XCTAssertEqual(MagicByteValidator.validate(headerData: data, kind: .mp4), .success("mp4"))
    }

    func testRejectsHTMLAsMP4OrImage() {
        let html = Data("<!DOCTYPE html><html><body>Login".utf8)
        if case .success = MagicByteValidator.validate(headerData: html, kind: .mp4) {
            XCTFail("HTML must not pass MP4 validation")
        }
        if case .success = MagicByteValidator.validate(headerData: html, kind: .image) {
            XCTFail("HTML must not pass image validation")
        }
    }

    func testValidatesImageFormats() {
        let jpeg = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10])
        XCTAssertEqual(MagicByteValidator.validate(headerData: jpeg, kind: .image), .success("jpg"))

        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00])
        XCTAssertEqual(MagicByteValidator.validate(headerData: png, kind: .image), .success("png"))

        let webp = Data("RIFF".utf8) + Data([0x24, 0x00, 0x00, 0x00]) + Data("WEBP".utf8)
        XCTAssertEqual(MagicByteValidator.validate(headerData: webp, kind: .image), .success("webp"))

        let gif = Data("GIF89a".utf8)
        XCTAssertEqual(MagicByteValidator.validate(headerData: gif, kind: .image), .success("gif"))
    }
}
