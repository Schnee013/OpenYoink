import XCTest
@testable import OpenYoink

@MainActor
final class IslandTimerStoreTests: XCTestCase {
    private func suite() throws -> (UserDefaults, String) {
        let name = "IslandTimerTests-\(UUID().uuidString)"
        return (try XCTUnwrap(UserDefaults(suiteName: name)), name)
    }

    func testPauseResumeUsesRemainingDuration() throws {
        let (defaults, name) = try suite()
        defer { defaults.removePersistentDomain(forName: name) }
        var now = Date(timeIntervalSince1970: 1_000)
        let timer = IslandTimerStore(defaults: defaults, now: { now })
        timer.start(duration: 600)
        now = now.addingTimeInterval(125)
        timer.pause()
        XCTAssertEqual(timer.remaining(), 475, accuracy: 0.001)
        now = now.addingTimeInterval(500)
        XCTAssertEqual(timer.remaining(), 475, accuracy: 0.001)
        timer.resume()
        XCTAssertEqual(timer.remaining(), 475, accuracy: 0.001)
        timer.stop()
    }

    func testRunningTimerRestoresAcrossLaunch() throws {
        let (defaults, name) = try suite()
        defer { defaults.removePersistentDomain(forName: name) }
        var now = Date(timeIntervalSince1970: 2_000)
        let first = IslandTimerStore(defaults: defaults, now: { now })
        first.start(duration: 300)
        first.stop()
        now = now.addingTimeInterval(40)
        let restored = IslandTimerStore(defaults: defaults, now: { now })
        XCTAssertEqual(restored.remaining(), 260, accuracy: 0.001)
        restored.stop()
    }

    func testElapsedTimerRestoresAsFinished() throws {
        let (defaults, name) = try suite()
        defer { defaults.removePersistentDomain(forName: name) }
        var now = Date(timeIntervalSince1970: 3_000)
        let first = IslandTimerStore(defaults: defaults, now: { now })
        first.start(duration: 10)
        first.stop()
        now = now.addingTimeInterval(11)
        let restored = IslandTimerStore(defaults: defaults, now: { now })
        guard case .finished = restored.state else {
            return XCTFail("Expected finished timer after elapsed end date")
        }
    }

    func testSystemTimeJumpFinishesWithoutPollingLoop() throws {
        let (defaults, name) = try suite()
        defer { defaults.removePersistentDomain(forName: name) }
        var now = Date(timeIntervalSince1970: 4_000)
        let timer = IslandTimerStore(defaults: defaults, now: { now })
        timer.start(duration: 60)
        timer.stop()
        now = now.addingTimeInterval(120)
        timer.updateForCurrentTime()
        guard case .finished = timer.state else {
            return XCTFail("Expected clock jump to finish timer")
        }
    }

    func testTickRefreshesFormattedTimeAndProgress() throws {
        let (defaults, name) = try suite()
        defer { defaults.removePersistentDomain(forName: name) }
        var now = Date(timeIntervalSince1970: 5_000)
        let timer = IslandTimerStore(defaults: defaults, now: { now })
        timer.start(duration: 60)
        let initialTick = timer.tick

        now = now.addingTimeInterval(1)
        timer.updateForCurrentTime()

        XCTAssertGreaterThan(timer.tick, initialTick)
        XCTAssertEqual(timer.formattedRemaining, "00:59")
        XCTAssertEqual(timer.progress, 1.0 / 60.0, accuracy: 0.000_001)
        XCTAssertEqual(timer.remainingFraction, 59.0 / 60.0, accuracy: 0.000_001)
        timer.stop()
    }

    func testFlowModeAndGoalPersistAcrossLaunch() throws {
        let (defaults, name) = try suite()
        defer { defaults.removePersistentDomain(forName: name) }

        let first = IslandTimerStore(defaults: defaults)
        XCTAssertEqual(first.mode, .focus)
        first.selectMode(.rest)
        first.setGoal("Read the architecture notes")

        let restored = IslandTimerStore(defaults: defaults)
        XCTAssertEqual(restored.mode, .rest)
        XCTAssertEqual(restored.mode.defaultMinutes, 10)
        XCTAssertEqual(restored.goal, "Read the architecture notes")
    }

    func testLegacyShortAndLongBreakModesDecodeToMergedBreak() throws {
        for legacyRaw in ["shortBreak", "longBreak", "break"] {
            let data = try XCTUnwrap("\"\(legacyRaw)\"".data(using: .utf8))
            let decoded = try JSONDecoder().decode(IslandTimerStore.Mode.self, from: data)
            XCTAssertEqual(decoded, .rest, "Expected \(legacyRaw) to decode as .rest")
        }
    }

    func testMinutesParserSanitizesAndClamps() {
        XCTAssertEqual(IslandTimerMinutesParser.sanitize("4a5m"), "45")
        XCTAssertEqual(IslandTimerMinutesParser.sanitize("１２０"), "120")
        XCTAssertEqual(IslandTimerMinutesParser.sanitize("999"), "360")
        XCTAssertEqual(IslandTimerMinutesParser.parsed("", fallback: 25), 25)
        XCTAssertEqual(IslandTimerMinutesParser.parsed("0", fallback: 25), 25)
        XCTAssertEqual(IslandTimerMinutesParser.parsed("42", fallback: 25), 42)
        XCTAssertEqual(IslandTimerMinutesParser.parsed("500", fallback: 25), 360)
    }

