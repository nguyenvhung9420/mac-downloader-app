import MacDownloaderCore
import SwiftUI

struct SettingsView: View {
    @Bindable var viewModel: DownloadManagerViewModel

    var body: some View {
        TabView {
            GeneralSettingsTab(viewModel: viewModel)
                .tabItem {
                    Label("General", systemImage: "slider.horizontal.3")
                }

            AuthenticationSettingsTab(viewModel: viewModel)
                .tabItem {
                    Label("Authentication", systemImage: "person.badge.key")
                }

            ToolsSettingsTab(viewModel: viewModel)
                .tabItem {
                    Label("Tools", systemImage: "wrench.and.screwdriver")
                }
        }
        .frame(width: 560, height: 420)
        .padding(12)
    }
}

private struct GeneralSettingsTab: View {
    @Bindable var viewModel: DownloadManagerViewModel

    var body: some View {
        Form {
            Section("Output Destination") {
                HStack {
                    Text(viewModel.settings.outputDirectory)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Choose...") {
                        viewModel.chooseOutputDirectory()
                    }
                    Button("Open") {
                        viewModel.openOutputDirectory()
                    }
                }
                Text("Files are prefixed with the publisher name or username: e.g. `Thỏ_Tắm_Nắng_123456_1.jpg`.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Queue & File Behavior") {
                Stepper(
                    "Max concurrent downloads: \(viewModel.settings.maxConcurrentDownloads)",
                    value: $viewModel.settings.maxConcurrentDownloads,
                    in: 1...4
                )
                Toggle("Overwrite existing files with the same filename", isOn: $viewModel.settings.overwriteExisting)
            }
        }
        .formStyle(.grouped)
    }
}

private struct AuthenticationSettingsTab: View {
    @Bindable var viewModel: DownloadManagerViewModel

    var body: some View {
        Form {
            Section("Browser Session for Private Content") {
                Picker("Cookie Source", selection: $viewModel.settings.cookieSource) {
                    ForEach(BrowserCookieSource.allCases) { source in
                        Text(source.displayName).tag(source)
                    }
                }

                if viewModel.settings.cookieSource == .cookiesFile {
                    HStack {
                        TextField("Path to Netscape cookies.txt", text: $viewModel.settings.cookiesFilePath)
                        Button("Browse...") {
                            viewModel.chooseCookiesFile()
                        }
                    }
                } else if viewModel.settings.cookieSource.chromiumSupportSubpath != nil {
                    TextField("Browser Profile (leave blank for latest/Default)", text: $viewModel.settings.browserProfile)
                }
            }

            Section("Diagnostics & macOS Permissions") {
                HStack(spacing: 10) {
                    Button {
                        Task { await viewModel.runCookieDiagnostic() }
                    } label: {
                        if viewModel.isCheckingCookies {
                            ProgressView().controlSize(.small)
                        } else {
                            Text("Test Facebook Cookies")
                        }
                    }
                    .disabled(viewModel.isCheckingCookies)

                    Button {
                        Task { await viewModel.runInstagramCookieDiagnostic() }
                    } label: {
                        Text("Test Instagram Cookies")
                    }
                    .disabled(viewModel.isCheckingCookies)

                    Button("Open Full Disk Access Settings") {
                        viewModel.openFullDiskAccessSettings()
                    }
                }

                if let diag = viewModel.cookieDiagnostic {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: diag.success ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(diag.success ? .green : .orange)
                        Text(diag.message)
                            .font(.caption)
                            .textSelection(.enabled)
                    }
                }

                Text("Note: Reading Chrome's cookie database directly requires enabling MacDownloader in System Settings → Privacy & Security → Full Disk Access, and clicking Allow on the Chrome Safe Storage Keychain prompt.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

private struct ToolsSettingsTab: View {
    @Bindable var viewModel: DownloadManagerViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Detected CLI Backends")
                    .font(.headline)
                Spacer()
                Button("Refresh") {
                    Task { await viewModel.refreshToolStatuses() }
                }
                Button {
                    Task { await viewModel.installOrUpdateTools() }
                } label: {
                    if viewModel.isInstallingTools {
                        ProgressView().controlSize(.small)
                    } else {
                        Text("Install / Update to ~/.local/bin")
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(viewModel.isInstallingTools)
            }

            ForEach(viewModel.toolStatuses) { tool in
                HStack(spacing: 10) {
                    Image(systemName: tool.isAvailable ? "checkmark.circle.fill" : "xmark.circle.fill")
                        .foregroundStyle(tool.isAvailable ? .green : .orange)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(tool.name).fontWeight(.medium)
                            if let version = tool.version {
                                Text(version)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                        Text(tool.path ?? "Not found")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer()
                }
                .padding(.vertical, 4)
            }

            Divider()

            Form {
                TextField("Custom yt-dlp path (optional)", text: $viewModel.settings.customYtDlpPath)
                TextField("Custom gallery-dl path (optional)", text: $viewModel.settings.customGalleryDlPath)
                TextField("Custom ffmpeg path (optional)", text: $viewModel.settings.customFFmpegPath)
            }
            .formStyle(.columns)

            if !viewModel.installerLogs.isEmpty {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(viewModel.installerLogs.enumerated()), id: \.offset) { _, line in
                            Text(line)
                                .font(.system(.caption2, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(6)
                }
                .frame(height: 80)
                .background(Color(nsColor: .textBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 6))
            }
        }
        .padding(8)
    }
}
