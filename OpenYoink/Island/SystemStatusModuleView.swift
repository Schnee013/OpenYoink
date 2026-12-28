import AppKit
import SwiftUI

extension SystemMetricSeverity {
    var indicatorColor: Color? {
        switch self {
        case .normal: nil
        case .warning: .orange
        case .critical: .red
        }
    }
}

private enum SystemStatusFormatting {
    static func memoryPercent(_ snapshot: SystemSnapshot) -> String {
        guard let used = snapshot.memoryUsedBytes,
              let total = snapshot.memoryTotalBytes,
              total > 0 else {
            return "--"
        }
        return "\(Int((Double(used) / Double(total) * 100).rounded()))%"
    }

    static func memorySummary(_ snapshot: SystemSnapshot) -> String {
        guard let used = snapshot.memoryUsedBytes,
              let total = snapshot.memoryTotalBytes else {
            return String(localized: "Not Available")
        }
        return "\(ByteCountFormatter.string(fromByteCount: Int64(used), countStyle: .memory)) / \(ByteCountFormatter.string(fromByteCount: Int64(total), countStyle: .memory))"
    }

    static func memoryBreakdown(_ snapshot: SystemSnapshot) -> String? {
        if let app = snapshot.memoryAppBytes, let compressed = snapshot.memoryCompressedBytes {
            return String(
                localized: "App \(memoryBytes(app, compact: true)) · Comp \(memoryBytes(compressed, compact: true))"
            )
        }
        return pressureTitle(snapshot.memoryPressure)
    }

    static func wiredMemoryDetail(_ snapshot: SystemSnapshot) -> String? {
        guard let wired = snapshot.memoryWiredBytes else { return nil }
        return String(localized: "Wired \(memoryBytes(wired, compact: true))")
    }

    static func memoryBytes(_ value: UInt64?, compact: Bool = false) -> String {
        guard let value else {
            return compact ? "--" : String(localized: "Not Available")
        }
        return ByteCountFormatter.string(fromByteCount: Int64(value), countStyle: .memory)
    }

    static func exitIPCompact(_ state: ExitIPProbeState) -> String {
        switch state {
        case .resolved(let location):
            return ExitIPLocationFormatter.compactLabel(for: location)
        case .probing(let previous):
            return previous.map(ExitIPLocationFormatter.compactLabel)
                ?? String(localized: "Probing…")
        case .offline:
            return String(localized: "Offline")
        case .unavailable(let previous):
            return previous.map(ExitIPLocationFormatter.compactLabel) ?? "--"
        case .disabled:
            return "--"
        }
    }

    static func exitIPDetail(_ state: ExitIPProbeState) -> String? {
        switch state {
        case .resolved(let location):
            return ExitIPLocationFormatter.detailLabel(for: location)
        case .probing(let previous):
            return previous.map(ExitIPLocationFormatter.detailLabel)
                ?? String(localized: "Probing…")
        case .offline:
            return String(localized: "Offline")
        case .unavailable(let previous):
            return previous.map(ExitIPLocationFormatter.detailLabel)
                ?? String(localized: "Not Available")
        case .disabled:
            return nil
        }
    }

    static func networkDownload(_ snapshot: SystemSnapshot, compact: Bool = false) -> String {
        guard let down = snapshot.networkDownloadBytesPerSecond,
              snapshot.networkUploadBytesPerSecond != nil else {
            return compact ? "--" : String(localized: "Not Available")
        }
        return "↓ \(rate(down))"
    }

    static func networkUpload(_ snapshot: SystemSnapshot) -> String? {
        guard let up = snapshot.networkUploadBytesPerSecond else { return nil }
        return "↑ \(rate(up))"
    }

    static func batterySummary(_ snapshot: SystemSnapshot) -> String {
        snapshot.battery.map { "\($0.percentage)%" }
            ?? String(localized: "Not Available")
    }

    static func batteryDetail(_ snapshot: SystemSnapshot) -> String? {
        guard let battery = snapshot.battery else { return nil }
        let status = if battery.isCharging {
            String(localized: "Charging")
        } else if battery.isConnectedToPower {
            String(localized: "Connected to Power")
        } else {
            String(localized: "On Battery")
        }
        guard let powerWatts = battery.powerWatts else { return status }
        return "\(status) · \(BatteryPowerFormatting.string(watts: powerWatts))"
    }

