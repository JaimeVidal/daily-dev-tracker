import Foundation
import TokenMeterCore

func fail(_ message: String, file: StaticString = #file, line: UInt = #line) -> Never {
    fputs("FAIL \(file):\(line): \(message)\n", stderr)
    exit(1)
}

func assertEqual<T: Equatable>(_ actual: T, _ expected: T, _ msg: String = "", file: StaticString = #file, line: UInt = #line) {
    if actual != expected {
        fail("Expected \(expected), got \(actual). \(msg)", file: file, line: line)
    }
}

func assertApprox(_ actual: Double, _ expected: Double, accuracy: Double = 0.0001, _ msg: String = "", file: StaticString = #file, line: UInt = #line) {
    if abs(actual - expected) > accuracy {
        fail("Expected \(expected) ± \(accuracy), got \(actual). \(msg)", file: file, line: line)
    }
}

func assertTrue(_ cond: Bool, _ msg: String = "", file: StaticString = #file, line: UInt = #line) {
    if !cond {
        fail("Assertion failed. \(msg)", file: file, line: line)
    }
}

func testPricingCalculations() {
    let opusTokens = TokenCounts(input: 1_000_000, output: 1_000_000, cacheWrite: 1_000_000, cacheRead: 1_000_000)
    assertApprox(PricingTable.costUSD(model: "claude-opus-4-6", tokens: opusTokens), 36.75)

    let sonnetCost = PricingTable.costUSD(model: "claude-sonnet-4-5", tokens: TokenCounts(input: 1_000_000, output: 1_000_000))
    assertApprox(sonnetCost, 18.0)

    let geminiPro = PricingTable.costUSD(model: "gemini-2.5-pro", tokens: TokenCounts(input: 1_000_000, output: 1_000_000, cacheRead: 1_000_000))
    assertApprox(geminiPro, 11.5625)

    let geminiFlash = PricingTable.costUSD(model: "gemini-2.5-flash", tokens: TokenCounts(input: 1_000_000, output: 1_000_000))
    assertApprox(geminiFlash, 2.80)

    let grokCost = PricingTable.costUSD(model: "grok-4", tokens: TokenCounts(input: 1_000_000, output: 1_000_000))
    assertApprox(grokCost, 18.0)

    assertEqual(Currency.defaultForCurrentLocale(Locale(identifier: "sv_SE")), .sek)
    assertEqual(Currency.defaultForCurrentLocale(Locale(identifier: "en_US")), .usd)
    assertEqual(Currency.defaultForCurrentLocale(Locale(identifier: "de_DE")), .eur)
    assertEqual(Currency.defaultForCurrentLocale(Locale(identifier: "en_GB")), .gbp)
}

func testClaudeParserDedupAndSubagents() throws {
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tmp) }

    let jsonl = """
    {"timestamp":"2026-12-14T10:00:00.000Z","message":{"id":"msg_1","model":"claude-opus-4-6","usage":{"input_tokens":1000,"output_tokens":50,"cache_creation_input_tokens":200,"cache_read_input_tokens":500}}}
    {"timestamp":"2026-12-14T10:00:01.000Z","message":{"id":"msg_1","model":"claude-opus-4-6","usage":{"input_tokens":1000,"output_tokens":250,"cache_creation_input_tokens":200,"cache_read_input_tokens":500}}}
    {"timestamp":"2026-12-14T10:00:02.000Z","message":{"id":"msg_2","model":"<synthetic>","usage":{"input_tokens":9999,"output_tokens":9999}}}
    """

    let fileURL = tmp.appendingPathComponent("session.jsonl")
    try jsonl.write(to: fileURL, atomically: true, encoding: .utf8)

    var utcCal = Calendar(identifier: .gregorian)
    utcCal.timeZone = TimeZone(secondsFromGMT: 0)!

    let mainEntry = ClaudeParser.parseFile(url: fileURL, isSubagent: false, calendar: utcCal)
    guard let day = mainEntry.dailyRecords["2026-12-14"] else { fail("Missing 2026-12-14") }
    assertEqual(day.tokens.input, 1000)
    assertEqual(day.tokens.output, 250)
    assertEqual(day.tokens.cacheWrite, 200)
    assertEqual(day.tokens.cacheRead, 500)
    assertEqual(mainEntry.sessionDayKeys, ["2026-12-14"])

    let subEntry = ClaudeParser.parseFile(url: fileURL, isSubagent: true, calendar: utcCal)
    assertEqual(subEntry.dailyRecords["2026-12-14"]?.tokens.output, 250)
    assertTrue(subEntry.sessionDayKeys.isEmpty)
}

