import XCTest
@testable import OpenYoink

final class SystemStatusMetricTests: XCTestCase {
    func testCPUUsageUsesTickDifferences() {
        let usage = SystemMetricMath.cpuUsage(
            previous: .init(user: 100, system: 50, idle: 350, nice: 0),
            current: .init(user: 140, system: 70, idle: 420, nice: 10)
        )
        XCTAssertEqual(usage ?? -1, 0.5, accuracy: 0.0001)
    }

    func testCounterRolloverIsHandled() {
        XCTAssertEqual(
            SystemMetricMath.wrappingDelta(previous: UInt64.max - 4, current: 3),
            8
        )
        let rates = SystemMetricMath.networkRates(
            previous: .init(received: UInt64.max - 9, sent: 100),
            current: .init(received: 10, sent: 300),
            elapsed: 2
        )
        XCTAssertEqual(rates?.download, 10)
        XCTAssertEqual(rates?.upload, 100)
    }

    func testCPUTickRolloverUsesMachThirtyTwoBitCounterWidth() {
        let maximum = UInt64(UInt32.max)
        let usage = SystemMetricMath.cpuUsage(
            previous: .init(user: maximum - 4, system: 10, idle: maximum - 9, nice: 0),
            current: .init(user: 5, system: 20, idle: 10, nice: 0)
        )
        XCTAssertEqual(usage ?? -1, 20.0 / 40.0, accuracy: 0.0001)
    }

    func testMemoryUsedExcludesPurgeableActivePages() {
        XCTAssertEqual(SystemMetricMath.memoryUsedPages(
            active: 100,
            wired: 30,
            compressor: 20,
            purgeable: 10
        ), 140)
        XCTAssertEqual(SystemMetricMath.memoryUsedPages(
            active: 5,
            wired: 3,
            compressor: 2,
            purgeable: 20
        ), 5)
    }

    func testAdaptiveRefreshIntervals() {
        XCTAssertEqual(SystemRefreshPolicy.interval(
            isSelectedAndExpanded: true,
            isLowPowerModeEnabled: false,
            thermalStatus: .nominal
        ), .seconds(1))
        XCTAssertEqual(SystemRefreshPolicy.interval(
            isSelectedAndExpanded: false,
            isLowPowerModeEnabled: false,
            thermalStatus: .nominal
        ), .seconds(5))
        XCTAssertEqual(SystemRefreshPolicy.interval(
            isSelectedAndExpanded: true,
            isLowPowerModeEnabled: true,
            thermalStatus: .nominal
        ), .seconds(15))
        XCTAssertEqual(SystemRefreshPolicy.interval(
            isSelectedAndExpanded: true,
            isLowPowerModeEnabled: false,
            thermalStatus: .critical
        ), .seconds(15))
    }

    @MainActor
    func testMemoryPressureEventUpdatesSnapshotSilentlyWithoutAlertBanner() async {
        let provider = FixedSystemProvider(snapshot: .unavailable())
        let store = SystemStatusModuleStore(
            provider: provider,
            isSelectedAndExpanded: { false }
        )
        store.start()
        await store.refresh()
        store.processMemoryPressureEvent(.critical)
        XCTAssertEqual(store.snapshot.memoryPressure, .critical)
        XCTAssertEqual(store.snapshot.memorySeverity, .critical)
        XCTAssertEqual(store.snapshot.highestSeverity, .critical)
        XCTAssertTrue(store.alerts.isEmpty)
        store.processMemoryPressureEvent(.warning)
        XCTAssertEqual(store.snapshot.memorySeverity, .warning)
        XCTAssertTrue(store.alerts.isEmpty)
        store.stop()
    }

    func testSnapshotDiskAndThermalSeverityLevels() {
        var snapshot = SystemSnapshot.unavailable()
        XCTAssertEqual(snapshot.highestSeverity, .normal)

        snapshot.thermalStatus = .serious
        XCTAssertEqual(snapshot.thermalSeverity, .warning)
        XCTAssertEqual(snapshot.highestSeverity, .warning)

        snapshot.thermalStatus = .nominal
        snapshot.diskTotalBytes = 250_000_000_000
        snapshot.diskAvailableBytes = 15_000_000_000
        XCTAssertEqual(snapshot.diskSeverity, .warning)

        snapshot.diskAvailableBytes = 8_000_000_000
        XCTAssertEqual(snapshot.diskSeverity, .critical)
        XCTAssertEqual(snapshot.highestSeverity, .critical)
    }

