import AppKit
import MacDownloaderCore
import QuickLookThumbnailing
import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @Bindable var viewModel: DownloadManagerViewModel
    @State private var isDropTargeted = false

    var body: some View {
        VStack(spacing: 0) {
            URLInputHeader(viewModel: viewModel)

            if viewModel.isYtDlpMissing {
                WarningBanner(
                    icon: "wrench.and.screwdriver.fill",
                    message: "yt-dlp was not found. Install tools in Settings → Tools for Reels, Videos, and Instagram support.",
                    buttonTitle: "Install Tools",
                    action: {
                        Task { await viewModel.installOrUpdateTools() }
                    }
                )
            } else if viewModel.showFullDiskAccessBanner {
                WarningBanner(
                    icon: "lock.shield.fill",
                    message: "macOS blocked reading browser cookies. Grant Full Disk Access to La Vitrine: Mac or switch to a cookies.txt file in Settings.",
                    buttonTitle: "Open Full Disk Access",
                    action: { viewModel.openFullDiskAccessSettings() }
                )
            }

            Divider()

            HSplitView {
                JobSidebarView(viewModel: viewModel)
                    .frame(minWidth: 280, idealWidth: 330, maxWidth: 440)

                JobDetailView(viewModel: viewModel, job: viewModel.selectedJob)
                    .frame(minWidth: 430, maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 760, minHeight: 520)
        .onDrop(of: [.url, .plainText], isTargeted: $isDropTargeted) { providers in
            handleDrop(providers: providers)
        }
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 3, dash: [8]))
                    .background(Color.accentColor.opacity(0.08))
                    .padding(8)
                    .allowsHitTesting(false)
            }
        }
    }

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        var accepted = false
        for provider in providers {
            if provider.canLoadObject(ofClass: URL.self) {
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    guard let url else { return }
                    Task { @MainActor in
                        viewModel.enqueueURLs(from: url.absoluteString)
                    }
                }
                accepted = true
            } else if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                provider.loadItem(forTypeIdentifier: UTType.plainText.identifier, options: nil) { item, _ in
                    let text: String?
                    if let s = item as? String {
                        text = s
                    } else if let data = item as? Data {
                        text = String(data: data, encoding: .utf8)
                    } else {
                        text = nil
                    }
                    if let text {
                        Task { @MainActor in
                            viewModel.enqueueURLs(from: text)
                        }
                    }
                }
                accepted = true
            }
        }
        return accepted
    }
}

