import AppKit
import Darwin
import Foundation
import IOKit.ps
import Observation

enum SystemMemoryPressure: String, Codable, Sendable, Equatable {
    case normal
    case warning
    case critical
    case unavailable
}

enum SystemThermalStatus: String, Codable, Sendable, Equatable {
    case nominal
    case fair
    case serious
    case critical
    case unavailable
}

struct SystemProcessMetric: Identifiable, Codable, Sendable, Equatable {
    let id: String
    let processIdentifier: Int32
    let name: String
    let bundleIdentifier: String?
    let cpuUsage: Double?
    let memoryBytes: UInt64?
    var processCount: Int = 1
}

struct SystemBatteryMetric: Codable, Sendable, Equatable {
    let percentage: Int
    let isCharging: Bool
    let isConnectedToPower: Bool
    let powerWatts: Double?
}

enum SystemMetricSeverity: String, Codable, Sendable, Equatable {
    case normal
    case warning
    case critical
}

struct SystemSnapshot: Codable, Sendable, Equatable {
    var sampledAt: Date
    var cpuUsage: Double?
    var memoryUsedBytes: UInt64?
    var memoryTotalBytes: UInt64?
    var memoryAppBytes: UInt64? = nil
    var memoryWiredBytes: UInt64? = nil
    var memoryCompressedBytes: UInt64? = nil
    var memoryPressure: SystemMemoryPressure
    var diskAvailableBytes: Int64?
    var diskTotalBytes: Int64?
    var networkDownloadBytesPerSecond: Double?
    var networkUploadBytesPerSecond: Double?
    var battery: SystemBatteryMetric?
    var thermalStatus: SystemThermalStatus
    var isLowPowerModeEnabled: Bool
    var topApplications: [SystemProcessMetric]

    var memorySeverity: SystemMetricSeverity {
        switch memoryPressure {
        case .critical: .critical
        case .warning: .warning
        case .normal, .unavailable: .normal
        }
    }

    var thermalSeverity: SystemMetricSeverity {
        switch thermalStatus {
        case .critical: .critical
        case .serious: .warning
        case .nominal, .fair, .unavailable: .normal
        }
    }

    var diskSeverity: SystemMetricSeverity {
        guard let available = diskAvailableBytes,
              let total = diskTotalBytes,
              total > 0 else { return .normal }
        let ratio = Double(available) / Double(total)
        if available < 10_000_000_000 && ratio < 0.05 { return .critical }
        if available < 20_000_000_000 && ratio < 0.10 { return .warning }
        return .normal
    }

    var highestSeverity: SystemMetricSeverity {
        let levels = [memorySeverity, thermalSeverity, diskSeverity]
        if levels.contains(.critical) { return .critical }
        if levels.contains(.warning) { return .warning }
        return .normal
    }

    static func unavailable(at date: Date = Date()) -> Self {
        .init(
            sampledAt: date,
            cpuUsage: nil,
            memoryUsedBytes: nil,
            memoryTotalBytes: nil,
            memoryPressure: .unavailable,
            diskAvailableBytes: nil,
            diskTotalBytes: nil,
            networkDownloadBytesPerSecond: nil,
            networkUploadBytesPerSecond: nil,
            battery: nil,
            thermalStatus: .unavailable,
            isLowPowerModeEnabled: false,
            topApplications: []
        )
    }
}

protocol SystemStatusProviding: Sendable {
    func sample() async -> SystemSnapshot
}

struct SystemCPUTicks: Sendable, Equatable {
    var user: UInt64
    var system: UInt64
    var idle: UInt64
    var nice: UInt64
}

struct SystemNetworkCounters: Sendable, Equatable {
    var received: UInt64
    var sent: UInt64
}

enum SystemMetricMath {
    static func wrappingDelta(previous: UInt64, current: UInt64) -> UInt64 {
        wrappingDelta(previous: previous, current: current, maximum: .max)
    }

    static func wrappingDelta(
        previous: UInt64,
        current: UInt64,
        maximum: UInt64
    ) -> UInt64 {
        current >= previous
            ? current - previous
            : (maximum - previous) + current + 1
    }

