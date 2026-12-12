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
        WindowGroup("La Vitrine: Mac") {
            ContentView(viewModel: viewModel)
        }
        .defaultSize(width: 980, height: 680)

        Settings {
            SettingsView(viewModel: viewModel)
        }

        MenuBarExtra(
            "La Vitrine: Mac",
            systemImage: viewModel.activeCount > 0 ? "arrow.down.circle.dotted" : "arrow.down.circle.fill"
        ) {
            MenuBarView(viewModel: viewModel)
        }
        .menuBarExtraStyle(.window)
    }
}
