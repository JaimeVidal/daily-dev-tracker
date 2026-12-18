import SwiftUI
import TokenMeterCore

struct SettingsView: View {
    @Bindable var store: UsageStore

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("TokenMeter Settings")
                .font(.headline)

            GroupBox("Cursor Exact Billing (Optional)") {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Paste your `WorkosCursorSessionToken` cookie from cursor.com/dashboard for exact Cursor tokens & USD. Leave blank for automatic offline estimation.")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    SecureField("WorkosCursorSessionToken", text: $store.tokenInput)
                        .textFieldStyle(.roundedBorder)

                    HStack {
                        Button("Save & Refresh") {
                            Task {
                                await store.saveCursorToken(store.tokenInput)
                                if let err = store.snapshot.cursorAPIError {
                                    store.statusMessage = "Error: \(err)"
                                } else if store.hasCursorToken {
                                    store.statusMessage = "Connected (live Cursor API)"
                                } else {
                                    store.statusMessage = "Using local estimate"
                                }
                            }
                        }
                        .buttonStyle(.borderedProminent)

                        Button("Clear") {
                            store.tokenInput = ""
                            Task {
                                await store.clearCursorToken()
                                store.statusMessage = "Cleared — using local estimate"
                            }
                        }

                        Spacer()

                        Text(store.snapshot.cursorMode == .apiExact ? "Live API" : "Local Estimate")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(store.snapshot.cursorMode == .apiExact ? .green : .secondary)
                    }

                    if let statusMessage = store.statusMessage {
                        Text(statusMessage)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(6)
            }

            GroupBox("Display & System") {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Picker("Currency", selection: $store.currency) {
                            ForEach(Currency.allCases) { curr in
                                Text(curr.menuLabel).tag(curr)
                            }
                        }
                        .frame(maxWidth: 210)
                        Spacer()
                        if store.currency != .usd {
                            Text(String(format: "1 USD = %.2f %@", store.currentRate, store.currency.rawValue))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Picker("Top Bar Window", selection: $store.menuBarWindow) {
                        ForEach(TimeWindow.allCases) { w in
                            Text(w.label).tag(w)
                        }
                    }
                    .frame(maxWidth: 210)

                    Toggle("Float above app windows", isOn: $store.floatAboveWindows)

                    Toggle("Show GitHub stats (via gh CLI)", isOn: $store.showGitHub)

                    Toggle("Launch TokenMeter at login", isOn: $store.launchAtLogin)
                        .onChange(of: store.launchAtLogin) { _, enabled in
                            LaunchAgentManager.setEnabled(enabled)
                        }

                    HStack {
                        Button("Rescan Live Logs") {
                            Task {
                                await store.clearCacheAndRefresh()
                                store.statusMessage = "Rescanned in \(store.lastRefreshDurationMs)ms (deleted history kept)"
                            }
                        }
                        Spacer()
                        Text("Last refresh: \(store.lastRefreshDurationMs)ms")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                }
                .padding(6)
            }
        }
        .padding(18)
        .frame(width: 420)
    }
}

enum LaunchAgentManager {
    private static let label = "com.jaimevidal.tokenmeter"
    private static var plistURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(label).plist")
    }

    static var isEnabled: Bool {
        FileManager.default.fileExists(atPath: plistURL.path)
    }

    static func setEnabled(_ enabled: Bool) {
        let fm = FileManager.default
        if !enabled {
            try? fm.removeItem(at: plistURL)
            return
        }
        let execPath = Bundle.main.executablePath ?? "/Applications/TokenMeter.app/Contents/MacOS/TokenMeter"
        let plist: [String: Any] = [
            "Label": label,
            "ProgramArguments": [execPath],
            "RunAtLoad": true,
            "KeepAlive": false
        ]
        try? fm.createDirectory(at: plistURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0) {
            try? data.write(to: plistURL, options: .atomic)
        }
    }
}
