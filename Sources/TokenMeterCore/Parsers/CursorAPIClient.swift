import Foundation

public enum CursorAPIError: Error, LocalizedError, Sendable {
    case unauthorized
    case httpStatus(Int)
    case invalidResponse

    public var errorDescription: String? {
        switch self {
        case .unauthorized: "Cursor session token expired or invalid"
        case .httpStatus(let code): "Cursor API HTTP \(code)"
        case .invalidResponse: "Invalid Cursor API response"
        }
    }
}

public struct CursorAPIClient: Sendable {
    public init() {}

    public func fetchUsage(
        sessionToken: String,
        startDate: Date,
        endDate: Date,
        calendar: Calendar = .current
    ) async throws -> (
        daily: [String: (tokens: TokenCounts, usd: Double)],
        dailyByModel: [String: [String: (tokens: TokenCounts, usd: Double)]]
    ) {
        let startMs = String(Int64(startDate.timeIntervalSince1970 * 1000))
        let endMs = String(Int64(endDate.timeIntervalSince1970 * 1000))
        guard let url = URL(string: "https://cursor.com/api/dashboard/get-filtered-usage-events") else {
            throw CursorAPIError.invalidResponse
        }

        var daily: [String: (tokens: TokenCounts, usd: Double)] = [:]
        var dailyByModel: [String: [String: (tokens: TokenCounts, usd: Double)]] = [:]
        let pageSize = 500
        let maxPages = 10

        for page in 1...maxPages {
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.timeoutInterval = 15
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("WorkosCursorSessionToken=\(sessionToken)", forHTTPHeaderField: "Cookie")

            let body: [String: Any] = [
                "startDate": startMs,
                "endDate": endMs,
                "page": page,
                "pageSize": pageSize
            ]
            request.httpBody = try JSONSerialization.data(withJSONObject: body)

            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw CursorAPIError.invalidResponse
            }
            if http.statusCode == 401 || http.statusCode == 403 {
                throw CursorAPIError.unauthorized
            }
            guard (200...299).contains(http.statusCode) else {
                throw CursorAPIError.httpStatus(http.statusCode)
            }

            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw CursorAPIError.invalidResponse
            }

            let events = json["usageEventsDisplay"] as? [[String: Any]] ?? []
            for event in events {
                let tsDate: Date? = {
                    if let ms = event["timestamp"] as? Double {
                        return Date(timeIntervalSince1970: ms / 1000.0)
                    }
                    if let str = event["timestamp"] as? String {
                        if let ms = Double(str) {
                            return Date(timeIntervalSince1970: ms / 1000.0)
                        }
                        return DateFormatting.parseISO8601(str)
                    }
                    return nil
                }()
                guard let date = tsDate else { continue }
                let dayKey = DateFormatting.localDayKey(from: date, calendar: calendar)
                let model = event["model"] as? String
                let displayModel = PricingTable.displayModelName(model)

                var tokens = TokenCounts.zero
                var usd = 0.0

                if let tu = event["tokenUsage"] as? [String: Any] {
                    tokens = TokenCounts(
                        input: tu["inputTokens"] as? Int ?? 0,
                        output: tu["outputTokens"] as? Int ?? 0,
                        cacheWrite: tu["cacheWriteTokens"] as? Int ?? 0,
                        cacheRead: tu["cacheReadTokens"] as? Int ?? 0
                    )
                    if let cents = tu["totalCents"] as? Double, cents > 0 {
                        usd = cents / 100.0
                    } else if let centsInt = tu["totalCents"] as? Int, centsInt > 0 {
                        usd = Double(centsInt) / 100.0
                    } else {
                        usd = PricingTable.costUSD(model: model, tokens: tokens)
                    }
                } else if let reqCost = event["requestsCosts"] as? Double, reqCost > 0 {
                    usd = reqCost
                }

                var existing = daily[dayKey] ?? (.zero, 0.0)
                existing.tokens.add(tokens)
                existing.usd += usd
                daily[dayKey] = existing

                var dayModels = dailyByModel[dayKey] ?? [:]
                var mExisting = dayModels[displayModel] ?? (.zero, 0.0)
                mExisting.tokens.add(tokens)
                mExisting.usd += usd
                dayModels[displayModel] = mExisting
                dailyByModel[dayKey] = dayModels
            }

            let totalCount = json["totalUsageEventsCount"] as? Int ?? events.count
            if events.count < pageSize || page * pageSize >= totalCount {
                break
            }
        }

        return (daily, dailyByModel)
    }
}
