import AppKit
import OsskilCore
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    var onLaunchComplete: (() -> Void)?
    var onReopen: (() -> Void)?
    var onTerminate: (() -> Void)?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApplication.shared.setActivationPolicy(.accessory)
        installStandardMainMenu()
        DispatchQueue.main.async { [weak self] in
            self?.onLaunchComplete?()
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        onReopen?()
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        onTerminate?()
    }

    /// Registers a minimal Edit + Window menu so standard shortcuts (⌘C, ⌘V, ⌘A, ⌘Z, ⌘W, ⌘Q)
    /// work reliably inside Settings text fields for an accessory (`LSUIElement`) app.
    private func installStandardMainMenu() {
        let mainMenu = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu(title: "Osskil")
        appMenu.addItem(withTitle: "Quit Osskil", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        mainMenu.addItem(appItem)

        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redoItem = NSMenuItem(title: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        redoItem.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(redoItem)
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = editMenu
        mainMenu.addItem(editItem)

        let windowItem = NSMenuItem()
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowItem.submenu = windowMenu
        mainMenu.addItem(windowItem)

        NSApplication.shared.mainMenu = mainMenu
    }
}

@main
struct OsskilApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var controller: DictationController
    private let settingsWindow = SettingsWindowController()
    private let onboardingWindow = OnboardingWindowController()

    init() {
        SettingsStore.removeStoredAPIKeys()
        let controller = DictationController()
        _controller = StateObject(wrappedValue: controller)

        let settingsWindow = self.settingsWindow
        let onboardingWindow = self.onboardingWindow
        settingsWindow.onShowOnboarding = { [weak controller] in
            guard let controller else { return }
            onboardingWindow.show(controller: controller)
        }

        appDelegate.onLaunchComplete = { [weak controller] in
            guard let controller else { return }
            let missingPermissions = !controller.accessibilityTrusted || !controller.microphoneAuthorized
            let missingModel: Bool = {
                if case .missing = controller.modelState { return true }
                return false
            }()

            if !controller.settings.hasCompletedOnboarding {
                if missingPermissions || missingModel {
                    onboardingWindow.show(controller: controller)
                } else {
                    controller.settings.hasCompletedOnboarding = true
                }
            } else if missingPermissions {
                settingsWindow.show(controller: controller, tab: .general)
            } else if missingModel {
                settingsWindow.show(controller: controller, tab: .models)
            }
        }
        appDelegate.onTerminate = { [weak controller] in
            controller?.shutDown()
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
                updater: controller.updater
            ) { tab in
                settingsWindow.show(controller: controller, tab: tab)
            }
        } label: {
            Image(nsImage: MenuBarIconRenderer.image(for: menuBarVariant))
        }
        .menuBarExtraStyle(.window)
    }

    private var menuBarVariant: MenuBarIconRenderer.Variant {
        switch controller.phase {
        case .recording:
            return .recording
        case .transcribing:
            return .transcribing
        case .idle:
            if !controller.accessibilityTrusted || !controller.microphoneAuthorized || !controller.modelState.isReady {
                return .warning
            }
            return .idle
        }
    }
}
