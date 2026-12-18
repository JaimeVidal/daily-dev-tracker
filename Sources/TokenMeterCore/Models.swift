import Foundation

public enum Provider: String, CaseIterable, Codable, Sendable, Identifiable {
    case claude
    case agy
    case cursor
    case codex
    case pi

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .claude: "Claude"
        case .agy: "AGY"
        case .cursor: "Cursor"
        case .codex: "Codex"
        case .pi: "Pi"
        }
    }
}

public enum TimeWindow: Int, CaseIterable, Codable, Sendable, Identifiable {
    case oneDay = 1
    case sevenDays = 7
    case thirtyDays = 30
    case ninetyDays = 90
    case allTime = 0

    public var id: Int { rawValue }

    public var label: String {
        switch self {
        case .oneDay: "1D"
        case .sevenDays: "7D"
        case .thirtyDays: "30D"
        case .ninetyDays: "90D"
        case .allTime: "ALL"
        }
    }

    public var dayCount: Int? {
        switch self {
        case .oneDay: 1
        case .sevenDays: 7
        case .thirtyDays: 30
        case .ninetyDays: 90
        case .allTime: nil
        }
    }
}

public enum GroupBy: String, CaseIterable, Codable, Sendable, Identifiable {
    case provider
    case model

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .provider: "App"
        case .model: "Model"
        }
    }
}

public enum ChartMetric: String, CaseIterable, Sendable, Identifiable {
    case usd
    case tokens

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .usd: "$"
        case .tokens: "Tok"
        }
    }
}

public enum ChartGranularity: String, Sendable {
    case daily
    case weekly
    case monthly
}

public enum CursorDataMode: String, Codable, Sendable {
    case apiExact
    case localEstimate
}

public enum Currency: String, CaseIterable, Codable, Sendable, Identifiable {
    case usd = "USD"
    case sek = "SEK"
    case eur = "EUR"
    case gbp = "GBP"

    public var id: String { rawValue }

    public var shortSymbol: String {
        switch self {
        case .usd: "$"
        case .sek: "kr"
        case .eur: "€"
        case .gbp: "£"
        }
    }

    public var menuLabel: String {
        switch self {
        case .usd: "USD ($)"
        case .sek: "SEK (kr)"
        case .eur: "EUR (€)"
        case .gbp: "GBP (£)"
        }
    }

    public var fallbackRateFromUSD: Double {
        switch self {
        case .usd: 1.0
        case .sek: 10.50
        case .eur: 0.92
        case .gbp: 0.79
        }
    }

    public static func defaultForCurrentLocale(_ locale: Locale = .current) -> Currency {
        if let code = locale.currency?.identifier.uppercased(),
           let matched = Currency(rawValue: code) {
            return matched
        }
        if locale.region?.identifier.uppercased() == "SE" {
            return .sek
        }
        return .usd
    }
}

public struct GitHubStats: Codable, Sendable, Equatable {
    public let login: String
    public let window: TimeWindow
    public let commits: Int
    public let prsOpened: Int
    public let prsMerged: Int
    public let prsReviewed: Int
    public let additions: Int
    public let deletions: Int
    public let fetchedAt: Date

    public init(
        login: String,
        window: TimeWindow,
        commits: Int,
        prsOpened: Int,
        prsMerged: Int,
        prsReviewed: Int,
        additions: Int,
        deletions: Int,
        fetchedAt: Date = Date()
    ) {
        self.login = login
        self.window = window
        self.commits = commits
        self.prsOpened = prsOpened
        self.prsMerged = prsMerged
        self.prsReviewed = prsReviewed
        self.additions = additions
        self.deletions = deletions
        self.fetchedAt = fetchedAt
    }
}

public struct TokenCounts: Codable, Sendable, Equatable {
    public var input: Int
    public var output: Int
    public var cacheWrite: Int
    public var cacheRead: Int

    public init(input: Int = 0, output: Int = 0, cacheWrite: Int = 0, cacheRead: Int = 0) {
        self.input = input
        self.output = output
        self.cacheWrite = cacheWrite
        self.cacheRead = cacheRead
    }

    public var total: Int {
        input + output + cacheWrite + cacheRead
    }

    public static let zero = TokenCounts()

    public mutating func add(_ other: TokenCounts) {
        input += other.input
        output += other.output
        cacheWrite += other.cacheWrite
        cacheRead += other.cacheRead
    }

    public static func + (lhs: TokenCounts, rhs: TokenCounts) -> TokenCounts {
        TokenCounts(
            input: lhs.input + rhs.input,
            output: lhs.output + rhs.output,
            cacheWrite: lhs.cacheWrite + rhs.cacheWrite,
            cacheRead: lhs.cacheRead + rhs.cacheRead
        )
    }
}

public struct DailyUsage: Codable, Sendable, Identifiable, Equatable {
    public let dateKey: String // bucket key ("YYYY-MM-DD" or "YYYY-MM")
    public let provider: Provider
    public var tokens: TokenCounts
    public var usd: Double

    public var id: String { "\(dateKey)-\(provider.rawValue)" }

    public init(dateKey: String, provider: Provider, tokens: TokenCounts = .zero, usd: Double = 0) {
        self.dateKey = dateKey
        self.provider = provider
        self.tokens = tokens
        self.usd = usd
    }
}