    func testConfiguredMinutesPersistSeparatelyForFocusAndBreak() throws {
        let (defaults, name) = try suite()
        defer { defaults.removePersistentDomain(forName: name) }

        let first = IslandTimerStore(defaults: defaults)
        XCTAssertEqual(first.configuredMinutes(for: .focus), 25)
        XCTAssertEqual(first.configuredMinutes(for: .rest), 10)

        first.setConfiguredMinutes(42, for: .focus)
        first.setConfiguredMinutes(7, for: .rest)
        XCTAssertEqual(first.configuredMinutes(for: .focus), 42)
        XCTAssertEqual(first.configuredMinutes(for: .rest), 7)

        let restored = IslandTimerStore(defaults: defaults)
        XCTAssertEqual(restored.configuredMinutes(for: .focus), 42)
        XCTAssertEqual(restored.configuredMinutes(for: .rest), 7)

        restored.setConfiguredMinutes(0, for: .focus)
        restored.setConfiguredMinutes(999, for: .rest)
        XCTAssertEqual(restored.configuredMinutes(for: .focus), 1)
        XCTAssertEqual(restored.configuredMinutes(for: .rest), 360)
    }

    func testLegacyConfigurationWithoutSavedMinutesFallsBackToDefaults() throws {
        let (defaults, name) = try suite()
        defer { defaults.removePersistentDomain(forName: name) }
        let legacyJSON = try XCTUnwrap(#"{"mode":"shortBreak","goal":"draft"}"#.data(using: .utf8))
        defaults.set(legacyJSON, forKey: "OpenYoink.islandTimerConfiguration")

        let restored = IslandTimerStore(defaults: defaults)
        XCTAssertEqual(restored.mode, .rest)
        XCTAssertEqual(restored.goal, "draft")
        XCTAssertEqual(restored.configuredMinutes(for: .focus), 25)
        XCTAssertEqual(restored.configuredMinutes(for: .rest), 10)
    }

    func testRunningTimerKeepsItsSelectedMode() throws {
        let (defaults, name) = try suite()
        defer { defaults.removePersistentDomain(forName: name) }

        let timer = IslandTimerStore(defaults: defaults)
        timer.selectMode(.rest)
        timer.start(duration: 300)
        timer.selectMode(.focus)

        XCTAssertEqual(timer.mode, .rest)
        timer.stop()
    }

    func testFocusGoalIsUsedForCompactActivity() throws {
        let (defaults, name) = try suite()
        defer { defaults.removePersistentDomain(forName: name) }

        let timer = IslandTimerStore(defaults: defaults)
        var publishedActivity: IslandActivity?
        timer.onActivity = { publishedActivity = $0 }
        timer.setGoal("Finish the timer redesign")
        timer.start(duration: 60)

        XCTAssertEqual(publishedActivity?.title, "Finish the timer redesign")
        XCTAssertEqual(publishedActivity?.systemImage, "scope")
        timer.stop()
    }

    func testGoalLengthIsBoundedBeforePersistence() throws {
        let (defaults, name) = try suite()
        defer { defaults.removePersistentDomain(forName: name) }

        let timer = IslandTimerStore(defaults: defaults)
        timer.setGoal(String(repeating: "x", count: 120))

        XCTAssertEqual(timer.goal.count, 80)
        let restored = IslandTimerStore(defaults: defaults)
        XCTAssertEqual(restored.goal.count, 80)
    }

    func testResolvedCompactActivitySurfacesActiveTimerRegardlessOfSelectedModule() throws {
        let (defaults, name) = try suite()
        defer { defaults.removePersistentDomain(forName: name) }

        let timer = IslandTimerStore(defaults: defaults)
        timer.setGoal("Write notes")
        timer.start(duration: 90)
        defer { timer.stop() }

        let running = IslandRootView.resolvedCompactActivity(
            primary: nil,
            timerEnabled: true,
            timerState: timer.state,
            timerLiveActivity: timer.liveActivity
        )
        XCTAssertEqual(running?.id, "timer.running")
        XCTAssertEqual(running?.title, "Write notes")
        XCTAssertEqual(running?.systemImage, "scope")

        timer.pause()
        let paused = IslandRootView.resolvedCompactActivity(
            primary: nil,
            timerEnabled: true,
            timerState: timer.state,
            timerLiveActivity: timer.liveActivity
        )
        XCTAssertEqual(paused?.id, "timer.running")

        let disabled = IslandRootView.resolvedCompactActivity(
            primary: nil,
            timerEnabled: false,
            timerState: timer.state,
            timerLiveActivity: timer.liveActivity
        )
        XCTAssertNil(disabled)

        let transfer = IslandActivity(
            id: "folders.copy",
            moduleID: .folders,
            priority: .transfer,
            title: "Copying",
            detail: "1 of 2",
            systemImage: "doc.on.doc",
            expiresAt: nil
        )
        let overridden = IslandRootView.resolvedCompactActivity(
            primary: transfer,
            timerEnabled: true,
            timerState: timer.state,
            timerLiveActivity: timer.liveActivity
        )
        XCTAssertEqual(overridden?.id, "folders.copy")
    }
}
