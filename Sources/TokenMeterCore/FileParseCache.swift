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
    public var isSubagent: Bool

    public init(
        mtime: TimeInterval,
        size: Int64,
        dailyRecords: [String: CachedDayStats],
        dailyByModel: [String: [String: CachedDayStats]] = [:],
        sessionDayKeys: Set<String>,
        modelSessionDayKeys: [String: Set<String>] = [:],
        isSubagent: Bool
    ) {
        self.mtime = mtime
        self.size = size
        self.dailyRecords = dailyRecords
        self.dailyByModel = dailyByModel
        self.sessionDayKeys = sessionDayKeys
        self.modelSessionDayKeys = modelSessionDayKeys
        self.isSubagent = isSubagent
    }
}

public actor FileParseCache {
    private let cacheURL: URL
    private var entries: [String: CachedFileEntry] = [:]
    private var loaded = false
    private var dirty = false

    public init(cacheURL: URL? = nil) {
        if let cacheURL {
            self.cacheURL = cacheURL
        } else {
            let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSTemporaryDirectory())
            self.cacheURL = caches
                .appendingPathComponent("TokenMeter", isDirectory: true)
                .appendingPathComponent("cache-v3.json")
        }
    }

    public func loadIfNeeded() {
        guard !loaded else { return }
        loaded = true
        guard let data = try? Data(contentsOf: cacheURL) else { return }
        if let decoded = try? JSONDecoder().decode([String: CachedFileEntry].self, from: data) {
            self.entries = decoded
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

    public func clear() {
        entries.removeAll()
        loaded = true
        dirty = false
        try? FileManager.default.removeItem(at: cacheURL)
    }
}