    func testApplicationCPURequiresSixtySecondsAndThenCoolsDown() {
        var evaluator = SystemApplicationAlertEvaluator()
        let start = Date(timeIntervalSince1970: 1_000)
        var snapshot = snapshotWithApplication(cpu: 0.9, memory: 100)
        XCTAssertTrue(evaluator.alerts(for: snapshot, at: start).isEmpty)
        XCTAssertEqual(evaluator.alerts(for: snapshot,
                                        at: start.addingTimeInterval(60)).count, 1)
        XCTAssertTrue(evaluator.alerts(for: snapshot,
                                       at: start.addingTimeInterval(120)).isEmpty)

        snapshot = snapshotWithApplication(cpu: 0.1, memory: 3_000_000_000)
        XCTAssertTrue(evaluator.alerts(for: snapshot,
                                       at: start.addingTimeInterval(959)).isEmpty)
        XCTAssertEqual(evaluator.alerts(for: snapshot,
                                        at: start.addingTimeInterval(961)).count, 1)
    }

    func testApplicationMemoryThresholdIsMaxOfTwoGBAndFifteenPercent() {
        var evaluator = SystemApplicationAlertEvaluator()
        let date = Date(timeIntervalSince1970: 2_000)
        var snapshot = snapshotWithApplication(cpu: 0, memory: 2_100_000_000)
        snapshot.memoryTotalBytes = 64_000_000_000
        XCTAssertTrue(evaluator.alerts(for: snapshot, at: date).isEmpty)

        snapshot = snapshotWithApplication(cpu: 0, memory: 10_000_000_000)
        snapshot.memoryTotalBytes = 64_000_000_000
        XCTAssertEqual(evaluator.alerts(for: snapshot,
                                        at: date.addingTimeInterval(1)).count, 1)
    }

    func testProcessAggregatorGroupsChildHelpersAndRetainsStandaloneProcesses() {
        let regularApps: [SystemProcessAggregator.RegularAppInfo] = [
            .init(pid: 100, name: "Browser", bundleIdentifier: "com.example.browser"),
            .init(pid: 200, name: "Chat", bundleIdentifier: "com.example.chat"),
        ]
        let samples: [SystemProcessAggregator.ProcessSample] = [
            .init(pid: 100, parentPID: 1, name: "Browser", cpuUsage: 0.10, memoryBytes: 200_000_000),
            .init(pid: 101, parentPID: 100, name: "Browser Helper", cpuUsage: 0.25, memoryBytes: 1_800_000_000),
            .init(pid: 102, parentPID: 101, name: "Browser GPU", cpuUsage: 0.05, memoryBytes: 600_000_000),
            .init(pid: 200, parentPID: 1, name: "Chat", cpuUsage: 0.02, memoryBytes: 500_000_000),
            .init(pid: 300, parentPID: 1, name: "node", cpuUsage: 0.15, memoryBytes: 900_000_000),
            .init(pid: 301, parentPID: 1, name: "node", cpuUsage: 0.05, memoryBytes: 300_000_000),
        ]

        let result = SystemProcessAggregator.aggregate(
            samples: samples,
            regularApps: regularApps,
            limit: 8
        )
        XCTAssertEqual(result.map(\.name), ["Browser", "node", "Chat"])
        XCTAssertEqual(result[0].memoryBytes, 2_600_000_000)
        XCTAssertEqual(result[0].processCount, 3)
        XCTAssertEqual(result[0].cpuUsage ?? -1, 0.40, accuracy: 0.0001)
        XCTAssertEqual(result[1].memoryBytes, 1_200_000_000)
        XCTAssertEqual(result[1].processCount, 2)
        XCTAssertEqual(result[2].memoryBytes, 500_000_000)
        XCTAssertEqual(result[2].processCount, 1)
    }

