import Foundation

public enum ExchangeRateService {
    public static func defaultRates() -> [String: Double] {
        var map: [String: Double] = [:]
        for c in Currency.allCases {
            map[c.rawValue] = c.fallbackRateFromUSD
        }
        return map
    }

    public static func convert(usd: Double, to currency: Currency, rates: [String: Double]) -> Double {
        let rate = rates[currency.rawValue] ?? currency.fallbackRateFromUSD
        return usd * rate
    }

    public static func fetchRates() async -> [String: Double]? {
        guard let url = URL(string: "https://api.frankfurter.app/latest?from=USD&to=SEK,EUR,GBP") else {
            return nil
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let ratesObj = json["rates"] as? [String: Any] else {
            return nil
        }

        var merged = defaultRates()
        for (key, value) in ratesObj {
            if let d = value as? Double, d > 0 {
                merged[key] = d
            } else if let n = value as? NSNumber, n.doubleValue > 0 {
                merged[key] = n.doubleValue
            }
        }
        merged["USD"] = 1.0
        return merged
    }
}
