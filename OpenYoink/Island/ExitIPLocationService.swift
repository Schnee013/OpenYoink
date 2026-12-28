import AppKit
import Foundation
import Network
import Observation
import os
import OSLog
import SystemConfiguration

struct ExitIPLocation: Codable, Sendable, Equatable {
    let countryCode: String?
    let country: String
    let region: String?
    let city: String?
    let fetchedAt: Date
    let languageCode: String
}

enum ExitIPProbeState: Sendable, Equatable {
    case disabled
    case probing(previous: ExitIPLocation?)
    case resolved(ExitIPLocation)
    case offline
    case unavailable(previous: ExitIPLocation?)

    var latestLocation: ExitIPLocation? {
        switch self {
        case .resolved(let location):
            return location
        case .probing(let previous), .unavailable(let previous):
            return previous
        case .disabled, .offline:
            return nil
        }
    }

    var isProbing: Bool {
        if case .probing = self { return true }
        return false
    }
}

enum ExitIPProbeLanguage {
    static func resolve(
        preference: SettingsStore.LanguagePreference,
        preferredLanguages: [String] = Locale.preferredLanguages
    ) -> String {
        switch preference {
        case .chinese:
            return "zh-CN"
        case .english:
            return "en"
        case .system:
            let primary = preferredLanguages.first?.lowercased() ?? ""
            return primary.hasPrefix("zh") ? "zh-CN" : "en"
        }
    }
}

enum ExitIPLocationFormatter {
    private static let chineseAdminSuffixes = [
        "特别行政区", "自治区", "省", "市", "州", "都", "府",
    ]

    /// Concise `Country · Region` string sized for the always-visible Island
    /// status bar, matched to the app's active language (`zh-CN` or `en`).
    static func compactLabel(for location: ExitIPLocation) -> String {
        let isChinese = location.languageCode.lowercased().hasPrefix("zh")
        let country = normalizedCountry(location, isChinese: isChinese, compact: true)
        let aliases = countryAliases(for: location, resolvedCountry: country)
        let subRegion = normalizedSubRegion(
            primary: location.region,
            fallback: location.city,
            countryAliases: aliases,
            isChinese: isChinese
        )
        guard let subRegion, !subRegion.isEmpty else { return country }
        return "\(country) · \(subRegion)"
    }

    /// Full `Country · Region · City` string for tooltips and expanded details.
    static func detailLabel(for location: ExitIPLocation) -> String {
        let isChinese = location.languageCode.lowercased().hasPrefix("zh")
        let country = normalizedCountry(location, isChinese: isChinese, compact: false)
        var parts = [country]
        var seen = countryAliases(for: location, resolvedCountry: country)
        if let region = cleaned(location.region),
           !isDuplicate(region, against: seen) {
            parts.append(region)
            seen.append(region)
        }
        if let city = cleaned(location.city),
           !isDuplicate(city, against: seen) {
            parts.append(city)
        }
        return parts.joined(separator: " · ")
    }

    private static func countryAliases(
        for location: ExitIPLocation,
        resolvedCountry: String
    ) -> [String] {
        var aliases = [resolvedCountry]
        if let raw = cleaned(location.country) {
            aliases.append(raw)
        }
        if let code = cleaned(location.countryCode)?.uppercased() {
            aliases.append(code)
            for localeID in ["en", "zh-Hans"] {
                if let localized = Locale(identifier: localeID).localizedString(forRegionCode: code),
                   !localized.isEmpty {
                    aliases.append(localized)
                }
            }
        }
        return aliases
    }

    private static func normalizedCountry(
        _ location: ExitIPLocation,
        isChinese: Bool,
        compact: Bool
    ) -> String {
        let code = location.countryCode?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if !isChinese, compact, let code {
            switch code {
            case "US": return "US"
            case "GB": return "UK"
            default: break
            }
        }
        let raw = location.country.trimmingCharacters(in: .whitespacesAndNewlines)
        if let code, !code.isEmpty {
            let locale = Locale(identifier: isChinese ? "zh-Hans" : "en")
            if let localized = locale.localizedString(forRegionCode: code), !localized.isEmpty {
                if isChinese {
                    // Prefer localized Chinese region name if upstream returned English/code.
                    if raw.isEmpty || raw.allSatisfy(\.isASCII) {
                        return localized
                    }
                    return raw
                } else {
                    return localized
                }
            }
        }
        return raw.isEmpty ? (code ?? "--") : raw
    }

