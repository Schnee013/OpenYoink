import AppKit
import Foundation
import Observation
@_exported import OpenYoinkModuleCore

extension IslandModuleID {
    static let shelf = Self(rawValue: "shelf")
    static let folders = Self(rawValue: "folders")
    static let timer = Self(rawValue: "timer")
    static let system = Self(rawValue: "system")

    static let retiredBuiltInIDs: Set<Self> = [
        Self(rawValue: "transfers"),
        Self(rawValue: "battery"),
        Self(rawValue: "media"),
        Self(rawValue: "clipboard"),
        Self(rawValue: "aiUsage"),
    ]
}

enum IslandFocusZone: Equatable, Sendable {
    case shelf
    case folders
}

enum IslandSurfaceState: Equatable, Sendable {
    case hidden
    case compact
    case expanded
    case pinned

    var isExpanded: Bool {
        self == .expanded || self == .pinned
    }
}

/// Pure policy governing when an external drag may reveal the Island and which
/// module receives the drag state. Single source of truth shared by
/// `AppServices`, `IslandSurfaceController`, and `SettingsView`.
enum IslandDragRevealPolicy {
    struct Input: Equatable, Sendable {
        var islandEnabled: Bool
        var shelfEnabled: Bool
        var foldersEnabled: Bool
        var dragApproachEnabled: Bool
        var internalDragSessionsInFlight: Int = 0
    }

    static func hasDropTarget(shelfEnabled: Bool, foldersEnabled: Bool) -> Bool {
        shelfEnabled || foldersEnabled
    }

    static func primaryDropTargetModule(
        shelfEnabled: Bool,
        foldersEnabled: Bool
    ) -> IslandModuleID? {
        if shelfEnabled { return .shelf }
        if foldersEnabled { return .folders }
        return nil
    }

    static func canRevealOnDirectPanelDrag(_ input: Input) -> Bool {
        input.islandEnabled
            && hasDropTarget(
                shelfEnabled: input.shelfEnabled,
                foldersEnabled: input.foldersEnabled
            )
    }

    /// Independent of Side Shelf's `dragAutoAppearMode`, matching the separate
    /// trigger controls in Settings.
    static func shouldMonitorDragApproach(_ input: Input) -> Bool {
        canRevealOnDirectPanelDrag(input) && input.dragApproachEnabled
    }

    static func canAutoRevealOnApproach(_ input: Input) -> Bool {
        shouldMonitorDragApproach(input) && input.internalDragSessionsInFlight == 0
    }

    static func acceptsPasteboardTypes(
        _ types: [NSPasteboard.PasteboardType],
        shelfEnabled: Bool,
        foldersEnabled: Bool
    ) -> Bool {
        if shelfEnabled { return !types.isEmpty }
        if foldersEnabled { return PasteboardTypes.supports(.fileURL, types: types) }
        return false
    }
}

/// Shared timing keeps the SwiftUI silhouette transition and the AppKit panel
/// resize in one rhythm. On collapse the visible surface finishes tucking into
/// the notch before the now-transparent window footprint is reduced.
enum IslandMotion {
    /// Match the Web demo's continuous notch morph: the AppKit canvas and the
    /// SwiftUI reveal share a single, velocity-preserving visual rhythm.
    static let expandContentDuration: TimeInterval = 0.38
    static let expandWindowDuration: TimeInterval = 0.38
    /// Exit remains a little quicker, but still visibly morphs back into the
    /// compact surface rather than disappearing before the window shrinks.
    static let collapseContentDuration: TimeInterval = 0.28
    static let collapseWindowDuration: TimeInterval = 0.30
}

/// Lifecycle contract for built-in modules. The app does not load external
/// bundles; the protocol keeps first-party lifecycles consistent and gives a
/// future SDK a stable conceptual boundary.
@MainActor
protocol IslandModule: AnyObject {
    var descriptor: IslandModuleDescriptor { get }
    func start()
    func stop()
}

@MainActor
@Observable
final class IslandModuleRegistry {
    let descriptors = IslandModuleCatalog.descriptors

    private(set) var enabledIDs: Set<IslandModuleID> = [.shelf, .folders, .timer, .system]

    func apply(settings: SettingsStore) {
        enabledIDs = Set(settings.islandModuleConfiguration.enabledModuleIDs)
    }

    var enabledDescriptors: [IslandModuleDescriptor] {
        descriptors
            .filter { enabledIDs.contains($0.id) }
            .sorted { $0.order < $1.order }
    }

    func isEnabled(_ id: IslandModuleID) -> Bool {
        enabledIDs.contains(id)
    }

    func descriptor(for id: IslandModuleID) -> IslandModuleDescriptor? {
        descriptors.first { $0.id == id }
    }
}

