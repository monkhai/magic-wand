import AppKit
import CloudKit
import Combine
import ServiceManagement
import SwiftUI

/// A status item lets setup open at the wand itself, including on first launch
/// and when someone opens the running app again from Finder.
@main
@MainActor
final class MagicWandMac: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private let receiver = MacReceiver()
    private let popover = NSPopover()
    private lazy var item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let defaults = UserDefaults.standard
    private var observation: AnyCancellable?
    private var didPromptForAccess = false
    private var page = MacPanel.Page.status
    private var loginError: String?
    private var host: NSHostingController<MacPanel>?

    static func main() {
        let application = NSApplication.shared
        let delegate = MagicWandMac()
        application.setActivationPolicy(.accessory)
        application.delegate = delegate
        withExtendedLifetime(delegate) { application.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        item.button?.target = self
        item.button?.action = #selector(togglePanel)
        item.button?.setAccessibilityLabel("MagicWand")
        item.button?.image = MacMenuIcon.idle
        popover.behavior = .transient
        popover.delegate = self

        Self.observeSession(receiver)
        observation = receiver.$state.combineLatest(receiver.$advertisedName)
            .removeDuplicates { $0.0 == $1.0 && $0.1 == $1.1 }
            .receive(on: RunLoop.main)
            .sink { [weak self] state, _ in self?.updateStatus(state) }
        receiver.start()
        if receiver.state == .needsAccessibility {
            DispatchQueue.main.async { self.showPanel() }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showPanel()
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        receiver.disconnect()
    }

    @objc private func togglePanel() {
        if popover.isShown {
            popover.performClose(nil)
        } else {
            showPanel()
        }
    }

    private func showPanel() {
        guard let button = item.button else { return }
        receiver.refreshAuthorization()
        page = landingPage
        updatePanel()
        if !popover.isShown {
            popover.animates = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
            button.highlight(true)
        }
    }

    private var landingPage: MacPanel.Page {
        receiver.state == .needsAccessibility && !defaults.bool(forKey: "didStartMacSetup")
            ? .welcome : .status
    }

    func popoverDidClose(_ notification: Notification) {
        item.button?.highlight(false)
    }

    private func updateStatus(_ state: MacReceiver.State) {
        guard state == receiver.state else { return }
        let description = "MagicWand · \(state.menuDescription)"
        item.button?.toolTip = description
        item.button?.setAccessibilityValue(state.menuDescription)
        item.button?.appearsDisabled = state == .paused
        if case .connected = state {
            item.button?.image = MacMenuIcon.connected
        } else {
            item.button?.image = MacMenuIcon.idle
        }
        if page == .welcome && state != .needsAccessibility { page = .status }
        if didPromptForAccess && (state == .available || state == .checkingAccount) {
            didPromptForAccess = false
            if !popover.isShown { showPanel(); return }
        }
        if popover.isShown { updatePanel() }
    }

    private func updatePanel() {
        let panel = MacPanel(page: page, state: receiver.state, macName: receiver.advertisedName,
                             requested: defaults.bool(forKey: "didRequestAccessibility"),
                             login: SMAppService.mainApp.status, loginError: loginError) { [weak self] command in
            self?.perform(command)
        }
        if let host {
            host.rootView = panel
            popover.contentSize = host.view.fittingSize
        } else {
            let controller = NSHostingController(rootView: panel)
            controller.sizingOptions = [.preferredContentSize]
            popover.contentViewController = controller
            host = controller
        }
    }

    private func perform(_ command: MacPanel.Command) {
        switch command {
        case .getStarted:
            defaults.set(true, forKey: "didStartMacSetup")
            page = .status
        case .help:
            page = .help
        case .back:
            page = landingPage
        case .requestAccess:
            defaults.set(true, forKey: "didRequestAccessibility")
            didPromptForAccess = true
            receiver.allowAccessibility()
        case .openAccess:
            didPromptForAccess = true
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                NSWorkspace.shared.open(url)
            }
            receiver.refreshAuthorization()
        case .openLoginItems:
            SMAppService.openSystemSettingsLoginItems()
        case .setLogin(let enabled):
            loginError = nil
            let service = SMAppService.mainApp
            do {
                if enabled { try service.register() } else { try service.unregister() }
            } catch {
                if service.status != .requiresApproval {
                    loginError = "Couldn’t update login items. Move MagicWand to Applications, then try again."
                }
            }
        case .refresh:
            receiver.start()
        case .togglePause:
            didPromptForAccess = false
            receiver.togglePause()
        case .disconnect:
            receiver.disconnect()
        case .quit:
            NSApp.terminate(nil)
            return
        }
        updatePanel()
    }

    private static func observeSession(_ receiver: MacReceiver) {
        let workspace = NSWorkspace.shared.notificationCenter
        let distributed = DistributedNotificationCenter.default()
        NotificationCenter.default.addObserver(forName: .CKAccountChanged, object: nil, queue: .main) { [weak receiver] _ in
            MainActor.assumeIsolated { receiver?.start() }
        }
        for (name, active) in [
            (NSWorkspace.sessionDidResignActiveNotification, false),
            (NSWorkspace.sessionDidBecomeActiveNotification, true),
            (NSWorkspace.willSleepNotification, false),
            (NSWorkspace.didWakeNotification, true)
        ] {
            workspace.addObserver(forName: name, object: nil, queue: .main) { [weak receiver] _ in
                MainActor.assumeIsolated { receiver?.updateSession(active: active) }
            }
        }
        for (name, locked) in [("com.apple.screenIsLocked", true), ("com.apple.screenIsUnlocked", false)] {
            distributed.addObserver(forName: Notification.Name(name), object: nil, queue: .main) { [weak receiver] _ in
                MainActor.assumeIsolated { receiver?.updateLock(locked: locked) }
            }
        }
    }
}