    private static func normalizedSubRegion(
        primary: String?,
        fallback: String?,
        countryAliases: [String],
        isChinese: Bool
    ) -> String? {
        let rawCandidate = cleaned(primary) ?? cleaned(fallback)
        guard var candidate = rawCandidate else { return nil }
        if isChinese {
            candidate = stripChineseAdminSuffix(candidate)
        }
        if isDuplicate(candidate, against: countryAliases) {
            return nil
        }
        return candidate
    }

    private static func stripChineseAdminSuffix(_ value: String) -> String {
        for suffix in chineseAdminSuffixes {
            if value.hasSuffix(suffix) {
                let stem = String(value.dropLast(suffix.count))
                if stem.count >= 2 { return stem }
            }
        }
        return value
    }

    private static func cleaned(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else { return nil }
        return trimmed
    }

    private static func isDuplicate(_ candidate: String, against existing: [String]) -> Bool {
        let normalizedCandidate = candidate.lowercased()
        return existing.contains { item in
            let normalizedItem = item.lowercased()
            return normalizedItem == normalizedCandidate
                || normalizedItem.contains(normalizedCandidate)
                || normalizedCandidate.contains(normalizedItem)
        }
    }
}

enum ExitIPResponseParser {
    private struct IPWhoIsPayload: Decodable {
        let success: Bool?
        let country: String?
        let countryCode: String?
        let region: String?
        let city: String?

        enum CodingKeys: String, CodingKey {
            case success
            case country
            case countryCode = "country_code"
            case region
            case city
        }
    }

    private struct IPInfoPayload: Decodable {
        let country: String?
        let region: String?
        let city: String?
    }

    static func parseIPWhoIs(
        _ data: Data,
        languageCode: String,
        at date: Date
    ) -> ExitIPLocation? {
        guard let payload = try? JSONDecoder().decode(IPWhoIsPayload.self, from: data),
              payload.success != false else { return nil }
        let country = payload.country?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let code = payload.countryCode?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !country.isEmpty || !(code?.isEmpty ?? true) else { return nil }
        return ExitIPLocation(
            countryCode: code,
            country: country,
            region: payload.region,
            city: payload.city,
            fetchedAt: date,
            languageCode: languageCode
        )
    }

    static func parseIPInfo(
        _ data: Data,
        languageCode: String,
        at date: Date
    ) -> ExitIPLocation? {
        guard let payload = try? JSONDecoder().decode(IPInfoPayload.self, from: data),
              let code = payload.country?.trimmingCharacters(in: .whitespacesAndNewlines),
              !code.isEmpty else { return nil }
        return ExitIPLocation(
            countryCode: code,
            country: code,
            region: payload.region,
            city: payload.city,
            fetchedAt: date,
            languageCode: languageCode
        )
    }
}

/// Bridges C-style `SCDynamicStore` callbacks back to Swift and owns teardown
/// cleanly inside a `Sendable` wrapper so `@MainActor` `deinit` remains safe
/// under Swift 6 strict concurrency.
private final class DynamicStoreObserver: @unchecked Sendable {
    private final class CallbackBox {
        let onChange: @Sendable () -> Void
        init(onChange: @escaping @Sendable () -> Void) {
            self.onChange = onChange
        }
    }

    private struct LockedState: @unchecked Sendable {
        var store: SCDynamicStore?
    }

    private let state: OSAllocatedUnfairLock<LockedState>