    static func pressureTitle(_ pressure: SystemMemoryPressure) -> String? {
        switch pressure {
        case .normal: String(localized: "Normal")
        case .warning: String(localized: "Warning")
        case .critical: String(localized: "Critical")
        case .unavailable: nil
        }
    }

    static func thermalTitle(_ status: SystemThermalStatus) -> String {
        switch status {
        case .nominal: String(localized: "Nominal")
        case .fair: String(localized: "Fair")
        case .serious: String(localized: "Serious")
        case .critical: String(localized: "Critical")
        case .unavailable: String(localized: "Not Available")
        }
    }

    static func percent(_ value: Double?, compact: Bool = false) -> String {
        value.map { String(format: "%.0f%%", $0 * 100) }
            ?? (compact ? "--" : String(localized: "Not Available"))
    }

    static func bytes(_ value: Int64?, compact: Bool = false) -> String {
        value.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
            ?? (compact ? "--" : String(localized: "Not Available"))
    }

    static func rate(_ value: Double) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(max(0, value)), countStyle: .file) + "/s"
    }

    @MainActor
    @ViewBuilder
    static func applicationIcon(_ application: SystemProcessMetric, size: CGFloat = 17) -> some View {
        if let icon = NSRunningApplication(
            processIdentifier: application.processIdentifier
        )?.icon {
            Image(nsImage: icon)
                .resizable()
                .scaledToFit()
                .frame(width: size, height: size)
        } else {
            Image(systemName: "app.fill")
                .font(.system(size: size * 0.72))
                .foregroundStyle(.white.opacity(0.5))
                .frame(width: size, height: size)
        }
    }
}

/// Single-row read-only system status bar for the unified Island dashboard.
/// Surfaces elevated memory, thermal, and disk conditions silently via tinted
/// values and status dots, and expands inline details on click.
struct IslandCompactSystemBar: View {
    @Environment(SystemStatusModuleStore.self) private var store
    @Environment(ExitIPLocationService.self) private var exitIPService
    @Environment(SettingsStore.self) private var settings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var isExpanded: Bool
    var detailsHeight = IslandGeometryResolver.systemDetailsExtraHeight
    @State private var isBarHovering = false

    private var snapshot: SystemSnapshot { store.snapshot }

