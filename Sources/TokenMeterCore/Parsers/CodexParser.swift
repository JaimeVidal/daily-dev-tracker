import Foundation

public struct CodexParser: Sendable {
    public let sessionsDirectories: [URL]
    private let cache: FileParseCache

    public init(
        sessionsDirectories: [URL]? = nil,
        cache: FileParseCache = FileParseCache()
    ) {
        self.sessionsDirectories = sessionsDirectories ?? Self.discoverSessionsDirectories()
        self.cache = cache
    }

    public init(
        sessionsDirectory: URL,
        cache: FileParseCache = FileParseCache()
    ) {
        self.sessionsDirectories = [sessionsDirectory]
        self.cache = cache
    }

    public static func discoverSessionsDirectories(
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> [URL] {
        let fm = FileManager.default
        var candidates: [URL] = [
            home.appendingPathComponent(".codex/sessions", isDirectory: true)
        ]

        func appendCodexHome(_ rawPath: String) {
            let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            let expanded: String
            if trimmed.hasPrefix("~/") {
                expanded = home.appendingPathComponent(String(trimmed.dropFirst(2))).path
            } else if trimmed == "~" {
                expanded = home.path
            } else {
                expanded = trimmed
            }
            var url = URL(fileURLWithPath: expanded, isDirectory: true)
            if url.lastPathComponent != "sessions" {
                url = url.appendingPathComponent("sessions", isDirectory: true)
            }
            candidates.append(url)
        }

        // T3 providerInstances (~/.t3/userdata/settings.json)
        let t3Settings = home.appendingPathComponent(".t3/userdata/settings.json")
        if let data = try? Data(contentsOf: t3Settings),
           let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let instances = root["providerInstances"] as? [String: Any] {
            for value in instances.values {
                guard let inst = value as? [String: Any],
                      let driver = inst["driver"] as? String,
                      driver.lowercased().contains("codex"),
                      let cfg = inst["config"] as? [String: Any] else { continue }
                for key in ["homePath", "shadowHomePath", "configDir"] {
                    if let path = cfg[key] as? String {
                        appendCodexHome(path)
                    }
                }
            }
        }

        if let envHome = ProcessInfo.processInfo.environment["CODEX_HOME"] {
            appendCodexHome(envHome)
        }

        var seen: Set<String> = []
        var unique: [URL] = []
        for dir in candidates {
            let resolved = dir.resolvingSymlinksInPath()
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: resolved.path, isDirectory: &isDir), isDir.boolValue else { continue }
            if seen.insert(resolved.path).inserted {
                unique.append(resolved)
            }
        }
        return unique
    }

    private struct FileJob: Sendable {
        let url: URL
        let path: String
        let mtime: TimeInterval
        let size: Int64
    }

    public func parse(cutoff: Date?, calendar: Calendar = .current) async -> ProviderParseResult {
        let fm = FileManager.default
        let mtimeCutoff = cutoff?.addingTimeInterval(-86_400)
        var jobs: [FileJob] = []
        var seenFilePaths: Set<String> = []

        for root in sessionsDirectories {
            let resolvedRoot = root.resolvingSymlinksInPath()
            guard fm.fileExists(atPath: resolvedRoot.path) else { continue }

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
                    let resolvedPath = url.resolvingSymlinksInPath().path
                    guard seenFilePaths.insert(resolvedPath).inserted else { continue }
                    jobs.append(FileJob(
                        url: url,
                        path: resolvedPath,
                        mtime: modDate.timeIntervalSince1970,
                        size: Int64(vals.fileSize ?? 0)
                    ))
                }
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
        let archived = await cache.archivedEntries(for: .codex, excludingPaths: livePaths)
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
        for (dayKey, hits) in entry.dailyLimitHits where hits > 0 {
            result.dailyLimitHits[dayKey, default: 0] += hits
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
        var dailyLimitHits: [String: Int] = [:]
        var lastLimitHitDate: Date?

        var currentModel: String?
        var lastCumulativeTotal: Int?

        let isoWithFrac = ISO8601DateFormatter()
        isoWithFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let isoPlain = ISO8601DateFormatter()
        isoPlain.formatOptions = [.withInternetDateTime]

        content.enumerateLines { line, _ in
            guard line.contains("\"turn_context\"") || line.contains("\"token_count\"") else { return }
            guard let lineData = line.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any],
                  let type = obj["type"] as? String,
                  let payload = obj["payload"] as? [String: Any] else {
                return
            }

            if type == "turn_context" {
                if let m = payload["model"] as? String, !m.isEmpty {
                    currentModel = m
                }
                return
            }

            guard type == "event_msg",
                  (payload["type"] as? String) == "token_count" else {
                return
            }

            if let rl = payload["rate_limits"] as? [String: Any] {
                let reachedType = (rl["rate_limit_reached_type"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let spendReached = (rl["spend_control_reached"] as? Bool) == true
                let primaryPct = ((rl["primary"] as? [String: Any])?["used_percent"] as? NSNumber)?.doubleValue ?? 0
                let secondaryPct = ((rl["secondary"] as? [String: Any])?["used_percent"] as? NSNumber)?.doubleValue ?? 0
                if !reachedType.isEmpty || spendReached || primaryPct >= 100 || secondaryPct >= 100,
                   let tsStr = obj["timestamp"] as? String,
                   let date = isoWithFrac.date(from: tsStr) ?? isoPlain.date(from: tsStr) {
                    if lastLimitHitDate == nil || abs(date.timeIntervalSince(lastLimitHitDate!)) >= 900 {
                        let dk = DateFormatting.localDayKey(from: date, calendar: calendar)
                        dailyLimitHits[dk, default: 0] += 1
                        lastLimitHitDate = date
                    }
                }
            }

            guard let info = payload["info"] as? [String: Any],
                  let lastUsage = info["last_token_usage"] as? [String: Any] else {
                return
            }

            if let totalObj = info["total_token_usage"] as? [String: Any],
               let cumTotal = totalObj["total_tokens"] as? Int {
                if lastCumulativeTotal == cumTotal {
                    return
                }
                lastCumulativeTotal = cumTotal
            }

            let rawInput = lastUsage["input_tokens"] as? Int ?? 0
            let cached = lastUsage["cached_input_tokens"] as? Int ?? 0
            let cacheWrite = lastUsage["cache_write_input_tokens"] as? Int ?? 0
            let output = lastUsage["output_tokens"] as? Int ?? 0
            let uncachedInput = max(0, rawInput - cached)
            let tokens = TokenCounts(input: uncachedInput, output: output, cacheWrite: cacheWrite, cacheRead: cached)
            guard tokens.total > 0 else { return }

            guard let tsStr = obj["timestamp"] as? String,
                  let date = isoWithFrac.date(from: tsStr) ?? isoPlain.date(from: tsStr) else {
                return
            }

            let dayKey = DateFormatting.localDayKey(from: date, calendar: calendar)
            let rawModel = currentModel ?? "gpt-5"
            let displayModel = PricingTable.displayModelName(rawModel)
            let cost = PricingTable.costUSD(model: rawModel, tokens: tokens)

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
            dailyLimitHits: dailyLimitHits,
            isSubagent: false,
            provider: .codex
        )
    }
}
