import AppKit
import Combine
import EQAppCore
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private let controller = AudioController()
    private let updateController = UpdateController()
    private let popover = NSPopover()
    private var statusItem: NSStatusItem?
    private var bypassObservation: AnyCancellable?
    private var signalSources: [any DispatchSourceSignal] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = Self.makeMainMenu()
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
        let host = NSHostingController(
            rootView: PopoverView(controller: controller, updateController: updateController)
        )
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
            button.image = NSImage(systemSymbolName: "slider.vertical.3", accessibilityDescription: "ContourEQ")
            button.toolTip = "ContourEQ"
            button.target = self
            button.action = #selector(statusItemClicked)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        statusItem = item

        bypassObservation = controller.$isBypassed.sink { [weak self] bypassed in
            self?.statusItem?.button?.appearsDisabled = bypassed
        }
    }

    /// Routes termination signals through AppKit so `applicationWillTerminate` always releases the process tap.
    private func quitOnTerminationSignals() {
        signalSources = [SIGINT, SIGTERM, SIGHUP].map { number in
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

    /// Accessory apps show no menu bar, but inline text fields still need standard editing shortcuts.
    private static func makeMainMenu() -> NSMenu {
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Quit ContourEQ", action: #selector(NSApplication.terminate), keyEquivalent: "q")

        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll), keyEquivalent: "a")

        let main = NSMenu()
        for submenu in [appMenu, editMenu] {
            let item = NSMenuItem()
            item.submenu = submenu
            main.addItem(item)
        }
        return main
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
        menu.autoenablesItems = false

        let power = NSMenuItem(title: "EQ Enabled", action: #selector(toggleEQ), keyEquivalent: "")
        power.target = self
        power.state = controller.isEnabled ? .on : .off
        menu.addItem(power)

        let profilesMenu = NSMenu()
        for profile in controller.profileStore.builtInProfiles {
            profilesMenu.addItem(profileMenuItem(for: profile))
        }
        let customs = controller.profileStore.customProfiles
        if !customs.isEmpty {
            profilesMenu.addItem(.separator())
            for profile in customs {
                profilesMenu.addItem(profileMenuItem(for: profile))
            }
        }
        let profilesItem = NSMenuItem(title: "Profile", action: nil, keyEquivalent: "")
        profilesItem.submenu = profilesMenu
        menu.addItem(profilesItem)

        menu.addItem(.separator())
        let checkUpdates = NSMenuItem(
            title: "Check for Updates…",
            action: #selector(checkForUpdates),
            keyEquivalent: ""
        )
        checkUpdates.target = self
        checkUpdates.isEnabled = updateController.canCheckForUpdates
        menu.addItem(checkUpdates)

        menu.addItem(NSMenuItem(title: "Quit ContourEQ", action: #selector(NSApplication.terminate), keyEquivalent: "q"))

        // Attaching the menu only for this click keeps left-click free for the popover.
        statusItem?.menu = menu
        statusItem?.button?.performClick(nil)
        statusItem?.menu = nil
    }

    private func profileMenuItem(for profile: EQProfile) -> NSMenuItem {
        let item = NSMenuItem(title: profile.name, action: #selector(switchProfile), keyEquivalent: "")
        item.target = self
        item.representedObject = profile.id
        item.state = profile.id == controller.activeProfileID ? .on : .off
        return item
    }

    @objc private func toggleEQ() {
        controller.isEnabled.toggle()
    }

    @objc private func switchProfile(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        controller.selectProfile(id: id)
    }

    @objc private func checkForUpdates() {
        updateController.checkForUpdates()
    }
}