func testAgyParserStepsAndSubagents() throws {
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tmp) }

    let jsonl = """
    {"step_index":1,"model":"gemini-2.5-pro-high","input_tokens":10000,"output_tokens":500,"cache_read_tokens":2000,"created_at":"2026-12-14T12:00:00Z"}
    {"step_index":2,"model":"gemini-2.5-flash","input_tokens":4000,"output_tokens":300,"cache_read_tokens":1000,"created_at":"2026-12-14T12:05:00Z"}
    {"step_index":3,"type":"CHECKPOINT","input_tokens":1000,"output_tokens":200,"cache_read_tokens":500,"created_at":"2026-12-14T12:10:00Z"}
    """

    let fileURL = tmp.appendingPathComponent("transcript.jsonl")
    try jsonl.write(to: fileURL, atomically: true, encoding: .utf8)

    var utcCal = Calendar(identifier: .gregorian)
    utcCal.timeZone = TimeZone(secondsFromGMT: 0)!

    let entry = AgyParser.parseTranscriptFile(url: fileURL, isSubagent: false, calendar: utcCal)
    guard let day = entry.dailyRecords["2026-12-14"] else { fail("Missing 2026-12-14") }
    assertEqual(day.tokens.input, 15000)
    assertEqual(day.tokens.output, 1000)
    assertEqual(day.tokens.cacheRead, 3500)
    assertEqual(entry.sessionDayKeys, ["2026-12-14"])
    assertTrue(entry.dailyByModel["2026-12-14"]?["Gemini Compact"] != nil)
    assertTrue(entry.dailyByModel["2026-12-14"]?["Unknown"] == nil)

    let subEntry = AgyParser.parseTranscriptFile(url: fileURL, isSubagent: true, calendar: utcCal)
    assertTrue(subEntry.sessionDayKeys.isEmpty)
}

