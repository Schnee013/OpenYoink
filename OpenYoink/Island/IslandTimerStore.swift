import Foundation
import Observation

@MainActor
@Observable
final class IslandTimerStore: IslandModule {
    enum Mode: String, Codable, CaseIterable, Sendable {
        case focus
        case rest = "break"

        init(from decoder: any Decoder) throws {
            let container = try decoder.singleValueContainer()
            let raw = try container.decode(String.self)
            switch raw {
            case "focus":
                self = .focus
            case "break", "shortBreak", "longBreak":
                self = .rest
            default:
                throw DecodingError.dataCorruptedError(
                    in: container,
                    debugDescription: "Unknown timer mode: \(raw)"
                )
            }
        }

        var defaultMinutes: Int {
            switch self {
            case .focus: 25
            case .rest: 10
            }
        }

        var title: String {
            switch self {
            case .focus: String(localized: "Focus")
            case .rest: String(localized: "Break")
            }
        }

        var systemImage: String {
            switch self {
            case .focus: "scope"
            case .rest: "cup.and.saucer.fill"
            }
        }
    }

    enum State: Equatable, Sendable {
        case idle
        case running(endDate: Date, originalDuration: TimeInterval)
        case paused(remaining: TimeInterval, originalDuration: TimeInterval)
        case finished(originalDuration: TimeInterval)

        var isActive: Bool {
            switch self {
            case .running, .paused: true
            case .idle, .finished: false
            }
        }
    }

    private struct PersistedState: Codable {
        enum Kind: String, Codable { case running, paused, finished }
        var kind: Kind
        var endDate: Date?
        var remaining: TimeInterval?
        var originalDuration: TimeInterval
    }

    private struct PersistedConfiguration: Codable {
        var mode: Mode
        var goal: String
        var focusMinutes: Int?
        var breakMinutes: Int?
    }

    let descriptor = IslandModuleCatalog.descriptor(for: .timer)

    private static let persistenceKey = "OpenYoink.islandTimerState"
    private static let configurationKey = "OpenYoink.islandTimerConfiguration"

    private let defaults: UserDefaults
    private let nowProvider: @MainActor () -> Date
    @ObservationIgnored
    nonisolated(unsafe) private var tickerTask: Task<Void, Never>?
    private(set) var state: State = .idle
    private(set) var tick = 0
    private(set) var mode: Mode = .focus
    private(set) var goal = ""
    private(set) var focusMinutes: Int = Mode.focus.defaultMinutes
    private(set) var breakMinutes: Int = Mode.rest.defaultMinutes
    var onActivity: (@MainActor (IslandActivity?) -> Void)?
    var onStateChange: (@MainActor () -> Void)?

    init(defaults: UserDefaults = .standard,
         now: @escaping @MainActor () -> Date = Date.init) {
        self.defaults = defaults
        self.nowProvider = now
        restoreConfiguration()
        restore()
    }

    deinit {
        tickerTask?.cancel()
    }

    func start() {
        updateForCurrentTime()
        publishActivity()
        scheduleTickerIfNeeded()
    }

    func stop() {
        tickerTask?.cancel()
        tickerTask = nil
        onActivity?(nil)
    }

    func configuredMinutes(for mode: Mode) -> Int {
        switch mode {
        case .focus: focusMinutes
        case .rest: breakMinutes
        }
    }

    func setConfiguredMinutes(_ minutes: Int, for mode: Mode? = nil) {
        let targetMode = mode ?? self.mode
        let clamped = min(IslandTimerMinutesParser.maximum,
                          max(IslandTimerMinutesParser.minimum, minutes))
        guard configuredMinutes(for: targetMode) != clamped else { return }
        switch targetMode {
        case .focus: focusMinutes = clamped
        case .rest: breakMinutes = clamped
        }
        persistConfiguration()
        onStateChange?()
    }

    func start(minutes: Double) {
        setConfiguredMinutes(Int(minutes.rounded()), for: mode)
        start(duration: max(1, minutes * 60))
    }

    func start(duration: TimeInterval) {
        let duration = max(1, duration)
        state = .running(endDate: nowProvider().addingTimeInterval(duration),
                         originalDuration: duration)
        persist()
        publishActivity()
        scheduleTickerIfNeeded()
        onStateChange?()
    }

    func selectMode(_ mode: Mode) {
        guard state == .idle, self.mode != mode else { return }
        self.mode = mode
        persistConfiguration()
        publishActivity()
        onStateChange?()
    }

    func setGoal(_ goal: String) {
        let sanitized = String(goal.prefix(80))
        guard self.goal != sanitized else { return }
        self.goal = sanitized
        persistConfiguration()
        publishActivity()
        onStateChange?()
    }

    func pause() {
        guard case let .running(endDate, originalDuration) = state else { return }
        state = .paused(remaining: max(0, endDate.timeIntervalSince(nowProvider())),
                        originalDuration: originalDuration)
        stop()
        persist()
        publishActivity()
        onStateChange?()
    }

    func resume() {
        guard case let .paused(remaining, originalDuration) = state else { return }
        state = .running(endDate: nowProvider().addingTimeInterval(max(1, remaining)),
                         originalDuration: originalDuration)
        persist()
        publishActivity()
        scheduleTickerIfNeeded()
        onStateChange?()
    }

    func reset() {
        stop()
        state = .idle
        defaults.removeObject(forKey: Self.persistenceKey)
        onActivity?(nil)
        onStateChange?()
    }

