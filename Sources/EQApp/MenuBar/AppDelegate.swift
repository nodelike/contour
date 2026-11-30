import AppKit
import Combine
import EQAppCore
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private let controller = AudioController()
    private let popover = NSPopover()
    private var statusItem: NSStatusItem?
    private var bypassObservation: AnyCancellable?
    private var signalSources: [any DispatchSourceSignal] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = MainMenu.make()
        configurePopover()
        configureStatusItem()
        quitOnTerminationSignals()
        controller.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        controller.shutdown()
    }

    func popoverDidClose(_ notification: Notification) {
        controller.setPopoverVisible(false)
    }

    // MARK: - Setup

    private func configurePopover() {
        let host = NSHostingController(rootView: PopoverView(controller: controller))
        host.sizingOptions = []
        popover.contentViewController = host
        popover.contentSize = PopoverView.size
        popover.behavior = .transient
        popover.appearance = NSAppearance(named: .darkAqua)
        popover.delegate = self
    }

    private func configureStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            button.image = NSImage(systemSymbolName: "slider.vertical.3", accessibilityDescription: "Contour")
            button.toolTip = "Contour"
            button.target = self
            button.action = #selector(statusItemClicked)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        statusItem = item

        bypassObservation = controller.$isBypassed.sink { [weak self] bypassed in
            self?.statusItem?.button?.appearsDisabled = bypassed
        }
    }

    /// Ctrl-C and `kill` quit through AppKit, so the engine still releases its process tap.
    private func quitOnTerminationSignals() {
        signalSources = [SIGINT, SIGTERM].map { number in
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler {
                MainActor.assumeIsolated {
                    NSApp.terminate(nil)
                }
            }
            source.resume()
            return source
        }
    }

    // MARK: - Status item actions

    @objc private func statusItemClicked() {
        let event = NSApp.currentEvent
        let wantsMenu = event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true
        if wantsMenu {
            showContextMenu()
        } else {
            togglePopover()
        }
    }

    private func togglePopover() {
        if popover.isShown {
            popover.performClose(nil)
            return
        }
        guard let button = statusItem?.button else { return }
        controller.setPopoverVisible(true)
        NSApp.activate()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
    }

    private func showContextMenu() {
        popover.performClose(nil)
        let menu = NSMenu()

        let power = NSMenuItem(title: "EQ Enabled", action: #selector(toggleEQ), keyEquivalent: "")
        power.target = self
        power.state = controller.isEnabled ? .on : .off
        menu.addItem(power)

        let profiles = NSMenu()
        for profile in controller.profileStore.profiles {
            let item = NSMenuItem(title: profile.name, action: #selector(switchProfile), keyEquivalent: "")
            item.target = self
            item.representedObject = profile.id
            item.state = profile.id == controller.activeProfileID ? .on : .off
            profiles.addItem(item)
        }
        let profilesItem = NSMenuItem(title: "Profile", action: nil, keyEquivalent: "")
        profilesItem.submenu = profiles
        menu.addItem(profilesItem)

        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit Contour", action: #selector(NSApplication.terminate), keyEquivalent: "q"))

        // Attaching the menu only for this click keeps left-click free for the popover.
        statusItem?.menu = menu
        statusItem?.button?.performClick(nil)
        statusItem?.menu = nil
    }

    @objc private func toggleEQ() {
        controller.isEnabled.toggle()
    }

    @objc private func switchProfile(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID else { return }
        controller.selectProfile(id: id)
    }
}
