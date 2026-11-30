import Foundation
import MacDownloaderCore

if CommandLine.arguments.count >= 3 && CommandLine.arguments[1] == "--download" {
    let rawURL = CommandLine.arguments[2]
    let semaphore = DispatchSemaphore(value: 0)
    var exitCode: Int32 = 0

    let callbacks = MediaDownloadCoordinator.Callbacks(
        onLog: { line in
            print(line)
        },
        onStatus: { status, message in
            print("[\(status.displayTitle)] \(message)")
        },
        onProgress: { _ in },
        onResolvedURL: { resolved in
            print("Resolved: \(resolved)")
        },
        onPublisher: { publisher in
            print("Publisher: \(publisher)")
        }
    )

    Task.detached {
        do {
            let result = try await MediaDownloadCoordinator.run(
                rawURL: rawURL,
                settings: AppSettings(),
                callbacks: callbacks
            )
            for file in result.savedFiles {
                print("SAVED: \(file.path) (\(file.fileSizeBytes) bytes)")
            }
        } catch {
            fputs("ERROR: \(error.localizedDescription)\n", stderr)
            exitCode = 1
        }
        semaphore.signal()
    }

    semaphore.wait()
    exit(exitCode)
} else {
    MacDownloaderApp.main()
}