    init?(queue: DispatchQueue, keys: [CFString], onChange: @escaping @Sendable () -> Void) {
        let box = CallbackBox(onChange: onChange)
        var context = SCDynamicStoreContext(
            version: 0,
            info: Unmanaged.passUnretained(box).toOpaque(),
            retain: { info in
                UnsafeRawPointer(Unmanaged<CallbackBox>.fromOpaque(info).retain().toOpaque())
            },
            release: { info in
                Unmanaged<CallbackBox>.fromOpaque(info).release()
            },
            copyDescription: nil
        )
        let callback: SCDynamicStoreCallBack = { _, _, info in
            guard let info else { return }
            let box = Unmanaged<CallbackBox>.fromOpaque(info).takeUnretainedValue()
            box.onChange()
        }
        guard let store = SCDynamicStoreCreate(
            nil,
            "com.weijue.OpenYoink.ExitIPMonitor" as CFString,
            callback,
            &context
        ),
        SCDynamicStoreSetNotificationKeys(store, keys as CFArray, nil),
        SCDynamicStoreSetDispatchQueue(store, queue) else {
            return nil
        }
        self.state = OSAllocatedUnfairLock(initialState: LockedState(store: store))
    }

    func invalidate() {
        let detached: LockedState = state.withLock { current in
            let existing = current
            current.store = nil
            return existing
        }
        if let store = detached.store {
            SCDynamicStoreSetDispatchQueue(store, nil)
        }
    }

    deinit {
        invalidate()
    }
}

/// Ultra-low-cost, purely event-driven exit IP geolocation probe.
/// Never polls on a timer: issues a single ~135 B HTTPS GET only on startup,
/// debounced network/proxy configuration changes, language switches, or manual refresh.
@MainActor
@Observable
final class ExitIPLocationService {
    struct FetchResult: Sendable {
        let location: ExitIPLocation?
        let bytesReceived: Int
        let attempts: Int
    }

    typealias LocationFetcher = @Sendable (String) async -> FetchResult

    static let defaultDebounceDelay: Duration = .seconds(2)
    static let defaultWakeSettlingDelay: Duration = .seconds(3)
    static let defaultAutoProbeCooldown: Duration = .seconds(10)
    static let defaultRetryDelays: [Duration] = [.seconds(3), .seconds(8), .seconds(20)]

    private(set) var state: ExitIPProbeState = .disabled
    private(set) var requestCount = 0
    private(set) var totalBytesReceived = 0
    private(set) var lastLatencyMilliseconds: Int?

    @ObservationIgnored private let debounceDelay: Duration
    @ObservationIgnored private let wakeSettlingDelay: Duration
    @ObservationIgnored private let autoProbeCooldown: Duration
    @ObservationIgnored private let retryDelays: [Duration]
    @ObservationIgnored private let startsSystemMonitors: Bool
    @ObservationIgnored private let fetcher: LocationFetcher
    @ObservationIgnored private let workspaceNotificationCenter: NotificationCenter

    @ObservationIgnored private let logger = Log.make(category: "ExitIPProbe")
    @ObservationIgnored private let monitorQueue = DispatchQueue(
        label: "com.weijue.OpenYoink.exit-ip-monitor",
        qos: .utility
    )
    @ObservationIgnored private var pathMonitor: NWPathMonitor?
    @ObservationIgnored private var dynamicStoreObserver: DynamicStoreObserver?
    @ObservationIgnored nonisolated(unsafe) private var wakeObserver: NSObjectProtocol?
    @ObservationIgnored private var debounceTask: Task<Void, Never>?
    @ObservationIgnored private var retryTask: Task<Void, Never>?
    @ObservationIgnored private var probeTask: Task<Void, Never>?
    @ObservationIgnored private var probeGeneration: UInt64 = 0
    @ObservationIgnored private var retryAttempt = 0
    @ObservationIgnored private var isMonitoring = false
    @ObservationIgnored private var isNetworkSatisfied = true
    @ObservationIgnored private var hasObservedInitialPath = false
    @ObservationIgnored private var lastPathFingerprint: String?
    @ObservationIgnored private var lastProbeStartedAt: ContinuousClock.Instant?
    @ObservationIgnored private var currentLanguageCode = "en"
    @ObservationIgnored private var isEnabled = false