    static func cpuUsage(previous: SystemCPUTicks, current: SystemCPUTicks) -> Double? {
        let maximum = UInt64(UInt32.max)
        let user = wrappingDelta(previous: previous.user, current: current.user,
                                 maximum: maximum)
        let system = wrappingDelta(previous: previous.system, current: current.system,
                                   maximum: maximum)
        let idle = wrappingDelta(previous: previous.idle, current: current.idle,
                                 maximum: maximum)
        let nice = wrappingDelta(previous: previous.nice, current: current.nice,
                                 maximum: maximum)
        let total = user + system + idle + nice
        guard total > 0 else { return nil }
        return min(1, max(0, Double(user + system + nice) / Double(total)))
    }

    static func networkRates(
        previous: SystemNetworkCounters,
        current: SystemNetworkCounters,
        elapsed: TimeInterval
    ) -> (download: Double, upload: Double)? {
        guard elapsed > 0 else { return nil }
        return (
            Double(wrappingDelta(previous: previous.received, current: current.received))
                / elapsed,
            Double(wrappingDelta(previous: previous.sent, current: current.sent))
                / elapsed
        )
    }

    static func memoryUsedPages(
        active: UInt64,
        wired: UInt64,
        compressor: UInt64,
        purgeable: UInt64
    ) -> UInt64 {
        active - min(active, purgeable) + wired + compressor
    }
}

enum SystemRefreshPolicy {
    static func interval(
        isSelectedAndExpanded: Bool,
        isLowPowerModeEnabled: Bool,
        thermalStatus: SystemThermalStatus
    ) -> Duration {
        if isLowPowerModeEnabled || thermalStatus == .serious || thermalStatus == .critical {
            return .seconds(15)
        }
        return isSelectedAndExpanded ? .seconds(1) : .seconds(5)
    }
}

/// Pure process-tree memory & CPU aggregator. Groups child helper/renderer
/// processes under their nearest `.regular` GUI ancestor while keeping
/// standalone high-usage processes (such as CLI tools or system web workers)
/// visible.
enum SystemProcessAggregator {
    struct RegularAppInfo: Sendable, Equatable {
        let pid: pid_t
        let name: String
        let bundleIdentifier: String?
    }

    struct ProcessSample: Sendable, Equatable {
        let pid: pid_t
        let parentPID: pid_t
        let name: String
        let cpuUsage: Double?
        let memoryBytes: UInt64
    }

