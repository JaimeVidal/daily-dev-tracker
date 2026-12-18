import Foundation
import Observation
import OSLog
import TokenMeterCore

@MainActor
@Observable
final class UsageStore {
    var selectedWindow: TimeWindow {
        didSet {
            UserDefaults.standard.set(selectedWindow.rawValue, forKey: Keys.window)
            if let raw = cachedRawResults {
                let updated = UsageAggregator.buildSnapshot(from: raw, window: selectedWindow, now: cachedGeneratedAt)
                self.snapshot = updated
                onPreferredHeightChanged?()
            } else {
                Task { await refresh() }
            }
            if showGitHub {
                self.githubStats = githubByWindow[selectedWindow]
                let targetWindow = selectedWindow
                Task { await refreshGitHub(window: targetWindow, force: false) }
            }
        }
    }

    var menuBarWindow: TimeWindow {
        didSet {
            UserDefaults.standard.set(menuBarWindow.rawValue, forKey: Keys.menuBarWindow)
            if let raw = cachedRawResults {
                self.menuBarSnapshot = UsageAggregator.buildSnapshot(from: raw, window: menuBarWindow, now: cachedGeneratedAt)
            }
            onStatusBarChanged?()
        }
    }

    var currency: Currency {
        didSet {
            UserDefaults.standard.set(currency.rawValue, forKey: Keys.currency)
            onStatusBarChanged?()
        }
    }

    var fxRates: [String: Double] {
        didSet {
            onStatusBarChanged?()
        }
    }

    var currentRate: Double {
        fxRates[currency.rawValue] ?? currency.fallbackRateFromUSD
    }

    var groupBy: GroupBy {
        didSet {
            UserDefaults.standard.set(groupBy.rawValue, forKey: Keys.groupBy)
            onGroupByChanged?(groupBy)
            onPreferredHeightChanged?()
        }
    }

    var selectedMetric: ChartMetric = .usd

    var floatAboveWindows: Bool {
        didSet {
            UserDefaults.standard.set(floatAboveWindows, forKey: Keys.floatAboveWindows)
            onFloatModeChanged?(floatAboveWindows)
        }
    }

    var showGitHub: Bool {
        didSet {
            UserDefaults.standard.set(showGitHub, forKey: Keys.showGitHub)
            if showGitHub {
                Task { await refreshGitHub(force: false) }
            } else {
                githubStats = nil
            }
            onStatusBarChanged?()
            onPreferredHeightChanged?()
        }
    }

    var snapshot: UsageSnapshot
    var menuBarSnapshot: UsageSnapshot
    var githubStats: GitHubStats?
    var isLoading = false
    var isLoadingGitHub = false
    var lastRefreshDurationMs: Int = 0
    var hasCursorToken: Bool

    // UI state (kept on @Observable to avoid SwiftUIMacros @State dependency in CommandLineTools)
    var isHovering = false
    var tokenInput: String = ""
    var launchAtLogin: Bool = false
    var statusMessage: String?

    var onFloatModeChanged: ((Bool) -> Void)?
    var onStatusBarChanged: (() -> Void)?
    var onGroupByChanged: ((GroupBy) -> Void)?
    var onPreferredHeightChanged: (() -> Void)?
    var onOpenSettings: (() -> Void)?
    var onStartDrag: (() -> Void)?

    private let aggregator: UsageAggregator
    private var cachedRawResults: [Provider: ProviderParseResult]?
    private var githubByWindow: [TimeWindow: GitHubStats] = [:]
    private var cachedGeneratedAt: Date = Date()
    private var refreshTimer: Timer?
    private let logger = Logger(subsystem: "com.jaimevidal.tokenmeter", category: "UsageStore")

    private enum Keys {
        static let window = "TokenMeter.selectedWindow"
        static let menuBarWindow = "TokenMeter.menuBarWindow"
        static let currency = "TokenMeter.currency"
        static let fxRates = "TokenMeter.fxRates"
        static let fxUpdatedAt = "TokenMeter.fxUpdatedAt"
        static let groupBy = "TokenMeter.groupBy"
        static let floatAboveWindows = "TokenMeter.floatAboveWindows"
        static let showGitHub = "TokenMeter.showGitHub"
    }