    init(
        debounceDelay: Duration = ExitIPLocationService.defaultDebounceDelay,
        wakeSettlingDelay: Duration = ExitIPLocationService.defaultWakeSettlingDelay,
        autoProbeCooldown: Duration = ExitIPLocationService.defaultAutoProbeCooldown,
        retryDelays: [Duration] = ExitIPLocationService.defaultRetryDelays,
        startsSystemMonitors: Bool = true,
        workspaceNotificationCenter: NotificationCenter = NSWorkspace.shared.notificationCenter,
        fetcher: @escaping LocationFetcher = ExitIPLocationService.defaultFetchLocation
    ) {
        self.debounceDelay = debounceDelay
        self.wakeSettlingDelay = wakeSettlingDelay
        self.autoProbeCooldown = autoProbeCooldown
        self.retryDelays = retryDelays
        self.startsSystemMonitors = startsSystemMonitors
        self.workspaceNotificationCenter = workspaceNotificationCenter
        self.fetcher = fetcher
    }

    deinit {
        debounceTask?.cancel()
        retryTask?.cancel()
        probeTask?.cancel()
        pathMonitor?.cancel()
        dynamicStoreObserver?.invalidate()
        if let wakeObserver {
            workspaceNotificationCenter.removeObserver(wakeObserver)
        }
    }

    func apply(enabled: Bool, languagePreference: SettingsStore.LanguagePreference) {
        let nextLanguage = ExitIPProbeLanguage.resolve(preference: languagePreference)
        let languageChanged = nextLanguage != currentLanguageCode
        currentLanguageCode = nextLanguage

        guard enabled else {
            isEnabled = false
            stop()
            state = .disabled
            return
        }

        let wasEnabled = isEnabled
        isEnabled = true
        startMonitoringIfNeeded()

        if !wasEnabled || languageChanged || state == .disabled {
            scheduleProbe(delay: nil, bypassCooldown: true)
        }
    }

    func stop() {
        probeGeneration &+= 1
        retryAttempt = 0
        debounceTask?.cancel()
        debounceTask = nil
        retryTask?.cancel()
        retryTask = nil
        probeTask?.cancel()
        probeTask = nil
        pathMonitor?.cancel()
        pathMonitor = nil
        dynamicStoreObserver?.invalidate()
        dynamicStoreObserver = nil
        if let wakeObserver {
            workspaceNotificationCenter.removeObserver(wakeObserver)
            self.wakeObserver = nil
        }
        isMonitoring = false
        hasObservedInitialPath = false
        lastPathFingerprint = nil
    }

    func refreshNow() {
        guard isEnabled else { return }
        scheduleProbe(delay: nil, bypassCooldown: true)
    }

    /// Triggered when the user expands the Island: self-heals a previous
    /// wake/tunnel failure without introducing any background polling timer.
    func recoverIfNeeded() {
        guard isEnabled,
              isNetworkSatisfied,
              probeTask == nil,
              debounceTask == nil,
              retryTask == nil else { return }
        switch state {
        case .unavailable, .offline:
            scheduleProbe(delay: nil, bypassCooldown: false)
        case .disabled, .probing, .resolved:
            break
        }
    }

    // MARK: - Event monitoring (NWPathMonitor + SCDynamicStore + Wake)

