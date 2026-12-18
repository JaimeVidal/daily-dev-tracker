import AppKit
import Foundation
import TokenMeterCore

if CommandLine.arguments.contains("--dump-stats") {
    let semaphore = DispatchSemaphore(value: 0)
    Task.detached(priority: .userInitiated) {
        let aggregator = UsageAggregator()
        let token = KeychainStore.loadCursorToken()
        let loadStart = Date()
        let raw = await aggregator.loadAllRaw(cursorSessionToken: token)
        let loadMs = Int(Date().timeIntervalSince(loadStart) * 1000)
        print("Loaded all-time raw data in \(loadMs)ms")

        for window in TimeWindow.allCases {
            let snap = UsageAggregator.buildSnapshot(from: raw, window: window)
            print("=== TokenMeter \(window.label) [\(snap.chartGranularity.rawValue), \(snap.chartBucketKeys.count) buckets] ===")
            print(String(format: "Total: $%.2f | %lld tokens | %d sessions | %d limits | cursor=%@",
                         snap.totalUSD, Int64(snap.totalTokens), snap.totalSessions, snap.totalLimitHits, snap.cursorMode.rawValue))
            for p in snap.providers {
                print(String(format: "  %-7s | $%8.2f | %14lld tok | %4d sessions%@",
                             (p.provider.displayName as NSString).utf8String!,
                             p.usd, Int64(p.tokens.total), p.sessions, p.isEstimate ? " [est]" : ""))
            }
            if window == .allTime {
                print("  Top Models (ALL):")
                for m in snap.models {
                    print(String(format: "    %-18s | $%8.2f | %14lld tok | %4d sessions",
                                 (m.model as NSString).utf8String!,
                                 m.usd, Int64(m.tokens.total), m.sessions))
                }
            }
            if let err = snap.cursorAPIError {
                print("  Cursor API error: \(err)")
            }
        }
        let gh = GitHubClient()
        for w in [TimeWindow.oneDay, TimeWindow.sevenDays] {
            if let stats = gh.fetch(window: w, forceRefresh: true) {
                print("=== GitHub \(w.label) (@\(stats.login)) ===")
                print("  commits=\(stats.commits) prs=\(stats.prsOpened) merged=\(stats.prsMerged) reviews=\(stats.prsReviewed) +\(stats.additions)/-\(stats.deletions)")
            }
        }
        semaphore.signal()
    }
    semaphore.wait()
    exit(0)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
