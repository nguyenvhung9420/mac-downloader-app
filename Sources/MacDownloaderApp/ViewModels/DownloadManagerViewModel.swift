import AppKit
import Foundation
import MacDownloaderCore
import Observation

public enum JobFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case active = "Active"
    case completed = "Completed"
    case failed = "Failed"

    public var id: String { rawValue }
}

@MainActor
@Observable
public final class DownloadManagerViewModel {
    public var jobs: [DownloadJob] = []
    public var selectedJobID: UUID?
    public var inputText: String = ""
    public var filter: JobFilter = .all
    public var settings: AppSettings {
        didSet {
            saveSettings()
            scheduleQueueIfNeeded()
        }
    }

    public var toolStatuses: [ToolStatus] = []
    public var cookieDiagnostic: CookieDiagnosticResult?
    public var isCheckingCookies = false
    public var isInstallingTools = false
    public var installerLogs: [String] = []
    public var showFullDiskAccessBanner = false

    private var activeTasks: [UUID: Task<Void, Never>] = [:]
    private let settingsKey = "MacDownloader.AppSettings.v1"
    private let jobsKey = "MacDownloader.DownloadJobs.v1"

    public init() {
        if let data = UserDefaults.standard.data(forKey: settingsKey),
           let decoded = try? JSONDecoder().decode(AppSettings.self, from: data) {
            self.settings = decoded
        } else {
            self.settings = AppSettings()
        }

        if let data = UserDefaults.standard.data(forKey: jobsKey),
           var decodedJobs = try? JSONDecoder().decode([DownloadJob].self, from: data) {
            for idx in decodedJobs.indices where decodedJobs[idx].status.isActive {
                decodedJobs[idx].status = .cancelled
                decodedJobs[idx].statusMessage = "Interrupted when app closed"
            }
            self.jobs = decodedJobs
            self.selectedJobID = decodedJobs.first?.id
        }

        Task {
            await refreshToolStatuses()
        }
    }

    public var filteredJobs: [DownloadJob] {
        switch filter {
        case .all:
            return jobs
        case .active:
            return jobs.filter { $0.status.isActive }
        case .completed:
            return jobs.filter { $0.status == .completed }
        case .failed:
            return jobs.filter { $0.status == .failed || $0.status == .cancelled }
        }
    }

    public var selectedJob: DownloadJob? {
        guard let selectedJobID else { return filteredJobs.first }
        return jobs.first(where: { $0.id == selectedJobID }) ?? filteredJobs.first
    }

    public var activeCount: Int {
        jobs.filter { $0.status.isActive }.count
    }

    public var isYtDlpMissing: Bool {
        guard !toolStatuses.isEmpty else { return false }
        return toolStatuses.first(where: { $0.name == "yt-dlp" })?.isAvailable == false
    }

    // MARK: - Enqueue & Queue Scheduler

    public func submitInput() {
        let count = enqueueURLs(from: inputText)
        if count > 0 {
            inputText = ""
        }
    }

