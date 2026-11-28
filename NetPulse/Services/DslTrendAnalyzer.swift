import Foundation

enum DslTrendAnalyzer {
    /// Son N dakikalık DSL örneklerinden ΔCRC/dakika hızını ve SNR düşüş trendini analiz edip kopma uyarısı üretir.
    static func analyze(samples: [DslTrendSample], windowMinutes: Int = 30) -> DslTrendSummary {
        guard !samples.isEmpty else {
            return DslTrendSummary(
                sampleCount: 0,
                windowMinutes: windowMinutes,
                crcDeltaTotal: 0,
                crcPerMinute: 0,
                snrDropDb: 0,
                earlyWarning: nil,
                isCriticalTrend: false
            )
        }

        let sorted = samples.sorted { $0.timestamp < $1.timestamp }
        let latestTs = sorted.last?.timestamp ?? 0
        let cutoff = latestTs - Double(windowMinutes) * 60.0
        let windowed = sorted.filter { $0.timestamp >= cutoff }

        guard windowed.count >= 2 else {
            return DslTrendSummary(
                sampleCount: windowed.count,
                windowMinutes: windowMinutes,
                crcDeltaTotal: 0,
                crcPerMinute: 0,
                snrDropDb: 0,
                earlyWarning: nil,
                isCriticalTrend: false
            )
        }

        // Pozitif CRC artışlarını topla (modem reboot/sıfırlamasında sayaç düşerse negatif farkı atla)
        var crcDelta = 0
        for i in 1..<windowed.count {
            if let prev = windowed[i - 1].crcErrors, let curr = windowed[i].crcErrors, curr >= prev {
                crcDelta += (curr - prev)
            }
        }

        let firstTs = windowed.first?.timestamp ?? latestTs
        let elapsedMin = max(1.0, (latestTs - firstTs) / 60.0)
        let crcPerMin = ((Double(crcDelta) / elapsedMin) * 10).rounded() / 10

        let snrs = windowed.compactMap(\.snrDownDb)
        let snrDrop: Double
        if let firstSnr = snrs.first, let minSnr = snrs.min(), firstSnr > minSnr {
            snrDrop = ((firstSnr - minSnr) * 10).rounded() / 10
        } else {
            snrDrop = 0
        }

        let isCritical = crcDelta >= 500 || crcPerMin >= 25.0
        let warning: String?
        if isCritical {
            warning = String(
                format: "Son %d dakikada %d yeni CRC hatası (%.1f/dk) oluştu; hat kopmak üzere olabilir.",
                Int(elapsedMin.rounded()),
                crcDelta,
                crcPerMin
            )
        } else if snrDrop >= 2.5 || crcPerMin >= 5.0 {
            warning = String(
                format: "Son %d dakikada SNR %.1f dB düştü (CRC artışı: %.1f/dk); hat gürültüsü artıyor.",
                Int(elapsedMin.rounded()),
                snrDrop,
                crcPerMin
            )
        } else {
            warning = nil
        }

        return DslTrendSummary(
            sampleCount: windowed.count,
            windowMinutes: windowMinutes,
            crcDeltaTotal: crcDelta,
            crcPerMinute: crcPerMin,
            snrDropDb: snrDrop,
            earlyWarning: warning,
            isCriticalTrend: isCritical
        )
    }
}
