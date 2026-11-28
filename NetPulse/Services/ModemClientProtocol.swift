import Foundation

/// Tüm modem/ONT sürücüleri için ortak okuma ve onaylı yeniden başlatma arayüzü.
protocol ModemClient: Sendable {
    var vendor: ModemVendor { get }
    func readDslStats(host: String, username: String, password: String) async -> ModemDslStats
    func rebootModem(host: String, username: String, password: String, confirmed: Bool) async -> (ok: Bool, message: String)
}

enum ModemClientRegistry {
    static func client(for vendor: ModemVendor) -> any ModemClient {
        switch vendor {
        case .auto, .airties:
            return AirTiesModemClient()
        case .keenetic:
            return KeeneticModemClient()
        case .fiberOnt:
            return FiberOntModemClient()
        case .tplink:
            return GenericRouterModemClient(vendor: .tplink)
        case .asus:
            return GenericRouterModemClient(vendor: .asus)
        }
    }

    static func detectAndRead(
        host: String,
        username: String,
        password: String,
        preferredVendor: ModemVendor
    ) async -> (vendor: ModemVendor, stats: ModemDslStats) {
        if preferredVendor != .auto {
            let cli = client(for: preferredVendor)
            let st = await cli.readDslStats(host: host, username: username, password: password)
            return (preferredVendor, st)
        }

        let probeOrder: [ModemVendor] = [.airties, .keenetic, .fiberOnt, .tplink, .asus]
        var firstError: ModemDslStats?
        for v in probeOrder {
            let cli = client(for: v)
            let st = await cli.readDslStats(host: host, username: username, password: password)
            if st.connected {
                return (v, st)
            }
            if firstError == nil {
                firstError = st
            }
            // Şifre/kimlik hatası kesinleştiyse diğer markaları gereksiz deneme (kilitleme riskini önle)
            if let err = st.error, err.contains("ErrorCode=6") || err.contains("hatalı") {
                return (v, st)
            }
        }
        return (.airties, firstError ?? ModemDslStats(connected: false, error: "Desteklenen bir modem arayüzü yanıt vermedi."))
    }
}

/// Keenetic RCI (`/rci/show/interface/Dsl0` + HTTP Basic/Challenge) sürücüsü.
final class KeeneticModemClient: ModemClient, Sendable {
    var vendor: ModemVendor { .keenetic }

    static func parseKeeneticDslJSON(_ data: Data) -> ModemDslStats? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        let now = Date().timeIntervalSince1970
        let stateRaw = (obj["state"] as? String) ?? (obj["link"] as? String)
        let upFlag = (obj["connected"] as? Bool) ?? ((stateRaw ?? "").lowercased() == "up")

        let downKbps = extractInt(obj["downstream"]) ?? extractInt((obj["rate"] as? [String: Any])?["downstream"])
        let upKbps = extractInt(obj["upstream"]) ?? extractInt((obj["rate"] as? [String: Any])?["upstream"])
        let snrDown = extractDouble(obj["snr-margin"]) ?? extractDouble((obj["snr"] as? [String: Any])?["downstream"])
        let snrUp = extractDouble((obj["snr"] as? [String: Any])?["upstream"])
        let attenDown = extractDouble(obj["attenuation"]) ?? extractDouble((obj["atten"] as? [String: Any])?["downstream"])
        let crc = extractInt(obj["crc"]) ?? extractInt(obj["crc-errors"])
        let atucCrc = extractInt(obj["atuc-crc"])
        let model = (obj["product"] as? String) ?? "Keenetic"
        let fw = obj["firmware"] as? String

