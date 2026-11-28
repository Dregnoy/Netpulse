import ActivityKit
import SwiftUI
import WidgetKit

struct NetPulseTimelineEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetSnapshot
}

struct NetPulseTimelineProvider: TimelineProvider {
    func placeholder(in context: Context) -> NetPulseTimelineEntry {
        NetPulseTimelineEntry(date: Date(), snapshot: WidgetSnapshot(healthScore: 96, statusLabel: "Sağlıklı", connectionKind: "Wi-Fi", modemMs: 2.1, internetMs: 18.4, dnsMs: 14.0, snrDownDb: 9.8, crcRatePerMin: 0.4))
    }

    func getSnapshot(in context: Context, completion: @escaping (NetPulseTimelineEntry) -> Void) {
        completion(NetPulseTimelineEntry(date: Date(), snapshot: AppGroupStore.loadSnapshot()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<NetPulseTimelineEntry>) -> Void) {
        let entry = NetPulseTimelineEntry(date: Date(), snapshot: AppGroupStore.loadSnapshot())
        let next = Calendar.current.date(byAdding: .minute, value: 15, to: Date()) ?? Date().addingTimeInterval(900)
        completion(Timeline(entries: [entry], policy: .after(next)))
    }
}

struct NetPulseWidgetEntryView: View {
    @Environment(\.widgetFamily) private var family
    var entry: NetPulseTimelineEntry

    private var scoreColor: Color {
        let s = entry.snapshot.healthScore
        if s >= 85 { return .green }
        if s >= 55 { return .orange }
        return .red
    }

    var body: some View {
        switch family {
        case .accessoryCircular:
            Gauge(value: Double(entry.snapshot.healthScore), in: 0...100) {
                Text("Ağ")
            } currentValueLabel: {
                Text("\(entry.snapshot.healthScore)")
                    .font(.system(.headline, design: .rounded).bold())
            }
            .gaugeStyle(.accessoryCircular)
            .containerBackground(.fill.tertiary, for: .widget)

        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Image(systemName: "waveform.path.ecg")
                    Text("NetPulse \(entry.snapshot.healthScore)/100")
                        .font(.headline)
                }
                Text("Modem: \(fmtMs(entry.snapshot.modemMs)) • Net: \(fmtMs(entry.snapshot.internetMs))")
                    .font(.caption2)
                if let snr = entry.snapshot.snrDownDb {
                    Text(String(format: "SNR %.1f dB • CRC %.1f/dk", snr, entry.snapshot.crcRatePerMin ?? 0))
                        .font(.caption2)
                }
            }
            .containerBackground(.fill.tertiary, for: .widget)

        default:
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("NetPulse")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(entry.snapshot.connectionKind)
                        .font(.caption2.weight(.medium))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(scoreColor.opacity(0.18), in: Capsule())
                        .foregroundStyle(scoreColor)
                }

                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("\(entry.snapshot.healthScore)")
                        .font(.system(size: 30, weight: .bold, design: .rounded))
                        .foregroundStyle(scoreColor)
                    Text("/100 • \(entry.snapshot.statusLabel)")
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                }

                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Modem")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Text(fmtMs(entry.snapshot.modemMs))
                            .font(.caption.monospacedDigit().weight(.semibold))
                    }
                    VStack(alignment: .leading, spacing: 1) {
                        Text("İnternet")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Text(fmtMs(entry.snapshot.internetMs))
                            .font(.caption.monospacedDigit().weight(.semibold))
                    }
                    if let snr = entry.snapshot.snrDownDb {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("SNR")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Text(String(format: "%.1f dB", snr))
                                .font(.caption.monospacedDigit().weight(.semibold))
                        }
                    } else if let rx = entry.snapshot.opticalRxDbm {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("RX")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Text(String(format: "%.1f dBm", rx))
                                .font(.caption.monospacedDigit().weight(.semibold))
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .containerBackground(for: .widget) {
                Color(.systemBackground)
            }
        }
    }

    private func fmtMs(_ v: Double?) -> String {
        guard let v else { return "—" }
        return "\(Int(v.rounded())) ms"
    }
}

struct NetPulseStatusWidget: Widget {
    let kind = "NetPulseStatusWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: NetPulseTimelineProvider()) { entry in
            NetPulseWidgetEntryView(entry: entry)
        }
        .configurationDisplayName("NetPulse Ağ Sağlığı")
        .description("Sağlık skoru, modem/internet gecikmesi ve DSL SNR özetini gösterir.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryCircular, .accessoryRectangular])
    }
}

struct NetPulseLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: NetPulseLiveActivityAttributes.self) { context in
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Image(systemName: context.attributes.activityKind == "modem_reboot" ? "power.circle.fill" : "speedometer")
                        .foregroundStyle(.cyan)
                    Text(context.state.phaseTitle)
                        .font(.headline)
                    Spacer()
                    if context.state.remainingSeconds > 0 && !context.state.isCompleted {
                        Text("\(context.state.remainingSeconds) sn")
                            .font(.subheadline.monospacedDigit().bold())
                            .foregroundStyle(.orange)
                    }
                }
                Text(context.state.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                ProgressView(value: context.state.progress)
                    .tint(context.state.isCompleted ? .green : .cyan)
            }
            .padding()
            .activityBackgroundTint(Color.black.opacity(0.85))
            .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Image(systemName: context.attributes.activityKind == "modem_reboot" ? "power.circle.fill" : "speedometer")
                        .foregroundStyle(.cyan)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text(context.state.isCompleted ? "Tamam" : "\(context.state.remainingSeconds) sn")
                        .font(.caption.monospacedDigit().bold())
                        .foregroundStyle(context.state.isCompleted ? .green : .orange)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(context.state.phaseTitle)
                            .font(.caption.bold())
                        Text(context.state.detail)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        ProgressView(value: context.state.progress)
                            .tint(.cyan)
                    }
                }
            } compactLeading: {
                Image(systemName: context.attributes.activityKind == "modem_reboot" ? "power" : "speedometer")
                    .foregroundStyle(.cyan)
            } compactTrailing: {
                Text(context.state.isCompleted ? "OK" : "\(context.state.remainingSeconds)s")
                    .font(.caption2.monospacedDigit())
            } minimal: {
                Image(systemName: "waveform.path.ecg")
                    .foregroundStyle(.cyan)
            }
        }
    }
}