func testAggregatorWindowingAndZeroFill() throws {
    var utcCal = Calendar(identifier: .gregorian)
    utcCal.timeZone = TimeZone(secondsFromGMT: 0)!
    guard let now = DateFormatting.parseISO8601("2026-12-15T12:00:00Z") else { fail("Bad date") }

    let claudeRes = ProviderParseResult(
        dailyByDate: [
            "2026-12-15": (TokenCounts(input: 100, output: 50), 1.50),
            "2026-12-01": (TokenCounts(input: 500, output: 100), 5.00)
        ],
        sessionDays: [
            "s1": ["2026-12-15"],
            "s2": ["2026-12-01"]
        ],
        isEstimate: false
    )
    let agyRes = ProviderParseResult(
        dailyByDate: ["2026-12-14": (TokenCounts(input: 200, output: 100), 2.00)],
        sessionDays: ["a1": ["2026-12-14"]],
        isEstimate: false
    )
    let cursorRes = ProviderParseResult(
        dailyByDate: ["2026-12-15": (TokenCounts(input: 300, output: 100), 0.75)],
        sessionDays: ["c1": ["2026-12-15"]],
        isEstimate: true
    )

    let snap1 = UsageAggregator.buildSnapshot(
        from: [.claude: claudeRes, .agy: agyRes, .cursor: cursorRes],
        window: .oneDay,
        now: now,
        calendar: utcCal
    )
    assertEqual(snap1.daily.count, 1 * 3)
    assertEqual(snap1.totalSessions, 2)
    assertApprox(snap1.totalUSD, 2.25)

    let snap7 = UsageAggregator.buildSnapshot(
        from: [.claude: claudeRes, .agy: agyRes, .cursor: cursorRes],
        window: .sevenDays,
        now: now,
        calendar: utcCal
    )
    assertEqual(snap7.daily.count, 7 * 3)
    assertEqual(snap7.totalSessions, 3)
    assertApprox(snap7.totalUSD, 4.25)

    let snap30 = UsageAggregator.buildSnapshot(
        from: [.claude: claudeRes, .agy: agyRes, .cursor: cursorRes],
        window: .thirtyDays,
        now: now,
        calendar: utcCal
    )
    assertEqual(snap30.daily.count, 30 * 3)
    assertEqual(snap30.totalSessions, 4)
    assertApprox(snap30.totalUSD, 9.25)

    // Test model display name normalization
    assertEqual(PricingTable.displayModelName("claude-opus-4-6"), "Opus 4.6")
    assertEqual(PricingTable.displayModelName("claude-sonnet-4-5"), "Sonnet 4.5")
    assertEqual(PricingTable.displayModelName("gemini-2.5-pro-high"), "Gemini 2.5 Pro")
    assertEqual(PricingTable.displayModelName("gemini-2.5-flash"), "Gemini 2.5 Flash")
    assertEqual(PricingTable.displayModelName("gpt-5-codex"), "GPT-5 Codex")
    assertEqual(PricingTable.displayModelName("grok-4"), "Grok 4")

    // Test 90D weekly bucketing & ALL monthly bucketing + top-6 + Other rollup
    var manyModels: [String: (tokens: TokenCounts, usd: Double)] = [:]
    for i in 1...8 {
        manyModels["Model \(i)"] = (TokenCounts(input: i * 100, output: i * 50), Double(i) * 10.0)
    }
    let longRes = ProviderParseResult(
        dailyByDate: [
            "2026-08-15": (TokenCounts(input: 100, output: 50), 10.0),
            "2026-12-15": (TokenCounts(input: 3600, output: 1800), 360.0)
        ],
        dailyByDateAndModel: [
            "2026-12-15": manyModels
        ],
        sessionDays: ["s1": ["2026-08-15", "2026-12-15"]],
        modelSessionDays: ["Model 8": ["s1": ["2026-12-15"]]],
        isEstimate: false
    )

    let snap90 = UsageAggregator.buildSnapshot(from: [.claude: longRes], window: .ninetyDays, now: now, calendar: utcCal)
    assertEqual(snap90.chartGranularity, .weekly)
    assertTrue(snap90.chartBucketKeys.count >= 13 && snap90.chartBucketKeys.count <= 15)
    assertEqual(snap90.models.count, 7) // top 6 + Other
    assertEqual(snap90.models.first?.model, "Model 8")
    assertEqual(snap90.models.last?.model, "Other")

    let snapAll = UsageAggregator.buildSnapshot(from: [.claude: longRes], window: .allTime, now: now, calendar: utcCal)
    assertEqual(snapAll.chartGranularity, .monthly)
    assertEqual(snapAll.chartBucketKeys, ["2026-08", "2026-09", "2026-10", "2026-11", "2026-12"])

    // Test currency conversion
    let rates = ["USD": 1.0, "SEK": 10.5, "EUR": 0.92]
    assertApprox(ExchangeRateService.convert(usd: 100.0, to: .sek, rates: rates), 1050.0)
    assertApprox(ExchangeRateService.convert(usd: 100.0, to: .eur, rates: rates), 92.0)
    assertApprox(ExchangeRateService.convert(usd: 100.0, to: .usd, rates: rates), 100.0)

    // Test GitHubClient offline JSON parsing
    let sampleGQL = """
    {"data":{"viewer":{"login":"devuser"},"opened":{"issueCount":12},"reviewed":{"issueCount":5},"merged":{"issueCount":10,"pageInfo":{"hasNextPage":false,"endCursor":null},"nodes":[{"additions":300,"deletions":50},{"additions":120,"deletions":30}]}}}
    """.data(using: .utf8)!
    guard let page = GitHubClient.parseGraphQLPage(sampleGQL) else { fail("Failed to parse GitHub GraphQL") }
    assertEqual(page.login, "devuser")
    assertEqual(page.openedCount, 12)
    assertEqual(page.mergedCount, 10)
    assertEqual(page.reviewedCount, 5)
    assertEqual(page.additions, 420)
    assertEqual(page.deletions, 80)

    let sampleCommits = #"{"total_count": 42}"#.data(using: .utf8)!
    assertEqual(GitHubClient.parseCommitCount(sampleCommits), 42)
}

