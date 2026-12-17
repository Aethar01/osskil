import AppKit
import OsskilCore
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    var onLaunchComplete: (() -> Void)?
    var onReopen: (() -> Void)?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApplication.shared.setActivationPolicy(.accessory)
        DispatchQueue.main.async { [weak self] in
            self?.onLaunchComplete?()
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        onReopen?()
        return true
    }
}

@main
struct OsskilApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var controller: DictationController
    private let settingsWindow = SettingsWindowController()

    init() {
        let controller = DictationController()
        _controller = StateObject(wrappedValue: controller)

        let settingsWindow = self.settingsWindow
        appDelegate.onLaunchComplete = { [weak controller] in
            guard let controller else { return }
            if !controller.accessibilityTrusted || !controller.microphoneAuthorized {
                settingsWindow.show(controller: controller, tab: .general)
            } else if case .missing = controller.modelState {
                settingsWindow.show(controller: controller, tab: .models)
            }
        }
        appDelegate.onReopen = { [weak controller] in
            guard let controller else { return }
            settingsWindow.show(controller: controller, tab: .general)
        }
    }

    var body: some Scene {
        MenuBarExtra {
            MenuBarView(
                controller: controller,
                settings: controller.settings,
                history: controller.history
            ) { tab in
                settingsWindow.show(controller: controller, tab: tab)
            }
        } label: {
            Image(systemName: menuBarSymbolName)
                .symbolRenderingMode(.hierarchical)
        }
        .menuBarExtraStyle(.window)
    }

    private var menuBarSymbolName: String {
        switch controller.phase {
        case .recording:
            return "waveform.circle.fill"
        case .transcribing:
            return "ellipsis.circle.fill"
        case .idle:
            if !controller.accessibilityTrusted || !controller.modelState.isReady {
                return "mic.badge.exclamationmark"
            }
            return "mic.fill"
        }
    }
}