    static func aggregate(
        samples: [ProcessSample],
        regularApps: [RegularAppInfo],
        limit: Int = 8
    ) -> [SystemProcessMetric] {
        // NSWorkspace.runningApplications can occasionally expose multiple
        // transient entries with pid == -1 (or duplicate PIDs during relaunch),
        // and proc_listallpids is an unlocked kernel snapshot that may repeat a
        // PID. Filter invalid PIDs and deduplicate instead of trapping.
        let regularByPID = Dictionary(
            regularApps.filter { $0.pid > 0 }.map { ($0.pid, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        var seenSamplePIDs: Set<pid_t> = []
        var uniqueSamples: [ProcessSample] = []
        uniqueSamples.reserveCapacity(samples.count)
        for sample in samples where sample.pid > 0 {
            if seenSamplePIDs.insert(sample.pid).inserted {
                uniqueSamples.append(sample)
            }
        }
        let parentByPID = Dictionary(
            uniqueSamples.map { ($0.pid, $0.parentPID) },
            uniquingKeysWith: { first, _ in first }
        )

        struct Bucket {
            let id: String
            var representativePID: pid_t
            let name: String
            let bundleIdentifier: String?
            var cpuUsage: Double
            var hasCPU: Bool
            var memoryBytes: UInt64
            var processCount: Int
        }

        var buckets: [String: Bucket] = [:]

        for sample in uniqueSamples {
            let owner = nearestRegularAncestor(
                for: sample.pid,
                regularByPID: regularByPID,
                parentByPID: parentByPID
            )
            let key: String
            let repPID: pid_t
            let displayName: String
            let bundleID: String?
            if let owner {
                key = owner.bundleIdentifier ?? "app:\(owner.pid)"
                repPID = owner.pid
                displayName = owner.name
                bundleID = owner.bundleIdentifier
            } else {
                let normalizedName = sample.name.trimmingCharacters(in: .whitespacesAndNewlines)
                displayName = normalizedName.isEmpty ? "pid:\(sample.pid)" : normalizedName
                key = "proc:\(displayName)"
                repPID = sample.pid
                bundleID = nil
            }

            if var bucket = buckets[key] {
                bucket.memoryBytes &+= sample.memoryBytes
                if let cpu = sample.cpuUsage {
                    bucket.cpuUsage += cpu
                    bucket.hasCPU = true
                }
                bucket.processCount += 1
                buckets[key] = bucket
            } else {
                buckets[key] = Bucket(
                    id: key,
                    representativePID: repPID,
                    name: displayName,
                    bundleIdentifier: bundleID,
                    cpuUsage: sample.cpuUsage ?? 0,
                    hasCPU: sample.cpuUsage != nil,
                    memoryBytes: sample.memoryBytes,
                    processCount: 1
                )
            }
        }

        return buckets.values
            .map { bucket in
                SystemProcessMetric(
                    id: bucket.id,
                    processIdentifier: bucket.representativePID,
                    name: bucket.name,
                    bundleIdentifier: bucket.bundleIdentifier,
                    cpuUsage: bucket.hasCPU ? bucket.cpuUsage : nil,
                    memoryBytes: bucket.memoryBytes,
                    processCount: bucket.processCount
                )
            }
            .sorted { lhs, rhs in
                let lhsMem = lhs.memoryBytes ?? 0
                let rhsMem = rhs.memoryBytes ?? 0
                if lhsMem != rhsMem { return lhsMem > rhsMem }
                let lhsCPU = lhs.cpuUsage ?? 0
                let rhsCPU = rhs.cpuUsage ?? 0
                if lhsCPU != rhsCPU { return lhsCPU > rhsCPU }
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }
            .prefix(max(0, limit))
            .map { $0 }
    }

    private static func nearestRegularAncestor(
        for pid: pid_t,
        regularByPID: [pid_t: RegularAppInfo],
        parentByPID: [pid_t: pid_t]
    ) -> RegularAppInfo? {
        var current = pid
        var visited: Set<pid_t> = []
        var depth = 0
        while current > 1 && depth < 16 {
            if let app = regularByPID[current] { return app }
            guard visited.insert(current).inserted,
                  let parent = parentByPID[current],
                  parent != current else { break }
            current = parent
            depth += 1
        }
        return nil
    }
}

actor SystemStatusSampler: SystemStatusProviding {
    private struct WorkspaceSnapshot: Sendable {
        let regularApps: [SystemProcessAggregator.RegularAppInfo]
        let allWorkspaceApps: [(pid: pid_t, name: String)]
    }

    private struct ProcessCounter: Sendable {
        let cpuNanoseconds: UInt64
        let sampledAt: Date
    }

    private let now: @Sendable () -> Date
    private var previousCPUTicks: SystemCPUTicks?
    private var previousNetworkCounters: SystemNetworkCounters?
    private var previousNetworkDate: Date?
    private var previousProcessCounters: [pid_t: ProcessCounter] = [:]
    private var cachedDisk: (available: Int64?, total: Int64?) = (nil, nil)
    private var diskSampleDate: Date?

    init(now: @escaping @Sendable () -> Date = Date.init) {
        self.now = now
    }

    func sample() async -> SystemSnapshot {
        let date = now()
        let cpuTicks = Self.readCPUTicks()
        let cpuUsage = previousCPUTicks.flatMap { previous in
            cpuTicks.flatMap { SystemMetricMath.cpuUsage(previous: previous, current: $0) }
        }
        previousCPUTicks = cpuTicks

        let memory = Self.readMemory()
        let networkCounters = Self.readNetworkCounters()
        var downloadRate: Double?
        var uploadRate: Double?
        if let previousNetworkCounters,
           let previousNetworkDate,
           let networkCounters,
           let rates = SystemMetricMath.networkRates(
                previous: previousNetworkCounters,
                current: networkCounters,
                elapsed: date.timeIntervalSince(previousNetworkDate)
           ) {
            downloadRate = rates.download
            uploadRate = rates.upload
        }
        previousNetworkCounters = networkCounters
        previousNetworkDate = date

        if diskSampleDate.map({ date.timeIntervalSince($0) >= 30 }) ?? true {
            cachedDisk = Self.readDisk()
            diskSampleDate = date
        }

        let workspace = await Self.runningWorkspaceSnapshot()
        let topApplications = readTopApplications(workspace, at: date)
        let power = Self.readBattery()

        return SystemSnapshot(
            sampledAt: date,
            cpuUsage: cpuUsage,
            memoryUsedBytes: memory.used,
            memoryTotalBytes: memory.total,
            memoryAppBytes: memory.app,
            memoryWiredBytes: memory.wired,
            memoryCompressedBytes: memory.compressed,
            // High occupancy is not the same thing as memory pressure on
            // macOS. DispatchSourceMemoryPressure below owns warning/critical
            // transitions; this initial value remains normal until an actual
            // system pressure event says otherwise.
            memoryPressure: .normal,
            diskAvailableBytes: cachedDisk.available,
            diskTotalBytes: cachedDisk.total,
            networkDownloadBytesPerSecond: downloadRate,
            networkUploadBytesPerSecond: uploadRate,
            battery: power,
            thermalStatus: Self.thermalStatus,
            isLowPowerModeEnabled: ProcessInfo.processInfo.isLowPowerModeEnabled,
            topApplications: topApplications
        )
    }

    private static func readCPUTicks() -> SystemCPUTicks? {
        var info = host_cpu_load_info_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<host_cpu_load_info_data_t>.size / MemoryLayout<integer_t>.size
        )
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        return SystemCPUTicks(
            user: UInt64(info.cpu_ticks.0),
            system: UInt64(info.cpu_ticks.1),
            idle: UInt64(info.cpu_ticks.2),
            nice: UInt64(info.cpu_ticks.3)
        )
    }

    private static func readMemory() -> (
        used: UInt64?,
        total: UInt64?,
        app: UInt64?,
        wired: UInt64?,
        compressed: UInt64?
    ) {
        var stats = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size
        )
        let result = withUnsafeMutablePointer(to: &stats) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        let total = ProcessInfo.processInfo.physicalMemory
        guard result == KERN_SUCCESS else { return (nil, total, nil, nil, nil) }
        var pageSize: vm_size_t = 0
        guard host_page_size(mach_host_self(), &pageSize) == KERN_SUCCESS else {
            return (nil, total, nil, nil, nil)
        }
        let ps = UInt64(pageSize)
        let active = UInt64(stats.active_count)
        let wired = UInt64(stats.wire_count)
        let compressor = UInt64(stats.compressor_page_count)
        let purgeable = UInt64(stats.purgeable_count)
        let internalPages = UInt64(stats.internal_page_count)
        let usedPages = SystemMetricMath.memoryUsedPages(
            active: active,
            wired: wired,
            compressor: compressor,
            purgeable: purgeable
        )
        let appPages = internalPages - min(internalPages, purgeable)
        return (
            usedPages * ps,
            total,
            appPages * ps,
            wired * ps,
            compressor * ps
        )
    }

    private static func readNetworkCounters() -> SystemNetworkCounters? {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0, let first else { return nil }
        defer { freeifaddrs(first) }
        var received: UInt64 = 0
        var sent: UInt64 = 0
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let interface = cursor?.pointee {
            defer { cursor = interface.ifa_next }
            guard let address = interface.ifa_addr,
                  address.pointee.sa_family == UInt8(AF_LINK),
                  (interface.ifa_flags & UInt32(IFF_UP)) != 0,
                  (interface.ifa_flags & UInt32(IFF_LOOPBACK)) == 0,
                  let data = interface.ifa_data?.assumingMemoryBound(to: if_data.self)
            else { continue }
            received &+= UInt64(data.pointee.ifi_ibytes)
            sent &+= UInt64(data.pointee.ifi_obytes)
        }
        return SystemNetworkCounters(received: received, sent: sent)
    }

    private static func readDisk() -> (available: Int64?, total: Int64?) {
        let keys: Set<URLResourceKey> = [
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeTotalCapacityKey,
        ]
        guard let values = try? URL(fileURLWithPath: "/").resourceValues(forKeys: keys)
        else { return (nil, nil) }
        return (
            values.volumeAvailableCapacityForImportantUsage,
            values.volumeTotalCapacity.map(Int64.init)
        )
    }

    private static func runningWorkspaceSnapshot() async -> WorkspaceSnapshot {
        await MainActor.run {
            let apps = NSWorkspace.shared.runningApplications.filter {
                !$0.isTerminated && $0.processIdentifier > 0
            }
            let regular = apps.compactMap { application -> SystemProcessAggregator.RegularAppInfo? in
                guard application.activationPolicy == .regular else { return nil }
                return .init(
                    pid: application.processIdentifier,
                    name: application.localizedName ?? String(localized: "Unknown App"),
                    bundleIdentifier: application.bundleIdentifier
                )
            }
            let all = apps.map { application in
                (
                    pid: application.processIdentifier,
                    name: application.localizedName
                        ?? application.bundleIdentifier
                        ?? String(localized: "Unknown App")
                )
            }
            return WorkspaceSnapshot(regularApps: regular, allWorkspaceApps: all)
        }
    }

    private static let machTimebase: mach_timebase_info_data_t = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        if info.denom == 0 {
            info.numer = 1
            info.denom = 1
        }
        return info
    }()

