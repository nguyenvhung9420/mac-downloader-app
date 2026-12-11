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

public struct VideoStreamCodecs: Equatable, Sendable {
    public let videoCodec: String?
    public let videoTag: String?
    public let audioCodec: String?

    public init(videoCodec: String?, videoTag: String?, audioCodec: String?) {
        self.videoCodec = videoCodec
        self.videoTag = videoTag
        self.audioCodec = audioCodec
    }

    public var needsVideoTranscode: Bool {
        guard let vc = videoCodec?.lowercased() else { return false }
        if vc == "h264" { return false }
        if vc == "hevc" && videoTag?.lowercased() == "hvc1" { return false }
        return true
    }

    public var needsHEVCTagFixOnly: Bool {
        videoCodec?.lowercased() == "hevc" && videoTag?.lowercased() != "hvc1"
    }

    public var needsAudioTranscode: Bool {
        guard let ac = audioCodec?.lowercased() else { return false }
        return !["aac", "mp3", "alac"].contains(ac)
    }

    public var isQuickTimeCompatible: Bool {
        !needsVideoTranscode && !needsAudioTranscode
    }
}

public enum YtDlpRunner {
    private static let authKeywords = [
        "login", "log in", "logged in", "cookies", "private", "sign in",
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
        onStatus: (@Sendable (JobStatus, String) -> Void)? = nil,
        onProgress: @escaping @Sendable (Double?) -> Void
    ) async throws -> [DownloadedFile] {
        let outTemplate = URL(fileURLWithPath: outputDir, isDirectory: true)
            .appendingPathComponent("\(prefix)_%(id)s.%(ext)s").path

        var args = [
            "--no-playlist",
            "--newline",
            "-f", "bv*+ba/b",
            "-S", "res,vcodec:h264,acodec:m4a",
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
            var file = DownloadedFile(path: path, fileSizeBytes: size)
            if let ffmpegPath, !ffmpegPath.isEmpty, file.mediaKind == .video {
                file = try await ensureQuickTimeCompatibleMP4(
                    file: file,
                    ffmpegPath: ffmpegPath,
                    onLog: onLog,
                    onStatus: onStatus
                )
            }
            saved.append(file)
        }
        return saved
    }

    public static func extractPublisher(from info: [String: Any]) -> String? {
        let extractor = (info["extractor_key"] as? String)?.lowercased() ?? ""
        let keys = extractor.contains("instagram")
            ? ["channel", "uploader", "creator", "uploader_id"]
            : ["uploader", "channel", "creator", "uploader_id"]

        for key in keys {
            if let val = info[key] as? String {
                let trimmed = val.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty && trimmed.uppercased() != "NA" {
                    return trimmed
                }
            }
        }
        return nil
    }

    public static func parseFFmpegStreamCodecs(from stderr: String) -> VideoStreamCodecs {
        var videoCodec: String?
        var videoTag: String?
        var audioCodec: String?

        for rawLine in stderr.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if videoCodec == nil,
               let vc = firstCapture(in: line, pattern: #"Stream #\d+:\d+[^:]*:\s*Video:\s*([A-Za-z0-9_]+)"#) {
                videoCodec = vc.lowercased()
                videoTag = firstCapture(in: line, pattern: #"\(([A-Za-z0-9_]{4})\s*/\s*0x[0-9A-Fa-f]+\)"#)?.lowercased()
            } else if audioCodec == nil,
                      let ac = firstCapture(in: line, pattern: #"Stream #\d+:\d+[^:]*:\s*Audio:\s*([A-Za-z0-9_]+)"#) {
                audioCodec = ac.lowercased()
            }
        }

        return VideoStreamCodecs(videoCodec: videoCodec, videoTag: videoTag, audioCodec: audioCodec)
    }

    private static func ensureQuickTimeCompatibleMP4(
        file: DownloadedFile,
        ffmpegPath: String,
        onLog: @escaping @Sendable (String) -> Void,
        onStatus: (@Sendable (JobStatus, String) -> Void)?
    ) async throws -> DownloadedFile {
        let ext = file.fileURL.pathExtension.lowercased()
        guard ["mp4", "mov", "m4v"].contains(ext) else { return file }

        let probeRes = try await ProcessRunner.run(
            executablePath: ffmpegPath,
            arguments: ["-nostdin", "-hide_banner", "-i", file.path]
        )
        let codecs = parseFFmpegStreamCodecs(from: probeRes.stderr)
        guard !codecs.isQuickTimeCompatible else {
            return file
        }

        onLog(
            "Detected non-QuickTime codec(s) (video=\(codecs.videoCodec ?? "none") tag=\(codecs.videoTag ?? "none"), audio=\(codecs.audioCodec ?? "none")); converting for macOS playback..."
        )
        onStatus?(.muxing, "Converting video to QuickTime-compatible H.264...")

        let dirURL = file.fileURL.deletingLastPathComponent()
        let tmpURL = dirURL.appendingPathComponent(".qt_tmp_\(UUID().uuidString).\(ext)")
        defer { try? FileManager.default.removeItem(at: tmpURL) }

        var ffArgs = ["-nostdin", "-y", "-hide_banner", "-loglevel", "error", "-i", file.path]
        if codecs.needsHEVCTagFixOnly {
            ffArgs.append(contentsOf: ["-c:v", "copy", "-tag:v", "hvc1"])
        } else if codecs.needsVideoTranscode {
            ffArgs.append(contentsOf: ["-c:v", "libx264", "-preset", "fast", "-crf", "18", "-pix_fmt", "yuv420p"])
        } else {
            ffArgs.append(contentsOf: ["-c:v", "copy"])
        }

        if codecs.needsAudioTranscode {
            ffArgs.append(contentsOf: ["-c:a", "aac", "-b:a", "192k"])
        } else {
            ffArgs.append(contentsOf: ["-c:a", "copy"])
        }
        ffArgs.append(contentsOf: ["-movflags", "+faststart", tmpURL.path])

        let convertRes = try await ProcessRunner.run(executablePath: ffmpegPath, arguments: ffArgs)
        guard convertRes.exitCode == 0 else {
            let detail = convertRes.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            throw DownloadEngineError.commandFailed(
                tool: "ffmpeg",
                exitCode: convertRes.exitCode,
                detail: String(detail.prefix(300))
            )
        }

        if case .failure(let err) = MagicByteValidator.validate(fileURL: tmpURL, kind: .mp4) {
            throw DownloadEngineError.validationFailed(err.localizedDescription)
        }

        let fm = FileManager.default
        try fm.removeItem(at: file.fileURL)
        try fm.moveItem(at: tmpURL, to: file.fileURL)

        let attrs = try? fm.attributesOfItem(atPath: file.path)
        let newSize = (attrs?[.size] as? NSNumber)?.int64Value ?? file.fileSizeBytes
        onLog("Converted to QuickTime-compatible H.264/AAC (\(newSize) bytes)")
        return DownloadedFile(path: file.path, fileSizeBytes: newSize)
    }

    private static func firstCapture(in text: String, pattern: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, options: [], range: range),
              match.numberOfRanges > 1,
              let r = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return String(text[r])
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
