import Charts
import SwiftUI
import TokenMeterCore

extension Provider {
    var color: Color {
        switch self {
        case .claude: Color(red: 0.851, green: 0.467, blue: 0.341) // #D97757
        case .agy: Color(red: 0.310, green: 0.557, blue: 0.969)    // #4F8EF7
        case .cursor: Color(red: 0.204, green: 0.827, blue: 0.600) // #34D399
        case .codex: Color(red: 0.918, green: 0.702, blue: 0.031)  // #EAB308
        case .pi: Color(red: 0.659, green: 0.333, blue: 0.969)     // #A855F7
        }
    }
}

enum ModelColors {
    private static let palette: [Color] = [
        Color(red: 0.961, green: 0.620, blue: 0.043), // #F59E0B
        Color(red: 0.388, green: 0.400, blue: 0.945), // #6366F1
        Color(red: 0.133, green: 0.827, blue: 0.933), // #22D3EE
        Color(red: 0.925, green: 0.286, blue: 0.600), // #EC4899
        Color(red: 0.063, green: 0.725, blue: 0.506), // #10B981
        Color(red: 0.659, green: 0.333, blue: 0.969)  // #A855F7
    ]

    static func color(for model: String) -> Color {
        let lower = model.lowercased()
        if lower == "other" { return Color(red: 0.580, green: 0.639, blue: 0.722) }           // #94A3B8
        if lower.contains("opus") { return Color(red: 0.851, green: 0.467, blue: 0.341) }     // #D97757
        if lower.contains("sonnet") { return Color(red: 0.984, green: 0.443, blue: 0.522) }   // #FB7185
        if lower.contains("haiku") { return Color(red: 0.925, green: 0.286, blue: 0.600) }    // #EC4899
        if lower.contains("compact") { return Color(red: 0.655, green: 0.545, blue: 0.980) }  // #A78BFA
        if lower.contains("flash") { return Color(red: 0.133, green: 0.827, blue: 0.933) }    // #22D3EE
        if lower.contains("gemini") {
            let idx = abs(lower.utf8.reduce(0) { ($0 &* 31) &+ Int($1) }) % 3
            let blues: [Color] = [
                Color(red: 0.310, green: 0.557, blue: 0.969), // #4F8EF7
                Color(red: 0.388, green: 0.400, blue: 0.945), // #6366F1
                Color(red: 0.133, green: 0.827, blue: 0.933)  // #22D3EE
            ]
            return blues[idx]
        }
        if lower.contains("grok") { return Color(red: 0.204, green: 0.827, blue: 0.600) }     // #34D399
        if lower.contains("qwen") { return Color(red: 0.078, green: 0.722, blue: 0.651) }     // #14B8A6
        if lower.contains("gpt") || lower.contains("codex") { return Color(red: 0.918, green: 0.702, blue: 0.031) } // #EAB308
        let hash = abs(lower.utf8.reduce(0) { ($0 &* 31) &+ Int($1) })
        return palette[hash % palette.count]
    }
}

enum Formatters {
    static func money(usd: Double, currency: Currency, rate: Double, compact: Bool = false) -> String {
        let val = usd * rate
        return formatConverted(val, currency: currency, compact: compact)
    }

    static func formatConverted(_ val: Double, currency: Currency, compact: Bool = false) -> String {
        if currency == .sek {
            if val >= 1_000_000 {
                return String(format: compact ? "%.1fM kr" : "%.2fM kr", val / 1_000_000)
            }
            if val >= 1_000 {
                if compact && val >= 100_000 {
                    return String(format: "%.0fk kr", val / 1_000)
                }
                return String(format: "%.1fk kr", val / 1_000)
            }
            if val >= 10 { return String(format: "%.0f kr", val) }
            return String(format: compact ? "%.1f kr" : "%.2f kr", val)
        }
        let sym = currency.shortSymbol
        if val >= 1_000_000 {
            return String(format: compact ? "%@%.1fM" : "%@%.2fM", sym, val / 1_000_000)
        }
        if val >= 1_000 {
            return String(format: "%@%.1fk", sym, val / 1_000)
        }
        if val >= 100 {
            return String(format: "%@%.1f", sym, val)
        }
        return String(format: "%@%.2f", sym, val)
    }

    static func exactMoney(usd: Double, currency: Currency, rate: Double) -> String {
        let val = usd * rate
        let nf = NumberFormatter()
        nf.numberStyle = .decimal
        nf.maximumFractionDigits = currency == .sek ? 0 : 2
        nf.minimumFractionDigits = currency == .sek ? 0 : 2
        let formatted = nf.string(from: NSNumber(value: val)) ?? String(format: "%.2f", val)
        return currency == .sek ? "\(formatted) kr" : "\(currency.shortSymbol)\(formatted)"
    }