    func acknowledgeFinished() {
        guard case .finished = state else { return }
        reset()
    }

    func remaining(at date: Date? = nil) -> TimeInterval {
        let date = date ?? nowProvider()
        switch state {
        case .idle, .finished:
            return 0
        case let .running(endDate, _):
            // `endDate` itself stays constant while a timer is running. Read
            // the observable tick so SwiftUI invalidates countdown text and
            // progress every time the low-frequency ticker advances.
            _ = tick
            return max(0, endDate.timeIntervalSince(date))
        case let .paused(remaining, _):
            return max(0, remaining)
        }
    }

    var progress: Double {
        let original: TimeInterval
        switch state {
        case let .running(_, duration), let .paused(_, duration), let .finished(duration):
            original = duration
        case .idle:
            return 0
        }
        guard original > 0 else { return 0 }
        return min(1, max(0, 1 - remaining() / original))
    }

    /// Fraction of the selected duration still remaining. The Island timer
    /// visual uses a shrinking ring, which maps more directly to a countdown
    /// than the elapsed-progress value above.
    var remainingFraction: Double {
        1 - progress
    }

    var formattedRemaining: String {
        let total = Int(remaining().rounded(.up))
        return String(format: "%02d:%02d", total / 60, total % 60)
    }

    func updateForCurrentTime() {
        guard case let .running(endDate, originalDuration) = state else { return }
        guard endDate <= nowProvider() else {
            tick &+= 1
            publishActivity()
            return
        }
        completeTimer(originalDuration: originalDuration)
    }

    private func completeTimer(originalDuration: TimeInterval) {
        state = .finished(originalDuration: originalDuration)
        stop()
        persist()
        publishActivity()
        onStateChange?()
    }

    private func scheduleTickerIfNeeded() {
        tickerTask?.cancel()
        guard case .running = state else {
            tickerTask = nil
            return
        }
        tickerTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self else { return }
                self.updateForCurrentTime()
                guard case .running = self.state else { return }
            }
        }
    }

    var liveActivity: IslandActivity? {
        switch state {
        case .idle:
            return nil
        case .running, .paused:
            return IslandActivity(
                id: "timer.running",
                moduleID: .timer,
                priority: .selectedModule,
                title: activityTitle,
                detail: formattedRemaining,
                systemImage: mode.systemImage,
                expiresAt: nil
            )
        case .finished:
            return IslandActivity(
                id: "timer.finished",
                moduleID: .timer,
                priority: .timerFinished,
                title: String(localized: "Timer finished"),
                detail: nil,
                systemImage: "timer",
                expiresAt: nil
            )
        }
    }

    private func publishActivity() {
        onActivity?(liveActivity)
    }

    private var activityTitle: String {
        let trimmedGoal = goal.trimmingCharacters(in: .whitespacesAndNewlines)
        if mode == .focus, !trimmedGoal.isEmpty { return trimmedGoal }
        return mode.title
    }

    private func persistConfiguration() {
        let value = PersistedConfiguration(
            mode: mode,
            goal: goal,
            focusMinutes: focusMinutes,
            breakMinutes: breakMinutes
        )
        guard let data = try? JSONEncoder().encode(value) else { return }
        defaults.set(data, forKey: Self.configurationKey)
    }

    private func restoreConfiguration() {
        guard let data = defaults.data(forKey: Self.configurationKey),
              let value = try? JSONDecoder().decode(PersistedConfiguration.self,
                                                     from: data) else { return }
        mode = value.mode
        goal = String(value.goal.prefix(80))
        if let savedFocus = value.focusMinutes {
            focusMinutes = min(IslandTimerMinutesParser.maximum,
                               max(IslandTimerMinutesParser.minimum, savedFocus))
        }
        if let savedBreak = value.breakMinutes {
            breakMinutes = min(IslandTimerMinutesParser.maximum,
                               max(IslandTimerMinutesParser.minimum, savedBreak))
        }
    }

    private func persist() {
        let value: PersistedState?
        switch state {
        case .idle:
            value = nil
        case let .running(endDate, originalDuration):
            value = .init(kind: .running, endDate: endDate, remaining: nil,
                          originalDuration: originalDuration)
        case let .paused(remaining, originalDuration):
            value = .init(kind: .paused, endDate: nil, remaining: remaining,
                          originalDuration: originalDuration)
        case let .finished(originalDuration):
            value = .init(kind: .finished, endDate: nil, remaining: nil,
                          originalDuration: originalDuration)
        }
        guard let value, let data = try? JSONEncoder().encode(value) else {
            defaults.removeObject(forKey: Self.persistenceKey)
            return
        }
        defaults.set(data, forKey: Self.persistenceKey)
    }

    private func restore() {
        guard let data = defaults.data(forKey: Self.persistenceKey),
              let value = try? JSONDecoder().decode(PersistedState.self, from: data) else {
            state = .idle
            return
        }
        switch value.kind {
        case .running:
            if let endDate = value.endDate, endDate > nowProvider() {
                state = .running(endDate: endDate, originalDuration: value.originalDuration)
            } else {
                completeTimer(originalDuration: value.originalDuration)
                return
            }
        case .paused:
            state = .paused(remaining: max(0, value.remaining ?? 0),
                            originalDuration: value.originalDuration)
        case .finished:
            state = .finished(originalDuration: value.originalDuration)
        }
        publishActivity()
    }
}