    private func startMonitoringIfNeeded() {
        guard !isMonitoring else { return }
        isMonitoring = true
        hasObservedInitialPath = false
        lastPathFingerprint = nil

        wakeObserver = workspaceNotificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleSystemWake()
            }
        }

        guard startsSystemMonitors else { return }

        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let satisfied = path.status == .satisfied
            let fingerprint = Self.pathFingerprint(path)
            Task { @MainActor [weak self] in
                self?.handleNetworkPathUpdate(satisfied: satisfied, fingerprint: fingerprint)
            }
        }
        monitor.start(queue: monitorQueue)
        pathMonitor = monitor

        startDynamicStoreMonitoring()
    }

    private func startDynamicStoreMonitoring() {
        let keys: [CFString] = [
            "State:/Network/Global/Proxies" as CFString,
            "State:/Network/Global/IPv4" as CFString,
            "State:/Network/Global/IPv6" as CFString,
            "State:/Network/Global/DNS" as CFString,
        ]
        dynamicStoreObserver = DynamicStoreObserver(queue: monitorQueue, keys: keys) { [weak self] in
            Task { @MainActor [weak self] in
                self?.handleProxyOrRouteChange()
            }
        }
    }

    func handleNetworkPathUpdateForTesting(satisfied: Bool, fingerprint: String) {
        handleNetworkPathUpdate(satisfied: satisfied, fingerprint: fingerprint)
    }

    func handleProxyOrRouteChangeForTesting() {
        handleProxyOrRouteChange()
    }

    private func handleSystemWake() {
        guard isEnabled else { return }
        // Cancel any pre-sleep hung request and allow Wi-Fi + proxy tunnels to
        // settle before probing with fresh ephemeral connections.
        probeGeneration &+= 1
        probeTask?.cancel()
        probeTask = nil
        scheduleProbe(delay: wakeSettlingDelay, bypassCooldown: true)
    }

    private func handleNetworkPathUpdate(satisfied: Bool, fingerprint: String) {
        guard isEnabled else { return }
        let wasSatisfied = isNetworkSatisfied
        isNetworkSatisfied = satisfied
        if !satisfied {
            probeGeneration &+= 1
            retryAttempt = 0
            debounceTask?.cancel()
            debounceTask = nil
            retryTask?.cancel()
            retryTask = nil
            probeTask?.cancel()
            probeTask = nil
            lastPathFingerprint = fingerprint
            hasObservedInitialPath = true
            state = .offline
            return
        }
        if !hasObservedInitialPath {
            hasObservedInitialPath = true
            lastPathFingerprint = fingerprint
            if (state == .offline || state == .disabled),
               debounceTask == nil,
               probeTask == nil {
                scheduleProbe(delay: debounceDelay, bypassCooldown: false)
            }
            return
        }
        guard !wasSatisfied || fingerprint != lastPathFingerprint else { return }
        lastPathFingerprint = fingerprint
        scheduleProbe(delay: debounceDelay, bypassCooldown: false)
    }

    private func handleProxyOrRouteChange() {
        guard isEnabled, isNetworkSatisfied else { return }
        scheduleProbe(delay: debounceDelay, bypassCooldown: false)
    }

    private nonisolated static func pathFingerprint(_ path: NWPath) -> String {
        let interfaces = path.availableInterfaces
            .map { "\($0.name):\($0.type)" }
            .sorted()
            .joined(separator: ",")
        return "\(path.status)|\(interfaces)|\(path.isExpensive)|\(path.isConstrained)"
    }

    // MARK: - Probe execution

    private func scheduleProbe(delay: Duration?, bypassCooldown: Bool) {
        guard isEnabled else { return }
        guard isNetworkSatisfied else {
            state = .offline
            return
        }
        retryAttempt = 0
        retryTask?.cancel()
        retryTask = nil
        debounceTask?.cancel()
        debounceTask = Task { @MainActor [weak self] in
            if let delay {
                try? await Task.sleep(for: delay)
            }
            guard let self, !Task.isCancelled, self.isEnabled else { return }
            // Defer rather than silently dropping route/proxy updates that
            // arrive shortly after an early post-wake probe.
            if !bypassCooldown, let last = self.lastProbeStartedAt {
                let elapsed = ContinuousClock.now - last
                if elapsed < self.autoProbeCooldown {
                    try? await Task.sleep(for: self.autoProbeCooldown - elapsed)
                }
            }
            guard !Task.isCancelled, self.isEnabled, self.isNetworkSatisfied else { return }
            self.debounceTask = nil
            self.runProbe()
        }
    }

    private func runProbe() {
        guard isEnabled, isNetworkSatisfied else { return }
        retryTask?.cancel()
        retryTask = nil
        probeTask?.cancel()
        probeGeneration &+= 1
        let generation = probeGeneration
        let previous = state.latestLocation
        let language = currentLanguageCode
        lastProbeStartedAt = ContinuousClock.now
        state = .probing(previous: previous)

        let fetcher = self.fetcher
        probeTask = Task { @MainActor [weak self] in
            let start = ContinuousClock.now
            let result = await fetcher(language)
            guard let self,
                  !Task.isCancelled,
                  self.isEnabled,
                  self.probeGeneration == generation else { return }
            self.probeTask = nil
            let elapsed = ContinuousClock.now - start
            let ms = Int((Double(elapsed.components.seconds) * 1000)
                + (Double(elapsed.components.attoseconds) / 1e15))
            self.requestCount += result.attempts
            self.totalBytesReceived += result.bytesReceived
            self.lastLatencyMilliseconds = ms
            if let location = result.location {
                self.retryAttempt = 0
                self.state = .resolved(location)
                self.logger.notice("Exit IP updated (\(result.bytesReceived)B, \(ms)ms, requests=\(self.requestCount))")
            } else if !self.isNetworkSatisfied {
                self.retryAttempt = 0
                self.state = .offline
            } else {
                self.state = .unavailable(previous: previous)
                self.scheduleBoundedRetryIfNeeded(for: generation)
            }
        }
    }

    private func scheduleBoundedRetryIfNeeded(for generation: UInt64) {
        guard debounceTask == nil,
              retryAttempt < retryDelays.count else {
            return
        }
        let delay = retryDelays[retryAttempt]
        retryAttempt += 1
        let attemptNumber = retryAttempt
        logger.info("Exit IP probe unavailable; scheduling bounded retry \(attemptNumber, privacy: .public)/\(self.retryDelays.count, privacy: .public)")
        retryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard let self,
                  !Task.isCancelled,
                  self.isEnabled,
                  self.isNetworkSatisfied,
                  self.debounceTask == nil,
                  self.probeGeneration == generation else { return }
            self.retryTask = nil
            self.runProbe()
        }
    }

    private nonisolated static func makeEphemeralSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.httpCookieAcceptPolicy = .never
        config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = 6
        config.timeoutIntervalForResource = 8
        config.waitsForConnectivity = false
        return URLSession(configuration: config)
    }

    private nonisolated static func defaultFetchLocation(languageCode: String) async -> FetchResult {
        // Use a fresh ephemeral session per probe so dead HTTP/2 sockets or
        // pre-sleep proxy states never persist across sleep/wake or tunnel restarts.
        let session = makeEphemeralSession()
        defer { session.finishTasksAndInvalidate() }

        var bytesTotal = 0
        var attempts = 0
        let now = Date()

        // Primary: ipwho.is (~135 B, supports localized zh-CN & en directly).
        if let primaryURL = URL(
            string: "https://ipwho.is/?fields=success,country,country_code,region,city&lang=\(languageCode)"
        ) {
            attempts += 1
            var request = URLRequest(url: primaryURL)
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.setValue("close", forHTTPHeaderField: "Connection")
            request.setValue("OpenYoink/1.9.1", forHTTPHeaderField: "User-Agent")
            if let (data, response) = try? await session.data(for: request),
               (response as? HTTPURLResponse)?.statusCode == 200 {
                bytesTotal += data.count
                if let parsed = ExitIPResponseParser.parseIPWhoIs(data, languageCode: languageCode, at: now) {
                    return FetchResult(location: parsed, bytesReceived: bytesTotal, attempts: attempts)
                }
            }
        }

        guard !Task.isCancelled else {
            return FetchResult(location: nil, bytesReceived: bytesTotal, attempts: attempts)
        }

        // Fallback: ipinfo.io (~267 B, country code localized via Foundation Locale).
        if let fallbackURL = URL(string: "https://ipinfo.io/json") {
            attempts += 1
            var request = URLRequest(url: fallbackURL)
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.setValue("close", forHTTPHeaderField: "Connection")
            request.setValue("OpenYoink/1.9.1", forHTTPHeaderField: "User-Agent")
            if let (data, response) = try? await session.data(for: request),
               (response as? HTTPURLResponse)?.statusCode == 200 {
                bytesTotal += data.count
                if let parsed = ExitIPResponseParser.parseIPInfo(data, languageCode: languageCode, at: now) {
                    return FetchResult(location: parsed, bytesReceived: bytesTotal, attempts: attempts)
                }
            }
        }

        return FetchResult(location: nil, bytesReceived: bytesTotal, attempts: attempts)
    }
}