    var body: some View {
        VStack(spacing: 0) {
            Button {
                if reduceMotion {
                    isExpanded.toggle()
                } else {
                    withAnimation(.smooth(duration: 0.24)) {
                        isExpanded.toggle()
                    }
                }
            } label: {
                HStack(spacing: 0) {
                    compactMetric(
                        systemImage: "cpu",
                        label: "CPU",
                        value: SystemStatusFormatting.percent(snapshot.cpuUsage, compact: true),
                        severity: .normal
                    )
                    barDivider
                    compactMetric(
                        systemImage: "memorychip",
                        label: "Memory",
                        value: SystemStatusFormatting.memoryPercent(snapshot),
                        severity: snapshot.memorySeverity,
                        minimumWidth: settings.islandCompactWidthEnabled ? 108 : 0
                    )
                    barDivider
                    if settings.systemExitIPProbeEnabled {
                        compactMetric(
                            systemImage: "globe",
                            label: nil,
                            value: SystemStatusFormatting.exitIPCompact(exitIPService.state),
                            severity: .normal,
                            monospaced: false,
                            valueFontSize: 11
                        )
                        .help(Text(SystemStatusFormatting.exitIPDetail(exitIPService.state) ?? ""))
                    } else {
                        compactMetric(
                            systemImage: "network",
                            label: nil,
                            value: SystemStatusFormatting.networkDownload(snapshot, compact: true),
                            severity: .normal
                        )
                    }
                    barDivider
                    compactMetric(
                        systemImage: "internaldrive",
                        label: nil,
                        value: SystemStatusFormatting.bytes(snapshot.diskAvailableBytes, compact: true),
                        severity: snapshot.diskSeverity
                    )

                    if let thermalColor = snapshot.thermalSeverity.indicatorColor {
                        HStack(spacing: 3) {
                            Image(systemName: "thermometer.high")
                                .font(.system(size: 9.5, weight: .semibold))
                            Circle()
                                .fill(thermalColor)
                                .frame(width: 5, height: 5)
                        }
                        .foregroundStyle(thermalColor)
                        .padding(.leading, 6)
                        .help(Text(SystemStatusFormatting.thermalTitle(snapshot.thermalStatus)))
                    }

                    Image(systemName: "chevron.down")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(isBarHovering ? 0.80 : 0.44))
                        .rotationEffect(.degrees(isExpanded ? 180 : 0))
                        .frame(width: 16)
                        .padding(.leading, 4)
                }
                .padding(.leading, settings.islandCompactWidthEnabled ? 10 : 12)
                .padding(.trailing, settings.islandCompactWidthEnabled ? 8 : 10)
                .frame(maxWidth: .infinity)
                .frame(height: 40)
                .background {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.white.opacity(isBarHovering || isExpanded ? 0.075 : 0.046))
                        .overlay {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(barBorderColor, lineWidth: 0.75)
                        }
                }
                .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(.plain)
            .onHover { isBarHovering = $0 }
            .accessibilityLabel(Text(isExpanded
                                     ? String(localized: "Hide system details")
                                     : String(localized: "Show system details")))
            .help(Text(isExpanded
                       ? String(localized: "Hide system details")
                       : String(localized: "Show system details")))

            if isExpanded && detailsHeight > 0 {
                let topInset = min(8, detailsHeight)
                ScrollView(.vertical) { expandedDetails }
                    .frame(height: detailsHeight - topInset)
                    .padding(.top, topInset)
                    .transition(reduceMotion
                                ? .opacity
                                : .opacity.combined(with: .move(edge: .top)))
            }
        }
        .clipped()
    }

    private var barBorderColor: Color {
        if let tint = snapshot.highestSeverity.indicatorColor {
            return tint.opacity(0.32)
        }
        return Color.white.opacity(isBarHovering || isExpanded ? 0.14 : 0.08)
    }

    private var barDivider: some View {
        Rectangle()
            .fill(Color.white.opacity(0.08))
            .frame(width: 1, height: 14)
            .padding(.horizontal, settings.islandCompactWidthEnabled ? 4 : 5)
            .accessibilityHidden(true)
    }

    private func compactMetric(
        systemImage: String,
        label: LocalizedStringKey?,
        value: String,
        severity: SystemMetricSeverity,
        minimumWidth: CGFloat = 0,
        monospaced: Bool = true,
        valueFontSize: CGFloat = 11.5
    ) -> some View {
        let tint = severity.indicatorColor
        return HStack(spacing: settings.islandCompactWidthEnabled ? 3 : 4) {
            Image(systemName: systemImage)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(tint?.opacity(0.92) ?? Color.white.opacity(0.48))
            if let label {
                Text(label)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.52))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            Text(value)
                .font(.system(size: valueFontSize, weight: .semibold, design: monospaced ? .rounded : .default))
                .monospacedDigit()
                .foregroundStyle(tint ?? Color.white.opacity(0.92))
                .lineLimit(1)
                .truncationMode(.tail)
                .minimumScaleFactor(0.75)
            if let tint {
                Circle()
                    .fill(tint)
                    .frame(width: 5, height: 5)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, settings.islandCompactWidthEnabled ? 3 : 4)
        .frame(minWidth: minimumWidth, maxWidth: .infinity)
    }

    private var expandedDetails: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                detailPill(
                    title: "Memory",
                    value: SystemStatusFormatting.memorySummary(snapshot),
                    subtitle: SystemStatusFormatting.memoryBreakdown(snapshot),
                    systemImage: "memorychip",
                    severity: snapshot.memorySeverity
                )
                networkDetailPill
                detailPill(
                    title: "Battery",
                    value: SystemStatusFormatting.batterySummary(snapshot),
                    subtitle: SystemStatusFormatting.batteryDetail(snapshot),
                    systemImage: "battery.75percent",
                    severity: .normal
                )
                detailPill(
                    title: "Thermal",
                    value: SystemStatusFormatting.thermalTitle(snapshot.thermalStatus),
                    subtitle: snapshot.isLowPowerModeEnabled
                        ? String(localized: "Low Power Mode")
                        : SystemStatusFormatting.wiredMemoryDetail(snapshot),
                    systemImage: "thermometer.medium",
                    severity: snapshot.thermalSeverity
                )
            }
            .frame(height: 52)

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 7) {
                    Text("Highest memory applications")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.48))
                    Spacer(minLength: 4)
                    Text("CPU")
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(.white.opacity(0.36))
                        .frame(width: 36, alignment: .trailing)
                    Text("Memory")
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(.white.opacity(0.36))
                        .frame(width: 58, alignment: .trailing)
                }

                if snapshot.topApplications.isEmpty {
                    Text("Not Available")
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.36))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    LazyVStack(spacing: 2) {
                        ForEach(snapshot.topApplications.prefix(8)) { application in
                            HStack(spacing: 7) {
                                SystemStatusFormatting.applicationIcon(application, size: 14)
                                Text(application.name)
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundStyle(.white.opacity(0.86))
                                    .lineLimit(1)
                                if application.processCount > 1 {
                                    Text("×\(application.processCount)")
                                        .font(.system(size: 8.5, weight: .medium, design: .rounded))
                                        .monospacedDigit()
                                        .foregroundStyle(.white.opacity(0.38))
                                }
                                Spacer(minLength: 4)
                                Text(SystemStatusFormatting.percent(application.cpuUsage, compact: true))
                                    .font(.system(size: 10, design: .rounded))
                                    .monospacedDigit()
                                    .foregroundStyle(.white.opacity(0.60))
                                    .frame(width: 36, alignment: .trailing)
                                Text(SystemStatusFormatting.memoryBytes(application.memoryBytes, compact: true))
                                    .font(.system(size: 10, design: .rounded))
                                    .monospacedDigit()
                                    .foregroundStyle(.white.opacity(0.76))
                                    .frame(width: 58, alignment: .trailing)
                            }
                            .frame(height: 20)
                        }
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity)
            .frame(minHeight: 116, alignment: .top)
            .background {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.white.opacity(0.038))
                    .overlay {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(IslandVisualStyle.hairline, lineWidth: 0.75)
                    }
            }
        }
    }

    private var networkDetailPill: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Image(systemName: "network")
                    .foregroundStyle(Color.white.opacity(0.46))
                Text("Network")
                    .foregroundStyle(Color.white.opacity(0.46))
                Spacer(minLength: 0)
                if settings.systemExitIPProbeEnabled {
                    Button {
                        exitIPService.refreshNow()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundStyle(Color.white.opacity(exitIPService.state.isProbing ? 0.85 : 0.48))
                    }
                    .buttonStyle(.plain)
                    .disabled(exitIPService.state.isProbing)
                    .help(Text("Refresh exit IP location"))
                    .accessibilityLabel(Text("Refresh exit IP location"))
                }
            }
            .font(.system(size: 8.5, weight: .semibold))
            Text(SystemStatusFormatting.networkDownload(snapshot, compact: true))
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(Color.white.opacity(0.92))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Text(SystemStatusFormatting.networkUpload(snapshot) ?? "↑ --")
                .font(.system(size: 8.5, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(Color.white.opacity(0.46))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.white.opacity(0.045))
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(IslandVisualStyle.hairline, lineWidth: 0.75)
                }
        }
        .help(Text(SystemStatusFormatting.exitIPDetail(exitIPService.state) ?? ""))
    }

    private func detailPill(
        title: LocalizedStringKey,
        value: String,
        subtitle: String?,
        systemImage: String,
        severity: SystemMetricSeverity
    ) -> some View {
        let tint = severity.indicatorColor
        let compactWidth = settings.islandCompactWidthEnabled
        return VStack(alignment: .leading, spacing: compactWidth ? 1 : 2) {
            HStack(spacing: 4) {
                Image(systemName: systemImage)
                    .foregroundStyle(tint?.opacity(0.9) ?? Color.white.opacity(0.46))
                Text(title)
                    .foregroundStyle(Color.white.opacity(0.46))
                if let tint {
                    Circle().fill(tint).frame(width: 4.5, height: 4.5)
                }
                Spacer(minLength: 0)
            }
            .font(.system(size: 8.5, weight: .semibold))
            Text(value)
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(tint ?? Color.white.opacity(0.92))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            if let subtitle {
                Text(subtitle)
                    .font(.system(size: 8.5))
                    .foregroundStyle(tint?.opacity(0.82) ?? Color.white.opacity(0.42))
                    .lineLimit(compactWidth ? 2 : 1)
                    .minimumScaleFactor(0.8)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, compactWidth ? 3 : 5)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.white.opacity(0.045))
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(tint?.opacity(0.28) ?? IslandVisualStyle.hairline, lineWidth: 0.75)
                }
        }
    }
}

