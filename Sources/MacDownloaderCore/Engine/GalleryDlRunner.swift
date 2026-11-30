import Foundation

public enum GalleryDlRunner {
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
            guard let browser = settings.cookieSource.galleryDlBrowserName else { return [] }
            let profile = settings.browserProfile.trimmingCharacters(in: .whitespacesAndNewlines)
            if !profile.isEmpty {
                return ["--cookies-from-browser", "\(browser):\(profile)"]
            }
            return ["--cookies-from-browser", browser]
        }
    }

    public static func download(
        url: String,
        outputDir: String,
        galleryDlPath: String,
        settings: AppSettings,
        useCookies: Bool,
        onLog: @escaping @Sendable (String) -> Void
    ) async throws -> (files: [DownloadedFile], exitCode: Int32, stderr: String) {
        var args = [
            "-D", outputDir,
            "-f", "{username|author[name]|uploader|category}_{post_shortcode|shortcode|post_id|id}_{num}.{extension}",
        ]
        args.append(contentsOf: cookieArguments(settings: settings, useCookies: useCookies))
        args.append(url)

        let res = try await ProcessRunner.run(executablePath: galleryDlPath, arguments: args) { line in
            onLog(line)
        }

        let files = parseSavedFiles(from: res.stdout)
        return (files, res.exitCode, res.stderr)
    }

    public static func parseSavedFiles(from stdout: String) -> [DownloadedFile] {
        let fm = FileManager.default
        var files: [DownloadedFile] = []
        var seenPaths = Set<String>()

        for rawLine in stdout.components(separatedBy: .newlines) {
            var line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            if line.hasPrefix("# ") {
                line = String(line.dropFirst(2)).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: line, isDirectory: &isDir), !isDir.boolValue, !seenPaths.contains(line) {
                seenPaths.insert(line)
                let attrs = try? fm.attributesOfItem(atPath: line)
                let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
                files.append(DownloadedFile(path: line, fileSizeBytes: size))
            }
        }
        return files
    }
}
