import Charts
import SwiftUI

struct ModemControlView: View {
    @ObservedObject var vm: AppViewModel

    var body: some View {
        VStack(spacing: 14) {
            upnpWanCard
            keychainCard
            dslTelemetryCard
            dslTrendCard
            pcCompanionCard
            backgroundAndSiriCard
        }
    }

    private var upnpWanCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("UPnP WAN Durumu (Şifresiz)")
                        .font(.subheadline.weight(.bold))
                    Text(upnpSummaryLine)
                        .font(.caption)
                        .foregroundStyle(Color.npMuted)
                }
                Spacer()
                if let st = vm.upnpInfo.wanStatus, vm.upnpInfo.available {
                    StatusPill(text: st, tone: st.lowercased() == "connected" ? .safe : .bad)
                }
            }

            HStack(spacing: 10) {
                Button("UPnP Yenile") {
                    Task { await vm.refreshUpnpNow() }
                }
                .font(.caption.weight(.semibold))
                .buttonStyle(.bordered)

                Button("WAN Bağlantısını Tazele") {
                    vm.triggerAction(
                        RecommendedAction(
                            actionID: .modemReconnectWAN,
                            label: "Modem WAN Bağlantısını Tazele (UPnP)",
                            description: "Modem PPPoE/WAN bağlantısını yeniden kurar (5–15 sn kesinti).",
                            safety: .disruptive,
                            requiresConfirmation: true
                        )
                    )
                }
                .font(.caption.weight(.semibold))
                .buttonStyle(.borderedProminent)
                .tint(Color.npAmber)
                .disabled(!vm.upnpInfo.wanControlAvailable)
            }
        }
        .npCard()
    }

    private var keychainCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Modem Girişi (AirTies DSL & Reboot)")
                    .font(.subheadline.weight(.bold))
                Spacer()
                StatusPill(
                    text: vm.modemState.credentialsSaved ? "Kayıtlı (\(vm.modemState.savedHost ?? "—"))" : "Kayıtlı Değil",
                    tone: vm.modemState.credentialsSaved ? .safe : .muted
                )
            }

            Text("Şifre yalnızca iOS Keychain kasasında şifreli saklanır; raporlara veya loglara yazılmaz.")
                .font(.caption)
                .foregroundStyle(Color.npMuted)

            HStack {
                Text("Modem / ONT Markası")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.npMuted)
                Spacer()
                Picker("Modem Tipi", selection: $vm.modemVendorInput) {
                    ForEach(ModemVendor.allCases) { v in
                        Text(v.title).tag(v)
                    }
                }
                .pickerStyle(.menu)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(Color.npBg)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

            TextField("Modem IP (örn. 192.168.2.1)", text: $vm.modemHostInput)
                .keyboardType(.numbersAndPunctuation)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .font(.system(.subheadline, design: .monospaced))
                .padding(10)
                .background(Color.npBg)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

            HStack(spacing: 8) {
                TextField("Kullanıcı adı", text: $vm.modemUserInput)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .padding(10)
                    .background(Color.npBg)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                SecureField("Modem şifresi", text: $vm.modemPassInput)
                    .padding(10)
                    .background(Color.npBg)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            HStack(spacing: 10) {
                Button {
                    Task { await vm.saveModemCredentials() }
                } label: {
                    HStack(spacing: 6) {
                        if vm.isSavingModem { ProgressView().scaleEffect(0.8) }
                        Text(vm.isSavingModem ? "Doğrulanıyor..." : "Kaydet & DSL Oku")
                    }
                    .font(.caption.weight(.semibold))
                }
                .buttonStyle(.borderedProminent)
                .tint(Color.npBlue)
                .disabled(vm.isSavingModem)

                if vm.modemState.credentialsSaved {
                    Button("Şifreyi Sil", role: .destructive) {
                        vm.deleteModemCredentials()
                    }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.bordered)
                }
            }

            if let fb = vm.modemSaveFeedback, !fb.isEmpty {
                Text(fb)
                    .font(.caption)
                    .foregroundStyle(Color(red: 253 / 255, green: 230 / 255, blue: 138 / 255))
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.npAmber.opacity(0.14))
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
        .npCard()
    }

    private var dslTelemetryCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Fiziksel DSL Hat Değerleri")
                    .font(.subheadline.weight(.bold))
                Spacer()
                if vm.modemState.credentialsSaved {
                    Button {
                        Task { await vm.refreshDslStats(silent: false) }
                    } label: {
                        HStack(spacing: 4) {
                            if vm.isReadingDsl { ProgressView().scaleEffect(0.7) }
                            Text(vm.isReadingDsl ? "Okunuyor" : "Yenile")
                        }
                        .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .disabled(vm.isReadingDsl)
                }
            }

            if let d = vm.modemState.dslStats {
                if d.connected {
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                        dslBox("Model / Durum", "\(d.routerModel ?? "Modem") • \(d.dslStatus ?? "—")")
                        dslBox(
                            "DSL Sync (↓ / ↑)",
                            "\(d.downlinkKbps.map { String(format: "%.1f", Double($0) / 1000.0) } ?? "—") / \(d.uplinkKbps.map { String(format: "%.1f", Double($0) / 1000.0) } ?? "—") Mbps"
                        )
                        dslBox(
                            "SNR Marjı (↓ / ↑)",
                            "\(d.snrDownDb.map { String(format: "%.1f", $0) } ?? "—") / \(d.snrUpDb.map { String(format: "%.1f", $0) } ?? "—") dB"
                        )
                        dslBox(
                            "CRC (Yerel / Santral)",
                            "\(d.crcErrors.map(String.init) ?? "—") / \(d.atucCrcErrors.map(String.init) ?? "—")"
                        )
                    }

                    if d.opticalRxDbm != nil || d.opticalTxDbm != nil {
                        dslBox(
                            "Fiber Optik Güç (RX / TX)",
                            "\(d.opticalRxDbm.map { String(format: "%.1f", $0) } ?? "—") / \(d.opticalTxDbm.map { String(format: "%.1f", $0) } ?? "—") dBm"
                        )
                    }

                    HStack(spacing: 8) {
                        StatusPill(text: d.lineHealth.label, tone: dslTone(d.lineHealth))
                        Text("\(d.healthNote) (Zayıflama: \(d.attenDownDb.map { String(format: "%.1f", $0) } ?? "—")/\(d.attenUpDb.map { String(format: "%.1f", $0) } ?? "—") dB • FW: \(d.firmware ?? "—"))")
                            .font(.caption2)
                            .foregroundStyle(Color.npMuted)
                    }

                    Button(role: .destructive) {
                        vm.triggerAction(
                            RecommendedAction(
                                actionID: .modemReboot,
                                label: "Modemi Yeniden Başlat (Reboot)",
                                description: "Modem tamamen yeniden başlatılır (60–90 sn internet kesintisi).",
                                safety: .disruptive,
                                requiresConfirmation: true
                            )
                        )
                    } label: {
                        Label("Modemi Yeniden Başlat", systemImage: "power")
                            .font(.caption.weight(.semibold))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Color.npRed)
                } else {
                    Text(d.error ?? "Fiziksel DSL verileri okunamadı.")
                        .font(.caption)
                        .foregroundStyle(Color(red: 253 / 255, green: 230 / 255, blue: 138 / 255))
                }
            } else {
                Text("SNR marjı, CRC hataları ve onaylı yeniden başlatma için yukarıdan modem şifrenizi kaydedin.")
                    .font(.caption)
                    .foregroundStyle(Color.npMuted)
            }
        }
        .npCard()
    }

    @ViewBuilder
    private var dslTrendCard: some View {
        if let trend = vm.dslTrendSummary, trend.sampleCount >= 1 {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("CRC Artış Hızı & SNR Trendi (30 dk)")
                        .font(.subheadline.weight(.bold))
                    Spacer()
                    StatusPill(
                        text: trend.isCriticalTrend ? "Kritik Artış" : (trend.earlyWarning != nil ? "Uyarı" : "Stabil"),
                        tone: trend.isCriticalTrend ? .bad : (trend.earlyWarning != nil ? .warn : .safe)
                    )
                }

                HStack(spacing: 8) {
                    dslBox("Yeni CRC (Δ)", "+\(trend.crcDeltaTotal) (\(String(format: "%.1f", trend.crcPerMinute))/dk)")
                    dslBox("SNR Düşüşü", String(format: "%.1f dB", trend.snrDropDb))
                }

                if let warn = trend.earlyWarning {
                    Text(warn)
                        .font(.caption)
                        .foregroundStyle(trend.isCriticalTrend ? Color(red: 252 / 255, green: 165 / 255, blue: 165 / 255) : Color(red: 253 / 255, green: 230 / 255, blue: 138 / 255))
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background((trend.isCriticalTrend ? Color.npRed : Color.npAmber).opacity(0.15))
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }

                let snrPoints = vm.dslTrendSamples.filter { $0.snrDownDb != nil }
                if snrPoints.count >= 2 {
                    Chart(snrPoints) { pt in
                        if let snr = pt.snrDownDb {
                            LineMark(
                                x: .value("Saat", Date(timeIntervalSince1970: pt.timestamp)),
                                y: .value("SNR dB", snr)
                            )
                            .foregroundStyle(Color.npBlue)
                        }
                    }
                    .chartYAxisLabel("dB")
                    .frame(height: 120)
                }
            }
            .npCard()
        }
    }

    private func dslBox(_ title: String, _ val: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(Color.npMuted)
            Text(val)
                .font(.system(.subheadline, design: .monospaced).weight(.bold))
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.npBg)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private var pcCompanionCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Windows PC Eşleştirme (LAN Companion)")
                    .font(.subheadline.weight(.bold))
                Spacer()
                if let snap = vm.companionSnapshot {
                    StatusPill(text: snap.pcName, tone: .safe)
                }
            }
            Text("Windows NetPulse → Ayarlar → iPhone Yerel Eşleştirme açıldığında PC IP ve Token ile ARP cihazları, Wi-Fi kanalları ve ağır süreçleri burada görün.")
                .font(.caption)
                .foregroundStyle(Color.npMuted)

            HStack(spacing: 8) {
                TextField("PC Yerel IP (örn. 192.168.1.35)", text: $vm.companionHostInput)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.decimalPad)
                    .font(.system(.caption, design: .monospaced))
                    .padding(8)
                    .background(Color.npBg)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                TextField("Port", value: $vm.companionPortInput, format: .number)
                    .keyboardType(.numberPad)
                    .font(.system(.caption, design: .monospaced))
                    .frame(width: 70)
                    .padding(8)
                    .background(Color.npBg)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            SecureField("Eşleştirme Anahtarı (Bearer Token)", text: $vm.companionTokenInput)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .font(.system(.caption, design: .monospaced))
                .padding(8)
                .background(Color.npBg)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

            Button {
                Task { await vm.syncCompanionSnapshot() }
            } label: {
                Label(vm.isSyncingCompanion ? "Eşleniyor..." : "PC ile Eşle & Veriyi Çek", systemImage: "laptopcomputer.and.iphone")
                    .font(.caption.weight(.semibold))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(Color.npBlue)
            .disabled(vm.isSyncingCompanion)

            if let err = vm.companionError {
                Text(err)
                    .font(.caption)
                    .foregroundStyle(Color(red: 252 / 255, green: 165 / 255, blue: 165 / 255))
            }

            if let snap = vm.companionSnapshot {
                VStack(alignment: .leading, spacing: 6) {
                    Text("PC Skor: \(snap.healthScore)/100 • \(snap.headline)")
                        .font(.caption.weight(.semibold))
                    if let ch = snap.wifiChannels, ch.supported {
                        Text("Önerilen Wi-Fi Kanalı: 2.4 GHz -> \(ch.recommended24ghz.map(String.init) ?? "—") • 5 GHz -> \(ch.recommended5ghz.map(String.init) ?? "—")")
                            .font(.caption2)
                            .foregroundStyle(Color.npMuted)
                    }
                    if !snap.lanDevices.isEmpty {
                        Text("Yerel Ağ Cihazları (\(snap.lanDevices.count)): " + snap.lanDevices.prefix(5).map { "\($0.ip)\($0.vendor.map { " (\($0))" } ?? "")" }.joined(separator: ", "))
                            .font(.caption2)
                            .foregroundStyle(Color.npMuted)
                    }
                    if !snap.heavyProcesses.isEmpty {
                        Text("Yoğun PC Süreçleri: " + snap.heavyProcesses.prefix(3).map { "\($0.name) (↓\(String(format: "%.1f", $0.downloadMbps)) Mbps)" }.joined(separator: ", "))
                            .font(.caption2)
                            .foregroundStyle(Color.npMuted)
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.npBg)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
        .npCard()
    }

    private var backgroundAndSiriCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Arka Plan Takibi, Bildirimler & Siri")
                .font(.subheadline.weight(.bold))
            Toggle(
                "Kesinti ve Kritik CRC Bildirimleri",
                isOn: Binding(
                    get: { vm.notificationsEnabled },
                    set: { vm.toggleNotifications($0) }
                )
            )
            .font(.caption)
            Text("iOS arka plan yenilemesinde internet kesintisi veya kritik ΔCRC/dk artışı görülürse yerel bildirim gönderir. Siri'ye \"NetPulse ile interneti kontrol et\" diyebilirsiniz.")
                .font(.caption2)
                .foregroundStyle(Color.npMuted)
        }
        .npCard()
    }

    private var upnpSummaryLine: String {
        guard vm.upnpInfo.available else {
            return vm.upnpInfo.note ?? "Modem UPnP WAN bilgisi bekleniyor."
        }
        var parts: [String] = []
        if let name = vm.upnpInfo.routerName { parts.append(name) }
        if let ip = vm.upnpInfo.wanExternalIP { parts.append("WAN IP: \(ip)") }
        if let err = vm.upnpInfo.wanLastError, err != "ERROR_NONE" { parts.append("Hata: \(err)") }
        return parts.joined(separator: " • ")
    }

    private func dslTone(_ h: DslLineHealth) -> PillTone {
        switch h {
        case .good: return .safe
        case .warn: return .warn
        case .bad: return .bad
        case .unknown: return .muted
        }
    }
}
