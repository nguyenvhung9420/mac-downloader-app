import Foundation

public struct ExtractionResult: Sendable {
    public let resolvedURL: String
    public let publisher: String
    public let savedFiles: [DownloadedFile]

    public init(resolvedURL: String, publisher: String, savedFiles: [DownloadedFile]) {
        self.resolvedURL = resolvedURL
        self.publisher = publisher
        self.savedFiles = savedFiles
    }
}

public enum DownloadEngineError: Error, LocalizedError, Sendable {
    case invalidURL(String)
    case missingTool(name: String, hint: String)
    case authRequired(String)
    case noMediaFound(String)
    case commandFailed(tool: String, exitCode: Int32, detail: String)
    case validationFailed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidURL(let url):
            return "Invalid URL: \(url)"
        case .missingTool(let name, let hint):
            return "Required tool '\(name)' was not found. \(hint)"
        case .authRequired(let msg):
            return msg
        case .noMediaFound(let msg):
            return msg
        case .commandFailed(let tool, let code, let detail):
            return "\(tool) exited with code \(code): \(detail)"
        case .validationFailed(let msg):
            return msg
        }
    }
}

public enum YtDlpRunner {
    private static let authKeywords = [
        "login", "logged in", "cookies", "private", "sign in",
        "authentication", "checkpoint", "401", "403", "unable to extract",
        "no video formats", "cannot parse data",
    ]

    public static func needsAuth(_ stderr: String) -> Bool {
        let lower = stderr.lowercased()
        return authKeywords.contains { lower.contains($0) }
    }

    public static func cookieArguments(settings: AppSettings, useCookies: Bool) -> [String] {
        guard useCookies else { return [] }
        switch settings.cookieSource {
        case .none:
            return []
        case .cookiesFile:
            let path = (settings.cookiesFilePath as NSString).expandingTildeInPath
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !path.isEmpty else { return [] }
            return ["--cookies", path]
        default:
            guard let browser = settings.cookieSource.ytDlpBrowserName else { return [] }
            let profile = settings.browserProfile.trimmingCharacters(in: .whitespacesAndNewlines)
            if !profile.isEmpty {
                return ["--cookies-from-browser", "\(browser):\(profile)"]
            }
            return ["--cookies-from-browser", browser]
        }
    }

    public static func fetchMetadataJSON(
        url: String,
        ytDlpPath: String,
        settings: AppSettings,
        useCookies: Bool
    ) async throws -> (json: [String: Any]?, stderr: String, exitCode: Int32) {
        var args = ["--dump-single-json", "--no-playlist", "--no-warnings"]
        args.append(contentsOf: cookieArguments(settings: settings, useCookies: useCookies))
        args.append(url)

        let res = try await ProcessRunner.run(executablePath: ytDlpPath, arguments: args)
        guard res.exitCode == 0,
              let data = res.stdout.trimmingCharacters(in: .whitespacesAndNewlines).data(using: .utf8),
              !data.isEmpty,
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return (nil, res.stderr, res.exitCode)
        }
        return (obj, res.stderr, res.exitCode)
    }

    public static func download(
        url: String,
        prefix: String,
        outputDir: String,
        ytDlpPath: String,
        ffmpegPath: String?,
        settings: AppSettings,
        useCookies: Bool,
        onLog: @escaping @Sendable (String) -> Void,
        onProgress: @escaping @Sendable (Double?) -> Void
    ) async throws -> [DownloadedFile] {
        let outTemplate = URL(fileURLWithPath: outputDir, isDirectory: true)
            .appendingPathComponent("\(prefix)_%(id)s.%(ext)s").path

        var args = [
            "--no-playlist",
            "--newline",
            "-f", "bv*+ba/b",
            "--merge-output-format", "mp4",
            "--print", "after_move:filepath",
            "-o", outTemplate,
        ]
        if let ffmpegPath, !ffmpegPath.isEmpty {
            args.append(contentsOf: ["--ffmpeg-location", ffmpegPath])
        }
        if !settings.overwriteExisting {
            args.append("--no-overwrites")
        }
        args.append(contentsOf: cookieArguments(settings: settings, useCookies: useCookies))
        args.append(url)

        let res = try await ProcessRunner.run(executablePath: ytDlpPath, arguments: args) { line in
            onLog(line)
            if let pct = parseProgressPercent(from: line) {
                onProgress(pct)
            }
        }

        guard res.exitCode == 0 else {
            let detail = res.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            throw DownloadEngineError.commandFailed(
                tool: "yt-dlp",
                exitCode: res.exitCode,
                detail: String(detail.prefix(400))
            )
        }

        let fm = FileManager.default
        var saved: [DownloadedFile] = []
        for rawLine in res.stdout.components(separatedBy: .newlines) {
            let path = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !path.isEmpty, fm.fileExists(atPath: path) else { continue }
            let attrs = try? fm.attributesOfItem(atPath: path)
            let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
            saved.append(DownloadedFile(path: path, fileSizeBytes: size))
        }
        return saved
    }

    public static func extractPublisher(from info: [String: Any]) -> String? {
        for key in ["uploader", "channel", "creator", "uploader_id"] {
            if let val = info[key] as? String {
                let trimmed = val.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty && trimmed.uppercased() != "NA" {
                    return trimmed
                }
            }
        }
        return nil
    }

    private static func parseProgressPercent(from line: String) -> Double? {
        guard line.contains("[download]"), let pctRange = line.range(of: #"(\d+(?:\.\d+)?)%"#, options: .regularExpression) else {
            return nil
        }
        let token = line[pctRange].dropLast()
        guard let value = Double(token) else { return nil }
        return min(max(value / 100.0, 0.0), 1.0)
    }
}