    /// Converts Mach absolute time ticks (24 MHz on Apple Silicon) to nanoseconds
    /// without overflowing `UInt64` for long-running processes.
    private static func machTicksToNanoseconds(_ ticks: UInt64) -> UInt64 {
        let numer = UInt64(machTimebase.numer)
        let denom = UInt64(machTimebase.denom)
        guard numer != denom else { return ticks }
        let (quotient, remainder) = ticks.quotientAndRemainder(dividingBy: denom)
        return quotient &* numer &+ (remainder &* numer) / denom
    }

    private func readTopApplications(
        _ workspace: WorkspaceSnapshot,
        at date: Date
    ) -> [SystemProcessMetric] {
        let workspaceNameByPID = Dictionary(
            workspace.allWorkspaceApps.filter { $0.pid > 0 }.map { ($0.pid, $0.name) },
            uniquingKeysWith: { first, _ in first }
        )

        var seenPIDs: Set<pid_t> = []
        var candidatePIDs: [pid_t] = []
        let estimatedCount = proc_listallpids(nil, 0)
        if estimatedCount > 0 {
            var buffer = [pid_t](repeating: 0, count: Int(estimatedCount) + 128)
            let actualCount = Int(proc_listallpids(
                &buffer,
                Int32(buffer.count * MemoryLayout<pid_t>.stride)
            ))
            if actualCount > 0 {
                for pid in buffer.prefix(actualCount) where pid > 0 {
                    if seenPIDs.insert(pid).inserted {
                        candidatePIDs.append(pid)
                    }
                }
            }
        }
        if candidatePIDs.isEmpty {
            // Fallback if run inside a restricted sandbox where proc_listallpids returns 0.
            for app in workspace.allWorkspaceApps where app.pid > 0 {
                if seenPIDs.insert(app.pid).inserted {
                    candidatePIDs.append(app.pid)
                }
            }
        }

        var nextCounters: [pid_t: ProcessCounter] = [:]
        var samples: [SystemProcessAggregator.ProcessSample] = []
        let bsdSize = Int32(MemoryLayout<proc_bsdinfo>.stride)
        let taskSize = Int32(MemoryLayout<proc_taskinfo>.stride)

        for pid in candidatePIDs {
            var bsd = proc_bsdinfo()
            let hasBSD = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, bsdSize) == bsdSize
            let parentPID: pid_t = hasBSD ? pid_t(bsd.pbi_ppid) : 0
            let bsdName: String = if hasBSD {
                withUnsafeBytes(of: bsd.pbi_name) { raw in
                    guard let base = raw.bindMemory(to: CChar.self).baseAddress else { return "" }
                    return String(cString: base)
                }
            } else {
                ""
            }

            var rusage = rusage_info_v4()
            let hasRUsage = withUnsafeMutablePointer(to: &rusage) { pointer in
                proc_pid_rusage(
                    pid,
                    RUSAGE_INFO_V4,
                    UnsafeMutableRawPointer(pointer).assumingMemoryBound(to: rusage_info_t?.self)
                )
            } == 0

            var taskInfo = proc_taskinfo()
            let hasTaskInfo = proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &taskInfo, taskSize) == taskSize

