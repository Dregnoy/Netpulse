import ActivityKit
import Foundation
import SwiftUI
import WidgetKit
#if canImport(UIKit)
import UIKit
#endif

enum AppTab: Hashable {
    case summary
    case tools
    case reports
}

enum ToolsSubTab: String, CaseIterable, Identifiable {
    case modem = "Modem"
    case dns = "DNS & DoH"
    case bloat = "Bufferbloat"
    case peering = "Peering"

    var id: String { rawValue }
}

@MainActor
final class AppViewModel: ObservableObject {
    @Published var selectedTab: AppTab = .summary
    @Published var selectedTool: ToolsSubTab = .modem

    @Published var pathSnapshot: NetworkPathSnapshot = .empty
    @Published var history: [TelemetrySample] = []
    @Published var diagnosis: DiagnosisReport?
    @Published var pinnedDeepDiagnosis: DiagnosisReport?
    @Published var upnpInfo: UpnpRouterInfo = UpnpRouterInfo()
    @Published var modemState: ModemState = ModemState()

    @Published var dnsBenchmark: DnsBenchmarkSummary?
    @Published var dohProfileURL: URL?
    @Published var dohProfileName: String?

    @Published var bufferbloat: BufferbloatResult?
    @Published var peeringProfile: PeeringProfile = .oyun
    @Published var peeringReport: PeeringReport?
    @Published var multiTargetDiag: MultiTargetDiagnosis?

    @Published var incidents: [IncidentRecord] = []
    @Published var heatmap24h: [HourlyBucket] = []
    @Published var summary7d: SevenDaySummary = SevenDaySummary()
    @Published var reportFileURL: URL?

    // Modem formu ve durumlar
    @Published var modemVendorInput: ModemVendor = .auto
    @Published var modemHostInput: String = ""
    @Published var modemUserInput: String = "admin"
    @Published var modemPassInput: String = ""
    @Published var modemSaveFeedback: String?
    @Published var modemSaveSuccess: Bool = false
    @Published var dslTrendSamples: [DslTrendSample] = []
    @Published var dslTrendSummary: DslTrendSummary?

    @Published var isDiagnosing: Bool = false
    @Published var isSavingModem: Bool = false
    @Published var isReadingDsl: Bool = false
    @Published var isRunningDns: Bool = false
    @Published var isRunningBloat: Bool = false
    @Published var isRunningPeering: Bool = false
    @Published var isRunningMultiTarget: Bool = false
    @Published var notificationsEnabled: Bool = UserDefaults.standard.bool(forKey: "np_notifications_enabled")
    @Published var companionHostInput: String = UserDefaults.standard.string(forKey: "np_companion_host") ?? ""
    @Published var companionPortInput: Int = (UserDefaults.standard.object(forKey: "np_companion_port") as? Int) ?? 8766
    @Published var companionTokenInput: String = UserDefaults.standard.string(forKey: "np_companion_token") ?? ""
    @Published var companionSnapshot: CompanionSnapshot?
    @Published var companionError: String?
    @Published var isSyncingCompanion: Bool = false
    @Published var statusBanner: (text: String, isError: Bool)?

    @Published var pendingConfirm: RecommendedAction?

    private let pathService = NetworkPathService()
    private let upnpService = UpnpWanService()
    private let modemClient = AirTiesModemClient()
    private let companionService = CompanionSyncService()
    private let vault = KeychainVault()
    private let storage = StorageService()

    private var monitorTask: Task<Void, Never>?
    private var tickCounter = 0
    private var hasAutoReadDsl = false
    private var hasRegisteredBgTask = false

    var activeDiagnosis: DiagnosisReport? {
        pinnedDeepDiagnosis ?? diagnosis
    }

    var effectiveGatewayIP: String? {
        if let saved = modemState.savedHost, !saved.isEmpty {
            return saved
        }
        return pathSnapshot.inferredGatewayIP
    }

    func startMonitoring() {
        pathService.start { [weak self] snap in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.pathSnapshot = snap
                if self.modemHostInput.isEmpty, let gw = snap.inferredGatewayIP {
                    self.modemHostInput = gw
                }
            }
        }

        loadModemMetadata()
        guard monitorTask == nil else { return }

