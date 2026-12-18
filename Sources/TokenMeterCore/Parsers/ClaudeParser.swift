import Foundation

public struct ClaudeParser: Sendable {
    public let projectsDirectories: [URL]
    private let cache: FileParseCache

    public init(
        projectsDirectories: [URL]? = nil,
        cache: FileParseCache = FileParseCache()
    ) {
        self.projectsDirectories = projectsDirectories ?? Self.discoverProjectsDirectories()
        self.cache = cache
    }

    public init(
        projectsDirectory: URL,
        cache: FileParseCache = FileParseCache()
    ) {
        self.projectsDirectories = [projectsDirectory]
        self.cache = cache
    }

    /// Discovers Claude Code `projects/` directories across:
    /// 1. Default `~/.claude/projects`
    /// 2. Extra `claudeAgent` provider instances configured in `~/.t3/userdata/settings.json`
    /// 3. Any `~/.claude*/projects` directories
    /// 4. `CLAUDE_CONFIG_DIR` environment variable if set
    public static func discoverProjectsDirectories(
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> [URL] {
        let fm = FileManager.default
        var candidates: [URL] = [
            home.appendingPathComponent(".claude/projects", isDirectory: true)
        ]

        func appendConfigDir(_ rawPath: String) {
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
            if url.lastPathComponent != "projects" {
                url = url.appendingPathComponent("projects", isDirectory: true)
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
                      driver.lowercased().contains("claude"),
                      let cfg = inst["config"] as? [String: Any] else { continue }
                for key in ["homePath", "shadowHomePath", "configDir", "claudeConfigDir"] {
                    if let path = cfg[key] as? String {
                        appendConfigDir(path)
                    }
                }
            }
        }

        // Any ~/.claude* directories in home
        if let homeEntries = try? fm.contentsOfDirectory(
            at: home,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: []
        ) {
            for entry in homeEntries {
                let name = entry.lastPathComponent
                guard name.hasPrefix(".claude"), !name.hasPrefix(".claude.json") else { continue }
                let isDir = (try? entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                if isDir {
                    candidates.append(entry.appendingPathComponent("projects", isDirectory: true))
                }
            }
        }

        // CLAUDE_CONFIG_DIR env var
        if let envDir = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"] {
            appendConfigDir(envDir)
        }

        // Deduplicate by resolved symlink path and keep existing directories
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
        let isSubagent: Bool
    }

    public func parse(cutoff: Date?, calendar: Calendar = .current) async -> ProviderParseResult {
        let fm = FileManager.default
        let mtimeCutoff = cutoff?.addingTimeInterval(-86_400)
        var jobs: [FileJob] = []
        var seenFilePaths: Set<String> = []

        for root in projectsDirectories {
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
                        size: Int64(vals.fileSize ?? 0),
                        isSubagent: resolvedPath.contains("/subagents/")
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
                        let entry = Self.parseFile(url: job.url, mtime: job.mtime, size: job.size, isSubagent: job.isSubagent, calendar: calendar)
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
                            let entry = Self.parseFile(url: job.url, mtime: job.mtime, size: job.size, isSubagent: job.isSubagent, calendar: calendar)
                            return (job, entry)
                        }
                    }
                }
            }
            await cache.saveIfDirty()
        }

        let livePaths = Set(jobs.map(\.path))
        let archived = await cache.archivedEntries(for: .claude, excludingPaths: livePaths)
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
        if !entry.isSubagent {
            if !entry.sessionDayKeys.isEmpty {
                result.sessionDays[filePath, default: []].formUnion(entry.sessionDayKeys)
            }
            for (model, days) in entry.modelSessionDayKeys where !days.isEmpty {
                result.modelSessionDays[model, default: [:]][filePath, default: []].formUnion(days)
            }
        }
    }

    /// Parses a single Claude Code JSONL file, deduplicating streaming chunks by `message.id`.
    public static func parseFile(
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

        struct UsageRecord {
            let dayKey: String
            let rawModel: String?
            let tokens: TokenCounts
        }

        var dedupedByMsgId: [String: UsageRecord] = [:]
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
            let hasUsage = line.contains("\"usage\"")
            let lowerLine = line.lowercased()
            let mightBeLimit = lowerLine.contains("rate_limit")
                || lowerLine.contains("hit your limit")
                || lowerLine.contains("usage limit")
                || lowerLine.contains("isapierrormessage")
            guard hasUsage || mightBeLimit else { return }
            guard let lineData = line.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any] else {
                return
            }

            if mightBeLimit,
               let tsStr = obj["timestamp"] as? String,
               let date = isoWithFrac.date(from: tsStr) ?? isoPlain.date(from: tsStr) {
                let errField = (obj["error"] as? String)?.lowercased() ?? ""
                let isApiErr = (obj["isApiErrorMessage"] as? Bool) == true
                let isLimitHit = errField.contains("rate_limit")
                    || lowerLine.contains("hit your limit")
                    || (isApiErr && (lowerLine.contains("rate_limit") || lowerLine.contains("usage limit") || lowerLine.contains("429")))
                if isLimitHit {
                    if lastLimitHitDate == nil || abs(date.timeIntervalSince(lastLimitHitDate!)) >= 900 {
                        let dk = DateFormatting.localDayKey(from: date, calendar: calendar)
                        dailyLimitHits[dk, default: 0] += 1
                        lastLimitHitDate = date
                    }
                }
            }

            guard hasUsage,
                  let msg = obj["message"] as? [String: Any],
                  let usage = msg["usage"] as? [String: Any] else {
                return
            }

            let model = msg["model"] as? String
            if model == "<synthetic>" { return }

            guard let tsStr = obj["timestamp"] as? String,
                  let date = isoWithFrac.date(from: tsStr) ?? isoPlain.date(from: tsStr) else {
                return
            }

            let dayKey = DateFormatting.localDayKey(from: date, calendar: calendar)
            let tokens = TokenCounts(
                input: usage["input_tokens"] as? Int ?? 0,
                output: usage["output_tokens"] as? Int ?? 0,
                cacheWrite: usage["cache_creation_input_tokens"] as? Int ?? 0,
                cacheRead: usage["cache_read_input_tokens"] as? Int ?? 0
            )
            guard tokens.total > 0 else { return }

            if !isSubagent {
                sessionDayKeys.insert(dayKey)
                let displayModel = PricingTable.displayModelName(model)
                modelSessionDayKeys[displayModel, default: []].insert(dayKey)
            }

            let msgKey = (msg["id"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "line-\(lineIndex)"
            if let prev = dedupedByMsgId[msgKey] {
                if tokens.output >= prev.tokens.output {
                    dedupedByMsgId[msgKey] = UsageRecord(dayKey: dayKey, rawModel: model, tokens: tokens)
                }
            } else {
                dedupedByMsgId[msgKey] = UsageRecord(dayKey: dayKey, rawModel: model, tokens: tokens)
            }
        }

        var daily: [String: CachedDayStats] = [:]
        var dailyByModel: [String: [String: CachedDayStats]] = [:]
        for record in dedupedByMsgId.values {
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
            provider: .claude
        )
    }
}