func testPiCodexAndT3Discovery() throws {
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tmp) }

    var utcCal = Calendar(identifier: .gregorian)
    utcCal.timeZone = TimeZone(secondsFromGMT: 0)!

    // 1. Pi local model JSONL
    let piJSONL = """
    {"type":"message","timestamp":"2026-12-07T09:20:04.345Z","message":{"role":"assistant","provider":"ollama","model":"mlx-community/Qwen3-27B-4bit","usage":{"input":6303,"output":114,"cacheRead":0,"cacheWrite":0,"cost":{"total":0,"totalFromProvider":false}}}}
    """
    let piFile = tmp.appendingPathComponent("pi-session.jsonl")
    try piJSONL.write(to: piFile, atomically: true, encoding: .utf8)

    let piEntry = PiParser.parseFile(url: piFile, calendar: utcCal)
    guard let day = piEntry.dailyRecords["2026-12-07"] else { fail("Missing Pi 2026-12-07") }
    assertEqual(day.tokens.input, 6303)
    assertEqual(day.tokens.output, 114)
    assertApprox(day.usd, 0.0)
    assertTrue(piEntry.dailyByModel["2026-12-07"]?["Qwen3-27B"] != nil)
    assertEqual(piEntry.sessionDayKeys, ["2026-12-07"])

    // 2. Codex CLI rollout JSONL (including cached_input_tokens subtraction & duplicate total dedup)
    let codexJSONL = """
    {"timestamp":"2026-12-08T10:48:36.671Z","type":"turn_context","payload":{"model":"gpt-5-codex"}}
    {"timestamp":"2026-12-08T10:48:39.442Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":23299},"last_token_usage":{"input_tokens":23246,"cached_input_tokens":14720,"cache_write_input_tokens":0,"output_tokens":53}}}}
    {"timestamp":"2026-12-08T10:48:40.000Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":23299},"last_token_usage":{"input_tokens":23246,"cached_input_tokens":14720,"cache_write_input_tokens":0,"output_tokens":53}}}}
    """
    let codexFile = tmp.appendingPathComponent("codex-rollout.jsonl")
    try codexJSONL.write(to: codexFile, atomically: true, encoding: .utf8)

    let codexEntry = CodexParser.parseFile(url: codexFile, calendar: utcCal)
    guard let cDay = codexEntry.dailyRecords["2026-12-08"] else { fail("Missing Codex 2026-12-08") }
    assertEqual(cDay.tokens.input, 23246 - 14720)
    assertEqual(cDay.tokens.cacheRead, 14720)
    assertEqual(cDay.tokens.output, 53)
    assertEqual(cDay.tokens.total, 23299)
    assertTrue(codexEntry.dailyByModel["2026-12-08"]?["GPT-5 Codex"] != nil)
    assertEqual(codexEntry.sessionDayKeys, ["2026-12-08"])

    // 3. T3 multi-account Claude discovery
    let mockHome = tmp.appendingPathComponent("home", isDirectory: true)
    let defaultProjects = mockHome.appendingPathComponent(".claude/projects", isDirectory: true)
    let workProjects = mockHome.appendingPathComponent(".claude-work/projects", isDirectory: true)
    let t3ShadowProjects = mockHome.appendingPathComponent("t3-claude-2/projects", isDirectory: true)
    let t3Dir = mockHome.appendingPathComponent(".t3/userdata", isDirectory: true)
    try FileManager.default.createDirectory(at: defaultProjects, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: workProjects, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: t3ShadowProjects, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: t3Dir, withIntermediateDirectories: true)

    let t3Settings = """
    {"providerInstances":{"claude2":{"driver":"claudeAgent","config":{"shadowHomePath":"~/t3-claude-2"}}}}
    """
    try t3Settings.write(to: t3Dir.appendingPathComponent("settings.json"), atomically: true, encoding: .utf8)

    let discovered = ClaudeParser.discoverProjectsDirectories(home: mockHome).map(\.path)
    assertEqual(discovered.count, 3)
}

func testDeletedConversationHistoryPreserved() throws {
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let projectsDir = tmp.appendingPathComponent(".claude/projects/demo", isDirectory: true)
    try FileManager.default.createDirectory(at: projectsDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tmp) }

    let cacheURL = tmp.appendingPathComponent("usage-history.json")
    let cache = FileParseCache(cacheURL: cacheURL)

    let sessionFile = projectsDir.appendingPathComponent("conv-1.jsonl")
    let jsonl = """
    {"timestamp":"2026-12-14T10:00:00.000Z","message":{"id":"m1","model":"claude-opus-4-6","usage":{"input_tokens":5000,"output_tokens":1000,"cache_creation_input_tokens":0,"cache_read_input_tokens":2000}}}
    """
    try jsonl.write(to: sessionFile, atomically: true, encoding: .utf8)

    var utcCal = Calendar(identifier: .gregorian)
    utcCal.timeZone = TimeZone(secondsFromGMT: 0)!
    let cal = utcCal
    let parser = ClaudeParser(projectsDirectory: projectsDir, cache: cache)

    let sem = DispatchSemaphore(value: 0)
    Task.detached {
        let first = await parser.parse(cutoff: nil, calendar: cal)
        assertEqual(first.dailyByDate["2026-12-14"]?.tokens.total, 8000)
        assertEqual(first.sessionDays.count, 1)

        // Delete the conversation file from disk
        try? FileManager.default.removeItem(at: sessionFile)

        // Reload with a fresh cache instance reading from disk
        let reloadedCache = FileParseCache(cacheURL: cacheURL)
        let parser2 = ClaudeParser(projectsDirectory: projectsDir, cache: reloadedCache)
        let res = await parser2.parse(cutoff: nil, calendar: cal)
        assertEqual(res.dailyByDate["2026-12-14"]?.tokens.total, 8000)
        assertEqual(res.sessionDays.count, 1)
        assertTrue(res.dailyByDateAndModel["2026-12-14"]?["Opus 4.6"] != nil)
        sem.signal()
    }
    sem.wait()
}

