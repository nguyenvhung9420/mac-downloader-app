import Foundation

public enum ToolInstaller {
    public static func installOrUpdateTools(
        onLog: @escaping @Sendable (String) -> Void
    ) async throws {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.path
        let localBin = "\(home)/.local/bin"
        try fm.createDirectory(atPath: localBin, withIntermediateDirectories: true)

        // 1. Download yt-dlp_macos standalone binary
        let ytDlpURL = URL(string: "https://github.com/yt-dlp/yt-dlp/releases/latest/download/yt-dlp_macos")!
        let ytDlpDest = URL(fileURLWithPath: "\(localBin)/yt-dlp")
        onLog("Downloading latest yt-dlp_macos from GitHub...")
        var req = URLRequest(url: ytDlpURL)
        req.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 120
        let (tmpFile, response) = try await URLSession.shared.download(for: req)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw DownloadEngineError.commandFailed(
                tool: "yt-dlp installer",
                exitCode: Int32(http.statusCode),
                detail: "HTTP \(http.statusCode)"
            )
        }
        if fm.fileExists(atPath: ytDlpDest.path) {
            try fm.removeItem(at: ytDlpDest)
        }
        try fm.moveItem(at: tmpFile, to: ytDlpDest)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: ytDlpDest.path)
        _ = try? await ProcessRunner.run(
            executablePath: "/usr/bin/xattr",
            arguments: ["-d", "com.apple.quarantine", ytDlpDest.path]
        )
        onLog("Installed yt-dlp -> \(ytDlpDest.path)")

        // 2. Install/upgrade gallery-dl and imageio-ffmpeg via python3 pip --user
        let pythonPath = ToolLocator.findBinary(named: "python3") ?? "/usr/bin/python3"
        onLog("Installing/upgrading gallery-dl and imageio-ffmpeg via \(pythonPath)...")
        let pipRes = try await ProcessRunner.run(
            executablePath: pythonPath,
            arguments: [
                "-m", "pip", "install", "--user", "--upgrade", "--no-warn-script-location",
                "gallery-dl", "imageio-ffmpeg",
            ],
            onOutputLine: onLog
        )
        guard pipRes.exitCode == 0 else {
            throw DownloadEngineError.commandFailed(
                tool: "pip",
                exitCode: pipRes.exitCode,
                detail: String(pipRes.stderr.prefix(400))
            )
        }

        // 3. Symlink gallery-dl and imageio-ffmpeg binary into ~/.local/bin
        let pathProbe = try await ProcessRunner.run(
            executablePath: pythonPath,
            arguments: [
                "-c",
                "import os, site, sysconfig; " +
                "import imageio_ffmpeg; " +
                "print('SCRIPTS=' + sysconfig.get_path('scripts', 'osx_framework_user' if hasattr(site, 'ENABLE_USER_SITE') else 'posix_user')); " +
                "print('FFMPEG=' + imageio_ffmpeg.get_ffmpeg_exe())",
            ]
        )

        var scriptsDir: String?
        var ffmpegExe: String?
        for line in pathProbe.stdout.components(separatedBy: .newlines) {
            if line.hasPrefix("SCRIPTS=") {
                scriptsDir = String(line.dropFirst("SCRIPTS=".count)).trimmingCharacters(in: .whitespacesAndNewlines)
            } else if line.hasPrefix("FFMPEG=") {
                ffmpegExe = String(line.dropFirst("FFMPEG=".count)).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }

        if let scriptsDir {
            let gdlSource = "\(scriptsDir)/gallery-dl"
            if fm.fileExists(atPath: gdlSource) {
                try createSymlink(from: gdlSource, to: "\(localBin)/gallery-dl")
                onLog("Linked gallery-dl -> \(localBin)/gallery-dl")
            }
        } else if let discoveredGdl = ToolLocator.findBinary(named: "gallery-dl") {
            if discoveredGdl != "\(localBin)/gallery-dl" {
                try createSymlink(from: discoveredGdl, to: "\(localBin)/gallery-dl")
            }
        }

        if let ffmpegExe, fm.fileExists(atPath: ffmpegExe) {
            try createSymlink(from: ffmpegExe, to: "\(localBin)/ffmpeg")
            onLog("Linked ffmpeg -> \(localBin)/ffmpeg")
        }

        onLog("All media tools installed/updated successfully.")
    }

    private static func createSymlink(from target: String, to linkPath: String) throws {
        let fm = FileManager.default
        if (try? fm.attributesOfItem(atPath: linkPath)) != nil {
            try fm.removeItem(atPath: linkPath)
        }
        try fm.createSymbolicLink(atPath: linkPath, withDestinationPath: target)
    }
}
