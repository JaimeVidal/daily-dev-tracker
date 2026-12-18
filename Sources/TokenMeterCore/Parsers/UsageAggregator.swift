import Foundation

public struct UsageAggregator: Sendable {
    public let claudeParser: ClaudeParser
    public let agyParser: AgyParser
    public let cursorParser: CursorParser
    public let codexParser: CodexParser
    public let piParser: PiParser
    public let cache: FileParseCache

    public init(
        cache: FileParseCache = FileParseCache(),
        claudeParser: ClaudeParser? = nil,
        agyParser: AgyParser? = nil,
        cursorParser: CursorParser = CursorParser(),
        codexParser: CodexParser? = nil,
        piParser: PiParser? = nil
    ) {
        self.cache = cache
        self.claudeParser = claudeParser ?? ClaudeParser(cache: cache)
        self.agyParser = agyParser ?? AgyParser(cache: cache)
        self.cursorParser = cursorParser
        self.codexParser = codexParser ?? CodexParser(cache: cache)
        self.piParser = piParser ?? PiParser(cache: cache)
    }

    public func loadAllRaw(
        cursorSessionToken: String? = nil,
        now: Date = Date(),
        calendar: Calendar = .current
    ) async -> [Provider: ProviderParseResult] {
        async let claudeResult = claudeParser.parse(cutoff: nil, calendar: calendar)
        async let agyResult = agyParser.parse(cutoff: nil, calendar: calendar)
        async let cursorResult = cursorParser.parse(
            cutoff: nil,
            now: now,
            sessionToken: cursorSessionToken,
            calendar: calendar
        )
        async let codexResult = codexParser.parse(cutoff: nil, calendar: calendar)
        async let piResult = piParser.parse(cutoff: nil, calendar: calendar)

        return [
            .claude: await claudeResult,
            .agy: await agyResult,
            .cursor: await cursorResult,
            .codex: await codexResult,
            .pi: await piResult
        ]
    }

    public func loadSnapshot(
        window: TimeWindow,
        cursorSessionToken: String? = nil,
        now: Date = Date(),
        calendar: Calendar = .current
    ) async -> UsageSnapshot {
        let results = await loadAllRaw(cursorSessionToken: cursorSessionToken, now: now, calendar: calendar)
        return Self.buildSnapshot(from: results, window: window, now: now, calendar: calendar)
    }