func testLimitHitDetectionAndLegacyCacheDecode() throws {
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tmp) }

    var utcCal = Calendar(identifier: .gregorian)
    utcCal.timeZone = TimeZone(secondsFromGMT: 0)!

    // 1. Legacy CachedFileEntry JSON without dailyLimitHits or provider decodes cleanly
    let legacyJSON = #"{"mtime":1700000000,"size":123,"dailyRecords":{},"sessionDayKeys":[],"isSubagent":false}"#.data(using: .utf8)!
    let decoded = try JSONDecoder().decode(CachedFileEntry.self, from: legacyJSON)
    assertEqual(decoded.dailyLimitHits, [:])
    assertEqual(decoded.provider, nil)

    // 2. AGY: ignores 503 capacity error, counts 429/RESOURCE_EXHAUSTED once per 15-min burst
    let agyJSONL = """
    {"step_index":1,"created_at":"2026-12-15T08:05:00Z","error":"transport error (Unavailable, HTTP 503): No capacity available"}
    {"step_index":2,"created_at":"2026-12-15T09:00:00Z","error":"RESOURCE_EXHAUSTED (HTTP 429): Quota exceeded"}
    {"step_index":3,"created_at":"2026-12-15T09:00:15Z","error":"RESOURCE_EXHAUSTED (HTTP 429): Quota exceeded"}
    """
    let agyFile = tmp.appendingPathComponent("agy-limits.jsonl")
    try agyJSONL.write(to: agyFile, atomically: true, encoding: .utf8)
    let agyEntry = AgyParser.parseTranscriptFile(url: agyFile, isSubagent: false, calendar: utcCal)
    assertEqual(agyEntry.dailyLimitHits["2026-12-15"], 1)

    // 3. Claude: detects rate_limit / hit your limit once per 15-min burst
    let claudeJSONL = """
    {"timestamp":"2026-12-15T10:00:00.000Z","isApiErrorMessage":true,"error":"rate_limit","message":{"content":"You've hit your limit"}}
    {"timestamp":"2026-12-15T10:02:00.000Z","isApiErrorMessage":true,"error":"rate_limit","message":{"content":"You've hit your limit"}}
    """
    let claudeFile = tmp.appendingPathComponent("claude-limits.jsonl")
    try claudeJSONL.write(to: claudeFile, atomically: true, encoding: .utf8)
    let claudeEntry = ClaudeParser.parseFile(url: claudeFile, isSubagent: false, calendar: utcCal)
    assertEqual(claudeEntry.dailyLimitHits["2026-12-15"], 1)

    // 4. Codex: detects rate_limit_reached_type
    let codexJSONL = """
    {"timestamp":"2026-12-15T11:00:00.000Z","type":"event_msg","payload":{"type":"token_count","rate_limits":{"rate_limit_reached_type":"primary","primary":{"used_percent":100}}}}
    """
    let codexFile = tmp.appendingPathComponent("codex-limits.jsonl")
    try codexJSONL.write(to: codexFile, atomically: true, encoding: .utf8)
    let codexEntry = CodexParser.parseFile(url: codexFile, calendar: utcCal)
    assertEqual(codexEntry.dailyLimitHits["2026-12-15"], 1)
}

do {
    testPricingCalculations()
    try testClaudeParserDedupAndSubagents()
    try testAgyParserStepsAndSubagents()
    try testAggregatorWindowingAndZeroFill()
    try testPiCodexAndT3Discovery()
    try testDeletedConversationHistoryPreserved()
    try testLimitHitDetectionAndLegacyCacheDecode()
    print("All 7 tests passed.")
} catch {
    fail("Unexpected error: \(error)")
}
