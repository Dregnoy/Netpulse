import AppIntents
import Foundation

struct CheckNetworkIntent: AppIntent {
    static var title: LocalizedStringResource = "İnterneti Kontrol Et"
    static var description = IntentDescription("Yerel modem ve internet gecikmesini ölçüp son sağlık skorunu bildirir.")
    static var openAppWhenRun: Bool = false

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let cached = AppGroupStore.loadSnapshot()
        let inet = await LatencyProbeService.measureTCPLatency(host: "1.1.1.1", port: 443, count: 2, timeoutSec: 2.0)
        if inet.reachable, let ms = inet.avgMs {
            return .result(
                dialog: IntentDialog("İnternet erişilebilir (\(Int(ms.rounded())) ms). Son sağlık skoru: \(cached.healthScore)/100 (\(cached.statusLabel)).")
            )
        }
        return .result(
            dialog: IntentDialog("Dikkat: İnternet şu an yanıtsız görünüyor. Son skor: \(cached.healthScore)/100.")
        )
    }
}

struct RefreshDslIntent: AppIntent {
    static var title: LocalizedStringResource = "DSL Hat Durumunu Oku"
    static var description = IntentDescription("Kayıtlı modemdeki son SNR ve CRC özetini gösterir.")
    static var openAppWhenRun: Bool = true

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let snap = AppGroupStore.loadSnapshot()
        if let snr = snap.snrDownDb {
            let rate = snap.crcRatePerMin.map { String(format: "%.1f/dk", $0) } ?? "—"
            return .result(
                dialog: IntentDialog("Son DSL verisi: SNR \(String(format: "%.1f", snr)) dB, CRC hızı \(rate).")
            )
        }
        if let rx = snap.opticalRxDbm {
            return .result(dialog: IntentDialog("Son Fiber ONT optik RX sinyali: \(String(format: "%.1f", rx)) dBm."))
        }
        return .result(dialog: IntentDialog("Henüz kayıtlı modem/ONT verisi yok; NetPulse açılıyor."))
    }
}

struct NetPulseShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: CheckNetworkIntent(),
            phrases: [
                "\(.applicationName) ile interneti kontrol et",
                "\(.applicationName) ağ durumunu söyle",
            ],
            shortTitle: "İnterneti Kontrol Et",
            systemImageName: "waveform.path.ecg"
        )
        AppShortcut(
            intent: RefreshDslIntent(),
            phrases: [
                "\(.applicationName) DSL durumunu oku",
                "\(.applicationName) hat sağlığını kontrol et",
            ],
            shortTitle: "DSL Hat Durumu",
            systemImageName: "antenna.radiowaves.left.and.right"
        )
    }
}