            guard hasRUsage || hasTaskInfo else { continue }
            let memoryBytes: UInt64 = hasRUsage ? rusage.ri_phys_footprint : taskInfo.pti_resident_size
            guard memoryBytes > 0 else { continue }

            let cpuUsage: Double?
            let rawCPUTicks: UInt64? = if hasRUsage {
                rusage.ri_user_time &+ rusage.ri_system_time
            } else if hasTaskInfo {
                taskInfo.pti_total_user &+ taskInfo.pti_total_system
            } else {
                nil
            }
            if let rawCPUTicks {
                let cpuNanoseconds = Self.machTicksToNanoseconds(rawCPUTicks)
                nextCounters[pid] = .init(cpuNanoseconds: cpuNanoseconds, sampledAt: date)
                if let previous = previousProcessCounters[pid] {
                    cpuUsage = Double(SystemMetricMath.wrappingDelta(
                        previous: previous.cpuNanoseconds,
                        current: cpuNanoseconds
                    )) / max(1, date.timeIntervalSince(previous.sampledAt) * 1_000_000_000)
                } else {
                    cpuUsage = nil
                }
            } else {
                cpuUsage = nil
            }

            let resolvedName = workspaceNameByPID[pid] ?? (bsdName.isEmpty ? "pid:\(pid)" : bsdName)
            samples.append(.init(
                pid: pid,
                parentPID: parentPID,
                name: resolvedName,
                cpuUsage: cpuUsage,
                memoryBytes: memoryBytes
            ))
        }
        previousProcessCounters = nextCounters

        return SystemProcessAggregator.aggregate(
            samples: samples,
            regularApps: workspace.regularApps,
            limit: 8
        )
    }

    private static func readBattery() -> SystemBatteryMetric? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef]
        else { return nil }
        let registryProperties = BatteryElectricalReader.readRegistryProperties()
        for source in sources {
            guard let description = IOPSGetPowerSourceDescription(info, source)?
                .takeUnretainedValue() as? [String: Any],
                  let type = description[kIOPSTypeKey] as? String,
                  type == kIOPSInternalBatteryType,
                  let maximum = description[kIOPSMaxCapacityKey] as? Int,
                  maximum > 0 else { continue }
            let current = description[kIOPSCurrentCapacityKey] as? Int ?? 0
            let isCharging = description[kIOPSIsChargingKey] as? Bool ?? false
            let isConnectedToPower = description[kIOPSPowerSourceStateKey] as? String
                == kIOPSACPowerValue
            let powerWatts = BatteryElectricalReader.sample(
                powerSourceDescription: description,
                registryProperties: registryProperties
            )?.signedPowerWatts(
                isCharging: isCharging,
                isConnectedToPower: isConnectedToPower
            )
            return .init(
                percentage: min(100, max(0, Int(
                    (Double(current) / Double(maximum) * 100).rounded()
                ))),
                isCharging: isCharging,
                isConnectedToPower: isConnectedToPower,
                powerWatts: powerWatts
            )
        }
        return nil
    }

    private static var thermalStatus: SystemThermalStatus {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: .nominal
        case .fair: .fair
        case .serious: .serious
        case .critical: .critical
        @unknown default: .unavailable
        }
    }
}

