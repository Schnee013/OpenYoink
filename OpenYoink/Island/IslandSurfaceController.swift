import AppKit
import Observation
import OSLog
import QuartzCore

@MainActor
final class IslandSurfaceController: NSObject {
    static var defaultHoverRevealDelay: Duration {
        .seconds(SettingsStore.defaultIslandHoverRevealDelay)
    }
    static var defaultHoverCollapseDelay: Duration {
        .seconds(SettingsStore.defaultIslandHoverCollapseDelay)
    }
    private static let idleDragProbeInterval: Duration = .milliseconds(200)
    private static let activeDragWatchInterval: Duration = .milliseconds(60)
    private static let dragReleaseGraceTicks = 3

    private let settings: SettingsStore
    private let modules: IslandModules
    private let shelfStore: ShelfStore
    private let transferStore: TransferStore
    private let shelfInteraction: ShelfInteractionState
    private let shelfDropTarget: DropTargetState
    private var isShutDown = false
    private let quickLookCoordinator: QuickLookCoordinator
    private let islandLogger = Log.make(category: "IslandPresentation")
    let panel: ShelfPanel
    private var islandActivityCoordinator: IslandActivityCoordinator { modules.islandActivityCoordinator }
    private var islandModuleRegistry: IslandModuleRegistry { modules.islandModuleRegistry }
    private var islandModuleContainer: IslandModuleContainer { modules.islandModuleContainer }

    private struct PointerEvent: Sendable {
        let mouse: MouseEventSample
        let eventNumber: Int
        let windowNumber: Int

        nonisolated init(_ event: NSEvent) {
            mouse = MouseEventSample(event)
            eventNumber = event.eventNumber
            windowNumber = event.windowNumber
        }
    }

