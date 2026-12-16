import AppKit
import SwiftUI
import TokenMeterCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let store = UsageStore()
    private var widgetPanel: DesktopWidgetPanel?
    private var settingsWindow: NSWindow?
    private var statusItem: NSStatusItem?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        let panel = DesktopWidgetPanel(
            rootView: WidgetView(store: store),
            floatAboveWindows: store.floatAboveWindows
        )
        panel.orderFrontRegardless()
        self.widgetPanel = panel

        store.onFloatModeChanged = { [weak self] floating in
            self?.widgetPanel?.applyFloatMode(floating)
            self?.rebuildMenu()
        }
        store.onStatusBarChanged = { [weak self] in
            self?.updateStatusTitle()
        }
        store.onGroupByChanged = { [weak self] _ in
            self?.rebuildMenu()
        }
        store.onPreferredHeightChanged = { [weak self] in
            DispatchQueue.main.async {
                self?.widgetPanel?.resizeToFitContentKeepingTopAnchor()
            }
        }
        store.onOpenSettings = { [weak self] in
            self?.openSettings()
        }
        store.onStartDrag = { [weak self] in
            guard let event = NSApp.currentEvent,
                  event.type == .leftMouseDown || event.type == .leftMouseDragged else { return }
            self?.widgetPanel?.performDrag(with: event)
        }

        setupStatusItem()
        store.startAutoRefresh()
    }

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.title = "⚡ --"
        self.statusItem = item
        rebuildMenu()
    }

    private func updateStatusTitle() {
        let formatted = Formatters.money(
            usd: store.menuBarSnapshot.totalUSD,
            currency: store.currency,
            rate: store.currentRate,
            compact: false
        )
        statusItem?.button?.title = "⚡ \(formatted) · \(store.menuBarWindow.label)"
        rebuildMenu()
    }

    private func rebuildMenu() {
        let menu = NSMenu()

        let refreshItem = NSMenuItem(title: "Refresh Now", action: #selector(refreshAction), keyEquivalent: "r")
        refreshItem.target = self
        menu.addItem(refreshItem)

        menu.addItem(.separator())

        // Top Bar Window submenu
        let barWindowParent = NSMenuItem(title: "Top Bar: \(store.menuBarWindow.label)", action: nil, keyEquivalent: "")
        let barWindowSub = NSMenu()
        for window in TimeWindow.allCases {
            let item = NSMenuItem(title: window.label, action: #selector(selectMenuBarWindowAction(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = window.rawValue
            item.state = store.menuBarWindow == window ? .on : .off
            barWindowSub.addItem(item)
        }
        barWindowParent.submenu = barWindowSub
        menu.addItem(barWindowParent)

        // Currency submenu
        let currParent = NSMenuItem(title: "Currency: \(store.currency.menuLabel)", action: nil, keyEquivalent: "")
        let currSub = NSMenu()
        for curr in Currency.allCases {
            let item = NSMenuItem(title: curr.menuLabel, action: #selector(selectCurrencyAction(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = curr.rawValue
            item.state = store.currency == curr ? .on : .off
            currSub.addItem(item)
        }
        currParent.submenu = currSub
        menu.addItem(currParent)

        // Widget Window submenu
        let widgetWindowParent = NSMenuItem(title: "Widget: \(store.selectedWindow.label)", action: nil, keyEquivalent: "")
        let widgetWindowSub = NSMenu()
        for window in TimeWindow.allCases {
            let item = NSMenuItem(title: window.label, action: #selector(selectWindowAction(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = window.rawValue
            item.state = store.selectedWindow == window ? .on : .off
            widgetWindowSub.addItem(item)
        }
        widgetWindowParent.submenu = widgetWindowSub
        menu.addItem(widgetWindowParent)

        // Group By submenu
        let groupParent = NSMenuItem(title: "Group By: \(store.groupBy.label)", action: nil, keyEquivalent: "")
        let groupSub = NSMenu()
        for mode in GroupBy.allCases {
            let item = NSMenuItem(title: mode.label, action: #selector(selectGroupByAction(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = mode.rawValue
            item.state = store.groupBy == mode ? .on : .off
            groupSub.addItem(item)
        }
        groupParent.submenu = groupSub
        menu.addItem(groupParent)

        menu.addItem(.separator())

        let visible = widgetPanel?.isVisible ?? false
        let toggleVis = NSMenuItem(title: visible ? "Hide Desktop Widget" : "Show Desktop Widget", action: #selector(toggleVisibilityAction), keyEquivalent: "")
        toggleVis.target = self
        menu.addItem(toggleVis)

        let floatItem = NSMenuItem(
            title: "Float Above Windows",
            action: #selector(toggleFloatAction),
            keyEquivalent: ""
        )
        floatItem.target = self
        floatItem.state = store.floatAboveWindows ? .on : .off
        menu.addItem(floatItem)

        let ghItem = NSMenuItem(
            title: "Show GitHub Stats",
            action: #selector(toggleGitHubAction),
            keyEquivalent: ""
        )
        ghItem.target = self
        ghItem.state = store.showGitHub ? .on : .off
        menu.addItem(ghItem)

        let resetPos = NSMenuItem(title: "Reset Widget Position", action: #selector(resetPositionAction), keyEquivalent: "")
        resetPos.target = self
        menu.addItem(resetPos)

        menu.addItem(.separator())

        let settingsItem = NSMenuItem(title: "Settings…", action: #selector(openSettingsAction), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        let quitItem = NSMenuItem(title: "Quit TokenMeter", action: #selector(quitAction), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem?.menu = menu
    }

    @objc private func refreshAction() {
        Task { await store.refresh() }
    }

    @objc private func selectMenuBarWindowAction(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? Int, let w = TimeWindow(rawValue: raw) {
            store.menuBarWindow = w
        }
    }

    @objc private func selectCurrencyAction(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let c = Currency(rawValue: raw) {
            store.currency = c
        }
    }

    @objc private func selectWindowAction(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? Int, let w = TimeWindow(rawValue: raw) {
            store.selectedWindow = w
        }
    }

    @objc private func selectGroupByAction(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let mode = GroupBy(rawValue: raw) {
            store.groupBy = mode
        }
    }

    @objc private func toggleVisibilityAction() {
        guard let panel = widgetPanel else { return }
        if panel.isVisible {
            panel.orderOut(nil)
        } else {
            panel.orderFrontRegardless()
        }
        rebuildMenu()
    }

    @objc private func toggleFloatAction() {
        store.floatAboveWindows.toggle()
    }

    @objc private func toggleGitHubAction() {
        store.showGitHub.toggle()
    }

    @objc private func resetPositionAction() {
        widgetPanel?.resetPosition()
    }

    @objc private func openSettingsAction() {
        openSettings()
    }

    private func openSettings() {
        if let existing = settingsWindow {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 400),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        win.title = "TokenMeter Settings"
        win.isReleasedWhenClosed = false
        win.center()
        win.contentView = NSHostingView(rootView: SettingsView(store: store))
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        self.settingsWindow = win
    }

    @objc private func quitAction() {
        NSApp.terminate(nil)
    }
}