    public static func buildSnapshot(
        from results: [Provider: ProviderParseResult],
        window: TimeWindow,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> UsageSnapshot {
        let todayKey = DateFormatting.localDayKey(from: now, calendar: calendar)
        let dayKeys: [String]
        if let days = window.dayCount {
            dayKeys = DateFormatting.dayKeys(for: days, endingAt: now, calendar: calendar)
        } else {
            var earliest: String?
            for res in results.values {
                for key in res.dailyByDate.keys {
                    if earliest == nil || key < earliest! { earliest = key }
                }
                for days in res.sessionDays.values {
                    for key in days {
                        if earliest == nil || key < earliest! { earliest = key }
                    }
                }
            }
            if let earliest, earliest <= todayKey {
                dayKeys = DateFormatting.allDayKeys(from: earliest, to: todayKey, calendar: calendar)
            } else {
                dayKeys = DateFormatting.dayKeys(for: 30, endingAt: now, calendar: calendar)
            }
        }

        let allowedDays = Set(dayKeys)

        let granularity: ChartGranularity
        if dayKeys.count <= 31 {
            granularity = .daily
        } else if dayKeys.count <= 100 {
            granularity = .weekly
        } else {
            granularity = .monthly
        }

        func bucketKey(for dayKey: String) -> String {
            switch granularity {
            case .daily: dayKey
            case .weekly: DateFormatting.weekBucketKey(for: dayKey, calendar: calendar)
            case .monthly: DateFormatting.monthBucketKey(for: dayKey)
            }
        }

        var bucketKeys: [String] = []
        var seenBuckets: Set<String> = []
        for dk in dayKeys {
            let bk = bucketKey(for: dk)
            if seenBuckets.insert(bk).inserted {
                bucketKeys.append(bk)
            }
        }

        // Provider summaries & bucketed chart series
        var daily: [DailyUsage] = []
        daily.reserveCapacity(bucketKeys.count * Provider.allCases.count)

        var summaries: [ProviderSummary] = []
        var totalTokens = 0
        var totalUSD = 0.0
        var totalSessions = 0
        var totalLimitHits = 0

        // Per-model aggregation across all providers
        var rawModelTotals: [String: (tokens: TokenCounts, usd: Double)] = [:]
        var rawModelSessions: [String: [String: Set<String>]] = [:]
        var rawModelByBucket: [String: [String: (tokens: TokenCounts, usd: Double)]] = [:]

        let piRaw = results[.pi]
        let hasAnyPiData = !(piRaw?.dailyByDate.isEmpty ?? true) || !(piRaw?.sessionDays.isEmpty ?? true)
        let codexRaw = results[.codex]
        let hasAnyCodexData = !(codexRaw?.dailyByDate.isEmpty ?? true) || !(codexRaw?.sessionDays.isEmpty ?? true)
        let activeProviders = Provider.allCases.filter {
            if $0 == .pi { return hasAnyPiData }
            if $0 == .codex { return hasAnyCodexData }
            return true
        }

        for provider in activeProviders {
            let res = results[provider] ?? ProviderParseResult()
            var provTokens = TokenCounts.zero
            var provUSD = 0.0
            var provBuckets: [String: (tokens: TokenCounts, usd: Double)] = [:]

            for dayKey in dayKeys {
                let bk = bucketKey(for: dayKey)
                if let entry = res.dailyByDate[dayKey] {
                    provTokens.add(entry.tokens)
                    provUSD += entry.usd
                    var b = provBuckets[bk] ?? (.zero, 0.0)
                    b.tokens.add(entry.tokens)
                    b.usd += entry.usd
                    provBuckets[bk] = b
                }
                if let dayModels = res.dailyByDateAndModel[dayKey] {
                    for (model, stats) in dayModels {
                        var mt = rawModelTotals[model] ?? (.zero, 0.0)
                        mt.tokens.add(stats.tokens)
                        mt.usd += stats.usd
                        rawModelTotals[model] = mt

                        var bm = rawModelByBucket[bk] ?? [:]
                        var mb = bm[model] ?? (.zero, 0.0)
                        mb.tokens.add(stats.tokens)
                        mb.usd += stats.usd
                        bm[model] = mb
                        rawModelByBucket[bk] = bm
                    }
                }
            }

            for bk in bucketKeys {
                let b = provBuckets[bk] ?? (.zero, 0.0)
                daily.append(DailyUsage(dateKey: bk, provider: provider, tokens: b.tokens, usd: b.usd))
            }

            let sessionCount = res.sessionDays.values.reduce(into: 0) { count, activeDays in
                if !activeDays.isDisjoint(with: allowedDays) {
                    count += 1
                }
            }

            for (model, sessMap) in res.modelSessionDays {
                for (sid, days) in sessMap where !days.isDisjoint(with: allowedDays) {
                    rawModelSessions[model, default: [:]]["\(provider.rawValue):\(sid)", default: []].formUnion(days)
                }
            }

            let limitHits = dayKeys.reduce(into: 0) { sum, dk in
                sum += res.dailyLimitHits[dk] ?? 0
            }

            summaries.append(ProviderSummary(
                provider: provider,
                tokens: provTokens,
                usd: provUSD,
                sessions: sessionCount,
                limitHits: limitHits,
                isEstimate: res.isEstimate
            ))

            totalTokens += provTokens.total
            totalUSD += provUSD
            totalSessions += sessionCount
            totalLimitHits += limitHits
        }

        // Top 6 models + "Other"
        let sortedModels = rawModelTotals.sorted { lhs, rhs in
            if abs(lhs.value.usd - rhs.value.usd) > 0.0001 {
                return lhs.value.usd > rhs.value.usd
            }
            return lhs.value.tokens.total > rhs.value.tokens.total
        }

        let maxModels = 6
        let topModelNames = Set(sortedModels.prefix(maxModels).map(\.key))
        var modelSummaries: [ModelSummary] = []
        var otherTokens = TokenCounts.zero
        var otherUSD = 0.0
        var otherSessionIds: Set<String> = []

        for (model, stats) in sortedModels {
            if topModelNames.contains(model) {
                let sCount = rawModelSessions[model]?.count ?? 0
                modelSummaries.append(ModelSummary(model: model, tokens: stats.tokens, usd: stats.usd, sessions: sCount))
            } else {
                otherTokens.add(stats.tokens)
                otherUSD += stats.usd
                if let sMap = rawModelSessions[model] {
                    otherSessionIds.formUnion(sMap.keys)
                }
            }
        }
        if otherTokens.total > 0 || otherUSD > 0 {
            modelSummaries.append(ModelSummary(model: "Other", tokens: otherTokens, usd: otherUSD, sessions: otherSessionIds.count))
        }

        let displayModelOrder = modelSummaries.map(\.model)
        var dailyByModel: [ModelDailyUsage] = []
        dailyByModel.reserveCapacity(bucketKeys.count * displayModelOrder.count)

        for bk in bucketKeys {
            let bucketModels = rawModelByBucket[bk] ?? [:]
            var collapsed: [String: (tokens: TokenCounts, usd: Double)] = [:]
            for (model, stats) in bucketModels {
                let target = topModelNames.contains(model) ? model : "Other"
                var c = collapsed[target] ?? (.zero, 0.0)
                c.tokens.add(stats.tokens)
                c.usd += stats.usd
                collapsed[target] = c
            }
            for model in displayModelOrder {
                let stats = collapsed[model] ?? (.zero, 0.0)
                dailyByModel.append(ModelDailyUsage(bucketKey: bk, model: model, tokens: stats.tokens, usd: stats.usd))
            }
        }

        let cursorRes = results[.cursor]
        let cursorMode: CursorDataMode = (cursorRes?.isEstimate == false) ? .apiExact : .localEstimate

        return UsageSnapshot(
            window: window,
            generatedAt: now,
            providers: summaries,
            daily: daily,
            models: modelSummaries,
            dailyByModel: dailyByModel,
            chartBucketKeys: bucketKeys,
            chartGranularity: granularity,
            totalTokens: totalTokens,
            totalUSD: totalUSD,
            totalSessions: totalSessions,
            totalLimitHits: totalLimitHits,
            cursorMode: cursorMode,
            cursorAPIError: cursorRes?.apiError
        )
    }
}
