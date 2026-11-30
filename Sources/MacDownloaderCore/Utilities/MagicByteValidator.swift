import Foundation

public enum ValidationKind: Sendable {
    case mp4
    case image
}

public enum MagicValidationError: Error, LocalizedError, Equatable, Sendable {
    case fileReadFailed(String)
    case unexpectedHeader(preview: String)

    public var errorDescription: String? {
        switch self {
        case .fileReadFailed(let msg):
            return "Could not read downloaded file for validation: \(msg)"
        case .unexpectedHeader(let preview):
            return "Downloaded payload is not valid media (header: \(preview))."
        }
    }
}

public enum MagicByteValidator {
    public static func validate(fileURL: URL, kind: ValidationKind) -> Result<String, MagicValidationError> {
        do {
            let handle = try FileHandle(forReadingFrom: fileURL)
            defer { try? handle.close() }
            let head = try handle.read(upToCount: 32) ?? Data()
            return validate(headerData: head, kind: kind)
        } catch {
            return .failure(.fileReadFailed(error.localizedDescription))
        }
    }

    public static func validate(headerData head: Data, kind: ValidationKind) -> Result<String, MagicValidationError> {
        switch kind {
        case .mp4:
            let slice = head.prefix(16)
            if slice.range(of: Data("ftyp".utf8)) != nil {
                return .success("mp4")
            }
            return .failure(.unexpectedHeader(preview: headerPreview(head)))

        case .image:
            let bytes = [UInt8](head)
            if bytes.count >= 3 && bytes[0] == 0xFF && bytes[1] == 0xD8 && bytes[2] == 0xFF {
                return .success("jpg")
            }
            if bytes.count >= 8 && bytes.prefix(8) == [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A] {
                return .success("png")
            }
            if bytes.count >= 12 &&
                bytes[0..<4] == [0x52, 0x49, 0x46, 0x46] &&
                bytes[8..<12] == [0x57, 0x45, 0x42, 0x50] {
                return .success("webp")
            }
            if bytes.count >= 6 {
                let prefix6 = String(bytes: bytes.prefix(6), encoding: .ascii)
                if prefix6 == "GIF87a" || prefix6 == "GIF89a" {
                    return .success("gif")
                }
            }
            return .failure(.unexpectedHeader(preview: headerPreview(head)))
        }
    }

    private static func headerPreview(_ data: Data) -> String {
        let prefix = data.prefix(16)
        if let text = String(data: prefix, encoding: .utf8),
           text.allSatisfy({ $0.isASCII && (!$0.isNewline || $0 == " ") }) {
            return "\"\(text)\""
        }
        return prefix.map { String(format: "%02x", $0) }.joined(separator: " ")
    }
}