@MainActor
@Observable
final class IslandActivityCoordinator {
    private(set) var surfaceState: IslandSurfaceState = .compact
    /// A completion belongs to one specific transition, even when rapid
    /// close/open/close gestures return to the same surface state.
    private(set) var surfaceTransitionID: UInt64 = 0
    private(set) var isSurfaceTransitionPending = false
    private(set) var animatesSurfaceTransition = true
    var currentLayout: IslandGeometryResolver.Layout?
    /// Floating (no-notch) Island only: pill, idle dot, or hidden. Visual
    /// state owned by the window controller, which also sizes the panel.
    var floatingPresentation: IslandFloatingPresentation = .capsule
    /// Visual-only hover state. It intentionally does not call
    /// `onStateDidChange`, because pointer movement must never resize the panel.
    var isPointerHovering = false
    /// A deliberate collapse must win over hover reveal until the pointer has
    /// actually left the compact surface. Without this latch, the mouse-move
    /// monitor immediately schedules another expansion while the click is
    /// still resting on the notch, which can look like the click selected the
    /// current activity's module instead of collapsing.
    private(set) var isHoverRevealSuppressed = false
    var selectedModule: IslandModuleID = .shelf {
        didSet {
            guard oldValue != selectedModule else { return }
            onStateDidChange?()
        }
    }
    var focusedZone: IslandFocusZone = .shelf
    var isSystemDetailsExpanded = false {
        didSet {
            guard oldValue != isSystemDetailsExpanded else { return }
            onStateDidChange?()
        }
    }
    var isShowingModuleLibrary = false {
        didSet {
            guard oldValue != isShowingModuleLibrary else { return }
            onStateDidChange?()
        }
    }
    var isPanelExternalDragActive = false {
        didSet {
            guard oldValue != isPanelExternalDragActive else { return }
            onStateDidChange?()
        }
    }
    var isExternalFileDrag = false

    var isDraggingIntoIsland: Bool {
        activities["drag"] != nil || isPanelExternalDragActive
    }
    private(set) var activities: [String: IslandActivity] = [:]
    private var stateBeforeDrag: IslandSurfaceState?
    private var moduleBeforeDrag: IslandModuleID?
    @ObservationIgnored private var expiryTask: Task<Void, Never>?
    @ObservationIgnored private var spotlightTask: Task<Void, Never>?
    @ObservationIgnored private var firstPublishedAt: [String: Date] = [:]
    private var spotlightRevision: UInt64 = 0

    var onSurfaceStateWillChange: (@MainActor (
        IslandSurfaceState,
        IslandSurfaceState
    ) -> Void)?
    var onStateDidChange: (@MainActor () -> Void)?
    @ObservationIgnored var onSurfaceAnimationCompleted: (@MainActor () -> Void)?

    func setSurfaceState(_ state: IslandSurfaceState, animated: Bool = true) {
        // A drop can end the drag in .compact before the immediate fold arrives.
        // Supersede that in-flight animation even when its target is unchanged.
        guard surfaceState != state || (!animated && isSurfaceTransitionPending && animatesSurfaceTransition) else { return }
        animatesSurfaceTransition = animated
        let previousState = surfaceState
        onSurfaceStateWillChange?(previousState, state)
        surfaceState = state
        surfaceTransitionID &+= 1
        isSurfaceTransitionPending = true
        if state.isExpanded {
            isPointerHovering = false
            isHoverRevealSuppressed = false
        }
        onStateDidChange?()
    }

    func completeSurfaceTransition(_ transitionID: UInt64) {
        guard transitionID == surfaceTransitionID, isSurfaceTransitionPending else { return }
        isSurfaceTransitionPending = false
        if !surfaceState.isExpanded {
            isShowingModuleLibrary = false
            isSystemDetailsExpanded = false
        }
        onSurfaceAnimationCompleted?()
    }

    func setPointerHovering(_ hovering: Bool) {
        // Clear the deliberate-collapse latch on exit even if the visual
        // hover value was already false. The next genuine pointer entry may
        // then reveal the Island normally.
        if !hovering { isHoverRevealSuppressed = false }
        guard isPointerHovering != hovering else { return }
        isPointerHovering = hovering
    }

    var canRevealOnHover: Bool {
        !isHoverRevealSuppressed
    }

    func show(module: IslandModuleID = .shelf, pinned: Bool = false) {
        selectedModule = module
        setSurfaceState(pinned ? .pinned : .expanded)
    }

    func toggle() {
        if surfaceState.isExpanded {
            collapse()
        } else {
            show(module: selectedModule)
        }
    }

    func collapse(suppressHoverUntilPointerExit: Bool = true, animated: Bool = true) {
        isHoverRevealSuppressed = suppressHoverUntilPointerExit
        setSurfaceState(.compact, animated: animated)
    }

    func setPinned(_ pinned: Bool) {
        setSurfaceState(pinned ? .pinned : .expanded)
    }

    func hide() {
        setSurfaceState(.hidden)
    }

    func publish(_ activity: IslandActivity?, at date: Date = Date()) {
        guard let activity else { return }
        if activities[activity.id] == nil {
            // Republishing an alert with fresh numbers must not restart its
            // spotlight, or a recurring warning could hold the notch forever.
            firstPublishedAt[activity.id] = date
        }
        activities[activity.id] = activity
        scheduleExpiry()
        scheduleSpotlightEnd(at: date)
        onStateDidChange?()
    }