        let health: DslLineHealth
        let note: String
        if !upFlag && stateRaw != nil {
            health = .bad
            note = "Keenetic DSL hattı bağlı görünmüyor (\(stateRaw ?? "down"))."
        } else if (snrDown ?? 99) < 6.0 || (crc ?? 0) >= 1000 {
            health = .bad
            note = "DSL hattında düşük SNR veya yüksek CRC hatası var."
        } else if (snrDown ?? 99) < 9.0 || (crc ?? 0) >= 200 {
            health = .warn
            note = "DSL hattında orta düzey gürültü veya CRC artışı var."
        } else {
            health = (snrDown != nil || crc != nil || downKbps != nil) ? .good : .unknown
            note = health == .good ? "Keenetic DSL hat değerleri sağlıklı." : "Keenetic DSL verisi kısmi okundu."
        }

        return ModemDslStats(
            connected: true,
            vendor: .keenetic,
            routerModel: model,
            firmware: fw,
            dslStatus: upFlag ? "Showtime" : (stateRaw ?? "Up"),
            physLinkStatus: upFlag ? "Up" : "Down",
            downlinkKbps: downKbps,
            uplinkKbps: upKbps,
            crcErrors: crc,
            atucCrcErrors: atucCrc,
            snrDownDb: snrDown,
            snrUpDb: snrUp,
            attenDownDb: attenDown,
            attenUpDb: nil,
            lineHealth: health,
            healthNote: note,
            readAt: now,
            error: nil
        )
    }

    func readDslStats(host: String, username: String, password: String) async -> ModemDslStats {
        let now = Date().timeIntervalSince1970
        guard let cleanHost = try? validatePrivateLANHost(host) else {
            return ModemDslStats(connected: false, vendor: .keenetic, readAt: now, error: "Geçersiz yerel modem IPv4 adresi.")
        }

        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 6.0
        let session = URLSession(configuration: cfg)
        defer { session.finishTasksAndInvalidate() }

        let authToken = Data("\(username):\(password)".utf8).base64EncodedString()
        for path in ["/rci/show/interface/Dsl0", "/rci/show/version"] {
            guard let url = URL(string: "http://\(cleanHost)\(path)") else { continue }
            var req = URLRequest(url: url)
            req.setValue("Basic \(authToken)", forHTTPHeaderField: "Authorization")
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            guard let (data, resp) = try? await session.data(for: req),
                  let http = resp as? HTTPURLResponse else { continue }
            if http.statusCode == 401 || http.statusCode == 403 {
                return ModemDslStats(connected: false, vendor: .keenetic, readAt: now, error: "Keenetic kullanıcı adı veya şifresi hatalı (HTTP \(http.statusCode)).")
            }
            if (200..<300).contains(http.statusCode), let parsed = Self.parseKeeneticDslJSON(data) {
                return parsed
            }
        }
        return ModemDslStats(connected: false, vendor: .keenetic, readAt: now, error: "Keenetic RCI arayüzüne erişilemedi.")
    }

    func rebootModem(host: String, username: String, password: String, confirmed: Bool) async -> (ok: Bool, message: String) {
        guard confirmed else {
            return (false, "Modemi yeniden başlatmak için kullanıcı onayı gereklidir.")
        }
        guard let cleanHost = try? validatePrivateLANHost(host),
              let url = URL(string: "http://\(cleanHost)/rci/system/reboot") else {
            return (false, "Geçersiz yerel modem adresi.")
        }

        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 5.0
        let session = URLSession(configuration: cfg)
        defer { session.finishTasksAndInvalidate() }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.httpBody = Data("{}".utf8)
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let authToken = Data("\(username):\(password)".utf8).base64EncodedString()
        req.setValue("Basic \(authToken)", forHTTPHeaderField: "Authorization")

        do {
            let (_, resp) = try await session.data(for: req)
            if let http = resp as? HTTPURLResponse, http.statusCode == 401 || http.statusCode == 403 {
                return (false, "Keenetic reboot yetkisi reddedildi (HTTP \(http.statusCode)).")
            }
        } catch {
            // Reboot komutu sonrası soket erken kapanabilir
        }
        return (true, "Keenetic yeniden başlatma komutu gönderildi; bağlantı 45–90 sn içinde geri gelecektir.")
    }

    private static func extractInt(_ val: Any?) -> Int? {
        if let i = val as? Int { return i }
        if let d = val as? Double { return Int(d) }
        if let s = val as? String { return Int(s.trimmingCharacters(in: .whitespaces)) }
        return nil
    }

    private static func extractDouble(_ val: Any?) -> Double? {
        if let d = val as? Double { return d }
        if let i = val as? Int { return Double(i) }
        if let s = val as? String { return Double(s.replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces)) }
        return nil
    }
}