    @discardableResult
    public func enqueueURLs(from rawText: String) -> Int {
        let tokens = rawText
            .components(separatedBy: .whitespacesAndNewlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        var added: [DownloadJob] = []
        for token in tokens {
            if let normalized = MediaDownloadCoordinator.normalizeInputURL(token) {
                let job = DownloadJob(originalURL: normalized)
                added.append(job)
            }
        }

        guard !added.isEmpty else { return 0 }
        jobs.insert(contentsOf: added.reversed(), at: 0)
        selectedJobID = added.first?.id
        saveJobs()
        scheduleQueueIfNeeded()
        return added.count
    }

    public func pasteAndDownload() {
        if let str = NSPasteboard.general.string(forType: .string) {
            let count = enqueueURLs(from: str)
            if count == 0 {
                inputText = str
            }
        }
    }

    public func cancelJob(_ id: UUID) {
        activeTasks[id]?.cancel()
        activeTasks[id] = nil
        updateJob(id) { job in
            job.status = .cancelled
            job.progress = nil
            job.statusMessage = "Cancelled by user"
            job.completedAt = Date()
        }
        scheduleQueueIfNeeded()
    }

    public func retryJob(_ id: UUID) {
        guard let existing = jobs.first(where: { $0.id == id }) else { return }
        activeTasks[id]?.cancel()
        activeTasks[id] = nil
        updateJob(id) { job in
            job.status = .queued
            job.progress = nil
            job.statusMessage = "Waiting in queue..."
            job.errorMessage = nil
            job.completedAt = nil
            job.logs.append("--- Retrying \(existing.originalURL) ---")
        }
        scheduleQueueIfNeeded()
    }

    public func removeJob(_ id: UUID) {
        activeTasks[id]?.cancel()
        activeTasks[id] = nil
        jobs.removeAll { $0.id == id }
        if selectedJobID == id {
            selectedJobID = jobs.first?.id
        }
        saveJobs()
        scheduleQueueIfNeeded()
    }

    public func clearCompleted() {
        jobs.removeAll { !$0.status.isActive }
        if let sel = selectedJobID, !jobs.contains(where: { $0.id == sel }) {
            selectedJobID = jobs.first?.id
        }
        saveJobs()
    }

    private func scheduleQueueIfNeeded() {
        let runningCount = activeTasks.count
        let slots = max(1, settings.maxConcurrentDownloads) - runningCount
        guard slots > 0 else { return }

        // Oldest queued first so batch pastes download in order
        let queuedJobs = jobs.reversed().filter { $0.status == .queued && activeTasks[$0.id] == nil }
        for job in queuedJobs.prefix(slots) {
            startJob(job)
        }
    }

    private func startJob(_ job: DownloadJob) {
        let jobID = job.id
        let rawURL = job.originalURL
        let currentSettings = settings

        updateJob(jobID) { item in
            item.status = .resolving
            item.statusMessage = "Starting..."
            item.errorMessage = nil
        }

        let task = Task { [weak self] in
            guard let self else { return }
            let callbacks = MediaDownloadCoordinator.Callbacks(
                onLog: { [weak self] line in
                    Task { @MainActor in
                        self?.appendLog(jobID, line: line)
                    }
                },
                onStatus: { [weak self] status, message in
                    Task { @MainActor in
                        self?.updateJob(jobID) { item in
                            item.status = status
                            item.statusMessage = message
                        }
                    }
                },
                onProgress: { [weak self] progress in
                    Task { @MainActor in
                        self?.updateJob(jobID) { item in
                            item.progress = progress
                        }
                    }
                },
                onResolvedURL: { [weak self] resolved in
                    Task { @MainActor in
                        self?.updateJob(jobID) { item in
                            item.resolvedURL = resolved
                            item.platform = MediaPlatform.classify(urlString: resolved)
                        }
                    }
                },
                onPublisher: { [weak self] publisher in
                    Task { @MainActor in
                        self?.updateJob(jobID) { item in
                            item.publisher = publisher
                        }
                    }
                }
            )

            do {
                let result = try await MediaDownloadCoordinator.run(
                    rawURL: rawURL,
                    settings: currentSettings,
                    callbacks: callbacks
                )
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    self.updateJob(jobID) { item in
                        item.status = .completed
                        item.progress = 1.0
                        item.resolvedURL = result.resolvedURL
                        item.publisher = result.publisher
                        item.savedFiles = result.savedFiles
                        let count = result.savedFiles.count
                        item.statusMessage = count == 1 ? "Saved 1 file" : "Saved \(count) files"
                        item.completedAt = Date()
                    }
                    self.activeTasks[jobID] = nil
                    self.scheduleQueueIfNeeded()
                }
            } catch is CancellationError {
                await MainActor.run {
                    self.activeTasks[jobID] = nil
                    self.scheduleQueueIfNeeded()
                }
            } catch {
                let isFDAError: Bool
                if case CookieStoreError.fullDiskAccessRequired = error {
                    isFDAError = true
                } else {
                    isFDAError = false
                }
                let message = error.localizedDescription
                await MainActor.run {
                    self.updateJob(jobID) { item in
                        if item.status != .cancelled {
                            item.status = .failed
                            item.progress = nil
                            item.errorMessage = message
                            item.statusMessage = "Failed"
                            item.logs.append("ERROR: \(message)")
                            item.completedAt = Date()
                        }
                    }
                    if isFDAError {
                        self.showFullDiskAccessBanner = true
                    }
                    self.activeTasks[jobID] = nil
                    self.scheduleQueueIfNeeded()
                }
            }
        }

        activeTasks[jobID] = task
    }

