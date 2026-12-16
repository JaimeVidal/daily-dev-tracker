import Foundation

public struct GitHubGraphQLPage: Sendable, Equatable {
    public let login: String
    public let openedCount: Int
    public let mergedCount: Int
    public let reviewedCount: Int
    public let additions: Int
    public let deletions: Int
    public let hasNextPage: Bool
    public let endCursor: String?
}

public struct GitHubClient: Sendable {
    private static let cacheTTL: TimeInterval = 600 // 10 minutes
    private static let ghCandidates = [
        "/opt/homebrew/bin/gh",
        "/usr/local/bin/gh",
        "/usr/bin/gh"
    ]

    public init() {}

    private static var cacheURL: URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return caches
            .appendingPathComponent("TokenMeter", isDirectory: true)
            .appendingPathComponent("github-cache-v1.json")
    }

    public static func locateGH() -> String? {
        let fm = FileManager.default
        for path in ghCandidates where fm.isExecutableFile(atPath: path) {
            return path
        }
        return nil
    }

    public static func loadAllCached() -> [TimeWindow: GitHubStats] {
        guard let data = try? Data(contentsOf: cacheURL),
              let map = try? JSONDecoder().decode([String: GitHubStats].self, from: data) else {
            return [:]
        }
        var result: [TimeWindow: GitHubStats] = [:]
        for (rawKey, stats) in map {
            if let rawInt = Int(rawKey), let window = TimeWindow(rawValue: rawInt) {
                result[window] = stats
            }
        }
        return result
    }

    public func fetch(
        window: TimeWindow,
        forceRefresh: Bool = false,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> GitHubStats? {
        if !forceRefresh, let cached = loadCached(window: window, now: now) {
            return cached
        }

        guard let ghPath = Self.locateGH() else { return nil }

        let endKey = DateFormatting.localDayKey(from: now, calendar: calendar)
        let startKey: String
        if let days = window.dayCount {
            let startDate = DateFormatting.cutoffDate(days: days, endingAt: now, calendar: calendar)
            startKey = DateFormatting.localDayKey(from: startDate, calendar: calendar)
        } else {
            startKey = "2020-01-01"
        }

        let prQuery = "author:@me is:pr created:\(startKey)..\(endKey)"
        let mergedQuery = "author:@me is:pr is:merged merged:\(startKey)..\(endKey)"
        let reviewedQuery = "reviewed-by:@me -author:@me is:pr updated:\(startKey)..\(endKey)"

        let query = """
        query($prQuery: String!, $mergedQuery: String!, $reviewedQuery: String!, $after: String) {
          viewer { login }
          opened: search(query: $prQuery, type: ISSUE, first: 1) { issueCount }
          reviewed: search(query: $reviewedQuery, type: ISSUE, first: 1) { issueCount }
          merged: search(query: $mergedQuery, type: ISSUE, first: 100, after: $after) {
            issueCount
            pageInfo { hasNextPage endCursor }
            nodes { ... on PullRequest { additions deletions } }
          }
        }
        """

        var login = ""
        var openedCount = 0
        var mergedCount = 0
        var reviewedCount = 0
        var totalAdditions = 0
        var totalDeletions = 0
        var cursor: String? = nil

        for _ in 0..<5 {
            var args = [
                "api", "graphql",
                "-f", "query=\(query)",
                "-f", "prQuery=\(prQuery)",
                "-f", "mergedQuery=\(mergedQuery)",
                "-f", "reviewedQuery=\(reviewedQuery)"
            ]
            if let cursor {
                args.append(contentsOf: ["-f", "after=\(cursor)"])
            }
            guard let data = Self.runGH(executable: ghPath, arguments: args),
                  let page = Self.parseGraphQLPage(data) else {
                return nil
            }
            login = page.login
            openedCount = page.openedCount
            mergedCount = page.mergedCount
            reviewedCount = page.reviewedCount
            totalAdditions += page.additions
            totalDeletions += page.deletions

            if page.hasNextPage, let nextCursor = page.endCursor, !nextCursor.isEmpty {
                cursor = nextCursor
            } else {
                break
            }
        }

        guard !login.isEmpty else { return nil }

        let commitsEndpoint = "search/commits?q=author:\(login)+committer-date:\(startKey)..\(endKey)&per_page=1"
        let commits: Int
        if let cData = Self.runGH(executable: ghPath, arguments: ["api", commitsEndpoint]),
           let count = Self.parseCommitCount(cData) {
            commits = count
        } else {
            commits = 0
        }

        let stats = GitHubStats(
            login: login,
            window: window,
            commits: commits,
            prsOpened: openedCount,
            prsMerged: mergedCount,
            prsReviewed: reviewedCount,
            additions: totalAdditions,
            deletions: totalDeletions,
            fetchedAt: now
        )
        saveCached(stats)
        return stats
    }

    public static func parseGraphQLPage(_ data: Data) -> GitHubGraphQLPage? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let dataObj = root["data"] as? [String: Any],
              let viewer = dataObj["viewer"] as? [String: Any],
              let login = viewer["login"] as? String else {
            return nil
        }

        let opened = (dataObj["opened"] as? [String: Any])?["issueCount"] as? Int ?? 0
        let reviewed = (dataObj["reviewed"] as? [String: Any])?["issueCount"] as? Int ?? 0
        let mergedObj = dataObj["merged"] as? [String: Any]
        let mergedCount = mergedObj?["issueCount"] as? Int ?? 0
        let pageInfo = mergedObj?["pageInfo"] as? [String: Any]
        let hasNextPage = pageInfo?["hasNextPage"] as? Bool ?? false
        let endCursor = pageInfo?["endCursor"] as? String

        var additions = 0
        var deletions = 0
        if let nodes = mergedObj?["nodes"] as? [[String: Any]] {
            for node in nodes {
                additions += node["additions"] as? Int ?? 0
                deletions += node["deletions"] as? Int ?? 0
            }
        }

        return GitHubGraphQLPage(
            login: login,
            openedCount: opened,
            mergedCount: mergedCount,
            reviewedCount: reviewed,
            additions: additions,
            deletions: deletions,
            hasNextPage: hasNextPage,
            endCursor: endCursor
        )
    }

    public static func parseCommitCount(_ data: Data) -> Int? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return root["total_count"] as? Int
    }

    private static func runGH(executable: String, arguments: [String]) -> Data? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
        proc.environment = env

        let outPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = FileHandle.nullDevice

        do {
            try proc.run()
        } catch {
            return nil
        }

        let data = outPipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0 else { return nil }
        return data
    }

    private func loadCached(window: TimeWindow, now: Date) -> GitHubStats? {
        guard let data = try? Data(contentsOf: Self.cacheURL),
              let map = try? JSONDecoder().decode([String: GitHubStats].self, from: data),
              let item = map[String(window.rawValue)] else {
            return nil
        }
        guard now.timeIntervalSince(item.fetchedAt) < Self.cacheTTL else { return nil }
        return item
    }

    private func saveCached(_ stats: GitHubStats) {
        var map: [String: GitHubStats] = [:]
        if let data = try? Data(contentsOf: Self.cacheURL),
           let decoded = try? JSONDecoder().decode([String: GitHubStats].self, from: data) {
            map = decoded
        }
        map[String(stats.window.rawValue)] = stats
        let dir = Self.cacheURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let encoded = try? JSONEncoder().encode(map) {
            try? encoded.write(to: Self.cacheURL, options: .atomic)
        }
    }
}