    func removeActivity(id: String) {
        guard activities.removeValue(forKey: id) != nil else { return }
        firstPublishedAt[id] = nil
        scheduleExpiry()
        onStateDidChange?()
    }

    func removeActivities(for moduleID: IslandModuleID) {
        replaceActivities(for: moduleID, with: nil)
    }

    func replaceActivities(for moduleID: IslandModuleID, with activity: IslandActivity?,
                           at date: Date = Date()) {
        var updatedActivities = activities.filter { $0.value.moduleID != moduleID }
        if let activity {
            guard activity.moduleID == moduleID,
                  updatedActivities[activity.id] == nil else { return }
            updatedActivities[activity.id] = activity
        }
        guard updatedActivities != activities else { return }

        // Keep the original spotlight for activities that survive a replacement.
        if let activity, activities[activity.id] == nil {
            firstPublishedAt[activity.id] = date
        }
        activities = updatedActivities
        forgetRemovedActivities()
        scheduleExpiry()
        scheduleSpotlightEnd(at: date)
        onStateDidChange?()
    }

    /// Advisory alerts (AI limits, system load, power changes) announce
    /// themselves in the compact Island for this long, then hand it back to
    /// Now Playing. They stay published, so the module still shows them and
    /// they return to the notch once media goes away. Critical battery,
    /// finished timers, transfers and drags keep outranking media.
    static let advisorySpotlightDuration: TimeInterval = 8

    func primaryActivity(at date: Date = Date()) -> IslandActivity? {
        // Read so SwiftUI re-evaluates when a spotlight ends, which changes the
        // answer without any activity changing.
        _ = spotlightRevision
        let candidates = activities.values
            .filter { $0.isActive(at: date) }
            .filter { activity in
                activity.priority != .selectedModule
                    || activity.moduleID == selectedModule
            }
        let hasMedia = candidates.contains { $0.priority == .nowPlaying }
        func rank(_ activity: IslandActivity) -> Int {
            guard hasMedia, isAdvisory(activity), !isInSpotlight(activity, at: date) else {
                return activity.priority.rawValue
            }
            return IslandActivityPriority.nowPlaying.rawValue - 1
        }
        return candidates.max { lhs, rhs in
            let lhsRank = rank(lhs), rhsRank = rank(rhs)
            if lhsRank != rhsRank { return lhsRank < rhsRank }
            return lhs.id < rhs.id
        }
    }

    func pruneExpired(at date: Date = Date()) {
        let previousCount = activities.count
        activities = activities.filter { $0.value.isActive(at: date) }
        forgetRemovedActivities()
        scheduleExpiry()
        if activities.count != previousCount { onStateDidChange?() }
    }

    private func isAdvisory(_ activity: IslandActivity) -> Bool {
        activity.priority == .powerChange || activity.priority == .systemWarning
    }

    private func isInSpotlight(_ activity: IslandActivity, at date: Date) -> Bool {
        guard let start = firstPublishedAt[activity.id] else { return false }
        return date.timeIntervalSince(start) < Self.advisorySpotlightDuration
    }

    private func forgetRemovedActivities() {
        firstPublishedAt = firstPublishedAt.filter { activities[$0.key] != nil }
    }

    private func scheduleSpotlightEnd(at date: Date) {
        spotlightTask?.cancel()
        let pendingEnds = activities.values
            .filter(isAdvisory)
            .compactMap { firstPublishedAt[$0.id] }
            .map { $0.addingTimeInterval(Self.advisorySpotlightDuration) }
            .filter { $0 > date }
        guard let nextEnd = pendingEnds.min() else {
            spotlightTask = nil
            return
        }
        let delay = nextEnd.timeIntervalSince(date)
        spotlightTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self else { return }
            self.spotlightRevision &+= 1
            self.scheduleSpotlightEnd(at: Date())
            self.onStateDidChange?()
        }
    }

    private func scheduleExpiry() {
        expiryTask?.cancel()
        guard let nextExpiry = activities.values.compactMap(\.expiresAt).min() else {
            expiryTask = nil
            return
        }
        let delay = max(0, nextExpiry.timeIntervalSinceNow)
        expiryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            self?.pruneExpired()
        }
    }

    func beginDrag(targetModule: IslandModuleID = .shelf) {
        if stateBeforeDrag == nil {
            stateBeforeDrag = surfaceState
            moduleBeforeDrag = selectedModule
        }
        isShowingModuleLibrary = false
        selectedModule = targetModule
        publish(.init(id: "drag", moduleID: targetModule, priority: .userDrag,
                      title: String(localized: "Drop into OpenYoink"), detail: nil,
                      systemImage: "arrow.down.to.line", expiresAt: nil))
        setSurfaceState(.expanded)
    }

    func endDrag(imported: Bool) {
        removeActivity(id: "drag")
        defer {
            stateBeforeDrag = nil
            moduleBeforeDrag = nil
        }
        guard !imported else {
            setSurfaceState(.expanded)
            return
        }
        if let moduleBeforeDrag { selectedModule = moduleBeforeDrag }
        setSurfaceState(stateBeforeDrag ?? .compact)
    }
}
