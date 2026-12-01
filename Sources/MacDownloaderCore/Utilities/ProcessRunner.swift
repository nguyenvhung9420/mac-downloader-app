import Foundation

public struct ProcessResult: Sendable {
    public let exitCode: Int32
    public let stdout: String
    public let stderr: String
}

public enum ProcessRunnerError: Error, LocalizedError, Sendable {
    case launchFailed(String)

    public var errorDescription: String? {
        switch self {
        case .launchFailed(let message):
            return "Failed to launch process: \(message)"
        }
    }
}

public enum ProcessRunner {
    public static func run(
        executablePath: String,
        arguments: [String],
        environment: [String: String]? = nil,
        onOutputLine: (@Sendable (String) -> Void)? = nil
    ) async throws -> ProcessResult {
        try Task.checkCancellation()

        let process = Process()
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = arguments

        var env = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let existingPath = env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        env["PATH"] = "\(home)/.local/bin:/opt/homebrew/bin:/usr/local/bin:\(existingPath)"
        if let extra = environment {
            for (k, v) in extra {
                env[k] = v
            }
        }
        process.environment = env

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let queue = DispatchQueue(label: "com.hungng.MacDownloader.ProcessRunner")
        let buffer = StreamAccumulator(onOutputLine: onOutputLine)

        let stdoutHandle = stdoutPipe.fileHandleForReading
        let stderrHandle = stderrPipe.fileHandleForReading

        stdoutHandle.readabilityHandler = { handle in
            let data = handle.availableData
            queue.async {
                if data.isEmpty {
                    handle.readabilityHandler = nil
                    buffer.markStdoutEOF()
                } else {
                    buffer.appendStdout(data)
                }
            }
        }

        stderrHandle.readabilityHandler = { handle in
            let data = handle.availableData
            queue.async {
                if data.isEmpty {
                    handle.readabilityHandler = nil
                    buffer.markStderrEOF()
                } else {
                    buffer.appendStderr(data)
                }
            }
        }

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let finishGroup = DispatchGroup()
                finishGroup.enter() // process exit
                finishGroup.enter() // stdout EOF
                finishGroup.enter() // stderr EOF

                queue.sync {
                    buffer.onStdoutEOF = { finishGroup.leave() }
                    buffer.onStderrEOF = { finishGroup.leave() }
                }

                process.terminationHandler = { _ in
                    finishGroup.leave()
                }

                do {
                    try process.run()
                } catch {
                    stdoutHandle.readabilityHandler = nil
                    stderrHandle.readabilityHandler = nil
                    try? stdoutHandle.close()
                    try? stderrHandle.close()
                    continuation.resume(throwing: ProcessRunnerError.launchFailed(error.localizedDescription))
                    return
                }

                finishGroup.notify(queue: queue) {
                    stdoutHandle.readabilityHandler = nil
                    stderrHandle.readabilityHandler = nil
                    try? stdoutHandle.close()
                    try? stderrHandle.close()

                    buffer.flushRemainingLines()
                    let result = ProcessResult(
                        exitCode: process.terminationStatus,
                        stdout: String(data: buffer.stdoutData, encoding: .utf8) ?? "",
                        stderr: String(data: buffer.stderrData, encoding: .utf8) ?? ""
                    )
                    continuation.resume(returning: result)
                }
            }
        } onCancel: {
            if process.isRunning {
                process.terminate()
            }
        }
    }
}

private final class StreamAccumulator: @unchecked Sendable {
    var stdoutData = Data()
    var stderrData = Data()
    private var stdoutLineBuffer = ""
    private var stderrLineBuffer = ""
    private var stdoutEOF = false
    private var stderrEOF = false
    var onStdoutEOF: (() -> Void)?
    var onStderrEOF: (() -> Void)?
    private let onOutputLine: (@Sendable (String) -> Void)?

    init(onOutputLine: (@Sendable (String) -> Void)?) {
        self.onOutputLine = onOutputLine
    }

    func appendStdout(_ data: Data) {
        stdoutData.append(data)
        if let text = String(data: data, encoding: .utf8) {
            emitLines(text, buffer: &stdoutLineBuffer)
        }
    }

    func appendStderr(_ data: Data) {
        stderrData.append(data)
        if let text = String(data: data, encoding: .utf8) {
            emitLines(text, buffer: &stderrLineBuffer)
        }
    }

    func markStdoutEOF() {
        guard !stdoutEOF else { return }
        stdoutEOF = true
        onStdoutEOF?()
        onStdoutEOF = nil
    }

    func markStderrEOF() {
        guard !stderrEOF else { return }
        stderrEOF = true
        onStderrEOF?()
        onStderrEOF = nil
    }

    func flushRemainingLines() {
        if !stdoutLineBuffer.isEmpty {
            onOutputLine?(stdoutLineBuffer)
            stdoutLineBuffer.removeAll()
        }
        if !stderrLineBuffer.isEmpty {
            onOutputLine?(stderrLineBuffer)
            stderrLineBuffer.removeAll()
        }
    }

    private func emitLines(_ chunk: String, buffer: inout String) {
        guard let onOutputLine else { return }
        let normalized = chunk.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        buffer.append(normalized)
        while let newlineIndex = buffer.firstIndex(of: "\n") {
            let line = String(buffer[..<newlineIndex])
            buffer.removeSubrange(...newlineIndex)
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                onOutputLine(trimmed)
            }
        }
    }
}
