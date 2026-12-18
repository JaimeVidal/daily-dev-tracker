import Foundation

public struct PiParser: Sendable {
    public let sessionsDirectory: URL
    private let cache: FileParseCache

    public init(
        sessionsDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".pi/agent/sessions", isDirectory: true),
        cache: FileParseCache = FileParseCache()
    ) {
        self.sessionsDirectory = sessionsDirectory
        self.cache = cache
    }

    private struct FileJob: Sendable {
        let url: URL
        let path: String
        let mtime: TimeInterval
        let size: Int64
    }

    public func parse(cutoff: Date?, calendar: Calendar = .current) async -> ProviderParseResult {
        let fm = FileManager.default
        let resolvedRoot = sessionsDirectory.resolvingSymlinksInPath()
        guard fm.fileExists(atPath: resolvedRoot.path) else {
            return ProviderParseResult()
        }

        let mtimeCutoff = cutoff?.addingTimeInterval(-86_400)
        var jobs: [FileJob] = []

        if let enumerator = fm.enumerator(
            at: resolvedRoot,
            includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) {
            while let obj = enumerator.nextObject() {
                guard let url = obj as? URL, url.pathExtension == "jsonl" else { continue }
                guard let vals = try? url.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey]),
                      vals.isRegularFile == true,
                      let modDate = vals.contentModificationDate else { continue }
                if let mtimeCutoff, modDate < mtimeCutoff { continue }
                jobs.append(FileJob(
                    url: url,
                    path: url.path,
                    mtime: modDate.timeIntervalSince1970,
                    size: Int64(vals.fileSize ?? 0)
                ))
            }
        }

        var result = ProviderParseResult(isEstimate: false)
        var toParse: [FileJob] = []

        for job in jobs {
            if let cached = await cache.entry(for: job.path, mtime: job.mtime, size: job.size) {
                mergeCached(cached, filePath: job.path, into: &result)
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
                        let entry = Self.parseFile(url: job.url, mtime: job.mtime, size: job.size, calendar: calendar)
                        return (job, entry)
                    }
                }

                for await item in group {
                    if let (job, entry) = item {
                        await cache.store(entry, for: job.path)
                        mergeCached(entry, filePath: job.path, into: &result)
                    }
                    if nextIdx < toParse.count {
                        let job = toParse[nextIdx]
                        nextIdx += 1
                        group.addTask {
                            let entry = Self.parseFile(url: job.url, mtime: job.mtime, size: job.size, calendar: calendar)
                            return (job, entry)
                        }
                    }
                }
            }
            await cache.saveIfDirty()
        }

        let livePaths = Set(jobs.map(\.path))
        let archived = await cache.archivedEntries(for: .pi, excludingPaths: livePaths)
        for (path, entry) in archived {
            mergeCached(entry, filePath: path, into: &result)
        }

        return result
    }

    private func mergeCached(_ entry: CachedFileEntry, filePath: String, into result: inout ProviderParseResult) {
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
        if !entry.sessionDayKeys.isEmpty {
            result.sessionDays[filePath, default: []].formUnion(entry.sessionDayKeys)
        }
        for (model, days) in entry.modelSessionDayKeys where !days.isEmpty {
            result.modelSessionDays[model, default: [:]][filePath, default: []].formUnion(days)
        }
    }

    public static func parseFile(
        url: URL,
        mtime: TimeInterval = 0,
        size: Int64 = 0,
        calendar: Calendar = .current
    ) -> CachedFileEntry {
        guard let data = try? Data(contentsOf: url),
              let content = String(data: data, encoding: .utf8) else {
            return CachedFileEntry(mtime: mtime, size: size, dailyRecords: [:], dailyByModel: [:], sessionDayKeys: [], modelSessionDayKeys: [:], isSubagent: false)
        }

        var daily: [String: CachedDayStats] = [:]
        var dailyByModel: [String: [String: CachedDayStats]] = [:]
        var sessionDayKeys: Set<String> = []
        var modelSessionDayKeys: [String: Set<String>] = [:]

        let isoWithFrac = ISO8601DateFormatter()
        isoWithFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let isoPlain = ISO8601DateFormatter()
        isoPlain.formatOptions = [.withInternetDateTime]

        content.enumerateLines { line, _ in
            guard line.contains("\"usage\"") else { return }
            guard let lineData = line.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any],
                  let msg = obj["message"] as? [String: Any],
                  let usage = msg["usage"] as? [String: Any] else {
                return
            }

            let tokens = TokenCounts(
                input: usage["input"] as? Int ?? 0,
                output: usage["output"] as? Int ?? 0,
                cacheWrite: usage["cacheWrite"] as? Int ?? 0,
                cacheRead: usage["cacheRead"] as? Int ?? 0
            )
            guard tokens.total > 0 else { return }

            guard let tsStr = obj["timestamp"] as? String,
                  let date = isoWithFrac.date(from: tsStr) ?? isoPlain.date(from: tsStr) else {
                return
            }

            let dayKey = DateFormatting.localDayKey(from: date, calendar: calendar)
            let rawModel = msg["model"] as? String
            let rawProvider = msg["provider"] as? String
            let displayModel = PricingTable.displayModelName(rawModel)

            let cost: Double = {
                let cloudProviders: Set<String> = ["anthropic", "openai", "google", "google-vertex", "xai", "openrouter"]
                if let costObj = usage["cost"] as? [String: Any] {
                    if let total = costObj["total"] as? Double, total > 0 {
                        return total
                    }
                    if let totalNum = costObj["total"] as? NSNumber, totalNum.doubleValue > 0 {
                        return totalNum.doubleValue
                    }
                    if let p = rawProvider?.lowercased(), !p.isEmpty, !cloudProviders.contains(p) {
                        return 0.0
                    }
                }
                if PricingTable.isLocalModel(provider: rawProvider, model: rawModel) {
                    return 0.0
                }
                return PricingTable.costUSD(model: rawModel, tokens: tokens)
            }()

            sessionDayKeys.insert(dayKey)
            modelSessionDayKeys[displayModel, default: []].insert(dayKey)

            var stats = daily[dayKey] ?? CachedDayStats()
            stats.tokens.add(tokens)
            stats.usd += cost
            daily[dayKey] = stats

            var dayModels = dailyByModel[dayKey] ?? [:]
            var mStats = dayModels[displayModel] ?? CachedDayStats()
            mStats.tokens.add(tokens)
            mStats.usd += cost
            dayModels[displayModel] = mStats
            dailyByModel[dayKey] = dayModels
        }

        return CachedFileEntry(
            mtime: mtime,
            size: size,
            dailyRecords: daily,
            dailyByModel: dailyByModel,
            sessionDayKeys: sessionDayKeys,
            modelSessionDayKeys: modelSessionDayKeys,
            isSubagent: false,
            provider: .pi
        )
    }
}