public struct ModelDailyUsage: Codable, Sendable, Identifiable, Equatable {
    public let bucketKey: String
    public let model: String
    public var tokens: TokenCounts
    public var usd: Double

    public var id: String { "\(bucketKey)-\(model)" }

    public init(bucketKey: String, model: String, tokens: TokenCounts = .zero, usd: Double = 0) {
        self.bucketKey = bucketKey
        self.model = model
        self.tokens = tokens
        self.usd = usd
    }
}

public struct ProviderSummary: Sendable, Identifiable, Equatable {
    public let provider: Provider
    public let tokens: TokenCounts
    public let usd: Double
    public let sessions: Int
    public let limitHits: Int
    public let isEstimate: Bool

    public var id: Provider { provider }

    public init(provider: Provider, tokens: TokenCounts, usd: Double, sessions: Int, limitHits: Int = 0, isEstimate: Bool) {
        self.provider = provider
        self.tokens = tokens
        self.usd = usd
        self.sessions = sessions
        self.limitHits = limitHits
        self.isEstimate = isEstimate
    }
}

public struct ModelSummary: Sendable, Identifiable, Equatable {
    public let model: String
    public let tokens: TokenCounts
    public let usd: Double
    public let sessions: Int

    public var id: String { model }

    public init(model: String, tokens: TokenCounts, usd: Double, sessions: Int) {
        self.model = model
        self.tokens = tokens
        self.usd = usd
        self.sessions = sessions
    }
}

public struct UsageSnapshot: Sendable, Equatable {
    public let window: TimeWindow
    public let generatedAt: Date
    public let providers: [ProviderSummary]
    public let daily: [DailyUsage]
    public let models: [ModelSummary]
    public let dailyByModel: [ModelDailyUsage]
    public let chartBucketKeys: [String]
    public let chartGranularity: ChartGranularity
    public let totalTokens: Int
    public let totalUSD: Double
    public let totalSessions: Int
    public let totalLimitHits: Int
    public let cursorMode: CursorDataMode
    public let cursorAPIError: String?

    public init(
        window: TimeWindow,
        generatedAt: Date,
        providers: [ProviderSummary],
        daily: [DailyUsage],
        models: [ModelSummary] = [],
        dailyByModel: [ModelDailyUsage] = [],
        chartBucketKeys: [String] = [],
        chartGranularity: ChartGranularity = .daily,
        totalTokens: Int,
        totalUSD: Double,
        totalSessions: Int,
        totalLimitHits: Int = 0,
        cursorMode: CursorDataMode,
        cursorAPIError: String? = nil
    ) {
        self.window = window
        self.generatedAt = generatedAt
        self.providers = providers
        self.daily = daily
        self.models = models
        self.dailyByModel = dailyByModel
        self.chartBucketKeys = chartBucketKeys
        self.chartGranularity = chartGranularity
        self.totalTokens = totalTokens
        self.totalUSD = totalUSD
        self.totalSessions = totalSessions
        self.totalLimitHits = totalLimitHits
        self.cursorMode = cursorMode
        self.cursorAPIError = cursorAPIError
    }

    public static func empty(window: TimeWindow) -> UsageSnapshot {
        UsageSnapshot(
            window: window,
            generatedAt: Date(),
            providers: Provider.allCases.map {
                ProviderSummary(provider: $0, tokens: .zero, usd: 0, sessions: 0, isEstimate: $0 == .cursor)
            },
            daily: [],
            models: [],
            dailyByModel: [],
            chartBucketKeys: [],
            chartGranularity: .daily,
            totalTokens: 0,
            totalUSD: 0,
            totalSessions: 0,
            cursorMode: .localEstimate,
            cursorAPIError: nil
        )
    }

    public var combinedTokenCounts: TokenCounts {
        providers.reduce(into: TokenCounts.zero) { acc, item in
            acc.add(item.tokens)
        }
    }
}

/// Internal per-provider raw result across all parsed dates.
public struct ProviderParseResult: Sendable {
    public var dailyByDate: [String: (tokens: TokenCounts, usd: Double)]
    /// dayKey -> displayModel -> (tokens, usd)
    public var dailyByDateAndModel: [String: [String: (tokens: TokenCounts, usd: Double)]]
    /// Map of unique session identifier -> set of local "YYYY-MM-DD" day keys when the session had activity.
    public var sessionDays: [String: Set<String>]
    /// displayModel -> sessionId -> set of local "YYYY-MM-DD" day keys
    public var modelSessionDays: [String: [String: Set<String>]]
    /// Local "YYYY-MM-DD" -> number of rate/usage limit hits
    public var dailyLimitHits: [String: Int]
    public var isEstimate: Bool
    public var apiError: String?

    public init(
        dailyByDate: [String: (tokens: TokenCounts, usd: Double)] = [:],
        dailyByDateAndModel: [String: [String: (tokens: TokenCounts, usd: Double)]] = [:],
        sessionDays: [String: Set<String>] = [:],
        modelSessionDays: [String: [String: Set<String>]] = [:],
        dailyLimitHits: [String: Int] = [:],
        isEstimate: Bool = false,
        apiError: String? = nil
    ) {
        self.dailyByDate = dailyByDate
        self.dailyByDateAndModel = dailyByDateAndModel
        self.sessionDays = sessionDays
        self.modelSessionDays = modelSessionDays
        self.dailyLimitHits = dailyLimitHits
        self.isEstimate = isEstimate
        self.apiError = apiError
    }
}