private struct URLInputHeader: View {
    @Bindable var viewModel: DownloadManagerViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "link")
                        .foregroundStyle(.secondary)
                    TextField(
                        "Paste Facebook Reel, Story, Post, Instagram, YouTube, or TikTok URL(s)...",
                        text: $viewModel.inputText
                    )
                    .textFieldStyle(.plain)
                    .onSubmit {
                        viewModel.submitInput()
                    }
                    if !viewModel.inputText.isEmpty {
                        Button {
                            viewModel.inputText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(Color(nsColor: .textBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
                )

                Button {
                    viewModel.pasteAndDownload()
                } label: {
                    Label("Paste & Go", systemImage: "doc.on.clipboard")
                }
                .help("Paste URL(s) from clipboard and start downloading immediately")

                Button {
                    viewModel.submitInput()
                } label: {
                    Label("Download", systemImage: "arrow.down.circle.fill")
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.return, modifiers: [.command])
                .disabled(viewModel.inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            HStack(spacing: 12) {
                Button {
                    viewModel.openOutputDirectory()
                } label: {
                    Label(
                        abbreviatedPath(viewModel.settings.outputDirectory),
                        systemImage: "folder"
                    )
                    .font(.caption)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Open download folder in Finder")

                Button("Change...") {
                    viewModel.chooseOutputDirectory()
                }
                .font(.caption)
                .buttonStyle(.link)

                Spacer()

                Menu {
                    ForEach(BrowserCookieSource.allCases) { source in
                        Button {
                            viewModel.settings.cookieSource = source
                        } label: {
                            if viewModel.settings.cookieSource == source {
                                Label(source.displayName, systemImage: "checkmark")
                            } else {
                                Text(source.displayName)
                            }
                        }
                    }
                } label: {
                    Label(
                        "Cookies: \(viewModel.settings.cookieSource.displayName)",
                        systemImage: "person.badge.key"
                    )
                    .font(.caption)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()

                SettingsLink {
                    Image(systemName: "gearshape")
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Open Settings (⌘,)")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.bar)
    }

    private func abbreviatedPath(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if path.hasPrefix(home) {
            return "~" + path.dropFirst(home.count)
        }
        return path
    }
}

private struct WarningBanner: View {
    let icon: String
    let message: String
    let buttonTitle: String
    let action: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .foregroundStyle(.orange)
            Text(message)
                .font(.callout)
                .lineLimit(2)
            Spacer()
            Button(buttonTitle, action: action)
                .controlSize(.small)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Color.orange.opacity(0.12))
    }
}

private struct JobSidebarView: View {
    @Bindable var viewModel: DownloadManagerViewModel

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("Filter", selection: $viewModel.filter) {
                    ForEach(JobFilter.allCases) { item in
                        Text(item.rawValue).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                if viewModel.jobs.contains(where: { !$0.status.isActive }) {
                    Button {
                        viewModel.clearCompleted()
                    } label: {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help("Clear finished jobs")
                }
            }
            .padding(10)

            Divider()

            if viewModel.filteredJobs.isEmpty {
                ContentUnavailableView {
                    Label("No Downloads", systemImage: "arrow.down.circle")
                } description: {
                    Text("Paste or drop links for Facebook (Reels, Videos, Stories, Multi-Photo Posts), Instagram, YouTube, or TikTok.")
                        .font(.caption)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(selection: $viewModel.selectedJobID) {
                    ForEach(viewModel.filteredJobs) { job in
                        JobRowView(job: job)
                            .tag(job.id)
                            .contextMenu {
                                if let firstPath = job.savedFiles.first?.path {
                                    Button("Reveal in Finder") {
                                        viewModel.revealInFinder(firstPath)
                                    }
                                }
                                if job.status.isActive {
                                    Button("Cancel") {
                                        viewModel.cancelJob(job.id)
                                    }
                                } else {
                                    Button("Retry") {
                                        viewModel.retryJob(job.id)
                                    }
                                }
                                Divider()
                                Button("Remove", role: .destructive) {
                                    viewModel.removeJob(job.id)
                                }
                            }
                    }
                }
                .listStyle(.sidebar)
            }
        }
    }
}

private struct JobRowView: View {
    let job: DownloadJob

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: job.platform.systemImage)
                    .foregroundStyle(platformColor(job.platform))
                    .frame(width: 18)

                VStack(alignment: .leading, spacing: 2) {
                    Text(job.publisher ?? job.platform.displayName)
                        .font(.headline)
                        .lineLimit(1)
                    Text(job.originalURL)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Spacer()
                statusBadge
            }

            if job.status.isActive {
                if let progress = job.progress {
                    ProgressView(value: progress)
                        .progressViewStyle(.linear)
                } else {
                    ProgressView()
                        .progressViewStyle(.linear)
                }
                Text(job.statusMessage)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            } else if let error = job.errorMessage {
                Text(error)
                    .font(.caption2)
                    .foregroundStyle(.red)
                    .lineLimit(1)
            } else if !job.savedFiles.isEmpty {
                Text(job.savedFiles.map(\.filename).joined(separator: ", "))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private var statusBadge: some View {
        switch job.status {
        case .completed:
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
        case .cancelled:
            Image(systemName: "minus.circle.fill")
                .foregroundStyle(.secondary)
        case .queued, .resolving, .downloading, .muxing:
            ProgressView()
                .controlSize(.small)
        }
    }
}

private struct JobDetailView: View {
    @Bindable var viewModel: DownloadManagerViewModel
    let job: DownloadJob?
    @State private var showLogs = true

    var body: some View {
        if let job {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    headerCard(for: job)

                    if let error = job.errorMessage {
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: "exclamationmark.octagon.fill")
                                .foregroundStyle(.red)
                            Text(error)
                                .font(.callout)
                                .textSelection(.enabled)
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.red.opacity(0.1))
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                    }

                    if !job.savedFiles.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Saved Files (\(job.savedFiles.count))")
                                .font(.headline)

                            ForEach(job.savedFiles) { file in
                                SavedFileRow(
                                    file: file,
                                    onOpen: { viewModel.openFile(file.path) },
                                    onReveal: { viewModel.revealInFinder(file.path) }
                                )
                            }
                        }
                    }

                    DisclosureGroup("Execution Log (\(job.logs.count) lines)", isExpanded: $showLogs) {
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 3) {
                                ForEach(Array(job.logs.enumerated()), id: \.offset) { _, line in
                                    Text(line)
                                        .font(.system(.caption, design: .monospaced))
                                        .foregroundStyle(line.hasPrefix("ERROR:") ? .red : .secondary)
                                        .textSelection(.enabled)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(8)
                        }
                        .frame(minHeight: 140, maxHeight: 260)
                        .background(Color(nsColor: .textBackgroundColor))
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                    }
                }
                .padding(18)
            }
        } else {
            ContentUnavailableView {
                Label("Ready to Download", systemImage: "arrow.down.to.line.compact")
            } description: {
                Text("Select a job from the left or paste a link above to start downloading silently into your Downloads folder.")
            }
        }
    }

    @ViewBuilder
    private func headerCard(for job: DownloadJob) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                HStack(spacing: 10) {
                    Image(systemName: job.platform.systemImage)
                        .font(.title2)
                        .foregroundStyle(platformColor(job.platform))
                        .frame(width: 32, height: 32)
                        .background(platformColor(job.platform).opacity(0.12))
                        .clipShape(RoundedRectangle(cornerRadius: 8))

                    VStack(alignment: .leading, spacing: 2) {
                        Text(job.publisher ?? job.platform.displayName)
                            .font(.title3.weight(.semibold))
                        Text("\(job.platform.displayName) • \(job.status.displayTitle)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer()

                HStack(spacing: 8) {
                    if job.status.isActive {
                        Button("Cancel") {
                            viewModel.cancelJob(job.id)
                        }
                    } else {
                        Button {
                            viewModel.retryJob(job.id)
                        } label: {
                            Label("Retry", systemImage: "arrow.clockwise")
                        }
                    }
                    if let first = job.savedFiles.first {
                        Button {
                            viewModel.revealInFinder(first.path)
                        } label: {
                            Label("Finder", systemImage: "folder")
                        }
                    }
                }
            }

            if job.status.isActive {
                if let progress = job.progress {
                    ProgressView(value: progress) {
                        Text(job.statusMessage).font(.caption)
                    }
                } else {
                    ProgressView {
                        Text(job.statusMessage).font(.caption)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(job.originalURL)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                if let resolved = job.resolvedURL, resolved != job.originalURL {
                    Text("Resolved: \(resolved)")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .textSelection(.enabled)
                }
            }
        }
        .padding(14)
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }
}

private struct SavedFileRow: View {
    let file: DownloadedFile
    let onOpen: () -> Void
    let onReveal: () -> Void

    @State private var thumbnail: NSImage?

    var body: some View {
        HStack(spacing: 12) {
            Group {
                if let thumbnail {
                    Image(nsImage: thumbnail)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                } else {
                    Image(systemName: file.mediaKind == .video ? "film" : "photo")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: 56, height: 56)
            .background(Color.secondary.opacity(0.1))
            .clipShape(RoundedRectangle(cornerRadius: 8))

            VStack(alignment: .leading, spacing: 3) {
                Text(file.filename)
                    .font(.body.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                HStack(spacing: 8) {
                    Text(file.formattedSize)
                    if let w = file.width, let h = file.height {
                        Text("• \(w)×\(h)")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            Spacer()

            Button("Open", action: onOpen)
                .controlSize(.small)
            Button {
                onReveal()
            } label: {
                Image(systemName: "magnifyingglass")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help("Reveal in Finder")
        }
        .padding(10)
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .task(id: file.path) {
            await loadThumbnail()
        }
    }

    private func loadThumbnail() async {
        let path = file.path
        guard FileManager.default.fileExists(atPath: path) else { return }
        if file.mediaKind == .image, let img = NSImage(contentsOfFile: path) {
            thumbnail = img
            return
        }
        let req = QLThumbnailGenerator.Request(
            fileAt: URL(fileURLWithPath: path),
            size: CGSize(width: 112, height: 112),
            scale: 2.0,
            representationTypes: .thumbnail
        )
        if let rep = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: req) {
            thumbnail = rep.nsImage
        }
    }
}

private func platformColor(_ platform: MediaPlatform) -> Color {
    switch platform.accentToken {
    case "blue": return .blue
    case "pink": return .pink
    case "purple": return .purple
    case "red": return .red
    case "teal": return .teal
    case "indigo": return .indigo
    default: return .secondary
    }
}