    func testProcessAggregatorToleratesDuplicateAndInvalidPIDs() {
        let regularApps: [SystemProcessAggregator.RegularAppInfo] = [
            .init(pid: -1, name: "LaunchingA", bundleIdentifier: "com.example.a"),
            .init(pid: -1, name: "LaunchingB", bundleIdentifier: "com.example.b"),
            .init(pid: 100, name: "Browser", bundleIdentifier: "com.example.browser"),
            .init(pid: 100, name: "Browser Duplicate", bundleIdentifier: "com.example.browser"),
        ]
        let samples: [SystemProcessAggregator.ProcessSample] = [
            .init(pid: -1, parentPID: 1, name: "Invalid", cpuUsage: 0.1, memoryBytes: 999_000_000),
            .init(pid: 100, parentPID: 1, name: "Browser", cpuUsage: 0.10, memoryBytes: 400_000_000),
            .init(pid: 100, parentPID: 1, name: "Browser", cpuUsage: 0.10, memoryBytes: 400_000_000),
            .init(pid: 101, parentPID: 100, name: "Browser Helper", cpuUsage: 0.20, memoryBytes: 600_000_000),
        ]

        let result = SystemProcessAggregator.aggregate(
            samples: samples,
            regularApps: regularApps,
            limit: 8
        )
        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(result[0].name, "Browser")
        XCTAssertEqual(result[0].memoryBytes, 1_000_000_000)
        XCTAssertEqual(result[0].processCount, 2)
    }

    func testExitIPLocationFormatterMatchesChineseAndEnglishAndDeduplicatesCityStates() {
        let now = Date(timeIntervalSince1970: 1_000)
        let usZh = ExitIPLocation(
            countryCode: "US", country: "美国", region: "加利福尼亚州",
            city: "圣何塞", fetchedAt: now, languageCode: "zh-CN"
        )
        XCTAssertEqual(ExitIPLocationFormatter.compactLabel(for: usZh), "美国 · 加利福尼亚")
        XCTAssertEqual(ExitIPLocationFormatter.detailLabel(for: usZh), "美国 · 加利福尼亚州 · 圣何塞")

        let usEn = ExitIPLocation(
            countryCode: "US", country: "United States", region: "California",
            city: "San Jose", fetchedAt: now, languageCode: "en"
        )
        XCTAssertEqual(ExitIPLocationFormatter.compactLabel(for: usEn), "US · California")
        XCTAssertEqual(ExitIPLocationFormatter.detailLabel(for: usEn), "United States · California · San Jose")

        let sgZh = ExitIPLocation(
            countryCode: "SG", country: "新加坡", region: "新加坡",
            city: "新加坡", fetchedAt: now, languageCode: "zh-CN"
        )
        XCTAssertEqual(ExitIPLocationFormatter.compactLabel(for: sgZh), "新加坡")
        XCTAssertEqual(ExitIPLocationFormatter.detailLabel(for: sgZh), "新加坡")

        let cnZh = ExitIPLocation(
            countryCode: "CN", country: "中国", region: "北京市",
            city: "北京", fetchedAt: now, languageCode: "zh-CN"
        )
        XCTAssertEqual(ExitIPLocationFormatter.compactLabel(for: cnZh), "中国 · 北京")

        XCTAssertEqual(ExitIPProbeLanguage.resolve(preference: .chinese), "zh-CN")
        XCTAssertEqual(ExitIPProbeLanguage.resolve(preference: .english), "en")
        XCTAssertEqual(ExitIPProbeLanguage.resolve(preference: .system, preferredLanguages: ["zh-Hans-CN"]), "zh-CN")
        XCTAssertEqual(ExitIPProbeLanguage.resolve(preference: .system, preferredLanguages: ["en-US"]), "en")
    }

