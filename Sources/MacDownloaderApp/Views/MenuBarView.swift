import AppKit
import MacDownloaderCore
import SwiftUI

struct MenuBarView: View {
    @Bindable var viewModel: DownloadManagerViewModel
    @State private var quickURL = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("La Vitrine: Mac")
                    .font(.headline)
                Spacer()
                if viewModel.activeCount > 0 {
                    Text("\(viewModel.activeCount) active")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            HStack(spacing: 6) {
                TextField("Paste URL...", text: $quickURL)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit {
                        submitQuickURL()
                    }
                Button("Go") {
                    submitQuickURL()
                }
                .disabled(quickURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            Button {
                viewModel.pasteAndDownload()
            } label: {
                Label("Paste & Download from Clipboard", systemImage: "doc.on.clipboard")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)

            if !viewModel.jobs.isEmpty {
                Divider()
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(viewModel.jobs.prefix(5)) { job in
                        HStack(spacing: 8) {
                            Image(systemName: job.platform.systemImage)
                                .foregroundStyle(.secondary)
                                .frame(width: 14)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(job.publisher ?? job.platform.displayName)
                                    .font(.caption.weight(.medium))
                                    .lineLimit(1)
                                Text(job.statusMessage)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            if let first = job.savedFiles.first {
                                Button {
                                    viewModel.revealInFinder(first.path)
                                } label: {
                                    Image(systemName: "folder")
                                }
                                .buttonStyle(.plain)
                            } else if job.status.isActive {
                                ProgressView().controlSize(.mini)
                            }
                        }
                    }
                }
            }

            Divider()

            HStack {
                Button("Open Window") {
                    NSApp.activate(ignoringOtherApps: true)
                    if let window = NSApp.windows.first(where: { $0.canBecomeMain }) {
                        window.makeKeyAndOrderFront(nil)
                    }
                }
                Spacer()
                Button("Quit") {
                    NSApp.terminate(nil)
                }
            }
            .buttonStyle(.link)
            .font(.caption)
        }
        .padding(12)
        .frame(width: 320)
    }

    private func submitQuickURL() {
        let count = viewModel.enqueueURLs(from: quickURL)
        if count > 0 {
            quickURL = ""
        }
    }
}