    private lazy var pointerMonitor = EventMonitor(
        matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp, .mouseMoved],
        capture: { PointerEvent($0) },
        handler: { [weak self] in self?.handleIslandEvent($0) }
    )
    private var islandHoverTask: Task<Void, Never>?
    private var hoverCollapseTask: Task<Void, Never>?
    private var islandLayoutTask: Task<Void, Never>?
    private var idleDragProbeTask: Task<Void, Never>?
    private var dragWatchTask: Task<Void, Never>?
    private var idleDragPasteboardChangeCount: Int = NSPasteboard(name: .drag).changeCount
    private var isActiveDragObserved = false
    private var wasDragActivated = false
    private var shelfCountBeforeDrag = 0
    private var favoritesCountBeforeDrag = 0
    private var didAcceptDropInActiveDrag = false
    private var isAirDropCollapsePending = false
    private var dragReleaseTicks = 0
    private var requiresPointerEntryBeforeAutoCollapse = false
    /// Floating Island idle dot / hidden mode.
    private var isFloatingIslandRevealed = false
    private var floatingConcealTask: Task<Void, Never>?
    private var floatingShrinkTask: Task<Void, Never>?
    /// Keeps the panel at pill size while SwiftUI shrinks the pill into the
    /// dot; shrinking the window first would clip that animation.
    private var isFloatingShrinkPending = false
    private var islandFrameTransition = ShelfFrameTransitionState()
    private var cachedRightStatusItemMinX: (screenFrame: CGRect, value: CGFloat?, fetchedAt: TimeInterval)?
    private static let statusItemCacheTTL: TimeInterval = 1.5
    var onWillExpand: (@MainActor () -> Void)?
    init(panel: ShelfPanel, settings: SettingsStore, modules: IslandModules,
         shelfStore: ShelfStore,
         transferStore: TransferStore,
         shelfInteraction: ShelfInteractionState,
         shelfDropTarget: DropTargetState,
         quickLookCoordinator: QuickLookCoordinator,
         onWillExpand: (@MainActor () -> Void)? = nil) {
        self.panel = panel
        self.settings = settings
        self.modules = modules
        self.shelfStore = shelfStore
        self.transferStore = transferStore
        self.shelfInteraction = shelfInteraction
        self.shelfDropTarget = shelfDropTarget
        self.quickLookCoordinator = quickLookCoordinator
        self.onWillExpand = onWillExpand
        super.init()
        let islandActivityCoordinator = modules.islandActivityCoordinator
        islandActivityCoordinator.onSurfaceStateWillChange = { [weak self] oldState, newState in
            self?.prepareIslandPanelTransition(from: oldState, to: newState)
        }
        islandActivityCoordinator.onStateDidChange = { [weak self] in
            self?.scheduleIslandLayoutUpdate()
        }
        islandActivityCoordinator.onSurfaceAnimationCompleted = { [weak self] in
            guard let self else { return }
            self.logIslandPresentation("surface-animation-completed")
            self.scheduleIslandLayoutUpdate()
        }
        for name in [NSWindow.didChangeOcclusionStateNotification,
                     NSWindow.didBecomeKeyNotification,
                     NSWindow.didResignKeyNotification] {
            NotificationCenter.default.addObserver(
                self, selector: #selector(islandWindowStateDidChange(_:)),
                name: name, object: panel
            )
        }
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(menuDidEndTracking(_:)),
            name: NSMenu.didEndTrackingNotification,
            object: nil
        )
        observeDashboardContent()
    }

    deinit {
        islandHoverTask?.cancel()
        hoverCollapseTask?.cancel()
        islandLayoutTask?.cancel()
        idleDragProbeTask?.cancel()
        dragWatchTask?.cancel()
        floatingConcealTask?.cancel()
        floatingShrinkTask?.cancel()
        NotificationCenter.default.removeObserver(self)
    }

    func shutdown() {
        isShutDown = true
        modules.favoriteFolderDropCoordinator.cancelCopy()
        islandHoverTask?.cancel()
        hoverCollapseTask?.cancel()
        islandLayoutTask?.cancel()
        idleDragProbeTask?.cancel()
        dragWatchTask?.cancel()
        floatingConcealTask?.cancel()
        floatingShrinkTask?.cancel()
        stopIslandModules()
        stopIslandEventMonitoring()
    }

    func expand(takeKeyboardFocus: Bool) {
        islandActivityCoordinator.show(module: .shelf)
        panel.orderFrontRegardless()
        if takeKeyboardFocus { panel.makeKey() }
    }

    func applySettings() {
        islandHoverTask?.cancel()
        islandHoverTask = nil
        hoverCollapseTask?.cancel()
        hoverCollapseTask = nil
        islandModuleRegistry.apply(settings: settings)
        if settings.islandEnabled {
            // A regular floating panel is constrained below the menu bar by AppKit.
            // Island chrome must occupy the camera-housing band itself, matching
            // status-item z-order while staying below screen-saver windows so drag
            // sessions keep reaching it.
            panel.allowsTopEdgeOverlap = true
            let level = NSWindow.Level(
                rawValue: NSWindow.Level.statusBar.rawValue + 8
            )
            if panel.level != level { panel.level = level }
            panel.hasShadow = false
            startEnabledIslandModules()
            pointerMonitor.start()
            syncIdleDragProbeState()
            if islandActivityCoordinator.surfaceState == .hidden {
                islandActivityCoordinator.setSurfaceState(.compact)
            }
            if !islandModuleRegistry.isEnabled(islandActivityCoordinator.selectedModule),
               let fallback = islandModuleRegistry.enabledDescriptors.first?.id {
                islandActivityCoordinator.selectedModule = fallback
            }
            if panel.isVisible {
                scheduleIslandLayoutUpdate()
            } else {
                islandLayoutTask?.cancel()
                islandLayoutTask = nil
                islandFrameTransition.reset()
                let target = islandTargetFrame()
                _ = islandFrameTransition.request(target, currentFrame: panel.frame)
                panel.alphaValue = 1
                panel.setFrame(target, display: true)
                panel.orderFront(nil)
            }
        } else {
            quickLookCoordinator.closeForShelfHide(origin: .island)
            islandLayoutTask?.cancel()
            islandLayoutTask = nil
            islandFrameTransition.reset()
            stopIslandModules()
            stopIslandEventMonitoring()
            islandActivityCoordinator.hide()
            panel.orderOut(nil)
        }
    }

    func collapseIsland(animated: Bool = true,
                        suppressHoverUntilPointerExit: Bool = true,
                        closeQuickLook: Bool = true) {
        guard settings.islandEnabled else { return }
        if closeQuickLook {
            quickLookCoordinator.closeForShelfHide(origin: .island)
        }
        islandHoverTask?.cancel()
        islandHoverTask = nil
        hoverCollapseTask?.cancel()
        hoverCollapseTask = nil
        floatingConcealTask?.cancel()
        floatingConcealTask = nil
        isFloatingIslandRevealed = false
        requiresPointerEntryBeforeAutoCollapse = false
        logIslandPresentation("collapse-request")
        islandActivityCoordinator.collapse(
            suppressHoverUntilPointerExit: suppressHoverUntilPointerExit, animated: animated
        )
        if !animated || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            islandLayoutTask?.cancel()
            islandLayoutTask = nil
            islandFrameTransition.reset()
            let target = islandTargetFrame()
            _ = islandFrameTransition.request(target, currentFrame: panel.frame)
            if panel.frame != target {
                // Let AppKit draw the new SwiftUI state on its next display pass.
                panel.setFrame(target, display: false)
            }
        }
    }

    func islandTargetFrame() -> NSRect {
        let layout = islandLayout(refreshStatusItems: true)
        islandActivityCoordinator.currentLayout = layout
        refreshFloatingPresentation(layout: layout)
        if islandActivityCoordinator.surfaceState.isExpanded { return layout.expandedFrame }
        return compactWindowFrame(for: layout)
    }

    /// The collapsed panel: the pill, or just the dot's hit area when the
    /// floating Island is idle. Hidden mode keeps the dot-sized panel but
    /// draws nothing and lets clicks through.
    private func compactWindowFrame(for layout: IslandGeometryResolver.Layout) -> NSRect {
        switch islandActivityCoordinator.floatingPresentation {
        case .capsule:
            return layout.compactWindowFrame
        case .dot, .hidden:
            return isFloatingShrinkPending ? layout.compactFrame : layout.floatingDotFrame
        }
    }

    private func refreshFloatingPresentation(layout: IslandGeometryResolver.Layout) {
        let coordinator = islandActivityCoordinator
        let urgent = (coordinator.primaryActivity()?.priority ?? .shelfSummary) >= .powerChange
        let hasActiveTimer = islandModuleRegistry.isEnabled(.timer)
            && modules.islandTimerStore.state.isActive
        if layout.hasPhysicalNotch || settings.islandFloatingIdleStyle == .capsule || hasActiveTimer {
            isFloatingIslandRevealed = false
            floatingConcealTask?.cancel()
            floatingConcealTask = nil
        }
        let next = IslandFloatingPresentation.resolve(
            style: settings.islandFloatingIdleStyle,
            hasPhysicalNotch: layout.hasPhysicalNotch,
            isExpanded: coordinator.surfaceState != .compact,
            hasUrgentActivity: urgent,
            hasActiveTimer: hasActiveTimer,
            isRevealed: isFloatingIslandRevealed
        )
        let current = coordinator.floatingPresentation
        guard next != current else { return }
        coordinator.floatingPresentation = next
        panel.ignoresMouseEvents = next == .hidden
        if next == .capsule {
            floatingShrinkTask?.cancel()
            floatingShrinkTask = nil
            isFloatingShrinkPending = false
            // Grow the panel before SwiftUI draws the pill into it.
            if coordinator.surfaceState == .compact, panel.frame != layout.compactWindowFrame {
                islandLayoutTask?.cancel()
                islandLayoutTask = nil
                islandFrameTransition.reset()
                _ = islandFrameTransition.request(layout.compactWindowFrame, currentFrame: panel.frame)
                panel.setFrame(layout.compactWindowFrame, display: true)
            }
        } else if current == .capsule,
                  !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            isFloatingShrinkPending = true
            floatingShrinkTask?.cancel()
            floatingShrinkTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(260))
                guard let self, !Task.isCancelled else { return }
                self.floatingShrinkTask = nil
                self.isFloatingShrinkPending = false
                self.scheduleIslandLayoutUpdate()
            }
        }
    }

    /// Dot / hidden mode: the pill comes back when the pointer reaches the
    /// dot or the top edge of the screen above it, and leaves again shortly
    /// after the pointer moves away.
    private func updateFloatingReveal(at point: CGPoint, layout: IslandGeometryResolver.Layout) {
        guard !layout.hasPhysicalNotch,
              settings.islandFloatingIdleStyle != .capsule,
              islandActivityCoordinator.surfaceState == .compact else { return }
        if !isFloatingIslandRevealed {
            let touchesDot = islandActivityCoordinator.floatingPresentation == .dot
                && layout.floatingDotHitFrame(classicPadding: 4).contains(point)
            guard touchesDot || layout.floatingEdgeRevealFrame.contains(point) else { return }
            isFloatingIslandRevealed = true
            refreshFloatingPresentation(layout: layout)
        } else if layout.floatingKeepRevealedFrame.contains(point) {
            floatingConcealTask?.cancel()
            floatingConcealTask = nil
        } else if floatingConcealTask == nil {
            floatingConcealTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(450))
                guard let self, !Task.isCancelled else { return }
                self.floatingConcealTask = nil
                self.isFloatingIslandRevealed = false
                self.scheduleIslandLayoutUpdate()
            }
        }
    }

    private func prepareIslandPanelTransition(
        from oldState: IslandSurfaceState,
        to newState: IslandSurfaceState
    ) {
        islandLogger.notice("surface-transition \(String(describing: oldState), privacy: .public) -> \(String(describing: newState), privacy: .public) id=\(self.islandActivityCoordinator.surfaceTransitionID)")
        guard settings.islandEnabled,
              !oldState.isExpanded,
              newState.isExpanded else { return }
        // A selected-module change can already have queued a compact layout
        // pass. Cancel it so no stale frame is applied between preparation and
        // the actual surface-state mutation.
        islandLayoutTask?.cancel()
        islandLayoutTask = nil
        hoverCollapseTask?.cancel()
        hoverCollapseTask = nil
        floatingConcealTask?.cancel()
        floatingConcealTask = nil
        floatingShrinkTask?.cancel()
        floatingShrinkTask = nil
        isFloatingShrinkPending = false
        islandActivityCoordinator.floatingPresentation = .capsule
        panel.ignoresMouseEvents = false
        onWillExpand?()
        if islandModuleRegistry.isEnabled(.system), settings.systemExitIPProbeEnabled {
            modules.exitIPLocationService.recoverIfNeeded()
        }

        let layout = islandLayout(refreshStatusItems: true)
        islandActivityCoordinator.currentLayout = layout
        // Require the pointer to enter before auto-collapsing only when the
        // panel was opened remotely (e.g. keyboard hotkey or timer alert while
        // the cursor rests elsewhere on screen).
        let keepFrame = layout.keepExpandedFrame(panelFrame: layout.expandedFrame)
        requiresPointerEntryBeforeAutoCollapse = !keepFrame.contains(NSEvent.mouseLocation)
        // Give SwiftUI a fixed, top-centred canvas before the visible morph
        // starts. The compact surface remains centred inside this transparent
        // canvas, while its mask grows to the expanded size. Animating the
        // AppKit window and SwiftUI hierarchy at the same time made hosting-view
        // relayout appear as a lateral jump from the right.
        _ = islandFrameTransition.request(layout.expandedFrame, currentFrame: panel.frame)
        if panel.frame != layout.expandedFrame {
            panel.setFrame(layout.expandedFrame, display: true)
        }
        panel.orderFrontRegardless()
    }

    private var workspaceContent: IslandGeometryResolver.WorkspaceContent {
        var content = IslandGeometryResolver.WorkspaceContent()
        if islandModuleRegistry.isEnabled(.folders) {
            content.folderCount = modules.favoriteFoldersStore.items.count
            content.showsFolderNotice = modules.favoriteFoldersStore.noticeMessage != nil
            let copy = modules.favoriteFolderDropCoordinator
            content.showsFolderCopyStatus = copy.isCopying || copy.message != nil
        }
        if islandModuleRegistry.isEnabled(.shelf) {
            content.shelfCount = shelfStore.visibleItems.count
            content.showsShelfSearch = shelfInteraction.isIslandSearchVisible(in: shelfStore)
            content.showsShelfActivity = transferStore.showsShelfActivityStrip
            content.showsShelfQuickActions = shelfInteraction.showsTopLevelQuickActions(
                for: shelfInteraction.topLevelActionItems(in: shelfStore),
                isDropTargeted: shelfDropTarget.isTargeted,
                showsAirDropBar: showsAirDropBar,
                isDraggingOut: transferStore.dragSessionsInFlight > 0
            )
        }
        return content
    }

    private var showsAirDropBar: Bool {
        settings.islandAirDropEnabled
            && IslandDragRevealPolicy.hasDropTarget(shelfEnabled: islandModuleRegistry.isEnabled(.shelf),
                                             foldersEnabled: islandModuleRegistry.isEnabled(.folders))
            && ((islandActivityCoordinator.isDraggingIntoIsland && islandActivityCoordinator.isExternalFileDrag)
                || transferStore.fileDragSessionsInFlight > 0)
    }

    private func observeDashboardContent() {
        // The coordinator's onStateDidChange also covers primary activity
        // publication, removal and expiration.
        withObservationTracking {
            _ = settings.islandStrictHitBoxEnabled
            _ = settings.islandAdaptiveWorkspaceHeightEnabled
            _ = settings.islandCompactWidthEnabled
            _ = settings.islandCompactTimerEnabled
            _ = workspaceContent
            _ = showsAirDropBar
            _ = modules.islandTimerStore.state
            _ = transferStore.hasVisibleActivity
            _ = modules.favoriteFolderDropCoordinator.isCopying
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, !self.isShutDown else { return }
                self.observeDashboardContent()
                self.scheduleIslandLayoutUpdate()
            }
        }
    }

    private func rightStatusItemMinX(
        for screen: IslandGeometryResolver.ScreenGeometry,
        forceRefresh: Bool = false
    ) -> CGFloat? {
        let now = ProcessInfo.processInfo.systemUptime
        if !forceRefresh,
           let cached = cachedRightStatusItemMinX,
           cached.screenFrame == screen.frame,
           now - cached.fetchedAt < Self.statusItemCacheTTL {
            return cached.value
        }
        let measured = MenuBarStatusItemLocator.currentLeftmostStatusItemX(on: screen)
        cachedRightStatusItemMinX = (screen.frame, measured, now)
        return measured
    }

    private func islandLayout(
        at point: CGPoint = NSEvent.mouseLocation,
        refreshStatusItems: Bool = false
    ) -> IslandGeometryResolver.Layout {
        let geometry: IslandGeometryResolver.ScreenGeometry
        if let screen = IslandScreenCatalog.selectedScreen(
            for: settings.islandDisplayTarget,
            pointerPoint: point
        ) {
            geometry = IslandScreenCatalog.geometry(for: screen)
        } else {
            geometry = .init(
                frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
                visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 875),
                safeAreaTop: 0,
                auxiliaryTopLeftArea: .zero,
                auxiliaryTopRightArea: .zero
            )
        }
        let hasNotch = IslandGeometryResolver.hasPhysicalNotch(
            screen: geometry,
            displayStyle: settings.islandDisplayStyle
        )
        let usesNonNotchTopAttached = !hasNotch && settings.islandDisplayStyle == .notch
        let primaryActivity = islandActivityCoordinator.primaryActivity()
        let timerEnabled = islandModuleRegistry.isEnabled(.timer)
        let timerState = modules.islandTimerStore.state
        let showsLiveNotchStatus = (timerEnabled && timerState.isActive)
            || transferStore.hasVisibleActivity
            || modules.favoriteFolderDropCoordinator.isCopying
            || (primaryActivity?.priority ?? .shelfSummary) > .shelfSummary
        let compactActivity = IslandRootView.resolvedCompactActivity(
            primary: primaryActivity,
            timerEnabled: timerEnabled,
            timerState: timerState,
            timerLiveActivity: modules.islandTimerStore.liveActivity
        )
        let preferredTopAttachedWidth: CGFloat? = compactActivity?.id == "timer.running"
            ? IslandGeometryResolver.topAttachedTimerCompactWidth
            : nil
        let rightLimit: CGFloat? = usesNonNotchTopAttached
            ? rightStatusItemMinX(for: geometry, forceRefresh: refreshStatusItems)
            : nil
        var layout = IslandGeometryResolver.resolve(
            screen: geometry,
            displayStyle: settings.islandDisplayStyle,
            preferredTopAttachedCompactWidth: preferredTopAttachedWidth,
            rightStatusItemMinX: rightLimit,
            strictHitBox: settings.islandStrictHitBoxEnabled,
            compactWidth: settings.islandCompactWidthEnabled,
            showsLiveNotchStatus: showsLiveNotchStatus
        )
        let workspaceHeight = IslandGeometryResolver.workspaceZoneHeight(
            workspaceContent, panelWidth: layout.expandedFrame.width,
            isAdaptive: settings.islandAdaptiveWorkspaceHeightEnabled
        )
        let showsAirDrop = showsAirDropBar
        let chromeHeight = (hasNotch ? geometry.safeAreaTop + 8 : 14) + 14
        if islandActivityCoordinator.isShowingModuleLibrary {
            layout.fitExpandedHeight(max(300, chromeHeight + 260), visibleHeight: geometry.visibleFrame.height)
        } else {
            layout.fitDashboardHeight(
                chromeHeight: chromeHeight,
                visibleHeight: geometry.visibleFrame.height,
                workspaceHeight: workspaceHeight,
                hasSystem: islandModuleRegistry.isEnabled(.system),
                isSystemDetailsExpanded: islandActivityCoordinator.isSystemDetailsExpanded,
                hasTimer: islandModuleRegistry.isEnabled(.timer),
                isTimerCompact: settings.islandCompactTimerEnabled,
                showsAirDropBar: showsAirDrop
            )
        }
        layout.showsAirDropBar = showsAirDrop
        return layout
    }

    func beginAirDropCollapseHandoff() {
        isAirDropCollapsePending = true
        islandLayoutTask?.cancel()
        islandLayoutTask = nil
        islandFrameTransition.reset()
    }

    func collapseForAirDrop() {
        // Suppress layout callbacks from endDrag and collapse until the single
        // explicit frame change is complete.
        defer { isAirDropCollapsePending = false }
        dragWatchTask?.cancel()
        dragWatchTask = nil
        if wasDragActivated || isActiveDragObserved {
            finishActiveDragReveal(imported: false)
        }
        collapseIsland(animated: false)
    }

    func handlePanelInternalFileDragEntered() {
        guard IslandDragRevealPolicy.canRevealOnDirectPanelDrag(dragRevealInput),
              !islandActivityCoordinator.surfaceState.isExpanded else { return }
        _ = activateDragReveal(layout: islandLayout())
        ensureDragWatchRunning()
    }

    private var dragRevealInput: IslandDragRevealPolicy.Input {
        var input = settings.islandDragRevealInput
        input.internalDragSessionsInFlight = transferStore.dragSessionsInFlight
        return input
    }

    func islandDragApproachedTop(at point: CGPoint) -> Bool {
        let input = dragRevealInput
        guard IslandDragRevealPolicy.canAutoRevealOnApproach(input) else { return false }
        let types = NSPasteboard(name: .drag).types ?? []
        guard IslandDragRevealPolicy.acceptsPasteboardTypes(
            types,
            shelfEnabled: input.shelfEnabled,
            foldersEnabled: input.foldersEnabled
        ) else { return false }
        let layout = islandLayout(at: point)
        let isInsideActivation = layout.activationFrame.contains(point)
            || (islandActivityCoordinator.surfaceState.isExpanded && panel.frame.contains(point))
        guard isInsideActivation else { return false }
        islandActivityCoordinator.isExternalFileDrag = PasteboardTypes.supports(.fileURL, types: types)
        return activateDragReveal(layout: layout)
    }

    func islandDragEnded() {
        guard settings.islandEnabled, wasDragActivated else { return }
        // Defer closing while the pointer is still dropping onto the panel so
        // AppKit's performDragOperation can commit before we decide to fold.
        if islandActivityCoordinator.isPanelExternalDragActive || isLeftMouseButtonDown() {
            ensureDragWatchRunning()
            return
        }
        let point = NSEvent.mouseLocation
        if !didAcceptDropInActiveDrag && panel.frame.contains(point) {
            ensureDragWatchRunning()
            return
        }
        finishActiveDragReveal(imported: false)
    }

    func handlePanelExternalDragHoverChanged(
        _ active: Bool,
        pasteboardTypes: [NSPasteboard.PasteboardType]
    ) {
        if active {
            let input = dragRevealInput
            guard IslandDragRevealPolicy.canRevealOnDirectPanelDrag(input),
                  IslandDragRevealPolicy.acceptsPasteboardTypes(
                      pasteboardTypes,
                      shelfEnabled: input.shelfEnabled,
                      foldersEnabled: input.foldersEnabled
                  ) else {
                islandActivityCoordinator.isPanelExternalDragActive = false
                return
            }
            islandActivityCoordinator.isExternalFileDrag = PasteboardTypes.supports(.fileURL, types: pasteboardTypes)
            islandActivityCoordinator.isPanelExternalDragActive = true
            hoverCollapseTask?.cancel()
            hoverCollapseTask = nil
            dragReleaseTicks = 0
            _ = activateDragReveal(layout: islandLayout())
            ensureDragWatchRunning()
        } else {
            islandActivityCoordinator.isPanelExternalDragActive = false
            if wasDragActivated && !isLeftMouseButtonDown() {
                ensureDragWatchRunning()
            }
        }
    }

    func handlePanelDestinationEnded(accepted: Bool) {
        if accepted {
            didAcceptDropInActiveDrag = true
        }
        guard !isAirDropCollapsePending else { return }
        if wasDragActivated && !isLeftMouseButtonDown() {
            finishActiveDragReveal(imported: accepted)
        }
    }

    private var canAutoRevealForDrag: Bool {
        IslandDragRevealPolicy.canAutoRevealOnApproach(dragRevealInput)
    }

    private func isLeftMouseButtonDown() -> Bool {
        (NSEvent.pressedMouseButtons & 1) != 0
            || CGEventSource.buttonState(.combinedSessionState, button: .left)
    }

    private func syncIdleDragProbeState() {
        guard IslandDragRevealPolicy.shouldMonitorDragApproach(dragRevealInput) else {
            idleDragProbeTask?.cancel()
            idleDragProbeTask = nil
            dragWatchTask?.cancel()
            dragWatchTask = nil
            isActiveDragObserved = false
            return
        }
        guard idleDragProbeTask == nil else { return }
        if !isLeftMouseButtonDown() && !isActiveDragObserved {
            idleDragPasteboardChangeCount = NSPasteboard(name: .drag).changeCount
        }
        // Lightweight metadata-only probe (no file reads or pasteboard data
        // access) so macOS Three-Finger Drag and drags whose synthetic
        // mouseDown/mouseDragged bypass NSEvent global monitors still reveal.
        idleDragProbeTask = Task { @MainActor [weak self] in
            while let self, !Task.isCancelled {
                try? await Task.sleep(for: Self.idleDragProbeInterval)
                guard !Task.isCancelled else { return }
                guard self.canAutoRevealForDrag else { continue }
                let changeCount = NSPasteboard(name: .drag).changeCount
                let leftDown = self.isLeftMouseButtonDown()
                if changeCount != self.idleDragPasteboardChangeCount || leftDown {
                    self.evaluateDragApproach(at: NSEvent.mouseLocation)
                    self.ensureDragWatchRunning()
                }
            }
        }
    }

    private func ensureDragWatchRunning() {
        guard dragWatchTask == nil, settings.islandEnabled else { return }
        dragReleaseTicks = 0
        dragWatchTask = Task { @MainActor [weak self] in
            defer {
                if !Task.isCancelled {
                    self?.dragWatchTask = nil
                }
            }
            while let self, !Task.isCancelled, self.settings.islandEnabled {
                let leftDown = self.isLeftMouseButtonDown()
                let panelTargeted = self.islandActivityCoordinator.isPanelExternalDragActive
                if leftDown || panelTargeted {
                    self.dragReleaseTicks = 0
                    self.evaluateDragApproach(at: NSEvent.mouseLocation)
                } else if self.wasDragActivated || self.isActiveDragObserved {
                    self.dragReleaseTicks += 1
                    if self.dragReleaseTicks >= Self.dragReleaseGraceTicks {
                        if self.wasDragActivated {
                            self.finishActiveDragReveal(imported: false)
                        }
                        self.isActiveDragObserved = false
                        self.idleDragPasteboardChangeCount = NSPasteboard(name: .drag).changeCount
                        return
                    }
                } else {
                    self.idleDragPasteboardChangeCount = NSPasteboard(name: .drag).changeCount
                    return
                }
                try? await Task.sleep(for: Self.activeDragWatchInterval)
            }
        }
    }

    private func evaluateDragApproach(at point: CGPoint) {
        let input = dragRevealInput
        guard IslandDragRevealPolicy.canAutoRevealOnApproach(input) else { return }
        guard !IgnoreListService.frontmostAppIsIgnored(in: settings.ignoredAppBundleIDs) else { return }
        let pasteboard = NSPasteboard(name: .drag)
        let changeCount = pasteboard.changeCount
        let types = pasteboard.types ?? []
        let hasAcceptedPayload = IslandDragRevealPolicy.acceptsPasteboardTypes(
            types,
            shelfEnabled: input.shelfEnabled,
            foldersEnabled: input.foldersEnabled
        )
        guard changeCount != idleDragPasteboardChangeCount, hasAcceptedPayload else { return }

        isActiveDragObserved = true
        let leftDown = isLeftMouseButtonDown()
        guard leftDown || islandActivityCoordinator.isPanelExternalDragActive else { return }

        let layout = islandLayout(at: point)
        let isNearTop = layout.activationFrame.contains(point)
            || (islandActivityCoordinator.surfaceState.isExpanded && panel.frame.contains(point))
        if isNearTop {
            islandActivityCoordinator.isExternalFileDrag = PasteboardTypes.supports(.fileURL, types: types)
            _ = activateDragReveal(layout: layout)
        } else if wasDragActivated && !islandActivityCoordinator.isPanelExternalDragActive {
            let expandedKeep = layout.keepExpandedFrame(panelFrame: panel.frame, margin: 48)
            if !expandedKeep.contains(point) {
                finishActiveDragReveal(imported: false)
            }
        }
    }

    @discardableResult
    private func activateDragReveal(layout: IslandGeometryResolver.Layout) -> Bool {
        let input = dragRevealInput
        guard let targetModule = IslandDragRevealPolicy.primaryDropTargetModule(
            shelfEnabled: input.shelfEnabled,
            foldersEnabled: input.foldersEnabled
        ) else {
            return false
        }
        hoverCollapseTask?.cancel()
        hoverCollapseTask = nil
        islandActivityCoordinator.currentLayout = layout
        if !wasDragActivated {
            shelfCountBeforeDrag = shelfStore.items.count
            favoritesCountBeforeDrag = modules.favoriteFoldersStore.items.count
            didAcceptDropInActiveDrag = false
            wasDragActivated = true
        }
        if !islandActivityCoordinator.surfaceState.isExpanded
            || islandActivityCoordinator.activities["drag"] == nil
            || islandActivityCoordinator.isShowingModuleLibrary {
            islandActivityCoordinator.beginDrag(targetModule: targetModule)
            panel.orderFrontRegardless()
            return true
        }
        return false
    }

    private func finishActiveDragReveal(imported: Bool) {
        let shelfImported = settings.islandShelfEnabled && (
            shelfStore.items.count > shelfCountBeforeDrag || transferStore.hasVisibleActivity
        )
        let didImport = imported
            || didAcceptDropInActiveDrag
            || shelfImported
            || modules.favoriteFoldersStore.items.count > favoritesCountBeforeDrag
            || modules.favoriteFolderDropCoordinator.isCopying
        wasDragActivated = false
        didAcceptDropInActiveDrag = false
        islandActivityCoordinator.isPanelExternalDragActive = false
        islandActivityCoordinator.isExternalFileDrag = false
        islandActivityCoordinator.endDrag(imported: didImport)
        if didImport, islandActivityCoordinator.surfaceState == .expanded {
            let point = NSEvent.mouseLocation
            updateHoverAutoCollapse(at: point, layout: islandLayout(at: point))
        }
    }

    private func startEnabledIslandModules() {
        if !islandModuleRegistry.isEnabled(islandActivityCoordinator.selectedModule) {
            islandActivityCoordinator.selectedModule =
                islandModuleRegistry.enabledDescriptors.first?.id ?? .shelf
        }
        islandModuleContainer.apply(
            configuration: settings.islandModuleConfiguration,
            isActive: true
        )
        modules.exitIPLocationService.apply(
            enabled: settings.islandEnabled
                && islandModuleRegistry.isEnabled(.system)
                && settings.systemExitIPProbeEnabled,
            languagePreference: settings.language
        )
    }

    private func stopIslandModules() {
        modules.exitIPLocationService.stop()
        islandModuleContainer.stopAll()
    }

    func scheduleIslandLayoutUpdate() {
        guard settings.islandEnabled, !isAirDropCollapsePending else { return }
        let target = islandTargetFrame()
        // SwiftUI owns the visible fold. A wall-clock sleep can expire before
        // that animation has even started during Show Desktop. Keep the host
        // canvas intact until its actual completion, including interrupted folds.
        if !islandActivityCoordinator.surfaceState.isExpanded,
           islandActivityCoordinator.isSurfaceTransitionPending,
           !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            return
        }
        // Activity samples, defaults notifications and desktop/Space changes
        // can all arrive during the same collapse. Compare destinations before
        // cancelling: identical requests must not restart its deadline.
        if islandLayoutTask == nil { islandFrameTransition.reset() }
        guard islandFrameTransition.request(target, currentFrame: panel.frame) else { return }
        islandLayoutTask?.cancel()
        islandLayoutTask = Task { @MainActor [weak self] in
            await Task.yield()
            guard let self, !Task.isCancelled else { return }
            defer {
                // A cancelled task may have been replaced by a newer request.
                if !Task.isCancelled {
                    self.islandLayoutTask = nil
                    self.islandFrameTransition.reset()
                }
            }

            guard target != self.panel.frame else { return }

            if !self.islandActivityCoordinator.surfaceState.isExpanded {
                guard !self.islandActivityCoordinator.isSurfaceTransitionPending
                        || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
                self.panel.setFrame(target, display: true)
                self.logIslandPresentation("compact-frame-applied")
                return
            }
            await self.animateIsland(to: target)
        }
    }

    private func animateIsland(to target: NSRect) async {
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            panel.setFrame(target, display: true)
            return
        }
        let isExpanding = target.height > panel.frame.height
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let duration = isExpanding ? IslandMotion.expandWindowDuration : IslandMotion.collapseWindowDuration
            let timing = isExpanding
                ? CAMediaTimingFunction(controlPoints: 0.22, 0.78, 0.18, 1.0)
                : CAMediaTimingFunction(controlPoints: 0.40, 0.00, 0.20, 1.0)
            PanelFrameAnimation.animate(panel, to: target, duration: duration, timing: timing) {
                continuation.resume()
            }
        }
    }

    private func stopIslandEventMonitoring() {
        pointerMonitor.stop()
        islandHoverTask?.cancel()
        islandHoverTask = nil
        hoverCollapseTask?.cancel()
        hoverCollapseTask = nil
        idleDragProbeTask?.cancel()
        idleDragProbeTask = nil
        dragWatchTask?.cancel()
        dragWatchTask = nil
        isActiveDragObserved = false
        if wasDragActivated { islandActivityCoordinator.endDrag(imported: false) }
        wasDragActivated = false
        islandActivityCoordinator.isExternalFileDrag = false
        islandActivityCoordinator.isPanelExternalDragActive = false
        islandActivityCoordinator.setPointerHovering(false)
    }

    private func handleIslandEvent(_ event: PointerEvent) {
        let point = event.mouse.location
        guard settings.islandEnabled else { return }
        switch event.mouse.type {
        case .leftMouseDown:
            islandHoverTask?.cancel()
            islandHoverTask = nil
            if !islandActivityCoordinator.surfaceState.isExpanded {
                let layout = islandLayout(at: point)
                if layout.containsCompactClickPoint(
                    point, floatingPresentation: islandActivityCoordinator.floatingPresentation
                ) {
                    islandActivityCoordinator.currentLayout = layout
                    islandActivityCoordinator.show(module: effectiveIslandOpenModule)
                    return
                }
                if canAutoRevealForDrag { ensureDragWatchRunning() }
                return
            }
            if !panel.frame.contains(point) {
                panel.dismissActiveFieldEditor()
            }
            if islandActivityCoordinator.surfaceState == .expanded,
               !panel.frame.contains(point) {
                islandLogger.notice("outside-click event=\(event.eventNumber) window=\(event.windowNumber)")
                collapseIsland(
                    animated: true,
                    closeQuickLook: !quickLookCoordinator.ownsWindow(windowNumber: event.windowNumber)
                )
            }
            if canAutoRevealForDrag { ensureDragWatchRunning() }
        case .leftMouseDragged:
            islandHoverTask?.cancel()
            islandHoverTask = nil
            if canAutoRevealForDrag {
                evaluateDragApproach(at: point)
                ensureDragWatchRunning()
            }
        case .leftMouseUp:
            if wasDragActivated || isActiveDragObserved {
                ensureDragWatchRunning()
            } else {
                idleDragPasteboardChangeCount = NSPasteboard(name: .drag).changeCount
            }
            if islandActivityCoordinator.surfaceState == .expanded {
                updateHoverAutoCollapse(at: point, layout: islandLayout(at: point))
            }
        case .mouseMoved:
            if !isLeftMouseButtonDown() && !isActiveDragObserved
                && !islandActivityCoordinator.isPanelExternalDragActive {
                idleDragPasteboardChangeCount = NSPasteboard(name: .drag).changeCount
            }
            let layout = islandLayout(at: point)
            let isExpanded = islandActivityCoordinator.surfaceState.isExpanded
            if isExpanded {
                islandHoverTask?.cancel()
                islandHoverTask = nil
                islandActivityCoordinator.setPointerHovering(false)
                updateHoverAutoCollapse(at: point, layout: layout)
                return
            }
            hoverCollapseTask?.cancel()
            hoverCollapseTask = nil
            if islandActivityCoordinator.currentLayout?.compactFrame != layout.compactFrame {
                scheduleIslandLayoutUpdate()
            }
            // When hover-reveal is enabled, skip the intermediate small pill
            // stage and expand directly into the full panel below.
            if !settings.islandHoverRevealEnabled {
                updateFloatingReveal(at: point, layout: layout)
            }
            let inHoverZone = layout.containsHoverActivationPoint(
                point,
                floatingPresentation: islandActivityCoordinator.floatingPresentation
            )
            islandActivityCoordinator.setPointerHovering(inHoverZone)
            guard settings.islandHoverRevealEnabled,
                  islandActivityCoordinator.canRevealOnHover,
                  inHoverZone else {
                islandHoverTask?.cancel()
                islandHoverTask = nil
                return
            }
            guard islandHoverTask == nil else { return }
            let revealDelay = settings.islandHoverRevealDelay
            islandHoverTask = Task { @MainActor [weak self] in
                if revealDelay > 0 {
                    try? await Task.sleep(for: .seconds(revealDelay))
                }
                guard let self, !Task.isCancelled else { return }
                self.islandHoverTask = nil
                let currentPoint = NSEvent.mouseLocation
                let currentLayout = self.islandLayout(at: currentPoint)
                guard self.settings.islandEnabled,
                      self.settings.islandHoverRevealEnabled,
                      self.islandActivityCoordinator.canRevealOnHover,
                      !self.islandActivityCoordinator.surfaceState.isExpanded,
                      !self.isLeftMouseButtonDown(),
                      !self.isActiveDragObserved,
                      currentLayout.containsHoverActivationPoint(
                          currentPoint,
                          floatingPresentation: self.islandActivityCoordinator.floatingPresentation
                      ) else { return }
                self.islandActivityCoordinator.currentLayout = currentLayout
                self.islandActivityCoordinator.show(module: self.effectiveIslandOpenModule)
            }
        default:
            break
        }
    }

    private func updateHoverAutoCollapse(
        at point: CGPoint,
        layout: IslandGeometryResolver.Layout
    ) {
        guard settings.islandEnabled,
              islandActivityCoordinator.surfaceState == .expanded else {
            hoverCollapseTask?.cancel()
            hoverCollapseTask = nil
            return
        }
        let panelLayout = islandActivityCoordinator.currentLayout ?? layout
        let activeFrame = panel.frame.height >= panelLayout.expandedFrame.height
            ? panel.frame
            : panelLayout.expandedFrame
        let keepFrame = panelLayout.keepExpandedFrame(panelFrame: activeFrame)
        if keepFrame.contains(point) {
            requiresPointerEntryBeforeAutoCollapse = false
            hoverCollapseTask?.cancel()
            hoverCollapseTask = nil
            return
        }
        guard !requiresPointerEntryBeforeAutoCollapse,
              !shouldPauseAutoCollapse() else {
            hoverCollapseTask?.cancel()
            hoverCollapseTask = nil
            return
        }
        guard hoverCollapseTask == nil else { return }
        let collapseDelay = settings.islandHoverCollapseDelay
        hoverCollapseTask = Task { @MainActor [weak self] in
            if collapseDelay > 0 {
                try? await Task.sleep(for: .seconds(collapseDelay))
            }
            guard let self, !Task.isCancelled else { return }
            self.hoverCollapseTask = nil
            guard self.settings.islandEnabled,
                  self.islandActivityCoordinator.surfaceState == .expanded,
                  !self.requiresPointerEntryBeforeAutoCollapse,
                  !self.shouldPauseAutoCollapse() else { return }
            let currentPoint = NSEvent.mouseLocation
            let currentLayout = self.islandActivityCoordinator.currentLayout
                ?? self.islandLayout(at: currentPoint)
            let currentFrame = self.panel.frame.height >= currentLayout.expandedFrame.height
                ? self.panel.frame
                : currentLayout.expandedFrame
            guard !currentLayout.keepExpandedFrame(panelFrame: currentFrame).contains(currentPoint) else {
                return
            }
            self.collapseIsland(
                animated: true,
                suppressHoverUntilPointerExit: false,
                closeQuickLook: false
            )
        }
    }

    private func shouldPauseAutoCollapse() -> Bool {
        if islandActivityCoordinator.isDraggingIntoIsland { return true }
        if isLeftMouseButtonDown() { return true }
        if transferStore.dragSessionsInFlight > 0 { return true }
        if modules.favoriteFolderDropCoordinator.conflictName != nil { return true }
        if !panel.sheets.isEmpty || NSApp.modalWindow != nil { return true }
        if panel.isKeyWindow,
           let editor = panel.firstResponder as? NSTextView,
           editor.isFieldEditor {
            return true
        }
        return NSApp.windows.contains { window in
            guard window.isVisible, window !== panel, window.alphaValue > 0.5 else { return false }
            let name = NSStringFromClass(type(of: window))
            return name.contains("Menu") || name.contains("Popover")
        }
    }

    @objc private nonisolated func menuDidEndTracking(_ notification: Notification) {
        Task { @MainActor [weak self] in
            guard let self,
                  self.islandActivityCoordinator.surfaceState == .expanded else { return }
            let point = NSEvent.mouseLocation
            self.updateHoverAutoCollapse(at: point, layout: self.islandLayout(at: point))
        }
    }

    /// Low-frequency lifecycle diagnostics only; never includes clipboard data,
    /// file names, screen contents or a continuous pointer trace.
    func logIslandPresentation(_ reason: String) {
        let state = String(describing: islandActivityCoordinator.surfaceState)
        let frame = NSStringFromRect(panel.frame)
        islandLogger.notice("\(reason, privacy: .public) state=\(state, privacy: .public) id=\(self.islandActivityCoordinator.surfaceTransitionID) pending=\(self.islandActivityCoordinator.isSurfaceTransitionPending) frame=\(frame, privacy: .public) visible=\(self.panel.isVisible) occluded=\(!self.panel.occlusionState.contains(.visible)) key=\(self.panel.isKeyWindow)")
    }

    @objc private nonisolated func islandWindowStateDidChange(_ notification: Notification) {
        let name = notification.name
        let reason = name.rawValue
        Task { @MainActor [weak self] in
            guard let self else { return }
            if name == NSWindow.didResignKeyNotification {
                self.panel.dismissActiveFieldEditor()
                if self.islandActivityCoordinator.surfaceState == .expanded {
                    let point = NSEvent.mouseLocation
                    self.updateHoverAutoCollapse(at: point, layout: self.islandLayout(at: point))
                }
            }
            self.logIslandPresentation(reason)
        }
    }

    private var effectiveIslandOpenModule: IslandModuleID {
        if let activity = islandActivityCoordinator.primaryActivity(),
           islandModuleRegistry.isEnabled(activity.moduleID) {
            return activity.moduleID
        }
        if islandModuleRegistry.isEnabled(islandActivityCoordinator.selectedModule) {
            return islandActivityCoordinator.selectedModule
        }
        return islandModuleRegistry.enabledDescriptors.first?.id ?? .shelf
    }
}