    private func updateJob(_ id: UUID, mutate: (inout DownloadJob) -> Void) {
        guard let idx = jobs.firstIndex(where: { $0.id == id }) else { return }
        mutate(&jobs[idx])
        saveJobs()
    }

    private func appendLog(_ id: UUID, line: String) {
        guard let idx = jobs.firstIndex(where: { $0.id == id }) else { return }
        jobs[idx].logs.append(line)
        if jobs[idx].logs.count > 400 {
            jobs[idx].logs.removeFirst(jobs[idx].logs.count - 400)
        }
    }

    // MARK: - Persistence

    private func saveSettings() {
        if let data = try? JSONEncoder().encode(settings) {
            UserDefaults.standard.set(data, forKey: settingsKey)
        }
    }

    private func saveJobs() {
        let trimmed = Array(jobs.prefix(100))
        if let data = try? JSONEncoder().encode(trimmed) {
            UserDefaults.standard.set(data, forKey: jobsKey)
        }
    }

    // MARK: - Finder, Panels & Diagnostics

    public func revealInFinder(_ path: String) {
        let url = URL(fileURLWithPath: path)
        if FileManager.default.fileExists(atPath: path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            NSWorkspace.shared.open(URL(fileURLWithPath: settings.outputDirectory, isDirectory: true))
        }
    }

    public func openFile(_ path: String) {
        let url = URL(fileURLWithPath: path)
        NSWorkspace.shared.open(url)
    }

    public func openOutputDirectory() {
        let url = URL(fileURLWithPath: settings.outputDirectory, isDirectory: true)
        NSWorkspace.shared.open(url)
    }

    public func chooseOutputDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: settings.outputDirectory, isDirectory: true)
        panel.prompt = "Select Download Folder"
        if panel.runModal() == .OK, let url = panel.url {
            settings.outputDirectory = url.path
        }
    }

    public func chooseCookiesFile() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Select cookies.txt"
        if panel.runModal() == .OK, let url = panel.url {
            settings.cookiesFilePath = url.path
            settings.cookieSource = .cookiesFile
        }
    }

    public func openFullDiskAccessSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(url)
        }
    }

    public func refreshToolStatuses() async {
        toolStatuses = await ToolLocator.checkAllTools(settings: settings)
    }

    public func runCookieDiagnostic() async {
        await runDiagnostic {
            await ChromiumCookieStore.testFacebookAuth(settings: settings)
        }
    }

    public func runInstagramCookieDiagnostic() async {
        await runDiagnostic {
            await ChromiumCookieStore.testInstagramAuth(settings: settings)
        }
    }

    private func runDiagnostic(_ check: () async -> CookieDiagnosticResult) async {
        isCheckingCookies = true
        await ChromiumCookieStore.clearKeychainCache()
        let result = await check()
        cookieDiagnostic = result
        showFullDiskAccessBanner = result.requiresFullDiskAccess
        isCheckingCookies = false
    }

    public func installOrUpdateTools() async {
        guard !isInstallingTools else { return }
        isInstallingTools = true
        installerLogs = ["Starting tool installation/update..."]
        do {
            try await ToolInstaller.installOrUpdateTools { [weak self] line in
                Task { @MainActor in
                    self?.installerLogs.append(line)
                }
            }
            await refreshToolStatuses()
        } catch {
            installerLogs.append("ERROR: \(error.localizedDescription)")
        }
        isInstallingTools = false
    }
}
