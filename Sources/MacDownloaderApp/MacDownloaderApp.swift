import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }
}

struct MacDownloaderApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var viewModel = DownloadManagerViewModel()

    var body: some Scene {
        WindowGroup("MacDownloader") {
            ContentView(viewModel: viewModel)
        }
        .defaultSize(width: 980, height: 680)

        Settings {
            SettingsView(viewModel: viewModel)
        }

        MenuBarExtra(
            "MacDownloader",
            systemImage: viewModel.activeCount > 0 ? "arrow.down.circle.dotted" : "arrow.down.circle.fill"
        ) {
            MenuBarView(viewModel: viewModel)
        }
        .menuBarExtraStyle(.window)
    }
}
