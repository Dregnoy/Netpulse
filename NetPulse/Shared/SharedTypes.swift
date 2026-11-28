import Foundation
import ActivityKit

public enum AppGroupConstants {
    public static let suiteName = "group.com.netpulse.ios"
    public static let snapshotFileName = "widget_snapshot.json"
    public static let bgRefreshTaskId = "com.netpulse.ios.refresh"
}

public struct WidgetSnapshot: Codable, Sendable, Equatable {
    public var healthScore: Int
    public var statusLabel: String
    public var connectionKind: String
    public var modemMs: Double?
    public var internetMs: Double?
    public var dnsMs: Double?
    public var snrDownDb: Double?
    public var crcRatePerMin: Double?
    public var trendStatus: String?
    public var opticalRxDbm: Double?
    public var updatedAt: Date

    public init(
        healthScore: Int = 100,
        statusLabel: String = "Sağlıklı",
        connectionKind: String = "Wi-Fi",
        modemMs: Double? = nil,
        internetMs: Double? = nil,
        dnsMs: Double? = nil,
        snrDownDb: Double? = nil,
        crcRatePerMin: Double? = nil,
        trendStatus: String? = nil,
        opticalRxDbm: Double? = nil,
        updatedAt: Date = Date()
    ) {
        self.healthScore = healthScore
        self.statusLabel = statusLabel
        self.connectionKind = connectionKind
        self.modemMs = modemMs
        self.internetMs = internetMs
        self.dnsMs = dnsMs
        self.snrDownDb = snrDownDb
        self.crcRatePerMin = crcRatePerMin
        self.trendStatus = trendStatus
        self.opticalRxDbm = opticalRxDbm
        self.updatedAt = updatedAt
    }
}

public enum AppGroupStore {
    public static func containerDirectory(fileManager: FileManager = .default) -> URL {
        if let groupURL = fileManager.containerURL(forSecurityApplicationGroupIdentifier: AppGroupConstants.suiteName) {
            return groupURL
        }
        let fallbackBase = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.temporaryDirectory
        let dir = fallbackBase.appendingPathComponent("NetPulseShared", isDirectory: true)
        if !fileManager.fileExists(atPath: dir.path) {
            try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    public static func saveSnapshot(_ snapshot: WidgetSnapshot, fileManager: FileManager = .default) {
        let url = containerDirectory(fileManager: fileManager).appendingPathComponent(AppGroupConstants.snapshotFileName)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(snapshot) {
            try? data.write(to: url, options: .atomic)
        }
    }

    public static func loadSnapshot(fileManager: FileManager = .default) -> WidgetSnapshot {
        let url = containerDirectory(fileManager: fileManager).appendingPathComponent(AppGroupConstants.snapshotFileName)
        guard let data = try? Data(contentsOf: url) else {
            return WidgetSnapshot()
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode(WidgetSnapshot.self, from: data)) ?? WidgetSnapshot()
    }
}

public struct NetPulseLiveActivityAttributes: ActivityAttributes {
    public struct ContentState: Codable, Hashable {
        public var phaseTitle: String
        public var detail: String
        public var progress: Double
        public var remainingSeconds: Int
        public var isCompleted: Bool

        public init(
            phaseTitle: String,
            detail: String,
            progress: Double,
            remainingSeconds: Int,
            isCompleted: Bool = false
        ) {
            self.phaseTitle = phaseTitle
            self.detail = detail
            self.progress = progress
            self.remainingSeconds = remainingSeconds
            self.isCompleted = isCompleted
        }
    }

    public var activityKind: String
    public var startedAt: Date

    public init(activityKind: String, startedAt: Date = Date()) {
        self.activityKind = activityKind
        self.startedAt = startedAt
    }
}