/// Türk Telekom Huawei / ZTE Fiber ONT optik sinyal (RX/TX dBm) okuyucu sürücüsü.
final class FiberOntModemClient: ModemClient, Sendable {
    var vendor: ModemVendor { .fiberOnt }

    static func parseOpticalPowerText(_ text: String) -> (rxDbm: Double?, txDbm: Double?) {
        let rxPatterns = [
            #"(?:rxpower|rx\s*power|receive\s*power|optik\s*al[ıi]m)\s*[:=]\s*['"]?(-?\d+(?:[.,]\d+)?)"#,
            #"<rxpower[^>]*>(-?\d+(?:[.,]\d+)?)</rxpower>"#,
        ]
        let txPatterns = [
            #"(?:txpower|tx\s*power|transmit\s*power|optik\s*g[öo]nderim)\s*[:=]\s*['"]?(-?\d+(?:[.,]\d+)?)"#,
            #"<txpower[^>]*>(-?\d+(?:[.,]\d+)?)</txpower>"#,
        ]
        let rx = firstDoubleMatch(in: text, patterns: rxPatterns)
        let tx = firstDoubleMatch(in: text, patterns: txPatterns)
        return (rx, tx)
    }

    static func evaluateOpticalHealth(rxDbm: Double?) -> (DslLineHealth, String) {
        guard let rx = rxDbm else {
            return (.unknown, "ONT optik sinyal değeri okunamadı.")
        }
        if rx < -27.5 || rx > -3.0 {
            return (.bad, String(format: "Fiber optik sinyal kritik aralıkta (RX: %.1f dBm); fiber patch/ek kontrolü gerekir.", rx))
        }
        if rx < -24.5 {
            return (.warn, String(format: "Fiber optik sinyal sınırda zayıf (RX: %.1f dBm).", rx))
        }
        return (.good, String(format: "Fiber optik sinyal sağlıklı (RX: %.1f dBm).", rx))
    }

    func readDslStats(host: String, username: String, password: String) async -> ModemDslStats {
        let now = Date().timeIntervalSince1970
        guard let cleanHost = try? validatePrivateLANHost(host) else {
            return ModemDslStats(connected: false, vendor: .fiberOnt, readAt: now, error: "Geçersiz yerel ONT IPv4 adresi.")
        }

        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 6.0
        let session = URLSession(configuration: cfg)
        defer { session.finishTasksAndInvalidate() }

        let authToken = Data("\(username):\(password)".utf8).base64EncodedString()
        for path in ["/html/amp/opticinfo/opticinfo.asp", "/api/ntwk/optic", "/getpage.gch"] {
            guard let url = URL(string: "http://\(cleanHost)\(path)") else { continue }
            var req = URLRequest(url: url)
            req.setValue("Basic \(authToken)", forHTTPHeaderField: "Authorization")
            guard let (data, resp) = try? await session.data(for: req),
                  let http = resp as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode),
                  let body = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else { continue }

            let (rx, tx) = Self.parseOpticalPowerText(body)
            if rx != nil || tx != nil {
                let (health, note) = Self.evaluateOpticalHealth(rxDbm: rx)
                return ModemDslStats(
                    connected: true,
                    vendor: .fiberOnt,
                    routerModel: "Fiber ONT",
                    dslStatus: "Fiber Link Up",
                    physLinkStatus: "Up",
                    opticalRxDbm: rx,
                    opticalTxDbm: tx,
                    lineHealth: health,
                    healthNote: note,
                    readAt: now,
                    error: nil
                )
            }
        }
        return ModemDslStats(connected: false, vendor: .fiberOnt, readAt: now, error: "Fiber ONT optik bilgi sayfası okunamadı veya kimlik doğrulama gerekiyor.")
    }

    func rebootModem(host: String, username: String, password: String, confirmed: Bool) async -> (ok: Bool, message: String) {
        guard confirmed else {
            return (false, "ONT yeniden başlatmak için kullanıcı onayı gereklidir.")
        }
        return (false, "Huawei/ZTE Fiber ONT cihazlarında güvenlik nedeniyle uzaktan yeniden başlatma yalnızca UPnP veya modem arayüzünden desteklenir.")
    }

    private static func firstDoubleMatch(in text: String, patterns: [String]) -> Double? {
        for pat in patterns {
            guard let regex = try? NSRegularExpression(pattern: pat, options: [.caseInsensitive]),
                  let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                  match.numberOfRanges >= 2,
                  let range = Range(match.range(at: 1), in: text) else { continue }
            let clean = String(text[range]).replacingOccurrences(of: ",", with: ".")
            if let v = Double(clean) {
                return v
            }
        }
        return nil
    }
}