    func testExitIPResponseParsersDecodeIPWhoIsAndIPInfo() throws {
        let date = Date(timeIntervalSince1970: 5_000)
        let ipWhoIsJSON = Data(#"{"success":true,"country":"美国","country_code":"US","region":"加利福尼亚州","city":"聖荷西"}"#.utf8)
        let parsedPrimary = try XCTUnwrap(
            ExitIPResponseParser.parseIPWhoIs(ipWhoIsJSON, languageCode: "zh-CN", at: date)
        )
        XCTAssertEqual(parsedPrimary.countryCode, "US")
        XCTAssertEqual(parsedPrimary.region, "加利福尼亚州")

        let ipWhoIsFail = Data(#"{"success":false}"#.utf8)
        XCTAssertNil(ExitIPResponseParser.parseIPWhoIs(ipWhoIsFail, languageCode: "en", at: date))

        let ipInfoJSON = Data(#"{"country":"SG","region":"Singapore","city":"Singapore"}"#.utf8)
        let parsedFallback = try XCTUnwrap(
            ExitIPResponseParser.parseIPInfo(ipInfoJSON, languageCode: "zh-CN", at: date)
        )
        XCTAssertEqual(ExitIPLocationFormatter.compactLabel(for: parsedFallback), "新加坡")
    }

    func testSandboxContainerMigratorCopiesMissingFilesAndPreferencesWithoutOverwriting() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("OpenYoink-MigrationTest-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let bundleID = "com.weijue.OpenYoink.Test"
        let fakeHome = root.appendingPathComponent("Home", isDirectory: true)
        let sourceSupport = fakeHome
            .appendingPathComponent("Library/Containers/\(bundleID)/Data/Library/Application Support/OpenYoink", isDirectory: true)
        let sourcePrefsDir = fakeHome
            .appendingPathComponent("Library/Containers/\(bundleID)/Data/Library/Preferences", isDirectory: true)
        let destSupport = root.appendingPathComponent("DestSupport", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceSupport, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: sourcePrefsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destSupport, withIntermediateDirectories: true)

        try "favorites-data".write(to: sourceSupport.appendingPathComponent("folder-favorites.json"), atomically: true, encoding: .utf8)
        try "old-shelf".write(to: sourceSupport.appendingPathComponent("shelf.json"), atomically: true, encoding: .utf8)
        try "existing-shelf".write(to: destSupport.appendingPathComponent("shelf.json"), atomically: true, encoding: .utf8)

        let plistData = try PropertyListSerialization.data(
            fromPropertyList: [
                "OpenYoink.shelfWidth": 360.0,
                "OpenYoink.classicHoverRevealEnabled": false,
                "UnrelatedKey": "ignored",
            ],
            format: .binary,
            options: 0
        )
        try plistData.write(to: sourcePrefsDir.appendingPathComponent("\(bundleID).plist"))

        let suiteName = "OpenYoink.MigrationTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set(400.0, forKey: "OpenYoink.shelfWidth")

        let migrated = SandboxContainerMigrator.migrateIfNeeded(
            bundleIdentifier: bundleID,
            defaults: defaults,
            defaultsDomainName: suiteName,
            destinationSupportURL: destSupport,
            homeDirectoryURL: fakeHome,
            isSandboxed: false,
            isUITesting: false
        )
        XCTAssertTrue(migrated)
        XCTAssertTrue(defaults.bool(forKey: SandboxContainerMigrator.sentinelKey))
        // Existing files & prefs are preserved; missing ones are migrated.
        XCTAssertEqual(
            try String(contentsOf: destSupport.appendingPathComponent("folder-favorites.json"), encoding: .utf8),
            "favorites-data"
        )
        XCTAssertEqual(
            try String(contentsOf: destSupport.appendingPathComponent("shelf.json"), encoding: .utf8),
            "existing-shelf"
        )
        XCTAssertEqual(defaults.double(forKey: "OpenYoink.shelfWidth"), 400.0, accuracy: 0.001)
        XCTAssertEqual(defaults.object(forKey: "OpenYoink.classicHoverRevealEnabled") as? Bool, false)
        XCTAssertNil(defaults.object(forKey: "UnrelatedKey"))

        // Second run is an idempotent no-op.
        XCTAssertFalse(SandboxContainerMigrator.migrateIfNeeded(
            bundleIdentifier: bundleID,
            defaults: defaults,
            destinationSupportURL: destSupport,
            homeDirectoryURL: fakeHome,
            isSandboxed: false,
            isUITesting: false
        ))
    }

    private func snapshotWithApplication(cpu: Double, memory: UInt64) -> SystemSnapshot {
        var snapshot = SystemSnapshot.unavailable(at: Date(timeIntervalSince1970: 0))
        snapshot.memoryTotalBytes = 8_000_000_000
        snapshot.topApplications = [
            .init(id: "com.example.app", processIdentifier: 42, name: "Example",
                  bundleIdentifier: "com.example.app", cpuUsage: cpu,
                  memoryBytes: memory),
        ]
        return snapshot
    }
}

private actor FixedSystemProvider: SystemStatusProviding {
    let fixedSnapshot: SystemSnapshot

    init(snapshot: SystemSnapshot) {
        fixedSnapshot = snapshot
    }

    func sample() async -> SystemSnapshot { fixedSnapshot }
}