    static func tokens(_ count: Int) -> String {
        let d = Double(count)
        if d >= 1_000_000_000 {
            return String(format: "%.2fB", d / 1_000_000_000)
        } else if d >= 1_000_000 {
            return String(format: "%.1fM", d / 1_000_000)
        } else if d >= 1_000 {
            return String(format: "%.1fK", d / 1_000)
        }
        return "\(count)"
    }

    static func lines(_ count: Int) -> String {
        let d = Double(count)
        if d >= 1_000_000 {
            return String(format: "%.1fM", d / 1_000_000)
        } else if d >= 1_000 {
            return String(format: "%.1fk", d / 1_000)
        }
        return "\(count)"
    }

    static func bucketLabel(for key: String, granularity: ChartGranularity, window: TimeWindow) -> String {
        if window == .oneDay { return "Today" }
        switch granularity {
        case .daily:
            guard let date = DateFormatting.date(fromDayKey: key) else { return "" }
            let df = DateFormatter()
            df.dateFormat = window == .sevenDays ? "EEE" : "d"
            return df.string(from: date)
        case .weekly:
            guard let date = DateFormatting.date(fromDayKey: key) else { return "" }
            let df = DateFormatter()
            df.dateFormat = "MMM d"
            return df.string(from: date)
        case .monthly:
            guard let date = DateFormatting.date(fromDayKey: "\(key)-15") else { return key }
            let df = DateFormatter()
            df.dateFormat = "MMM"
            return df.string(from: date)
        }
    }
}

