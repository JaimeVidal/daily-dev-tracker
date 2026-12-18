import Foundation

public struct AgyParser: Sendable {
    public let brainDirectory: URL
    public let summariesDBPath: String
    private let cache: FileParseCache

    public init(
        brainDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".gemini/antigravity/brain", isDirectory: true),
        summariesDBPath: String = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".gemini/antigravity/conversation_summaries.db").path,
        cache: FileParseCache = FileParseCache()
    ) {
        self.brainDirectory = brainDirectory
        self.summariesDBPath = summariesDBPath
        self.cache = cache
    }

    private struct FileJob: Sendable {
        let url: URL
        let path: String
        let conversationId: String
        let mtime: TimeInterval
        let size: Int64
        let isSubagent: Bool
    }

    public func parse(cutoff: Date?, calendar: Calendar = .current) async -> ProviderParseResult {
        let fm = FileManager.default
        let resolvedBrain = brainDirectory.resolvingSymlinksInPath()
        guard fm.fileExists(atPath: resolvedBrain.path) else {
            return ProviderParseResult()
        }

        let subagentIds = loadSubagentIds()
        let mtimeCutoff = cutoff?.addingTimeInterval(-86_400)

        var jobs: [FileJob] = []
        if let convDirs = try? fm.contentsOfDirectory(
            at: resolvedBrain,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) {
            for dir in convDirs {
                let transcriptURL = dir
                    .appendingPathComponent(".system_generated/logs/transcript.jsonl")
                guard let vals = try? transcriptURL.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey]),
                      vals.isRegularFile == true,
                      let modDate = vals.contentModificationDate else { continue }
                if let mtimeCutoff, modDate < mtimeCutoff { continue }
                let convId = dir.lastPathComponent
                jobs.append(FileJob(
                    url: transcriptURL,
                    path: transcriptURL.path,
                    conversationId: convId,
                    mtime: modDate.timeIntervalSince1970,
                    size: Int64(vals.fileSize ?? 0),
                    isSubagent: subagentIds.contains(convId)
                ))
            }
        }

        var result = ProviderParseResult(isEstimate: false)
        var toParse: [FileJob] = []

        for job in jobs {
            if let cached = await cache.entry(for: job.path, mtime: job.mtime, size: job.size),
               cached.isSubagent == job.isSubagent {
                mergeCached(cached, conversationId: job.conversationId, into: &result)
            } else {
                toParse.append(job)
            }
        }

        if !toParse.isEmpty {
            let maxConcurrency = 8
            await withTaskGroup(of: (FileJob, CachedFileEntry)?.self) { group in
                var nextIdx = 0
                let initial = min(maxConcurrency, toParse.count)
                for _ in 0..<initial {
                    let job = toParse[nextIdx]
                    nextIdx += 1
                    group.addTask {
                        let entry = Self.parseTranscriptFile(url: job.url, mtime: job.mtime, size: job.size, isSubagent: job.isSubagent, calendar: calendar)
                        return (job, entry)
                    }
                }

                for await item in group {
                    if let (job, entry) = item {
                        await cache.store(entry, for: job.path)
                        mergeCached(entry, conversationId: job.conversationId, into: &result)
                    }
                    if nextIdx < toParse.count {
                        let job = toParse[nextIdx]
                        nextIdx += 1
                        group.addTask {
                            let entry = Self.parseTranscriptFile(url: job.url, mtime: job.mtime, size: job.size, isSubagent: job.isSubagent, calendar: calendar)
                            return (job, entry)
                        }
                    }
                }
            }
            await cache.saveIfDirty()
        }

        let livePaths = Set(jobs.map(\.path))
        let archived = await cache.archivedEntries(for: .agy, excludingPaths: livePaths)
        for (path, entry) in archived {
            let convId = URL(fileURLWithPath: path)
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .lastPathComponent
            mergeCached(entry, conversationId: convId, into: &result)
        }

        return result
    }

    private func loadSubagentIds() -> Set<String> {
        var ids: Set<String> = []
        guard FileManager.default.fileExists(atPath: summariesDBPath),
              let reader = try? SQLiteReader(path: summariesDBPath) else {
            return ids
        }
        try? reader.query(
            "SELECT conversation_id FROM conversation_summaries WHERE parent_conversation_id != '' OR nesting_depth > 0"
        ) { stmt in
            if let cid = SQLiteReader.columnString(stmt, index: 0), !cid.isEmpty {
                ids.insert(cid)
            }
        }
        return ids
    }

    private func mergeCached(_ entry: CachedFileEntry, conversationId: String, into result: inout ProviderParseResult) {
        for (dayKey, stats) in entry.dailyRecords {
            var existing = result.dailyByDate[dayKey] ?? (.zero, 0.0)
            existing.tokens.add(stats.tokens)
            existing.usd += stats.usd
            result.dailyByDate[dayKey] = existing
        }
        for (dayKey, modelMap) in entry.dailyByModel {
            var dayModels = result.dailyByDateAndModel[dayKey] ?? [:]
            for (model, stats) in modelMap {
                var existing = dayModels[model] ?? (.zero, 0.0)
                existing.tokens.add(stats.tokens)
                existing.usd += stats.usd
                dayModels[model] = existing
            }
            result.dailyByDateAndModel[dayKey] = dayModels
        }
        for (dayKey, hits) in entry.dailyLimitHits where hits > 0 {
            result.dailyLimitHits[dayKey, default: 0] += hits
        }
        if !entry.isSubagent {
            if !entry.sessionDayKeys.isEmpty {
                result.sessionDays[conversationId, default: []].formUnion(entry.sessionDayKeys)
            }
            for (model, days) in entry.modelSessionDayKeys where !days.isEmpty {
                result.modelSessionDays[model, default: [:]][conversationId, default: []].formUnion(days)
            }
        }
    }

    public static func parseTranscriptFile(
        url: URL,
        mtime: TimeInterval = 0,
        size: Int64 = 0,
        isSubagent: Bool,
        calendar: Calendar = .current
    ) -> CachedFileEntry {
        guard let data = try? Data(contentsOf: url),
              let content = String(data: data, encoding: .utf8) else {
            return CachedFileEntry(mtime: mtime, size: size, dailyRecords: [:], dailyByModel: [:], sessionDayKeys: [], modelSessionDayKeys: [:], isSubagent: isSubagent)
        }

        struct StepRecord {
            let dayKey: String
            let rawModel: String?
            let tokens: TokenCounts
        }

        var dedupedByStep: [Int: StepRecord] = [:]
        var sessionDayKeys: Set<String> = []
        var modelSessionDayKeys: [String: Set<String>] = [:]
        var dailyLimitHits: [String: Int] = [:]
        var lastLimitHitDate: Date?
        var lineIndex = 0

        let isoWithFrac = ISO8601DateFormatter()
        isoWithFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let isoPlain = ISO8601DateFormatter()
        isoPlain.formatOptions = [.withInternetDateTime]

        content.enumerateLines { line, _ in
            lineIndex += 1
            let hasTokens = line.contains("\"input_tokens\"") || line.contains("\"output_tokens\"")
            let hasError = line.contains("\"error\"")
            guard hasTokens || hasError else { return }
            guard let lineData = line.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any] else {
                return
            }

            if hasError, let errVal = obj["error"] {
                let errStr = String(describing: errVal).lowercased()
                let isServer503 = errStr.contains("503") || errStr.contains("no capacity available") || errStr.contains("unavailable")
                let isQuotaLimit = errStr.contains("resource_exhausted")
                    || errStr.contains("http 429")
                    || errStr.contains("code 429")
                    || errStr.contains("quota exceeded")
                    || errStr.contains("rate limit")
                    || errStr.contains("usage limit")
                    || errStr.contains("hit your limit")
                if isQuotaLimit && !isServer503,
                   let tsStr = obj["created_at"] as? String,
                   let date = isoWithFrac.date(from: tsStr) ?? isoPlain.date(from: tsStr) {
                    if lastLimitHitDate == nil || abs(date.timeIntervalSince(lastLimitHitDate!)) >= 900 {
                        let dk = DateFormatting.localDayKey(from: date, calendar: calendar)
                        dailyLimitHits[dk, default: 0] += 1
                        lastLimitHitDate = date
                    }
                }
            }

            guard hasTokens else { return }

            let input = obj["input_tokens"] as? Int ?? 0
            let output = obj["output_tokens"] as? Int ?? 0
            let cacheRead = obj["cache_read_tokens"] as? Int ?? 0
            let tokens = TokenCounts(input: input, output: output, cacheWrite: 0, cacheRead: cacheRead)
            guard tokens.total > 0 else { return }

            guard let tsStr = obj["created_at"] as? String,
                  let date = isoWithFrac.date(from: tsStr) ?? isoPlain.date(from: tsStr) else {
                return
            }

            let dayKey = DateFormatting.localDayKey(from: date, calendar: calendar)
            let parsedModel = (obj["model"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let rawModel = (parsedModel?.isEmpty == false) ? parsedModel : "gemini-compact"
            if !isSubagent {
                sessionDayKeys.insert(dayKey)
                let displayModel = PricingTable.displayModelName(rawModel)
                modelSessionDayKeys[displayModel, default: []].insert(dayKey)
            }

            let stepIndex = obj["step_index"] as? Int ?? -lineIndex
            dedupedByStep[stepIndex] = StepRecord(dayKey: dayKey, rawModel: rawModel, tokens: tokens)
        }

        var daily: [String: CachedDayStats] = [:]
        var dailyByModel: [String: [String: CachedDayStats]] = [:]
        for record in dedupedByStep.values {
            let cost = PricingTable.costUSD(model: record.rawModel, tokens: record.tokens)
            let displayModel = PricingTable.displayModelName(record.rawModel)

            var stats = daily[record.dayKey] ?? CachedDayStats()
            stats.tokens.add(record.tokens)
            stats.usd += cost
            daily[record.dayKey] = stats

            var dayModels = dailyByModel[record.dayKey] ?? [:]
            var mStats = dayModels[displayModel] ?? CachedDayStats()
            mStats.tokens.add(record.tokens)
            mStats.usd += cost
            dayModels[displayModel] = mStats
            dailyByModel[record.dayKey] = dayModels
        }

        return CachedFileEntry(
            mtime: mtime,
            size: size,
            dailyRecords: daily,
            dailyByModel: dailyByModel,
            sessionDayKeys: sessionDayKeys,
            modelSessionDayKeys: modelSessionDayKeys,
            dailyLimitHits: dailyLimitHits,
            isSubagent: isSubagent,
            provider: .agy
        )
    }
}