    init(aggregator: UsageAggregator = UsageAggregator()) {
        self.aggregator = aggregator

        let savedWindow: TimeWindow
        if UserDefaults.standard.object(forKey: Keys.window) != nil,
           let w = TimeWindow(rawValue: UserDefaults.standard.integer(forKey: Keys.window)) {
            savedWindow = w
        } else {
            savedWindow = .sevenDays
        }
        self.selectedWindow = savedWindow

        let savedMenuWindow: TimeWindow
        if UserDefaults.standard.object(forKey: Keys.menuBarWindow) != nil,
           let w = TimeWindow(rawValue: UserDefaults.standard.integer(forKey: Keys.menuBarWindow)) {
            savedMenuWindow = w
        } else {
            savedMenuWindow = .oneDay
        }
        self.menuBarWindow = savedMenuWindow

        if let rawCurr = UserDefaults.standard.string(forKey: Keys.currency),
           let c = Currency(rawValue: rawCurr) {
            self.currency = c
        } else {
            self.currency = Currency.defaultForCurrentLocale()
        }

        if let savedRates = UserDefaults.standard.dictionary(forKey: Keys.fxRates) as? [String: Double], !savedRates.isEmpty {
            self.fxRates = savedRates
        } else {
            self.fxRates = ExchangeRateService.defaultRates()
        }

        if let rawGroup = UserDefaults.standard.string(forKey: Keys.groupBy),
           let g = GroupBy(rawValue: rawGroup) {
            self.groupBy = g
        } else {
            self.groupBy = .provider
        }

        self.floatAboveWindows = UserDefaults.standard.bool(forKey: Keys.floatAboveWindows)
        let initialShowGH: Bool
        if UserDefaults.standard.object(forKey: Keys.showGitHub) == nil {
            initialShowGH = true
        } else {
            initialShowGH = UserDefaults.standard.bool(forKey: Keys.showGitHub)
        }
        let cachedGH = GitHubClient.loadAllCached()
        self.showGitHub = initialShowGH
        self.githubByWindow = cachedGH
        self.githubStats = initialShowGH ? cachedGH[savedWindow] : nil
        self.snapshot = .empty(window: savedWindow)
        self.menuBarSnapshot = .empty(window: savedMenuWindow)
        let savedToken = KeychainStore.loadCursorToken() ?? ""
        self.tokenInput = savedToken
        self.hasCursorToken = !savedToken.isEmpty
        self.launchAtLogin = LaunchAgentManager.isEnabled
    }

    func startAutoRefresh() {
        Task { await refreshFXIfNeeded() }
        Task { await refresh() }
        Task { await warmAllGitHubWindows(force: false) }
        refreshTimer?.invalidate()
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in
            Task { @MainActor in
                await self?.refreshFXIfNeeded()
                await self?.refresh()
                await self?.warmAllGitHubWindows(force: false)
            }
        }
    }

    func refreshGitHub(window: TimeWindow? = nil, force: Bool = false) async {
        guard showGitHub else {
            githubStats = nil
            return
        }
        let target = window ?? selectedWindow
        if target == selectedWindow {
            isLoadingGitHub = true
        }
        let fetched = await Task.detached(priority: .userInitiated) {
            GitHubClient().fetch(window: target, forceRefresh: force)
        }.value
        if target == selectedWindow {
            isLoadingGitHub = false
        }
        if let fetched {
            githubByWindow[target] = fetched
            if selectedWindow == target && showGitHub {
                githubStats = fetched
                onPreferredHeightChanged?()
            }
        }
    }

    func warmAllGitHubWindows(force: Bool = false) async {
        guard showGitHub else { return }
        let active = selectedWindow
        await refreshGitHub(window: active, force: force)
        for window in TimeWindow.allCases where window != active {
            guard showGitHub else { return }
            let fetched = await Task.detached(priority: .utility) {
                GitHubClient().fetch(window: window, forceRefresh: force)
            }.value
            if let fetched {
                githubByWindow[window] = fetched
                if selectedWindow == window && showGitHub {
                    githubStats = fetched
                    onPreferredHeightChanged?()
                }
            }
        }
    }

    func refreshFXIfNeeded() async {
        let last = UserDefaults.standard.double(forKey: Keys.fxUpdatedAt)
        let age = Date().timeIntervalSince1970 - last
        guard age > 43_200 || last == 0 else { return } // 12 hours
        if let fetched = await ExchangeRateService.fetchRates() {
            self.fxRates = fetched
            UserDefaults.standard.set(fetched, forKey: Keys.fxRates)
            UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: Keys.fxUpdatedAt)
        }
    }

    func refresh() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }

        let start = Date()
        let window = selectedWindow
        let barWindow = menuBarWindow
        let token = KeychainStore.loadCursorToken()
        hasCursorToken = !(token?.isEmpty ?? true)

        let agg = aggregator
        let now = Date()
        let raw = await Task.detached(priority: .userInitiated) {
            await agg.loadAllRaw(cursorSessionToken: token, now: now)
        }.value

        self.cachedRawResults = raw
        self.cachedGeneratedAt = now
        let newSnapshot = UsageAggregator.buildSnapshot(from: raw, window: window, now: now)
        let newBarSnapshot = UsageAggregator.buildSnapshot(from: raw, window: barWindow, now: now)
        self.snapshot = newSnapshot
        self.menuBarSnapshot = newBarSnapshot
        self.lastRefreshDurationMs = Int(Date().timeIntervalSince(start) * 1000)
        logger.info("Refreshed \(window.label, privacy: .public) in \(self.lastRefreshDurationMs)ms: $\(String(format: "%.2f", newSnapshot.totalUSD), privacy: .public)")
        onStatusBarChanged?()
        onPreferredHeightChanged?()
        if showGitHub {
            Task { await warmAllGitHubWindows(force: true) }
        }
    }

    func clearCacheAndRefresh() async {
        cachedRawResults = nil
        await aggregator.cache.invalidateLiveEntries()
        await refresh()
    }

    func saveCursorToken(_ token: String) async {
        KeychainStore.saveCursorToken(token)
        hasCursorToken = !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        await refresh()
    }

    func clearCursorToken() async {
        KeychainStore.deleteCursorToken()
        hasCursorToken = false
        await refresh()
    }
}
