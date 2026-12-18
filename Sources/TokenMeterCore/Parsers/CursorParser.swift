import Foundation

public struct CursorParser: Sendable {
    public let stateDBPath: String
    public let cliChatsDirectory: URL
    public let acpSessionsDirectory: URL
    private let apiClient: CursorAPIClient

    public init(
        stateDBPath: String = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Cursor/User/globalStorage/state.vscdb").path,
        cliChatsDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".cursor/chats", isDirectory: true),
        acpSessionsDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".cursor/acp-sessions", isDirectory: true),
        apiClient: CursorAPIClient = CursorAPIClient()
    ) {
        self.stateDBPath = stateDBPath
        self.cliChatsDirectory = cliChatsDirectory
        self.acpSessionsDirectory = acpSessionsDirectory
        self.apiClient = apiClient
    }

    private struct ActiveComposer {
        let id: String
        let dayKey: String
        let model: String?
    }

    public func parse(
        cutoff: Date?,
        now: Date = Date(),
        sessionToken: String? = nil,
        calendar: Calendar = .current
    ) async -> ProviderParseResult {
        let cutoffMs: Int64? = cutoff.map { Int64($0.timeIntervalSince1970 * 1000) }

        var sessionDays: [String: Set<String>] = [:]
        var modelSessionDays: [String: [String: Set<String>]] = [:]
        var activeComposers: [ActiveComposer] = []
        var knownIds: Set<String> = []

        // 1. Cursor IDE composers (state.vscdb)
        if FileManager.default.fileExists(atPath: stateDBPath),
           let reader = try? SQLiteReader(path: stateDBPath) {
            try? reader.query(
                "SELECT key, value FROM cursorDiskKV WHERE key >= 'composerData:' AND key < 'composerData;'"
            ) { stmt in
                guard let key = SQLiteReader.columnString(stmt, index: 0),
                      let data = SQLiteReader.columnData(stmt, index: 1),
                      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    return
                }
                let lastUpdated = (obj["lastUpdatedAt"] as? NSNumber)?.int64Value ?? 0
                let created = (obj["createdAt"] as? NSNumber)?.int64Value ?? 0
                let tsMs = max(lastUpdated, created)
                guard tsMs > 0 else { return }
                if let cutoffMs, tsMs < cutoffMs { return }

                let cid = String(key.dropFirst("composerData:".count))
                let date = Date(timeIntervalSince1970: Double(tsMs) / 1000.0)
                let dayKey = DateFormatting.localDayKey(from: date, calendar: calendar)
                let modelConfig = obj["modelConfig"] as? [String: Any]
                let modelName = modelConfig?["modelName"] as? String
                let displayModel = PricingTable.displayModelName(modelName ?? "claude-sonnet-4-5")

                knownIds.insert(cid)
                sessionDays["ide:\(cid)", default: []].insert(dayKey)
                modelSessionDays[displayModel, default: [:]]["ide:\(cid)", default: []].insert(dayKey)
                activeComposers.append(ActiveComposer(id: cid, dayKey: dayKey, model: modelName))
            }
        }

        // 2. Cursor CLI chats (~/.cursor/chats/*/*/store.db)
        let cliDBs = findCLIStores(cutoff: cutoff)
        var activeCLIDBs: [(url: URL, dayKey: String, agentId: String, isSubagent: Bool)] = []
        for dbURL in cliDBs {
            guard let reader = try? SQLiteReader(path: dbURL.path) else { continue }
            var metaJSON: [String: Any]?
            try? reader.query("SELECT value FROM meta WHERE key = '0'") { stmt in
                if let hex = SQLiteReader.columnString(stmt, index: 0),
                   let decoded = Self.decodeHex(hex),
                   let obj = try? JSONSerialization.jsonObject(with: decoded) as? [String: Any] {
                    metaJSON = obj
                }
            }

            let createdMs = (metaJSON?["createdAt"] as? NSNumber)?.int64Value ?? 0
            let modDate = (try? dbURL.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            let effectiveDate: Date
            if createdMs > 0 && (cutoffMs == nil || createdMs >= cutoffMs!) {
                effectiveDate = Date(timeIntervalSince1970: Double(createdMs) / 1000.0)
            } else if let modDate, (cutoff == nil || modDate >= cutoff!) {
                effectiveDate = modDate
            } else {
                continue
            }

            let dayKey = DateFormatting.localDayKey(from: effectiveDate, calendar: calendar)
            let subagentInfo = metaJSON?["subagentInfo"] as? [String: Any]
            let parentId = subagentInfo?["parentAgentId"] as? String
            let isSubagent = !(parentId?.isEmpty ?? true)
            let agentId = (metaJSON?["agentId"] as? String) ?? dbURL.deletingLastPathComponent().lastPathComponent
            activeCLIDBs.append((dbURL, dayKey, agentId, isSubagent))

            if !isSubagent && !knownIds.contains(agentId) {
                knownIds.insert(agentId)
                sessionDays["cli:\(agentId)", default: []].insert(dayKey)
            }
        }

        // 3. Cursor ACP sessions (~/.cursor/acp-sessions/*/meta.json)
        let fm = FileManager.default
        if let acpDirs = try? fm.contentsOfDirectory(at: acpSessionsDirectory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
            for dir in acpDirs {
                let metaURL = dir.appendingPathComponent("meta.json")
                guard let data = try? Data(contentsOf: metaURL),
                      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
                guard (obj["hasConversation"] as? Bool) == true else { continue }
                let updatedMs = (obj["updatedAtMs"] as? NSNumber)?.int64Value ?? 0
                let createdMs = (obj["createdAtMs"] as? NSNumber)?.int64Value ?? 0
                let tsMs = max(updatedMs, createdMs)
                guard tsMs > 0 else { continue }
                if let cutoffMs, tsMs < cutoffMs { continue }
                let id = dir.lastPathComponent
                if !knownIds.contains(id) {
                    knownIds.insert(id)
                    let dayKey = DateFormatting.localDayKey(from: Date(timeIntervalSince1970: Double(tsMs) / 1000.0), calendar: calendar)
                    sessionDays["acp:\(id)", default: []].insert(dayKey)
                }
            }
        }

        // 4. Exact API Mode if session token is configured
        if let token = sessionToken?.trimmingCharacters(in: .whitespacesAndNewlines), !token.isEmpty {
            let apiStart = cutoff ?? (calendar.date(byAdding: .day, value: -365, to: now) ?? now)
            do {
                let (apiDaily, apiDailyByModel) = try await apiClient.fetchUsage(
                    sessionToken: token,
                    startDate: apiStart,
                    endDate: now,
                    calendar: calendar
                )
                return ProviderParseResult(
                    dailyByDate: apiDaily,
                    dailyByDateAndModel: apiDailyByModel,
                    sessionDays: sessionDays,
                    modelSessionDays: modelSessionDays,
                    isEstimate: false,
                    apiError: nil
                )
            } catch {
                let local = estimateLocalTokens(
                    activeComposers: activeComposers,
                    activeCLIDBs: activeCLIDBs,
                    modelSessionDays: &modelSessionDays
                )
                return ProviderParseResult(
                    dailyByDate: local.daily,
                    dailyByDateAndModel: local.dailyByModel,
                    sessionDays: sessionDays,
                    modelSessionDays: modelSessionDays,
                    dailyLimitHits: local.dailyLimitHits,
                    isEstimate: true,
                    apiError: error.localizedDescription
                )
            }
        }

        // 5. Offline local estimate fallback
        let local = estimateLocalTokens(
            activeComposers: activeComposers,
            activeCLIDBs: activeCLIDBs,
            modelSessionDays: &modelSessionDays
        )
        return ProviderParseResult(
            dailyByDate: local.daily,
            dailyByDateAndModel: local.dailyByModel,
            sessionDays: sessionDays,
            modelSessionDays: modelSessionDays,
            dailyLimitHits: local.dailyLimitHits,
            isEstimate: true,
            apiError: nil
        )
    }

    private func estimateLocalTokens(
        activeComposers: [ActiveComposer],
        activeCLIDBs: [(url: URL, dayKey: String, agentId: String, isSubagent: Bool)],
        modelSessionDays: inout [String: [String: Set<String>]]
    ) -> (
        daily: [String: (tokens: TokenCounts, usd: Double)],
        dailyByModel: [String: [String: (tokens: TokenCounts, usd: Double)]],
        dailyLimitHits: [String: Int]
    ) {
        var daily: [String: (tokens: TokenCounts, usd: Double)] = [:]
        var dailyByModel: [String: [String: (tokens: TokenCounts, usd: Double)]] = [:]
        var dailyLimitHits: [String: Int] = [:]

        // IDE bubbles via indexed key range per active composer
        if !activeComposers.isEmpty,
           FileManager.default.fileExists(atPath: stateDBPath),
           let reader = try? SQLiteReader(path: stateDBPath) {
            for comp in activeComposers {
                let lower = "bubbleId:\(comp.id):"
                let upper = "bubbleId:\(comp.id);"
                var compTokens = TokenCounts.zero
                var composerHitLimit = false

                try? reader.query(
                    "SELECT value FROM cursorDiskKV WHERE key >= ? AND key < ?",
                    bindings: [lower, upper]
                ) { stmt in
                    guard let data = SQLiteReader.columnData(stmt, index: 0),
                          let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                        return
                    }
                    if !composerHitLimit, (obj["errorDetails"] != nil || (obj["isError"] as? Bool) == true) {
                        let errText = "\(obj["errorDetails"] ?? "") \(obj["text"] ?? "")".lowercased()
                        if errText.contains("rate limit") || errText.contains("usage limit") || errText.contains("hit your limit") || errText.contains("quota exceeded") || errText.contains("429") {
                            composerHitLimit = true
                        }
                    }
                    if let tc = obj["tokenCount"] as? [String: Any] {
                        let inp = tc["inputTokens"] as? Int ?? 0
                        let out = tc["outputTokens"] as? Int ?? 0
                        if inp > 0 || out > 0 {
                            compTokens.input += inp
                            compTokens.output += out
                            return
                        }
                    }

                    let textLen = (obj["text"] as? String)?.count ?? 0
                    let thinkLen: Int = {
                        if let s = obj["thinking"] as? String { return s.count }
                        if let d = obj["thinking"] as? [String: Any], let t = d["text"] as? String { return t.count }
                        return 0
                    }()
                    let toolLen: Int = {
                        guard let tf = obj["toolFormerData"] else { return 0 }
                        if let s = tf as? String { return s.count }
                        if let d = try? JSONSerialization.data(withJSONObject: tf) { return d.count }
                        return 0
                    }()

                    let totalChars = textLen + thinkLen + toolLen
                    guard totalChars > 0 else { return }
                    let estTokens = max(1, (totalChars + 3) / 4)
                    let bubbleType = obj["type"] as? Int ?? 2
                    if bubbleType == 1 {
                        compTokens.input += estTokens
                    } else {
                        compTokens.output += estTokens
                    }
                }

                if composerHitLimit {
                    dailyLimitHits[comp.dayKey, default: 0] += 1
                }
                if compTokens.total > 0 {
                    let rawModel = comp.model ?? "claude-sonnet-4-5"
                    let displayModel = PricingTable.displayModelName(rawModel)
                    let usd = PricingTable.costUSD(model: rawModel, tokens: compTokens)

                    var existing = daily[comp.dayKey] ?? (.zero, 0.0)
                    existing.tokens.add(compTokens)
                    existing.usd += usd
                    daily[comp.dayKey] = existing

                    var dayModels = dailyByModel[comp.dayKey] ?? [:]
                    var mExisting = dayModels[displayModel] ?? (.zero, 0.0)
                    mExisting.tokens.add(compTokens)
                    mExisting.usd += usd
                    dayModels[displayModel] = mExisting
                    dailyByModel[comp.dayKey] = dayModels
                }
            }
        }

        // Cursor CLI blobs
        for item in activeCLIDBs {
            guard let reader = try? SQLiteReader(path: item.url.path) else { continue }
            var cliTokens = TokenCounts.zero
            var detectedModel: String?

            try? reader.query("SELECT data FROM blobs") { stmt in
                guard let data = SQLiteReader.columnData(stmt, index: 0),
                      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let role = obj["role"] as? String else {
                    return
                }
                let contentLen: Int = {
                    if let s = obj["content"] as? String {
                        if role == "system", detectedModel == nil {
                            if s.lowercased().contains("opus") { detectedModel = "claude-opus-4-6" }
                            else if s.lowercased().contains("sonnet") { detectedModel = "claude-sonnet-4-5" }
                            else if s.lowercased().contains("grok") { detectedModel = "grok-4" }
                            else if s.lowercased().contains("gemini") { detectedModel = "gemini-2.5-pro" }
                        }
                        return s.count
                    }
                    if let arr = obj["content"], let encoded = try? JSONSerialization.data(withJSONObject: arr) {
                        return encoded.count
                    }
                    return 0
                }()
                guard contentLen > 0 else { return }
                let est = max(1, (contentLen + 3) / 4)
                if role == "assistant" {
                    cliTokens.output += est
                } else {
                    cliTokens.input += est
                }
            }

            if cliTokens.total > 0 {
                let rawModel = detectedModel ?? "claude-sonnet-4-5"
                let displayModel = PricingTable.displayModelName(rawModel)
                let usd = PricingTable.costUSD(model: rawModel, tokens: cliTokens)

                var existing = daily[item.dayKey] ?? (.zero, 0.0)
                existing.tokens.add(cliTokens)
                existing.usd += usd
                daily[item.dayKey] = existing

                var dayModels = dailyByModel[item.dayKey] ?? [:]
                var mExisting = dayModels[displayModel] ?? (.zero, 0.0)
                mExisting.tokens.add(cliTokens)
                mExisting.usd += usd
                dayModels[displayModel] = mExisting
                dailyByModel[item.dayKey] = dayModels

                if !item.isSubagent {
                    modelSessionDays[displayModel, default: [:]]["cli:\(item.agentId)", default: []].insert(item.dayKey)
                }
            }
        }

        return (daily, dailyByModel, dailyLimitHits)
    }

    private func findCLIStores(cutoff: Date?) -> [URL] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: cliChatsDirectory.path) else { return [] }
        let mtimeCutoff = cutoff?.addingTimeInterval(-86_400)
        var urls: [URL] = []
        if let enumerator = fm.enumerator(
            at: cliChatsDirectory,
            includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) {
            while let obj = enumerator.nextObject() {
                guard let url = obj as? URL, url.lastPathComponent == "store.db" else { continue }
                guard let vals = try? url.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey]),
                      vals.isRegularFile == true,
                      let mod = vals.contentModificationDate else { continue }
                if let mtimeCutoff, mod < mtimeCutoff { continue }
                urls.append(url)
            }
        }
        return urls
    }

    private static func decodeHex(_ hex: String) -> Data? {
        let chars = Array(hex)
        guard chars.count % 2 == 0 else { return nil }
        var data = Data(capacity: chars.count / 2)
        var i = 0
        while i < chars.count {
            let pair = String(chars[i...i + 1])
            guard let byte = UInt8(pair, radix: 16) else { return nil }
            data.append(byte)
            i += 2
        }
        return data
    }
}