struct SystemApplicationAlertEvaluator: Sendable {
    private var cpuThresholdStart: [String: Date] = [:]
    private var cooldownUntil: [String: Date] = [:]

    mutating func alerts(
        for snapshot: SystemSnapshot,
        at date: Date
    ) -> [SystemProcessMetric] {
        let memoryThreshold = max(
            UInt64(2 * 1_024 * 1_024 * 1_024),
            UInt64(Double(snapshot.memoryTotalBytes ?? 0) * 0.15)
        )
        var result: [SystemProcessMetric] = []
        let currentIDs = Set(snapshot.topApplications.map(\.id))
        cpuThresholdStart = cpuThresholdStart.filter { currentIDs.contains($0.key) }

        for application in snapshot.topApplications {
            if let until = cooldownUntil[application.id], until > date { continue }
            let memoryExceeded = (application.memoryBytes ?? 0) > memoryThreshold
            let cpuExceeded = (application.cpuUsage ?? 0) > 0.8
            if cpuExceeded {
                let began = cpuThresholdStart[application.id] ?? date
                cpuThresholdStart[application.id] = began
                if date.timeIntervalSince(began) >= 60 || memoryExceeded {
                    result.append(application)
                    cooldownUntil[application.id] = date.addingTimeInterval(15 * 60)
                    cpuThresholdStart.removeValue(forKey: application.id)
                }
            } else {
                cpuThresholdStart.removeValue(forKey: application.id)
                if memoryExceeded {
                    result.append(application)
                    cooldownUntil[application.id] = date.addingTimeInterval(15 * 60)
                }
            }
        }
        return result
    }
}