struct WidgetView: View {
    @Bindable var store: UsageStore

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            header
            heroMetrics
            chartSection
            breakdownSection
            if store.showGitHub {
                if let gh = store.githubStats {
                    githubSection(gh)
                } else if store.isLoadingGitHub {
                    githubLoadingSection
                }
            }
            footer
        }
        .padding(16)
        .frame(width: 352)
        .background {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay {
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .strokeBorder(.white.opacity(0.14), lineWidth: 1)
                }
        }
        .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .gesture(
            DragGesture(minimumDistance: 4)
                .onChanged { _ in
                    store.onStartDrag?()
                }
        )
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.15)) {
                store.isHovering = hovering
            }
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            HStack(spacing: 5) {
                Image(systemName: "bolt.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                Text("TokenMeter")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.primary)
            }

            Spacer(minLength: 4)

            HStack(spacing: 1) {
                ForEach(TimeWindow.allCases) { window in
                    Button {
                        store.selectedWindow = window
                    } label: {
                        Text(window.label)
                            .font(.system(size: 9.5, weight: .semibold))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 3)
                            .background {
                                if store.selectedWindow == window {
                                    Capsule().fill(.primary.opacity(0.16))
                                }
                            }
                            .foregroundStyle(store.selectedWindow == window ? .primary : .secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(2)
            .background(Capsule().fill(.primary.opacity(0.06)))

            HStack(spacing: 2) {
                Button {
                    Task { await store.refresh() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 10.5, weight: .medium))
                        .rotationEffect(.degrees(store.isLoading ? 360 : 0))
                        .animation(
                            store.isLoading
                                ? .linear(duration: 0.8).repeatForever(autoreverses: false)
                                : .default,
                            value: store.isLoading
                        )
                        .frame(width: 18, height: 18)
                }
                .buttonStyle(.plain)
                .help("Refresh usage")

                if store.isHovering {
                    Button {
                        store.onOpenSettings?()
                    } label: {
                        Image(systemName: "gearshape")
                            .font(.system(size: 10.5, weight: .medium))
                            .frame(width: 18, height: 18)
                    }
                    .buttonStyle(.plain)
                    .help("Settings")
                }
            }
            .foregroundStyle(.secondary)
        }
    }

    private var heroMetrics: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 8) {
                Text(Formatters.money(usd: store.snapshot.totalUSD, currency: store.currency, rate: store.currentRate))
                    .font(.system(size: 26, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .foregroundStyle(.primary)
                    .help(Formatters.exactMoney(usd: store.snapshot.totalUSD, currency: store.currency, rate: store.currentRate))

                Spacer(minLength: 4)

                HStack(spacing: 1) {
                    ForEach(GroupBy.allCases) { mode in
                        Button {
                            store.groupBy = mode
                        } label: {
                            Text(mode.label)
                                .font(.system(size: 9.5, weight: .semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background {
                                    if store.groupBy == mode {
                                        Capsule().fill(.primary.opacity(0.16))
                                    }
                                }
                                .foregroundStyle(store.groupBy == mode ? .primary : .secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(2)
                .background(Capsule().fill(.primary.opacity(0.06)))
            }

            HStack(alignment: .center, spacing: 6) {
                Text("\(Formatters.tokens(store.snapshot.totalTokens)) tok")
                    .font(.system(size: 11.5, weight: .semibold))
                    .monospacedDigit()
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .foregroundStyle(.secondary)

                Text("\(store.snapshot.totalSessions) sessions")
                    .font(.system(size: 10.5, weight: .medium))
                    .monospacedDigit()
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(Capsule().fill(.primary.opacity(0.08)))
                    .foregroundStyle(.secondary)

                let hits = store.snapshot.totalLimitHits
                let breakdown = store.snapshot.providers
                    .map { "\($0.provider.displayName) \($0.limitHits)" }
                    .joined(separator: " · ")
                Text(hits == 1 ? "1 limit" : "\(hits) limits")
                    .font(.system(size: 10, weight: .medium))
                    .monospacedDigit()
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(Capsule().fill(hits > 0 ? Color.orange.opacity(0.18) : .primary.opacity(0.06)))
                    .foregroundStyle(hits > 0 ? Color.orange : Color.secondary)
                    .help("Rate/usage limit hits (\(store.selectedWindow.label)): \(breakdown)")

                Spacer(minLength: 4)

                HStack(spacing: 1) {
                    ForEach(ChartMetric.allCases) { metric in
                        Button {
                            store.selectedMetric = metric
                        } label: {
                            Text(metric == .usd ? store.currency.shortSymbol : metric.label)
                                .font(.system(size: 9.5, weight: .semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background {
                                    if store.selectedMetric == metric {
                                        Capsule().fill(.primary.opacity(0.16))
                                    }
                                }
                                .foregroundStyle(store.selectedMetric == metric ? .primary : .secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(2)
                .background(Capsule().fill(.primary.opacity(0.06)))
            }
        }
    }

    private var chartSection: some View {
        let keys = store.snapshot.chartBucketKeys
        let gran = store.snapshot.chartGranularity
        let strideStep: Int = {
            switch gran {
            case .daily: return store.selectedWindow == .sevenDays ? 1 : 6
            case .weekly: return 3
            case .monthly: return 1
            }
        }()
        let labeledKeys = Set(keys.enumerated().compactMap { idx, key in
            (idx % strideStep == 0 || idx == keys.count - 1) ? key : nil
        })

        return Group {
            if store.groupBy == .provider {
                Chart(store.snapshot.daily) { item in
                    let yVal: Double = store.selectedMetric == .usd
                        ? item.usd * store.currentRate
                        : Double(item.tokens.total)
                    BarMark(
                        x: .value("Bucket", item.dateKey),
                        y: .value(store.selectedMetric == .usd ? store.currency.rawValue : "Tokens", yVal)
                    )
                    .foregroundStyle(item.provider.color)
                    .cornerRadius(2)
                }
            } else {
                Chart(store.snapshot.dailyByModel) { item in
                    let yVal: Double = store.selectedMetric == .usd
                        ? item.usd * store.currentRate
                        : Double(item.tokens.total)
                    BarMark(
                        x: .value("Bucket", item.bucketKey),
                        y: .value(store.selectedMetric == .usd ? store.currency.rawValue : "Tokens", yVal)
                    )
                    .foregroundStyle(ModelColors.color(for: item.model))
                    .cornerRadius(2)
                }
            }
        }
        .chartLegend(.hidden)
        .chartYAxis {
            AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { value in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [2, 3]))
                    .foregroundStyle(.primary.opacity(0.1))
                AxisValueLabel {
                    if let d = value.as(Double.self) {
                        Text(store.selectedMetric == .usd
                             ? Formatters.formatConverted(d, currency: store.currency, compact: true)
                             : Formatters.tokens(Int(d)))
                            .font(.system(size: 9, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(.tertiary)
                    }
                }
            }
        }
        .chartXAxis {
            AxisMarks(values: keys) { value in
                if let key = value.as(String.self), labeledKeys.contains(key) {
                    AxisValueLabel {
                        Text(Formatters.bucketLabel(for: key, granularity: gran, window: store.selectedWindow))
                            .font(.system(size: 9, weight: .medium))
                            .foregroundStyle(.tertiary)
                    }
                }
            }
        }
        .frame(height: 92)
    }

    private var breakdownSection: some View {
        VStack(spacing: 6) {
            if store.groupBy == .provider {
                ForEach(store.snapshot.providers) { summary in
                    HStack(spacing: 8) {
                        Circle()
                            .fill(summary.provider.color)
                            .frame(width: 7, height: 7)

                        Text(summary.provider.displayName)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.primary)

                        if summary.provider == .cursor {
                            Text(summary.isEstimate ? "est" : "live")
                                .font(.system(size: 9, weight: .semibold))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Capsule().fill(.primary.opacity(0.08)))
                                .foregroundStyle(.secondary)
                        } else if summary.provider == .pi && summary.usd == 0 && summary.tokens.total > 0 {
                            Text("local")
                                .font(.system(size: 9, weight: .semibold))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Capsule().fill(.primary.opacity(0.08)))
                                .foregroundStyle(.secondary)
                        }

                        Spacer()

                        Text("\(summary.sessions)s")
                            .font(.system(size: 11, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(.tertiary)
                            .frame(width: 38, alignment: .trailing)

                        Text(Formatters.tokens(summary.tokens.total))
                            .font(.system(size: 11, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .frame(width: 54, alignment: .trailing)

                        Text(Formatters.money(usd: summary.usd, currency: store.currency, rate: store.currentRate, compact: true))
                            .font(.system(size: 12, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(.primary)
                            .frame(width: 68, alignment: .trailing)
                    }
                }
            } else {
                ForEach(store.snapshot.models) { summary in
                    HStack(spacing: 6) {
                        Circle()
                            .fill(ModelColors.color(for: summary.model))
                            .frame(width: 7, height: 7)

                        Text(summary.model)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)

                        Spacer(minLength: 4)

                        Text("\(summary.sessions)s")
                            .font(.system(size: 11, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(.tertiary)
                            .frame(width: 30, alignment: .trailing)

                        Text(Formatters.tokens(summary.tokens.total))
                            .font(.system(size: 11, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .frame(width: 48, alignment: .trailing)

                        Text(Formatters.money(usd: summary.usd, currency: store.currency, rate: store.currentRate, compact: true))
                            .font(.system(size: 11.5, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(.primary)
                            .frame(width: 60, alignment: .trailing)
                    }
                }
            }
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 10)
        .background {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(.primary.opacity(0.045))
        }
    }

    private func githubSection(_ gh: GitHubStats) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "chevron.left.forwardslash.chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                Text("GitHub · \(gh.window.label)")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.primary)

                if store.isLoadingGitHub && gh.window != store.selectedWindow {
                    ProgressView()
                        .controlSize(.mini)
                        .scaleEffect(0.75)
                }

                Spacer()

                HStack(spacing: 6) {
                    Text("+\(Formatters.lines(gh.additions))")
                        .foregroundStyle(Color(red: 0.204, green: 0.827, blue: 0.600))
                    Text("-\(Formatters.lines(gh.deletions))")
                        .foregroundStyle(Color(red: 0.973, green: 0.443, blue: 0.443))
                }
                .font(.system(size: 10.5, weight: .semibold))
                .monospacedDigit()
            }

            HStack(spacing: 0) {
                githubStatCell(value: gh.commits, label: "commits")
                githubStatCell(value: gh.prsOpened, label: "PRs")
                githubStatCell(value: gh.prsMerged, label: "merged")
                githubStatCell(value: gh.prsReviewed, label: "reviews")
            }
        }
        .padding(.vertical, 7)
        .padding(.horizontal, 10)
        .background {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(.primary.opacity(0.045))
        }
    }

    private func githubStatCell(value: Int, label: String) -> some View {
        VStack(spacing: 1) {
            Text("\(value)")
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.primary)
            Text(label)
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity)
    }

    private var githubLoadingSection: some View {
        HStack(spacing: 6) {
            Image(systemName: "chevron.left.forwardslash.chevron.right")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
            Text("GitHub · \(store.selectedWindow.label)")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.secondary)
            Spacer()
            ProgressView()
                .controlSize(.mini)
                .scaleEffect(0.75)
        }
        .padding(.vertical, 7)
        .padding(.horizontal, 10)
        .background {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(.primary.opacity(0.045))
        }
    }

    private var footer: some View {
        let combined = store.snapshot.combinedTokenCounts
        return HStack(spacing: 6) {
            Text("in \(Formatters.tokens(combined.input)) · out \(Formatters.tokens(combined.output)) · cache \(Formatters.tokens(combined.cacheRead + combined.cacheWrite))")
                .font(.system(size: 10))
                .monospacedDigit()
                .foregroundStyle(.tertiary)
                .lineLimit(1)

            Spacer()

            if let err = store.snapshot.cursorAPIError {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(.yellow)
                    .help(err)
            }

            Text(store.snapshot.generatedAt, style: .time)
                .font(.system(size: 10))
                .monospacedDigit()
                .foregroundStyle(.tertiary)
        }
    }
}