        monitorTask = Task { [weak self] in
            guard let self else { return }
            self.history = await self.storage.recentSamples(limit: 120)
            self.dslTrendSamples = await self.storage.recentDslSamples(limit: 60)
            self.dslTrendSummary = DslTrendAnalyzer.analyze(samples: self.dslTrendSamples)
            await self.refreshReportsData()
            await self.collectTick(pingCount: 2, refreshUpnp: true, pinDeep: false)

            if !self.hasAutoReadDsl, self.vault.metadata().saved {
                self.hasAutoReadDsl = true
                await self.refreshDslStats(silent: true)
            }

            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(2500))
                guard !Task.isCancelled else { break }
                self.tickCounter += 1
                let refreshUpnp = self.tickCounter % 6 == 0
                await self.collectTick(pingCount: 2, refreshUpnp: refreshUpnp, pinDeep: false)
                if self.tickCounter % 12 == 0, self.vault.metadata().saved {
                    await self.refreshDslStats(silent: true)
                }
                if self.tickCounter % 4 == 0 {
                    await self.refreshReportsData()
                }
            }
        }
    }

    func stopMonitoring() {
        monitorTask?.cancel()
        monitorTask = nil
        pathService.stop()
    }

    func loadModemMetadata() {
        let meta = vault.metadata()
        modemState = ModemState(
            credentialsSaved: meta.saved,
            vendor: meta.vendor,
            savedHost: meta.host,
            savedUsername: meta.username,
            dslStats: modemState.dslStats
        )
        modemVendorInput = meta.vendor
        if let host = meta.host, !host.isEmpty {
            modemHostInput = host
        } else if modemHostInput.isEmpty, let gw = pathSnapshot.inferredGatewayIP {
            modemHostInput = gw
        }
        if let user = meta.username, !user.isEmpty {
            modemUserInput = user
        }
    }

    func runDeepDiagnose() async {
        guard !isDiagnosing else { return }
        isDiagnosing = true
        defer { isDiagnosing = false }
        await collectTick(pingCount: 5, refreshUpnp: true, pinDeep: true)
        await refreshReportsData()
        showToast("3 katman derin teşhis güncellendi.", isError: false)
    }

    func clearPinnedDiagnosis() {
        pinnedDeepDiagnosis = nil
    }

    func collectTick(pingCount: Int, refreshUpnp: Bool, pinDeep: Bool) async {
        let snap = pathService.currentSnapshot()
        pathSnapshot = snap
        if modemHostInput.isEmpty, let gw = snap.inferredGatewayIP {
            modemHostInput = gw
        }

        let gwTarget = effectiveGatewayIP
        async let gwProbeTask = probeGatewayIfNeeded(gwTarget: gwTarget, path: snap, count: pingCount)
        async let inetProbeTask = LatencyProbeService.measureTCPLatency(host: "1.1.1.1", port: 443, count: pingCount, timeoutSec: 2.0)
        async let dnsMsTask = DnsProbeService.queryDnsUDP(serverIP: "1.1.1.1", domain: "cloudflare.com", timeoutSec: 2.0)

        let gwProbe = await gwProbeTask
        let inetProbe = await inetProbeTask
        let dnsMs = await dnsMsTask

        if refreshUpnp && (snap.connectionType == .wifi || snap.connectionType == .wired), let gw = gwTarget {
            upnpInfo = await upnpService.sample(gatewayIP: gw)
        }

        let sample = TelemetrySample(
            timestamp: Date().timeIntervalSince1970,
            gateway: gwProbe,
            internet: inetProbe,
            dnsMs: dnsMs,
            pathType: snap.connectionType
        )

        let report = DiagnosisEngine.analyze(
            sample: sample,
            path: snap,
            history: history,
            bufferbloat: bufferbloat,
            upnpInfo: upnpInfo,
            modemState: modemState,
            dslTrend: dslTrendSummary
        )

        history.append(sample)
        if history.count > 180 {
            history.removeFirst(history.count - 180)
        }
        diagnosis = report
        if pinDeep {
            pinnedDeepDiagnosis = report
        }

        await storage.recordTick(sample: sample, diagnosis: report)
    }

    func refreshUpnpNow() async {
        guard let gw = effectiveGatewayIP else {
            showToast("Yerel ağ geçidi bulunamadı (Wi-Fi bağlı mı?).", isError: true)
            return
        }
        upnpInfo = await upnpService.sample(gatewayIP: gw)
        showToast("Modem UPnP WAN bilgisi yenilendi.", isError: false)
    }

    func saveModemCredentials() async {
        guard !isSavingModem else { return }
        let candidateHost = modemHostInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? (effectiveGatewayIP ?? "192.168.2.1")
            : modemHostInput.trimmingCharacters(in: .whitespacesAndNewlines)
        modemHostInput = candidateHost

        let cleanHost: String
        do {
            cleanHost = try validatePrivateLANHost(candidateHost)
        } catch {
            modemSaveFeedback = error.localizedDescription
            modemSaveSuccess = false
            return
        }

        let user = modemUserInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "admin"
            : modemUserInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let pwd = modemPassInput

        isSavingModem = true
        modemSaveFeedback = nil
        defer { isSavingModem = false }

        let (detectedVendor, stats) = await ModemClientRegistry.detectAndRead(
            host: cleanHost,
            username: user,
            password: pwd,
            preferredVendor: modemVendorInput
        )
        guard stats.connected else {
            modemSaveFeedback = stats.error ?? "Modem girişi doğrulanamadı."
            modemSaveSuccess = false
            showToast(modemSaveFeedback ?? "Modem hatası", isError: true)
            return
        }

        do {
            try vault.save(host: cleanHost, username: user, password: pwd, vendor: detectedVendor)
        } catch {
            modemSaveFeedback = error.localizedDescription
            modemSaveSuccess = false
            return
        }

        modemPassInput = ""
        modemSaveFeedback = nil
        modemSaveSuccess = true
        modemVendorInput = detectedVendor
        modemState = ModemState(
            credentialsSaved: true,
            vendor: detectedVendor,
            savedHost: cleanHost,
            savedUsername: user,
            dslStats: stats
        )
        await storage.recordDslSample(stats)
        dslTrendSamples = await storage.recentDslSamples(limit: 60)
        dslTrendSummary = DslTrendAnalyzer.analyze(samples: dslTrendSamples)
        recomputeDiagnosisWithCurrentState()
        showToast("\(detectedVendor.title) iOS Keychain'e kaydedildi ve hat okundu.", isError: false)
    }

    func deleteModemCredentials() {
        _ = vault.delete()
        modemSaveFeedback = nil
        modemSaveSuccess = false
        modemState = ModemState(credentialsSaved: false, vendor: .auto, savedHost: nil, savedUsername: nil, dslStats: nil)
        recomputeDiagnosisWithCurrentState()
        showToast("Kayıtlı modem şifresi Keychain'den silindi.", isError: false)
    }

    func refreshDslStats(silent: Bool = false) async {
        guard !isReadingDsl else { return }
        guard let creds = vault.load() else {
            if !silent {
                modemSaveFeedback = "Önce modem giriş bilgilerini kaydedin."
                modemSaveSuccess = false
            }
            return
        }
        isReadingDsl = true
        defer { isReadingDsl = false }

        let activeVendor = creds.vendor ?? modemState.vendor
        let stats = await ModemClientRegistry.client(for: activeVendor).readDslStats(
            host: creds.host,
            username: creds.username,
            password: creds.password
        )
        modemState = ModemState(
            credentialsSaved: true,
            vendor: activeVendor,
            savedHost: creds.host,
            savedUsername: creds.username,
            dslStats: stats
        )
        if stats.connected {
            await storage.recordDslSample(stats)
            dslTrendSamples = await storage.recentDslSamples(limit: 60)
            dslTrendSummary = DslTrendAnalyzer.analyze(samples: dslTrendSamples)
        }
        recomputeDiagnosisWithCurrentState()

        if !silent {
            if stats.connected {
                modemSaveFeedback = nil
                showToast("Fiziksel DSL değerleri güncellendi.", isError: false)
            } else {
                modemSaveFeedback = stats.error
                modemSaveSuccess = false
                showToast(stats.error ?? "DSL okunamadı.", isError: true)
            }
        }
    }

    func triggerAction(_ action: RecommendedAction, confirmed: Bool = false) {
        if action.requiresConfirmation && !confirmed {
            pendingConfirm = action
            return
        }

        Task {
            switch action.actionID {
            case .modemReconnectWAN:
                let gw = effectiveGatewayIP
                let res = await upnpService.reconnectWAN(gatewayIP: gw, confirmed: confirmed)
                showToast(res.message, isError: !res.ok)
                if res.ok {
                    upnpInfo = await upnpService.sample(gatewayIP: gw)
                }
            case .modemReboot:
                guard let creds = vault.load() else {
                    selectedTab = .tools
                    selectedTool = .modem
                    showToast("Modemi yeniden başlatmak için önce giriş bilgilerini kaydedin.", isError: true)
                    return
                }
                let cli = ModemClientRegistry.client(for: creds.vendor ?? modemState.vendor)
                let res = await cli.rebootModem(
                    host: creds.host,
                    username: creds.username,
                    password: creds.password,
                    confirmed: confirmed
                )
                showToast(res.message, isError: !res.ok)
                if res.ok {
                    await runRebootLiveActivity()
                }
            case .runDnsTest:
                selectedTab = .tools
                selectedTool = .dns
                await runDnsBenchmark()
            case .runBufferbloat:
                selectedTab = .tools
                selectedTool = .bloat
                await runBufferbloat()
            }
        }
    }

    func runDnsBenchmark() async {
        guard !isRunningDns else { return }
        isRunningDns = true
        defer { isRunningDns = false }
        let res = await DnsProbeService.benchmarkAll()
        dnsBenchmark = res
        if let best = res.fastestProvider {
            prepareDoHProfile(for: best)
            showToast("En hızlı DNS: \(best.name) (\(String(format: "%.1f", best.avgMs ?? 0)) ms)", isError: false)
        } else {
            showToast("DNS testi tamamlandı.", isError: false)
        }
    }

    func prepareDoHProfile(for provider: DnsProviderResult) {
        guard let doh = provider.dohURL else { return }
        let xml = DnsProbeService.generateDoHMobileConfig(
            providerName: provider.name,
            primaryIP: provider.primaryIP,
            secondaryIP: provider.secondaryIP,
            dohURL: doh
        )
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("NetPulse_\(provider.id)_DoH.mobileconfig")
        if (try? xml.write(to: url, atomically: true, encoding: .utf8)) != nil {
            dohProfileURL = url
            dohProfileName = provider.name
        }
    }

    func runBufferbloat() async {
        guard !isRunningBloat else { return }
        isRunningBloat = true
        defer { isRunningBloat = false }
        let activity = startLiveActivity(
            kind: "bufferbloat",
            phaseTitle: "Bufferbloat Testi",
            detail: "Yük altında gecikme ölçülüyor...",
            remainingSeconds: 12
        )
        let res = await BufferbloatService.runTest()
        bufferbloat = res
        recomputeDiagnosisWithCurrentState()
        await endLiveActivity(
            activity,
            phaseTitle: "Bufferbloat: Not \(res.grade)",
            detail: res.summary,
            isCompleted: true
        )
        showToast("Bufferbloat testi tamamlandı (Not: \(res.grade)).", isError: res.error != nil)
    }

    func runPeering() async {
        guard !isRunningPeering else { return }
        isRunningPeering = true
        defer { isRunningPeering = false }
        let res = await LatencyProbeService.runPeeringTest(profile: peeringProfile)
        peeringReport = res
        showToast("Peering testi tamamlandı.", isError: false)
    }

    func runMultiTargetComparison() async {
        guard !isRunningMultiTarget else { return }
        isRunningMultiTarget = true
        defer { isRunningMultiTarget = false }
        let res = await MultiHopProbeService.runComparison(gatewayIP: effectiveGatewayIP)
        multiTargetDiag = res
        showToast("Katman analizi: \(res.bottleneckLayer)", isError: false)
    }

    func refreshReportsData() async {
        incidents = await storage.recentIncidents(limit: 25, days: 7)
        heatmap24h = await storage.hourlyHeatmap(hours: 24)
        summary7d = await storage.sevenDaySummary()
    }

    func prepareEvidenceReportFile() -> URL? {
        let generated = ReportGenerator.generateHTMLReport(
            path: pathSnapshot,
            sample: history.last,
            diagnosis: activeDiagnosis,
            upnpInfo: upnpInfo,
            modemState: modemState,
            bufferbloat: bufferbloat,
            sevenDay: summary7d,
            incidents: incidents
        )
        reportFileURL = generated.fileURL
        return generated.fileURL
    }

    func copySupportSummary() {
        let txt = ReportGenerator.buildSupportSummaryText(
            path: pathSnapshot,
            sample: history.last,
            diagnosis: activeDiagnosis,
            upnpInfo: upnpInfo,
            modemState: modemState,
            sevenDay: summary7d
        )
        #if canImport(UIKit)
        UIPasteboard.general.string = txt
        #endif
        showToast("ISS destek özet metni panoya kopyalandı.", isError: false)
    }

    private func probeGatewayIfNeeded(gwTarget: String?, path: NetworkPathSnapshot, count: Int) async -> ProbeMetrics {
        guard let gw = gwTarget, path.connectionType == .wifi || path.connectionType == .wired else {
            return ProbeMetrics.unreachable(gwTarget ?? "—", sent: 0)
        }
        return await LatencyProbeService.measureTCPLatency(host: gw, port: 80, count: count, timeoutSec: 1.5)
    }

    private func recomputeDiagnosisWithCurrentState() {
        guard let last = history.last else { return }
        let updated = DiagnosisEngine.analyze(
            sample: last,
            path: pathSnapshot,
            history: Array(history.dropLast()),
            bufferbloat: bufferbloat,
            upnpInfo: upnpInfo,
            modemState: modemState,
            dslTrend: dslTrendSummary
        )
        diagnosis = updated
        if pinnedDeepDiagnosis != nil {
            pinnedDeepDiagnosis = updated
        }
        syncWidgetSnapshot()
    }

    func registerBackgroundTasksIfNeeded() {
        guard !hasRegisteredBgTask else { return }
        hasRegisteredBgTask = true
        NotificationAndBgService.registerBackgroundTasks { [weak self] in
            guard let self else { return false }
            return await self.runBackgroundRefresh()
        }
    }

    func toggleNotifications(_ enabled: Bool) {
        if enabled {
            Task {
                let granted = await NotificationAndBgService.requestNotificationPermission()
                notificationsEnabled = granted
                UserDefaults.standard.set(granted, forKey: "np_notifications_enabled")
                showToast(
                    granted ? "Arka plan kesinti ve CRC uyarı bildirimleri açıldı." : "Bildirim izni verilmedi.",
                    isError: !granted
                )
            }
        } else {
            notificationsEnabled = false
            UserDefaults.standard.set(false, forKey: "np_notifications_enabled")
            showToast("Bildirimler kapatıldı.", isError: false)
        }
    }

    func syncCompanionSnapshot() async {
        guard !isSyncingCompanion else { return }
        isSyncingCompanion = true
        companionError = nil
        defer { isSyncingCompanion = false }
        UserDefaults.standard.set(companionHostInput, forKey: "np_companion_host")
        UserDefaults.standard.set(companionPortInput, forKey: "np_companion_port")
        UserDefaults.standard.set(companionTokenInput, forKey: "np_companion_token")
        do {
            let snap = try await companionService.fetchSnapshot(
                host: companionHostInput,
                port: companionPortInput,
                token: companionTokenInput
            )
            companionSnapshot = snap
            showToast("PC (\(snap.pcName)) ile yerel ağ verisi eşlendi.", isError: false)
        } catch {
            companionError = error.localizedDescription
            showToast(error.localizedDescription, isError: true)
        }
    }

    func syncWidgetSnapshot() {
        let diag = activeDiagnosis
        let last = history.last
        let snap = WidgetSnapshot(
            healthScore: diag?.healthScore ?? 100,
            statusLabel: diag?.headline ?? "Sağlıklı",
            connectionKind: pathSnapshot.connectionType.rawValue,
            modemMs: last?.gateway.avgMs,
            internetMs: last?.internet.avgMs,
            dnsMs: last?.dnsMs,
            snrDownDb: modemState.dslStats?.snrDownDb,
            crcRatePerMin: dslTrendSummary?.crcPerMinute,
            trendStatus: (dslTrendSummary?.isCriticalTrend ?? false) ? "critical" : (dslTrendSummary?.earlyWarning != nil ? "rising" : "stable"),
            opticalRxDbm: modemState.dslStats?.opticalRxDbm,
            updatedAt: Date()
        )
        AppGroupStore.saveSnapshot(snap)
        WidgetCenter.shared.reloadAllTimelines()
    }

    func runBackgroundRefresh() async -> Bool {
        let inet = await LatencyProbeService.measureTCPLatency(host: "1.1.1.1", port: 443, count: 2, timeoutSec: 2.0)
        var snap = AppGroupStore.loadSnapshot()
        snap.internetMs = inet.avgMs
        snap.updatedAt = Date()
        if !inet.reachable {
            snap.healthScore = min(snap.healthScore, 35)
            snap.statusLabel = "İnternet Kesintisi"
            if notificationsEnabled {
                await NotificationAndBgService.sendLocalAlert(
                    id: "netpulse_wan_down",
                    title: "NetPulse: İnternet Erişimi Yok",
                    body: "Arka plan kontrolünde dış ağ yanıt vermedi."
                )
            }
        }
        if let creds = vault.load() {
            let cli = ModemClientRegistry.client(for: creds.vendor ?? modemState.vendor)
            let stats = await cli.readDslStats(host: creds.host, username: creds.username, password: creds.password)
            if stats.connected {
                await storage.recordDslSample(stats)
                let samples = await storage.recentDslSamples(limit: 60)
                let trend = DslTrendAnalyzer.analyze(samples: samples)
                snap.snrDownDb = stats.snrDownDb
                snap.crcRatePerMin = trend.crcPerMinute
                snap.trendStatus = trend.isCriticalTrend ? "critical" : (trend.earlyWarning != nil ? "rising" : "stable")
                snap.opticalRxDbm = stats.opticalRxDbm
                if trend.isCriticalTrend, let warn = trend.earlyWarning, notificationsEnabled {
                    await NotificationAndBgService.sendLocalAlert(
                        id: "netpulse_crc_burst",
                        title: "NetPulse: DSL Kopma Riski",
                        body: warn
                    )
                }
            }
        }
        AppGroupStore.saveSnapshot(snap)
        WidgetCenter.shared.reloadAllTimelines()
        return true
    }

    private func startLiveActivity(
        kind: String,
        phaseTitle: String,
        detail: String,
        remainingSeconds: Int
    ) -> Activity<NetPulseLiveActivityAttributes>? {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return nil }
        let attrs = NetPulseLiveActivityAttributes(activityKind: kind)
        let state = NetPulseLiveActivityAttributes.ContentState(
            phaseTitle: phaseTitle,
            detail: detail,
            progress: 0.1,
            remainingSeconds: remainingSeconds,
            isCompleted: false
        )
        return try? Activity.request(attributes: attrs, content: .init(state: state, staleDate: nil))
    }

    private func endLiveActivity(
        _ activity: Activity<NetPulseLiveActivityAttributes>?,
        phaseTitle: String,
        detail: String,
        isCompleted: Bool
    ) async {
        guard let activity else { return }
        let finalState = NetPulseLiveActivityAttributes.ContentState(
            phaseTitle: phaseTitle,
            detail: detail,
            progress: 1.0,
            remainingSeconds: 0,
            isCompleted: isCompleted
        )
        await activity.end(.init(state: finalState, staleDate: nil), dismissalPolicy: .after(.now + 8))
    }

    private func runRebootLiveActivity() async {
        let total = 75
        guard let activity = startLiveActivity(
            kind: "modem_reboot",
            phaseTitle: "Modem Yeniden Başlatılıyor",
            detail: "DSL / PPPoE senkronizasyonu bekleniyor...",
            remainingSeconds: total
        ) else { return }

        for elapsed in stride(from: 5, through: total, by: 5) {
            try? await Task.sleep(for: .seconds(5))
            let rem = max(0, total - elapsed)
            let state = NetPulseLiveActivityAttributes.ContentState(
                phaseTitle: "Modem Yeniden Başlatılıyor",
                detail: rem > 0 ? "Hat senkronize ediliyor..." : "Bağlantı kontrol ediliyor...",
                progress: Double(elapsed) / Double(total),
                remainingSeconds: rem,
                isCompleted: false
            )
            await activity.update(.init(state: state, staleDate: nil))
        }
        await endLiveActivity(
            activity,
            phaseTitle: "Modem Hazır",
            detail: "Yeniden başlatma süresi tamamlandı.",
            isCompleted: true
        )
    }

    func showToast(_ text: String, isError: Bool) {
        statusBanner = (text, isError)
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            await MainActor.run {
                if self?.statusBanner?.text == text {
                    self?.statusBanner = nil
                }
            }
        }
    }
}