@MainActor
@Observable
final class SystemStatusModuleStore: IslandModuleRuntime {
    let descriptor = IslandModuleCatalog.descriptor(for: .system)
    let events: AsyncStream<IslandModuleRuntimeEvent>

    private let provider: any SystemStatusProviding
    private let isSelectedAndExpanded: @MainActor () -> Bool
    private let now: @MainActor () -> Date
    private let continuation: AsyncStream<IslandModuleRuntimeEvent>.Continuation
    @ObservationIgnored private var samplingTask: Task<Void, Never>?
    @ObservationIgnored private var immediateRefreshTask: Task<Void, Never>?
    @ObservationIgnored nonisolated(unsafe) private var notificationTokens: [NSObjectProtocol] = []
    @ObservationIgnored nonisolated(unsafe) private var memoryPressureSource:
        DispatchSourceMemoryPressure?
    @ObservationIgnored nonisolated(unsafe) private var batteryRunLoopSource: CFRunLoopSource?
    private var applicationAlertEvaluator = SystemApplicationAlertEvaluator()
    private var publishedWarningIDs: Set<String> = []
    private var ignoredWarningIDs: Set<String> = []
    private var eventMemoryPressure: SystemMemoryPressure?

    private(set) var snapshot = SystemSnapshot.unavailable()
    private(set) var isRunning = false
    private(set) var alerts: [IslandActivity] = []

    init(
        provider: any SystemStatusProviding = SystemStatusSampler(),
        isSelectedAndExpanded: @escaping @MainActor () -> Bool,
        now: @escaping @MainActor () -> Date = Date.init
    ) {
        self.provider = provider
        self.isSelectedAndExpanded = isSelectedAndExpanded
        self.now = now
        let stream = AsyncStream<IslandModuleRuntimeEvent>.makeStream()
        events = stream.stream
        continuation = stream.continuation
    }

    deinit {
        samplingTask?.cancel()
        immediateRefreshTask?.cancel()
        memoryPressureSource?.cancel()
        if let batteryRunLoopSource { CFRunLoopSourceInvalidate(batteryRunLoopSource) }
        for token in notificationTokens { NotificationCenter.default.removeObserver(token) }
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        registerNotifications()
        startMemoryPressureMonitoring()
        startBatteryMonitoring()
        restartSampling()
    }

    private func restartSampling() {
        samplingTask?.cancel()
        samplingTask = nil
        guard isRunning, ResourceUsageState.shared.samplingAllowed else { return }
        samplingTask = Task { @MainActor [weak self] in
            while let self, !Task.isCancelled, self.isRunning {
                await self.refresh()
                let interval = SystemRefreshPolicy.interval(
                    isSelectedAndExpanded: self.isSelectedAndExpanded(),
                    isLowPowerModeEnabled: self.snapshot.isLowPowerModeEnabled,
                    thermalStatus: self.snapshot.thermalStatus
                )
                try? await Task.sleep(for: interval)
            }
        }
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        samplingTask?.cancel()
        samplingTask = nil
        immediateRefreshTask?.cancel()
        immediateRefreshTask = nil
        unregisterNotifications()
        stopMemoryPressureMonitoring()
        stopBatteryMonitoring()
        alerts = []
        publishedWarningIDs = []
        continuation.yield(.activity(.removeAllActivities))
    }

