import Foundation

public struct CachedDayStats: Codable, Sendable, Equatable {
    public var tokens: TokenCounts
    public var usd: Double

    public init(tokens: TokenCounts = .zero, usd: Double = 0) {
        self.tokens = tokens
        self.usd = usd
    }
}

public struct CachedFileEntry: Codable, Sendable, Equatable {
    public var mtime: TimeInterval
    public var size: Int64
    public var dailyRecords: [String: CachedDayStats]
    public var dailyByModel: [String: [String: CachedDayStats]]
    public var sessionDayKeys: Set<String>
    public var modelSessionDayKeys: [String: Set<String>]
    public var dailyLimitHits: [String: Int]
    public var isSubagent: Bool
    public var provider: Provider?

    public init(
        mtime: TimeInterval,
        size: Int64,
        dailyRecords: [String: CachedDayStats],
        dailyByModel: [String: [String: CachedDayStats]] = [:],
        sessionDayKeys: Set<String>,
        modelSessionDayKeys: [String: Set<String>] = [:],
        dailyLimitHits: [String: Int] = [:],
        isSubagent: Bool,
        provider: Provider? = nil
    ) {
        self.mtime = mtime
        self.size = size
        self.dailyRecords = dailyRecords
        self.dailyByModel = dailyByModel
        self.sessionDayKeys = sessionDayKeys
        self.modelSessionDayKeys = modelSessionDayKeys
        self.dailyLimitHits = dailyLimitHits
        self.isSubagent = isSubagent
        self.provider = provider
    }

    private enum CodingKeys: String, CodingKey {
        case mtime, size, dailyRecords, dailyByModel, sessionDayKeys, modelSessionDayKeys, dailyLimitHits, isSubagent, provider
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.mtime = try c.decode(TimeInterval.self, forKey: .mtime)
        self.size = try c.decode(Int64.self, forKey: .size)
        self.dailyRecords = try c.decodeIfPresent([String: CachedDayStats].self, forKey: .dailyRecords) ?? [:]
        self.dailyByModel = try c.decodeIfPresent([String: [String: CachedDayStats]].self, forKey: .dailyByModel) ?? [:]
        self.sessionDayKeys = try c.decodeIfPresent(Set<String>.self, forKey: .sessionDayKeys) ?? []
        self.modelSessionDayKeys = try c.decodeIfPresent([String: Set<String>].self, forKey: .modelSessionDayKeys) ?? [:]
        self.dailyLimitHits = try c.decodeIfPresent([String: Int].self, forKey: .dailyLimitHits) ?? [:]
        self.isSubagent = try c.decodeIfPresent(Bool.self, forKey: .isSubagent) ?? false
        self.provider = try c.decodeIfPresent(Provider.self, forKey: .provider)
    }
}

public actor FileParseCache {
    private let cacheURL: URL
    private let legacyCacheURL: URL?
    private var entries: [String: CachedFileEntry] = [:]
    private var loaded = false
    private var dirty = false

    public init(cacheURL: URL? = nil) {
        if let cacheURL {
            self.cacheURL = cacheURL
            self.legacyCacheURL = nil
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
            self.cacheURL = appSupport
                .appendingPathComponent("TokenMeter", isDirectory: true)
                .appendingPathComponent("usage-history.json")

            let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSTemporaryDirectory())
            self.legacyCacheURL = caches
                .appendingPathComponent("TokenMeter", isDirectory: true)
                .appendingPathComponent("cache-v3.json")
        }
    }

    public static func inferredProvider(forPath path: String, stored: Provider?) -> Provider? {
        if let stored { return stored }
        if path.contains("/.claude") { return .claude }
        if path.contains("antigravity") || path.contains("/brain/") { return .agy }
        if path.contains("/.codex") { return .codex }
        if path.contains("/.pi/") { return .pi }
        return nil
    }

    public func loadIfNeeded() {
        guard !loaded else { return }
        loaded = true
        if let data = try? Data(contentsOf: cacheURL),
           let decoded = try? JSONDecoder().decode([String: CachedFileEntry].self, from: data) {
            self.entries = decoded
            return
        }
        // One-time migration from legacy Caches/TokenMeter/cache-v3.json
        if let legacy = legacyCacheURL,
           let data = try? Data(contentsOf: legacy),
           let decoded = try? JSONDecoder().decode([String: CachedFileEntry].self, from: data) {
            self.entries = decoded
            self.dirty = true
            saveIfDirty()
        }
    }

    public func entry(for path: String, mtime: TimeInterval, size: Int64) -> CachedFileEntry? {
        loadIfNeeded()
        guard let existing = entries[path] else { return nil }
        if abs(existing.mtime - mtime) < 0.001 && existing.size == size {
            return existing
        }
        return nil
    }

    public func archivedEntries(for provider: Provider, excludingPaths: Set<String>) -> [(path: String, entry: CachedFileEntry)] {
        loadIfNeeded()
        var result: [(String, CachedFileEntry)] = []
        for (path, entry) in entries {
            guard !excludingPaths.contains(path) else { continue }
            if Self.inferredProvider(forPath: path, stored: entry.provider) == provider {
                result.append((path, entry))
            }
        }
        return result
    }

    public func store(_ entry: CachedFileEntry, for path: String) {
        loadIfNeeded()
        entries[path] = entry
        dirty = true
    }

    public func saveIfDirty() {
        guard dirty else { return }
        dirty = false
        let dir = cacheURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(entries) {
            try? data.write(to: cacheURL, options: .atomic)
        }
    }

    /// Invalidates only entries whose files still exist on disk, preserving archived history of deleted conversations.
    public func invalidateLiveEntries() {
        loadIfNeeded()
        let fm = FileManager.default
        let liveKeys = entries.keys.filter { fm.fileExists(atPath: $0) }
        for key in liveKeys {
            entries.removeValue(forKey: key)
        }
        dirty = true
        saveIfDirty()
    }

    public func clear() {
        entries.removeAll()
        loaded = true
        dirty = false
        try? FileManager.default.removeItem(at: cacheURL)
    }
}
