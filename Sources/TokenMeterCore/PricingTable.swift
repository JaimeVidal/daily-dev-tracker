import Foundation

public struct ModelPricing: Sendable, Equatable {
    public let inputPerM: Double
    public let outputPerM: Double
    public let cacheWritePerM: Double
    public let cacheReadPerM: Double

    public init(inputPerM: Double, outputPerM: Double, cacheWritePerM: Double, cacheReadPerM: Double) {
        self.inputPerM = inputPerM
        self.outputPerM = outputPerM
        self.cacheWritePerM = cacheWritePerM
        self.cacheReadPerM = cacheReadPerM
    }
}

public enum PricingTable {
    public static let claudeOpusNew = ModelPricing(inputPerM: 5.0, outputPerM: 25.0, cacheWritePerM: 6.25, cacheReadPerM: 0.50)
    public static let claudeOpusLegacy = ModelPricing(inputPerM: 15.0, outputPerM: 75.0, cacheWritePerM: 18.75, cacheReadPerM: 1.50)
    public static let claudeSonnet = ModelPricing(inputPerM: 3.0, outputPerM: 15.0, cacheWritePerM: 3.75, cacheReadPerM: 0.30)
    public static let claudeHaiku = ModelPricing(inputPerM: 1.0, outputPerM: 5.0, cacheWritePerM: 1.25, cacheReadPerM: 0.10)

    public static let geminiFlash = ModelPricing(inputPerM: 0.30, outputPerM: 2.50, cacheWritePerM: 0.30, cacheReadPerM: 0.075)
    public static let geminiPro = ModelPricing(inputPerM: 1.25, outputPerM: 10.0, cacheWritePerM: 1.25, cacheReadPerM: 0.3125)

    public static let grok = ModelPricing(inputPerM: 3.0, outputPerM: 15.0, cacheWritePerM: 3.0, cacheReadPerM: 0.75)
    public static let openAI = ModelPricing(inputPerM: 2.50, outputPerM: 10.0, cacheWritePerM: 2.50, cacheReadPerM: 0.625)
    public static let fallback = ModelPricing(inputPerM: 3.0, outputPerM: 15.0, cacheWritePerM: 3.75, cacheReadPerM: 0.30)

    public static func pricing(for model: String?) -> ModelPricing {
        guard let raw = model?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !raw.isEmpty else {
            return fallback
        }

        // Anthropic Claude
        if raw.contains("opus") {
            if raw == "claude-opus-4" || raw.contains("opus-4-0") || raw.contains("opus-4-1") || raw.contains("opus-4.0") || raw.contains("opus-4.1") {
                return claudeOpusLegacy
            }
            return claudeOpusNew
        }
        if raw.contains("haiku") {
            return claudeHaiku
        }
        if raw.contains("sonnet") || raw.contains("claude") {
            return claudeSonnet
        }

        // Google Gemini
        if raw.contains("gemini") {
            if raw.contains("flash") || raw.contains("lite") || raw.contains("-mini") {
                return geminiFlash
            }
            return geminiPro
        }

        // xAI Grok
        if raw.contains("grok") {
            return grok
        }

        // OpenAI / Codex
        if raw.contains("gpt") || raw.contains("codex") || raw.hasPrefix("o1") || raw.hasPrefix("o3") || raw.hasPrefix("o4") {
            return openAI
        }

        return fallback
    }

    public static func costUSD(model: String?, tokens: TokenCounts) -> Double {
        let p = pricing(for: model)
        let inputCost = (Double(tokens.input) / 1_000_000.0) * p.inputPerM
        let outputCost = (Double(tokens.output) / 1_000_000.0) * p.outputPerM
        let cacheWriteCost = (Double(tokens.cacheWrite) / 1_000_000.0) * p.cacheWritePerM
        let cacheReadCost = (Double(tokens.cacheRead) / 1_000_000.0) * p.cacheReadPerM
        return inputCost + outputCost + cacheWriteCost + cacheReadCost
    }

    public static func displayModelName(_ raw: String?) -> String {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return "Unknown"
        }
        let lower = trimmed.lowercased()
        if lower == "gemini-compact" { return "Gemini Compact" }

        // Strip org prefix (e.g. "mlx-community/") and tag suffix (e.g. ":UD-IQ4_XS")
        var cleaned = trimmed
        if let slashIdx = cleaned.firstIndex(of: "/") {
            cleaned = String(cleaned[cleaned.index(after: slashIdx)...])
        }
        if let colonIdx = cleaned.firstIndex(of: ":") {
            cleaned = String(cleaned[..<colonIdx])
        }
        for suffix in ["-GGUF", "-gguf", "-4bit", "-8bit"] {
            if cleaned.hasSuffix(suffix) {
                cleaned = String(cleaned.dropLast(suffix.count))
            }
        }

        let cleanedLower = cleaned.lowercased()
        let effortTokens: Set<String> = ["high", "medium", "low", "tiered", "preview", "latest", "thinking"]

        // Claude: claude-<family>-<major>[-<minor>][-<date>] -> "<Family> <major>.<minor>"
        if cleanedLower.hasPrefix("claude-") {
            let parts = cleaned.split(separator: "-").map(String.init)
            if parts.count >= 2 {
                let family = parts[1].capitalized
                let rest = parts.dropFirst(2).filter { !effortTokens.contains($0.lowercased()) && $0.count < 8 }
                if rest.count >= 2, Int(rest[0]) != nil, Int(rest[1]) != nil {
                    return "\(family) \(rest[0]).\(rest[1])"
                } else if let first = rest.first {
                    return "\(family) \(first)"
                }
                return family
            }
        }

        // Gemini: gemini-<ver>-<variant>... -> "Gemini <ver> <Variant>"
        if cleanedLower.hasPrefix("gemini-") {
            let parts = cleaned.split(separator: "-").map(String.init)
            let filtered = parts.dropFirst().filter { !effortTokens.contains($0.lowercased()) }
            if !filtered.isEmpty {
                let formatted = filtered.map { token -> String in
                    token.first?.isNumber == true ? token : token.capitalized
                }
                return "Gemini " + formatted.joined(separator: " ")
            }
            return "Gemini"
        }

        // GPT: gpt-5-codex -> "GPT-5 Codex"
        if cleanedLower.hasPrefix("gpt-") {
            let rest = String(cleaned.dropFirst(4))
            let parts = rest.split(separator: "-").map(String.init)
            if let first = parts.first {
                let tail = parts.dropFirst().filter { !effortTokens.contains($0.lowercased()) }.map(\.capitalized)
                return tail.isEmpty ? "GPT-\(first)" : "GPT-\(first) " + tail.joined(separator: " ")
            }
            return "GPT"
        }

        // Grok: grok-4 -> "Grok 4"
        if cleanedLower.hasPrefix("grok-") {
            let rest = String(cleaned.dropFirst(5))
            return "Grok \(rest)"
        }

        return cleaned.isEmpty ? trimmed : cleaned
    }

    public static func isLocalModel(provider: String?, model: String?) -> Bool {
        let localProviders: Set<String> = ["ollama", "lmstudio", "local", "mlx", "llamacpp", "llama.cpp", "vllm"]
        if let p = provider?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           localProviders.contains(p) {
            return true
        }
        if let m = model?.lowercased() {
            if m.contains("mlx-community/") || m.contains("unsloth/") || m.contains("gguf") || m.contains("-4bit") || m.contains("-8bit") {
                return true
            }
        }
        return false
    }
}