    func refresh() async {
        guard isRunning, ResourceUsageState.shared.samplingAllowed else { return }
        let next = await provider.sample()
        guard isRunning, !Task.isCancelled, ResourceUsageState.shared.samplingAllowed else { return }
        snapshot = next
        if let eventMemoryPressure { snapshot.memoryPressure = eventMemoryPressure }
        evaluateWarnings()
    }

    func ignoreAlert(id: String) {
        ignoredWarningIDs.insert(id)
        continuation.yield(.activity(.removeActivity(id: id)))
        alerts.removeAll { $0.id == id }
    }

    private func requestImmediateRefresh() {
        guard isRunning else { return }
        immediateRefreshTask?.cancel()
        immediateRefreshTask = Task { @MainActor [weak self] in
            await self?.refresh()
        }
    }

    private func registerNotifications() {
        guard notificationTokens.isEmpty else { return }
        let names: [Notification.Name] = [
            Notification.Name.NSProcessInfoPowerStateDidChange,
            Notification.Name("NSProcessInfoThermalStateDidChangeNotification"),
        ]
        notificationTokens = names.map { name in
            NotificationCenter.default.addObserver(
                forName: name,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.requestImmediateRefresh() }
            }
        }
        _ = ResourceUsageState.shared
        notificationTokens.append(NotificationCenter.default.addObserver(
            forName: .openYoinkResourcePolicyDidChange, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.restartSampling() }
        })
    }

    private func unregisterNotifications() {
        for token in notificationTokens { NotificationCenter.default.removeObserver(token) }
        notificationTokens = []
    }

    /// Deterministic seam used by the DispatchSource bridge and unit tests.
    func processMemoryPressureEvent(_ pressure: SystemMemoryPressure) {
        eventMemoryPressure = pressure
        snapshot.memoryPressure = pressure
        evaluateWarnings()
    }

    private func startMemoryPressureMonitoring() {
        guard memoryPressureSource == nil else { return }
        let source = DispatchSource.makeMemoryPressureSource(
            eventMask: [.normal, .warning, .critical],
            queue: .main
        )
        source.setEventHandler { [weak self, weak source] in
            guard let source else { return }
            let pressure: SystemMemoryPressure
            if source.data.contains(.critical) {
                pressure = .critical
            } else if source.data.contains(.warning) {
                pressure = .warning
            } else {
                pressure = .normal
            }
            MainActor.assumeIsolated {
                self?.processMemoryPressureEvent(pressure)
            }
        }
        memoryPressureSource = source
        source.resume()
    }

    private func stopMemoryPressureMonitoring() {
        memoryPressureSource?.cancel()
        memoryPressureSource = nil
        eventMemoryPressure = nil
    }

    private func startBatteryMonitoring() {
        guard batteryRunLoopSource == nil else { return }
        let context = Unmanaged.passUnretained(self).toOpaque()
        guard let unmanaged = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            let store = Unmanaged<SystemStatusModuleStore>
                .fromOpaque(context)
                .takeUnretainedValue()
            Task { @MainActor in store.requestImmediateRefresh() }
        }, context) else { return }
        let source = unmanaged.takeRetainedValue()
        batteryRunLoopSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
    }

    private func stopBatteryMonitoring() {
        guard let batteryRunLoopSource else { return }
        CFRunLoopRemoveSource(CFRunLoopGetMain(), batteryRunLoopSource, .commonModes)
        CFRunLoopSourceInvalidate(batteryRunLoopSource)
        self.batteryRunLoopSource = nil
    }

    private func evaluateWarnings() {
        // System metrics surface silently via colored dots and value tints in the
        // Island status bar rather than hijacking the compact notch or popping alerts.
        for removedID in publishedWarningIDs {
            continuation.yield(.activity(.removeActivity(id: removedID)))
        }
        publishedWarningIDs = []
        ignoredWarningIDs = []
        alerts = []
    }
}