struct IslandSystemStatusView: View {
    @Environment(SystemStatusModuleStore.self) private var store

    private let columns = [
        GridItem(.flexible(), spacing: 8),
        GridItem(.flexible(), spacing: 8),
        GridItem(.flexible(), spacing: 8),
    ]

    var body: some View {
        VStack(spacing: 9) {
            IslandModuleHeader(
                title: "System Status",
                subtitle: String(localized: "Read-only Mac status"),
                systemImage: "gauge.with.dots.needle.67percent"
            )

            LazyVGrid(columns: columns, spacing: 8) {
                metricCard(
                    title: "CPU",
                    value: SystemStatusFormatting.percent(store.snapshot.cpuUsage),
                    detail: nil,
                    systemImage: "cpu",
                    severity: .normal
                )
                metricCard(
                    title: "Memory",
                    value: SystemStatusFormatting.memorySummary(store.snapshot),
                    detail: SystemStatusFormatting.pressureTitle(store.snapshot.memoryPressure),
                    systemImage: "memorychip",
                    severity: store.snapshot.memorySeverity
                )
                metricCard(
                    title: "Network",
                    value: SystemStatusFormatting.networkDownload(store.snapshot),
                    detail: SystemStatusFormatting.networkUpload(store.snapshot),
                    systemImage: "network",
                    severity: .normal
                )
                metricCard(
                    title: "Disk",
                    value: SystemStatusFormatting.bytes(store.snapshot.diskAvailableBytes),
                    detail: String(localized: "available"),
                    systemImage: "internaldrive",
                    severity: store.snapshot.diskSeverity
                )
                metricCard(
                    title: "Battery",
                    value: SystemStatusFormatting.batterySummary(store.snapshot),
                    detail: SystemStatusFormatting.batteryDetail(store.snapshot),
                    systemImage: "battery.75percent",
                    severity: .normal
                )
                metricCard(
                    title: "Thermal",
                    value: SystemStatusFormatting.thermalTitle(store.snapshot.thermalStatus),
                    detail: store.snapshot.isLowPowerModeEnabled
                        ? String(localized: "Low Power Mode") : nil,
                    systemImage: "thermometer.medium",
                    severity: store.snapshot.thermalSeverity
                )
            }

            applicationList
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private func metricCard(
        title: LocalizedStringKey,
        value: String,
        detail: String?,
        systemImage: String,
        severity: SystemMetricSeverity
    ) -> some View {
        let tint = severity.indicatorColor
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                Image(systemName: systemImage)
                Text(title)
                if let tint {
                    Circle().fill(tint).frame(width: 5, height: 5)
                }
            }
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(tint?.opacity(0.88) ?? .white.opacity(0.48))
            Text(value)
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .foregroundStyle(tint ?? .white.opacity(0.92))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            if let detail {
                Text(detail)
                    .font(.system(size: 8.5))
                    .foregroundStyle(tint?.opacity(0.78) ?? .white.opacity(0.42))
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .background {
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(Color.white.opacity(0.055))
                .overlay {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .strokeBorder(tint?.opacity(0.28) ?? Color.white.opacity(0.06), lineWidth: 0.75)
                }
        }
    }

    private var applicationList: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Highest usage applications")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.white.opacity(0.52))

            if store.snapshot.topApplications.isEmpty {
                Text("Not Available")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.38))
                    .frame(maxWidth: .infinity, minHeight: 28)
            } else {
                ScrollView(.vertical, showsIndicators: true) {
                    LazyVStack(spacing: 3) {
                        ForEach(store.snapshot.topApplications) { application in
                            HStack(spacing: 8) {
                                SystemStatusFormatting.applicationIcon(application)
                                Text(application.name)
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.white.opacity(0.86))
                                    .lineLimit(1)
                                Spacer()
                                Text(SystemStatusFormatting.percent(application.cpuUsage))
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.white.opacity(0.62))
                                    .frame(width: 42, alignment: .trailing)
                                Text(SystemStatusFormatting.memoryBytes(application.memoryBytes))
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.white.opacity(0.62))
                                    .frame(width: 58, alignment: .trailing)
                            }
                            .frame(height: 21)
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 60, maxHeight: .infinity,
               alignment: .top)
        .layoutPriority(1)
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background {
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(Color.white.opacity(0.04))
        }
    }
}
