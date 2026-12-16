import Foundation

enum KeychainStore {
    private static var tokenFileURL: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport
            .appendingPathComponent("TokenMeter", isDirectory: true)
            .appendingPathComponent("cursor-token")
    }

    static func loadCursorToken() -> String? {
        guard let raw = try? String(contentsOf: tokenFileURL, encoding: .utf8) else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    @discardableResult
    static func saveCursorToken(_ token: String) -> Bool {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return deleteCursorToken()
        }
        let fm = FileManager.default
        let dir = tokenFileURL.deletingLastPathComponent()
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        do {
            try trimmed.write(to: tokenFileURL, atomically: true, encoding: .utf8)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tokenFileURL.path)
            return true
        } catch {
            return false
        }
    }

    @discardableResult
    static func deleteCursorToken() -> Bool {
        try? FileManager.default.removeItem(at: tokenFileURL)
        return true
    }
}
