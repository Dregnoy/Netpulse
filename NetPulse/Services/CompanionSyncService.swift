import Foundation

struct CompanionAdapterInfo: Codable, Sendable {
    let interfaceAlias: String?
    let localIp: String?
    let gatewayIp: String?
    let connectionKind: String?

    enum CodingKeys: String, CodingKey {
        case interfaceAlias = "interface_alias"
        case localIp = "local_ip"
        case gatewayIp = "gateway_ip"
        case connectionKind = "connection_kind"
    }
}

struct CompanionWifiInfo: Codable, Sendable {
    let ssid: String?
    let signalPct: Int?
    let band: String?
    let channel: Int?

    enum CodingKeys: String, CodingKey {
        case ssid
        case signalPct = "signal_pct"
        case band
        case channel
    }
}

struct CompanionSampleInfo: Codable, Sendable {
    let gatewayMs: Double?
    let internetMs: Double?
    let dnsProbeMs: Double?
    let downloadMbps: Double?
    let uploadMbps: Double?

    enum CodingKeys: String, CodingKey {
        case gatewayMs = "gateway_ms"
        case internetMs = "internet_ms"
        case dnsProbeMs = "dns_probe_ms"
        case downloadMbps = "download_mbps"
        case uploadMbps = "upload_mbps"
    }
}

struct CompanionLanDevice: Codable, Sendable, Identifiable {
    var id: String { ip }
    let ip: String
    let mac: String?
    let vendor: String?
    let isGateway: Bool?
    let isSelf: Bool?

    enum CodingKeys: String, CodingKey {
        case ip, mac, vendor
        case isGateway = "is_gateway"
        case isSelf = "is_self"
    }
}

struct CompanionProcessInfo: Codable, Sendable, Identifiable {
    var id: Int { pid }
    let pid: Int
    let name: String
    let categoryLabel: String?
    let downloadMbps: Double
    let uploadMbps: Double

    enum CodingKeys: String, CodingKey {
        case pid, name
        case categoryLabel = "category_label"
        case downloadMbps = "download_mbps"
        case uploadMbps = "upload_mbps"
    }
}

struct CompanionWifiChannelStat: Codable, Sendable, Identifiable {
    var id: String { "\(band)-\(channel)" }
    let channel: Int
    let band: String
    let networkCount: Int
    let congestionScore: Int

    enum CodingKeys: String, CodingKey {
        case channel, band
        case networkCount = "network_count"
        case congestionScore = "congestion_score"
    }
}

struct CompanionWifiChannelsResult: Codable, Sendable {
    let supported: Bool
    let recommended24ghz: Int?
    let recommended5ghz: Int?
    let channels: [CompanionWifiChannelStat]?

    enum CodingKeys: String, CodingKey {
        case supported, channels
        case recommended24ghz = "recommended_24ghz"
        case recommended5ghz = "recommended_5ghz"
    }
}

struct CompanionSnapshot: Codable, Sendable {
    let timestamp: Double
    let pcName: String
    let healthScore: Int
    let status: String
    let headline: String
    let adapter: CompanionAdapterInfo?
    let wifi: CompanionWifiInfo?
    let latestSample: CompanionSampleInfo?
    let lanDevices: [CompanionLanDevice]
    let wifiChannels: CompanionWifiChannelsResult?
    let heavyProcesses: [CompanionProcessInfo]

    enum CodingKeys: String, CodingKey {
        case timestamp, status, headline, adapter, wifi
        case pcName = "pc_name"
        case healthScore = "health_score"
        case latestSample = "latest_sample"
        case lanDevices = "lan_devices"
        case wifiChannels = "wifi_channels"
        case heavyProcesses = "heavy_processes"
    }
}

final class CompanionSyncService: Sendable {
    func fetchSnapshot(host: String, port: Int, token: String) async throws -> CompanionSnapshot {
        let cleanHost = try validatePrivateLanHost(host)
        let cleanToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanToken.isEmpty else {
            throw NSError(domain: "NetPulseCompanion", code: 401, userInfo: [NSLocalizedDescriptionKey: "Eşleştirme anahtarı (token) boş olamaz."])
        }
        guard let url = URL(string: "http://\(cleanHost):\(port)/api/companion/snapshot") else {
            throw URLError(.badURL)
        }
        var request = URLRequest(url: url, timeoutInterval: 4.0)
        request.setValue("Bearer \(cleanToken)", forHTTPHeaderField: "Authorization")

        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            let msg = http.statusCode == 401 ? "PC eşleştirme anahtarı (token) geçersiz." : "PC yanıt kodu: \(http.statusCode)"
            throw NSError(domain: "NetPulseCompanion", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: msg])
        }
        return try JSONDecoder().decode(CompanionSnapshot.self, from: data)
    }
}
