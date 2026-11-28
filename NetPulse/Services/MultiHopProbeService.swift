import Foundation

enum MultiHopProbeService {
    /// Yerel modem, bölgesel TR/ISS uçları ve yurt dışı EU sunucularını paralel ölçüp darboğazı katman bazında ayırır.
    static func runComparison(gatewayIP: String?) async -> MultiTargetDiagnosis {
        var targets: [(tier: HopTier, name: String, host: String, port: UInt16)] = []
        if let gw = gatewayIP?.trimmingCharacters(in: .whitespacesAndNewlines),
           (try? validatePrivateLANHost(gw)) != nil {
            targets.append((.localModem, "Ev Modemi (LAN)", gw, 80))
        }
        targets.append(contentsOf: [
            (.regionalTR, "Türk Telekom DNS (TR)", "195.175.39.39", 53),
            (.regionalTR, "Cloudflare Edge (TR/Anycast)", "1.1.1.1", 443),
            (.regionalTR, "Google Edge", "8.8.8.8", 443),
            (.internationalEU, "Riot / LoL EU Frankfurt", "185.40.65.1", 443),
            (.internationalEU, "AWS Frankfurt (EU)", "dynamodb.eu-central-1.amazonaws.com", 443),
            (.internationalEU, "Valve Steam EU", "store.steampowered.com", 443),
        ])

        let results: [MultiTargetHopResult] = await withTaskGroup(of: (Int, MultiTargetHopResult).self) { group in
            for (idx, item) in targets.enumerated() {
                group.addTask {
                    let probe = await LatencyProbeService.measureTCPLatency(
                        host: item.host,
                        port: item.port,
                        count: 3,
                        timeoutSec: 2.0
                    )
                    return (
                        idx,
                        MultiTargetHopResult(
                            tier: item.tier,
                            name: item.name,
                            host: item.host,
                            port: item.port,
                            reachable: probe.reachable,
                            avgMs: probe.avgMs,
                            jitterMs: probe.jitterMs,
                            lossPct: probe.lossPct
                        )
                    )
                }
            }
            var pairs: [(Int, MultiTargetHopResult)] = []
            for await p in group { pairs.append(p) }
            return pairs.sorted(by: { $0.0 < $1.0 }).map(\.1)
        }

        let evaluation = evaluate(results: results)
        return MultiTargetDiagnosis(
            timestamp: Date().timeIntervalSince1970,
            bottleneckLayer: evaluation.bottleneckLayer,
            verdict: evaluation.verdict,
            results: results
        )
    }

    static func evaluate(results: [MultiTargetHopResult]) -> (bottleneckLayer: String, verdict: String) {
        let local = results.filter { $0.tier == .localModem }
        let regional = results.filter { $0.tier == .regionalTR }
        let intl = results.filter { $0.tier == .internationalEU }

        let localBad = local.contains { !$0.reachable || $0.lossPct >= 5.0 || ($0.avgMs ?? 0) >= 30.0 }
        if localBad {
            let maxLocal = local.compactMap(\.avgMs).max()
            return (
                "Ev Ağı / Modem",
                maxLocal.map { String(format: "Sorun modem veya Wi-Fi katmanında (Yerel gecikme %.1f ms / paket kaybı).", $0) }
                    ?? "Modeme yerel ağ üzerinden erişilemiyor veya paket kaybı var."
            )
        }

        let regReach = regional.filter(\.reachable)
        let regAvg = regReach.isEmpty ? nil : regReach.compactMap(\.avgMs).reduce(0, +) / Double(regReach.count)
        let regLoss = regional.map(\.lossPct).max() ?? 0
        if regReach.isEmpty || regLoss >= 5.0 || (regAvg ?? 0) >= 80.0 {
            return (
                "ISS Bölgesel Hat",
                String(
                    format: "Modem sağlıklı ancak yurt içi ISS/bölgesel çıkışta gecikme veya kayıp var (Ort: %@ • Kayıp: %%%.0f).",
                    regAvg.map { String(format: "%.1f ms", $0) } ?? "Kesik",
                    regLoss
                )
            )
        }

        let intlReach = intl.filter(\.reachable)
        let intlAvg = intlReach.isEmpty ? nil : intlReach.compactMap(\.avgMs).reduce(0, +) / Double(intlReach.count)
        let intlLoss = intl.map(\.lossPct).max() ?? 0
        let euDelta = (intlAvg ?? 0) - (regAvg ?? 0)
        if intlReach.isEmpty || intlLoss >= 5.0 || euDelta >= 75.0 {
            return (
                "Yurt Dışı Çıkış / Peering",
                String(
                    format: "Yerel ve yurt içi hatlar temiz (TR ort. %.1f ms); sorun yalnızca yurt dışı/EU çıkışında (EU ort. %@).",
                    regAvg ?? 0,
                    intlAvg.map { String(format: "%.1f ms", $0) } ?? "Erişilemedi"
                )
            )
        }

        return (
            "Tüm Katmanlar Dengeli",
            String(
                format: "Modem, TR omurgası (%.1f ms) ve yurt dışı EU çıkışı (%.1f ms) arasında belirgin darboğaz görünmüyor.",
                regAvg ?? 0,
                intlAvg ?? 0
            )
        )
    }
}
