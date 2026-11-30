import Foundation

public enum FilenameSanitizer {
    private static let illegalCharPattern = try! NSRegularExpression(pattern: #"[\\/:*?"<>|\r\n]+"#)
    private static let whitespacePattern = try! NSRegularExpression(pattern: #"\s+"#)

    /// Sanitizes a publisher display name or username for use as a filename prefix.
    /// Matches conversation `0d8299bf` rules: preserves Unicode letters (e.g. Vietnamese),
    /// strips filesystem-illegal chars, collapses whitespace to `_`, and caps at 80 characters.
    public static func sanitizePrefix(_ name: String?, fallback: String = "media") -> String {
        let trimmed = (name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return fallback }

        let fullRange = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
        let withoutIllegal = illegalCharPattern.stringByReplacingMatches(
            in: trimmed,
            options: [],
            range: fullRange,
            withTemplate: ""
        )

        let wsRange = NSRange(withoutIllegal.startIndex..<withoutIllegal.endIndex, in: withoutIllegal)
        let collapsed = whitespacePattern.stringByReplacingMatches(
            in: withoutIllegal,
            options: [],
            range: wsRange,
            withTemplate: "_"
        ).trimmingCharacters(in: CharacterSet(charactersIn: "_"))

        if collapsed.isEmpty {
            return fallback
        }
        return String(collapsed.prefix(80))
    }

    public static func uniqueOutputURL(
        directory: String,
        baseName: String,
        ext: String,
        overwrite: Bool
    ) -> URL {
        let dirURL = URL(fileURLWithPath: directory, isDirectory: true)
        let cleanExt = ext.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        let primary = dirURL.appendingPathComponent("\(baseName).\(cleanExt)")
        if overwrite || !FileManager.default.fileExists(atPath: primary.path) {
            return primary
        }
        var counter = 2
        while counter < 10_000 {
            let candidate = dirURL.appendingPathComponent("\(baseName)_\(counter).\(cleanExt)")
            if !FileManager.default.fileExists(atPath: candidate.path) {
                return candidate
            }
            counter += 1
        }
        return dirURL.appendingPathComponent("\(baseName)_\(UUID().uuidString.prefix(6)).\(cleanExt)")
    }
}