/// TP-Link ve Asus modemler için HTTP temel durum / onaylı reboot adaptörü.
final class GenericRouterModemClient: ModemClient, Sendable {
    let vendor: ModemVendor

    init(vendor: ModemVendor) {
        self.vendor = vendor
    }

    func readDslStats(host: String, username: String, password: String) async -> ModemDslStats {
        let now = Date().timeIntervalSince1970
        guard let cleanHost = try? validatePrivateLANHost(host) else {
            return ModemDslStats(connected: false, vendor: vendor, readAt: now, error: "Geçersiz yerel modem IPv4 adresi.")
        }

        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 6.0
        let session = URLSession(configuration: cfg)
        defer { session.finishTasksAndInvalidate() }

        let authToken = Data("\(username):\(password)".utf8).base64EncodedString()
        guard let url = URL(string: "http://\(cleanHost)/") else {
            return ModemDslStats(connected: false, vendor: vendor, readAt: now, error: "Geçersiz modem adresi.")
        }
        var req = URLRequest(url: url)
        req.setValue("Basic \(authToken)", forHTTPHeaderField: "Authorization")

        do {
            let (data, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse else {
                return ModemDslStats(connected: false, vendor: vendor, readAt: now, error: "Modemden HTTP yanıtı alınamadı.")
            }
            if http.statusCode == 401 || http.statusCode == 403 {
                return ModemDslStats(connected: false, vendor: vendor, readAt: now, error: "\(vendor.title) kullanıcı adı veya şifresi hatalı (HTTP \(http.statusCode)).")
            }
            let body = String(data: data, encoding: .utf8) ?? ""
            if (200..<400).contains(http.statusCode) && !body.isEmpty {
                return ModemDslStats(
                    connected: true,
                    vendor: vendor,
                    routerModel: vendor.title,
                    dslStatus: "Erişilebilir",
                    physLinkStatus: "Up",
                    lineHealth: .unknown,
                    healthNote: "\(vendor.title) arayüzüne erişildi; ayrıntılı WAN verileri UPnP üzerinden okunur.",
                    readAt: now,
                    error: nil
                )
            }
            return ModemDslStats(connected: false, vendor: vendor, readAt: now, error: "\(vendor.title) HTTP \(http.statusCode) döndürdü.")
        } catch {
            return ModemDslStats(connected: false, vendor: vendor, readAt: now, error: "\(vendor.title) modeme erişilemedi: \(error.localizedDescription)")
        }
    }

    func rebootModem(host: String, username: String, password: String, confirmed: Bool) async -> (ok: Bool, message: String) {
        guard confirmed else {
            return (false, "Modemi yeniden başlatmak için kullanıcı onayı gereklidir.")
        }
        return (false, "\(vendor.title) için otomatik reboot bu sürümde desteklenmiyor; yukarıdaki UPnP WAN Bağlantısını Tazele seçeneğini kullanabilirsiniz.")
    }
}
