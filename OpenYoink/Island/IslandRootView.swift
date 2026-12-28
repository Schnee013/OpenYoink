import AppKit
import SwiftUI

struct IslandRootView: View {
    @Environment(SettingsStore.self) private var settings
    @Environment(ShelfStore.self) private var shelfStore
    @Environment(TransferStore.self) private var transferStore
    @Environment(IslandActivityCoordinator.self) private var coordinator
    @Environment(IslandModuleRegistry.self) private var registry
    @Environment(IslandModuleContainer.self) private var moduleContainer
    @Environment(IslandTimerStore.self) private var timerStore
    @Environment(SystemStatusModuleStore.self) private var systemStatusStore
    @Environment(FavoriteFoldersStore.self) private var favoriteFoldersStore
    @Environment(FavoriteFolderDropCoordinator.self) private var folderCopy
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isCompactHovering = false
    @State private var renderedSurfaceState: IslandSurfaceState = .compact
    @State private var activeSurfaceAnimation: UUID?
    @State private var requestedSurfaceTransitionID: UInt64 = 0

    var onPerformRecovery: ((RecoveryAction) -> Void)?
    var onOpenSettings: (() -> Void)?

    var body: some View {
        ZStack(alignment: .top) {
            if renderedSurfaceState.isExpanded {
                expandedContent
                    .frame(minWidth: 0,
                           maxWidth: coordinator.currentLayout?.expandedFrame.width,
                           minHeight: 0,
                           maxHeight: .infinity,
                           alignment: .top)
                    .transition(.asymmetric(
                        insertion: .modifier(
                            active: IslandSurfaceRevealModifier(
                                progress: 0,
                                opacity: 0.82,
                                collapsedWidth: collapsedSurfaceWidth,
                                collapsedHeight: collapsedSurfaceHeight,
                                attachedToScreenTop: attachedToScreenTop
                            ),
                            identity: IslandSurfaceRevealModifier(
                                progress: 1,
                                opacity: 1,
                                collapsedWidth: collapsedSurfaceWidth,
                                collapsedHeight: collapsedSurfaceHeight,
                                attachedToScreenTop: attachedToScreenTop
                            )
                        ),
                        removal: .modifier(
                            active: IslandSurfaceRevealModifier(
                                progress: 0,
                                opacity: 0,
                                collapsedWidth: collapsedSurfaceWidth,
                                collapsedHeight: collapsedSurfaceHeight,
                                attachedToScreenTop: attachedToScreenTop
                            ),
                            identity: IslandSurfaceRevealModifier(
                                progress: 1,
                                opacity: 1,
                                collapsedWidth: collapsedSurfaceWidth,
                                collapsedHeight: collapsedSurfaceHeight,
                                attachedToScreenTop: attachedToScreenTop
                            )
                        )
                    ))
            } else {
                floatingAwareCompactContent
                    // Upper bounds only: a fixed size here becomes the hosting
                    // window's minimum size, and the floating idle dot needs
                    // the panel to shrink below the pill.
                    .frame(minWidth: 0,
                           maxWidth: coordinator.currentLayout?.compactFrame.width,
                           minHeight: 0,
                           maxHeight: coordinator.currentLayout?.compactFrame.height,
                           alignment: .top)
                    .transition(.asymmetric(
                        insertion: .opacity,
                        removal: .opacity
                    ))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .preferredColorScheme(.dark)
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("island.root")
        .alert("File Already Exists", isPresented: Binding(
            get: { folderCopy.conflictName != nil },
            set: { if !$0 { folderCopy.decideConflict(.cancel) } }
        )) {
            Button("Keep Both") { folderCopy.decideConflict(.keepBoth) }
            Button("Skip") { folderCopy.decideConflict(.skip) }
            Button("Cancel Copy", role: .cancel) { folderCopy.decideConflict(.cancel) }
        } message: {
            Text((folderCopy.conflictName ?? "") + "\n" + String(localized: "The existing file will not be overwritten."))
        }
        .onChange(of: coordinator.surfaceTransitionID, initial: true) {
            renderSurface(coordinator.surfaceState)
        }
        .onChange(of: settings.islandModuleConfiguration, initial: true) {
            registry.apply(settings: settings)
            moduleContainer.apply(
                configuration: settings.islandModuleConfiguration,
                isActive: settings.islandEnabled
            )
            if !registry.isEnabled(coordinator.selectedModule),
               let fallback = registry.enabledDescriptors.first?.id {
                coordinator.selectedModule = fallback
            }
        }
        .onChange(of: coordinator.selectedModule) { samplingContextChanged() }
        .onChange(of: coordinator.surfaceState) { samplingContextChanged() }
    }

    private func renderSurface(_ state: IslandSurfaceState) {
        requestedSurfaceTransitionID = coordinator.surfaceTransitionID
        if reduceMotion || !coordinator.animatesSurfaceTransition {
            activeSurfaceAnimation = nil
            var transaction = Transaction(animation: nil)
            transaction.disablesAnimations = true
            withTransaction(transaction) { renderedSurfaceState = state }
            coordinator.completeSurfaceTransition(requestedSurfaceTransitionID)
            return
        }
        guard renderedSurfaceState != state else {
            // A coalesced close/open/close may leave the same fold running.
            // Its real completion must still precede the host-window resize.
            if activeSurfaceAnimation == nil {
                coordinator.completeSurfaceTransition(requestedSurfaceTransitionID)
            }
            return
        }
        let animationID = UUID()
        activeSurfaceAnimation = animationID
        withAnimation(surfaceAnimation(for: state), completionCriteria: .removed) {
            renderedSurfaceState = state
        } completion: {
            guard activeSurfaceAnimation == animationID else { return }
            activeSurfaceAnimation = nil
            coordinator.completeSurfaceTransition(requestedSurfaceTransitionID)
        }
    }

    private func surfaceAnimation(for state: IslandSurfaceState) -> Animation {
        if state.isExpanded {
            return .smooth(
                duration: IslandMotion.expandContentDuration,
                extraBounce: 0
            )
        }
        return .smooth(
            duration: IslandMotion.collapseContentDuration,
            extraBounce: 0
        )
    }

    private func samplingContextChanged() {
        NotificationCenter.default.post(name: .openYoinkResourcePolicyDidChange, object: nil)
    }

    private var collapsedSurfaceHeight: CGFloat {
        coordinator.currentLayout?.compactFrame.height
            ?? IslandGeometryResolver.floatingCompactSize.height
    }

    private var collapsedSurfaceWidth: CGFloat {
        coordinator.currentLayout?.compactFrame.width
            ?? IslandGeometryResolver.floatingCompactSize.width
    }

    private var silentSystemSeverityColor: Color? {
        guard registry.isEnabled(.system) else { return nil }
        return systemStatusStore.snapshot.highestSeverity.indicatorColor
    }

    /// Displays without a notch can shrink the idle pill into a dot or hide
    /// it entirely. The window controller sizes the panel.
    private var floatingAwareCompactContent: some View {
        let presentation = hasPhysicalNotch ? .capsule : coordinator.floatingPresentation
        return ZStack(alignment: .top) {
            switch presentation {
            case .capsule:
                compactContent
                    .transition(.asymmetric(
                        insertion: .opacity.combined(with: .scale(scale: 0.5, anchor: .top)),
                        removal: .opacity.combined(with: .scale(scale: 0.08, anchor: .top))
                    ))
            case .dot:
                floatingIdleDot
                    .transition(.opacity.combined(with: .scale(scale: 0.3, anchor: .top)))
            case .hidden:
                Color.clear
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(reduceMotion ? nil : .smooth(duration: 0.24), value: presentation)
    }

    private var floatingIdleDot: some View {
        let activity = compactActivity
        let ring = activity != nil
            ? activityTint(activity)
            : (silentSystemSeverityColor ?? .white)
        let diameter = IslandGeometryResolver.floatingDotDiameter
        return Circle()
            .fill(Color.black.opacity(0.92))
            .overlay {
                Circle().strokeBorder(
                    ring.opacity(activity == nil && silentSystemSeverityColor == nil ? 0.32 : 0.78),
                    lineWidth: 1
                )
            }
            .frame(width: diameter, height: diameter)
            .padding(.top, (IslandGeometryResolver.floatingDotHitSize.height - diameter) / 2)
            .accessibilityElement()
            .accessibilityLabel(Text(compactAccessibilityLabel))
            .accessibilityHint(Text("Open OpenYoink Island"))
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { coordinator.show(module: defaultOpenModule) }
    }

    private var compactContent: some View {
        ZStack {
            Button {
                coordinator.show(module: defaultOpenModule)
            } label: {
                if hasPhysicalNotch {
                    physicalNotchCompactContent
                } else if usesCompactTopAttachedTimerPill {
                    HStack(spacing: 7) {
                        compactLeading
                        compactTrailing
                            .layoutPriority(1)
                    }
                    .padding(.horizontal, 12)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    HStack(spacing: 8) {
                        compactLeading
                        compactSummary
                        Spacer(minLength: 4)
                        compactTrailing
                            .layoutPriority(1)
                    }
                    .padding(.horizontal, attachedToScreenTop ? 14 : 12)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .buttonStyle(.plain)
            .contentShape(Rectangle())
            .accessibilityLabel(Text(compactAccessibilityLabel))
            .accessibilityHint(Text("Open OpenYoink Island"))
            .help(Text("Open OpenYoink Island"))
        }
        .contentShape(Rectangle())
        .background {
            if !hasPhysicalNotch {
                compactSurfaceShape
                    .fill(attachedToScreenTop ? Color.black : Color.black.opacity(0.94))
            }
        }
        .overlay {
            if !attachedToScreenTop && compactIsHighlighted {
                compactSurfaceShape
                    .strokeBorder(Color.accentColor.opacity(0.55), lineWidth: 1)
            } else if !attachedToScreenTop {
                compactSurfaceShape
                    .strokeBorder(Color.white.opacity(0.1), lineWidth: 1)
            }
        }
        .onHover { hovering in
            if reduceMotion {
                isCompactHovering = hovering
            } else {
                withAnimation(.easeOut(duration: 0.16)) {
                    isCompactHovering = hovering
                }
            }
        }
    }

    private var physicalNotchCompactContent: some View {
        let wingWidth = coordinator.currentLayout?.physicalNotchWingWidth ?? 0
        return ZStack(alignment: .top) {
            Color.clear
            if wingWidth > 0 {
                HStack(spacing: 0) {
                    compactLeading
                        .frame(width: wingWidth)
                    Spacer()
                        .frame(width: coordinator.currentLayout?.cameraHousingWidth ?? 0)
                    compactTrailing
                        .frame(width: wingWidth)
                }
                .frame(maxWidth: .infinity)
                .frame(height: coordinator.currentLayout?.topInset ?? 32)
                .background(IslandSurfaceShape(attachedToScreenTop: true, cornerRadius: 11).fill(.black))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .contentShape(Rectangle())
    }

    private var usesSlimNotchWings: Bool {
        hasPhysicalNotch && settings.islandCompactWidthEnabled
    }

    private var compactTimerCaptionFont: Font {
        let font: Font = usesSlimNotchWings ? .system(size: 10) : .caption
        return font.monospacedDigit().weight(.semibold)
    }

    private var compactCountdown: some View {
        let remaining = timerStore.formattedRemaining
        let font: Font = usesSlimNotchWings && remaining.count > 5
            ? .system(size: 8, weight: .semibold).monospacedDigit()
            : compactTimerCaptionFont
        return Text(remaining)
            .font(font)
            .lineLimit(1)
            .minimumScaleFactor(0.75)
    }

    @ViewBuilder
    private var compactLeading: some View {
        let activity = compactActivity
        Image(systemName: activity?.systemImage
              ?? defaultModuleDescriptor?.systemImage
              ?? "tray.full")
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(activityTint(activity))
            .opacity(compactIsHighlighted || activity != nil ? 1 : 0.72)
            .overlay(alignment: .topTrailing) {
                if activity?.moduleID != .timer, let tint = silentSystemSeverityColor {
                    Circle()
                        .fill(tint)
                        .frame(width: 5, height: 5)
                        .offset(x: 3, y: -2)
                }
            }
            .accessibilityHidden(true)
    }

    private var compactTrailing: some View {
        Group {
            if transferStore.hasVisibleActivity && !reduceMotion {
                ProgressView()
                    .controlSize(.mini)
            } else if usesSlimNotchWings && transferStore.hasVisibleActivity {
                Image(systemName: "arrow.left.arrow.right")
                    .font(.system(size: 10, weight: .semibold))
            } else if usesSlimNotchWings && folderCopy.isCopying {
                Text((Double(folderCopy.completed) / Double(max(1, folderCopy.total))).formatted(.percent))
                    .font(compactTimerCaptionFont)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            } else if registry.isEnabled(.timer), case .running = timerStore.state {
                compactCountdown
                    .foregroundStyle(.white)
            } else if registry.isEnabled(.timer), case .paused = timerStore.state {
                HStack(spacing: usesSlimNotchWings ? 2 : 3) {
                    Image(systemName: "pause.fill")
                        .font(.system(size: usesSlimNotchWings ? 8 : 8.5, weight: .bold))
                        .fixedSize()
                    compactCountdown
                }
                .foregroundStyle(.orange)
            } else if registry.isEnabled(.shelf) {
                Text("\(shelfStore.items.count)")
                    .font(.caption.monospacedDigit().weight(.semibold))
            } else {
                Image(systemName: "sparkles")
                    .font(.system(size: 11, weight: .semibold))
            }
        }
        .foregroundStyle(.white)
        .opacity(compactIsHighlighted || compactActivity != nil ? 1 : 0.72)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private var compactSummary: some View {
        if let activity = compactActivity {
            if activity.id == "timer.running" {
                Text(activity.title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.92))
                    .lineLimit(1)
                    .truncationMode(.tail)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    Text(activity.title)
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                    if let detail = activity.detail {
                        Text(detail)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }
        } else if registry.isEnabled(.system),
                  let cpu = systemStatusStore.snapshot.cpuUsage,
                  let used = systemStatusStore.snapshot.memoryUsedBytes,
                  let total = systemStatusStore.snapshot.memoryTotalBytes,
                  total > 0 {
            let memPct = Int((Double(used) / Double(total) * 100).rounded())
            Text("CPU \(Int((cpu * 100).rounded()))% · MEM \(memPct)%")
                .font(.caption2.monospacedDigit().weight(.semibold))
                .foregroundStyle(systemStatusStore.snapshot.memorySeverity.indicatorColor ?? .white)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        } else if registry.isEnabled(.folders), !favoriteFoldersStore.items.isEmpty {
            Text("Quick Access · \(favoriteFoldersStore.items.count)")
                .font(.caption2.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        } else {
            Text(String(localized: "Shelf"))
                .font(.caption.weight(.semibold))
                .lineLimit(1)
        }
    }

    private var expandedContent: some View {
        VStack(spacing: 0) {
            if hasPhysicalNotch {
                // Keep quiet vertical clearance behind the physical camera housing
                // without rendering top-bar action buttons.
                Color.clear
                    .frame(height: (coordinator.currentLayout?.topInset ?? 32) + 8)
                    .allowsHitTesting(false)
            }
            expandedBody
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .clipped()
                .padding(.top, hasPhysicalNotch ? 0 : 14)
                .padding(.horizontal, 14)
                .padding(.bottom, 14)
        }
        .contentShape(expandedSurfaceShape)
        .background {
            ZStack {
                Color.black
                LinearGradient(
                    colors: [Color.white.opacity(0.035), .clear],
                    startPoint: .top,
                    endPoint: .center
                )
            }
            .clipShape(expandedSurfaceShape)
        }
        .overlay {
            if !attachedToScreenTop {
                expandedSurfaceShape
                    .strokeBorder(Color.white.opacity(0.10), lineWidth: 1)
            }
        }
        // Screen-top-attached surfaces fuse directly with the display bezel, so
        // an elevation shadow reads as a translucent rectangle. Keep elevation
        // only when floating below the menu bar.
        .shadow(color: attachedToScreenTop ? .clear : .black.opacity(0.30),
                radius: attachedToScreenTop ? 0 : 16,
                y: attachedToScreenTop ? 0 : 8)
        .contextMenu {
            Button("Settings…") {
                openSettings()
            }
            Button(pinLabel) {
                coordinator.setPinned(coordinator.surfaceState != .pinned)
            }
            Button("Collapse Island") {
                coordinator.collapse()
            }
        }
    }

    @ViewBuilder
    private var expandedBody: some View {
        if coordinator.isShowingModuleLibrary {
            IslandModuleLibraryView(
                onOpenModule: { moduleID in
                    coordinator.selectedModule = moduleID
                    coordinator.isShowingModuleLibrary = false
                },
                onOpenSettings: openSettings
            )
        } else {
            IslandDashboardView()
        }
    }

    private var hasPhysicalNotch: Bool {
        coordinator.currentLayout?.hasPhysicalNotch == true
    }

    private var attachedToScreenTop: Bool {
        coordinator.currentLayout?.attachedToScreenTop ?? hasPhysicalNotch
    }

    private var usesCompactTopAttachedTimerPill: Bool {
        !hasPhysicalNotch && attachedToScreenTop && compactActivity?.id == "timer.running"
    }

    private var compactIsHighlighted: Bool {
        isCompactHovering || coordinator.isPointerHovering
    }

    private var compactSurfaceShape: IslandSurfaceShape {
        IslandSurfaceShape(attachedToScreenTop: attachedToScreenTop, cornerRadius: attachedToScreenTop ? 12 : 13)
    }

    private var expandedSurfaceShape: IslandSurfaceShape {
        IslandSurfaceShape(attachedToScreenTop: attachedToScreenTop, cornerRadius: 26)
    }

    private func openSettings() {
        // The Island panel intentionally sits above ordinary app windows.
        // Collapse it before presenting Settings so it cannot cover the
        // controls the user just asked to reach.
        coordinator.collapse()
        onOpenSettings?()
    }

    private var pinLabel: String {
        coordinator.surfaceState == .pinned
            ? String(localized: "Unpin Island")
            : String(localized: "Pin Island")
    }

    static func resolvedCompactActivity(
        primary: IslandActivity?,
        timerEnabled: Bool,
        timerState: IslandTimerStore.State,
        timerLiveActivity: IslandActivity?
    ) -> IslandActivity? {
        if let primary {
            return primary
        }
        guard timerEnabled, timerState.isActive else {
            return nil
        }
        return timerLiveActivity
    }

    private var compactActivity: IslandActivity? {
        Self.resolvedCompactActivity(
            primary: coordinator.primaryActivity(),
            timerEnabled: registry.isEnabled(.timer),
            timerState: timerStore.state,
            timerLiveActivity: timerStore.liveActivity
        )
    }

    private var compactAccessibilityLabel: String {
        if let activity = compactActivity {
            return [activity.title, activity.detail].compactMap { $0 }.joined(separator: ", ")
        }
        if registry.isEnabled(.shelf) {
            return String(localized: "OpenYoink Island, \(shelfStore.items.count) shelf items")
        }
        return String(localized: "OpenYoink Island")
    }

    private var defaultModuleDescriptor: IslandModuleDescriptor? {
        if registry.isEnabled(coordinator.selectedModule) {
            return registry.descriptors.first { $0.id == coordinator.selectedModule }
        }
        return registry.enabledDescriptors.first
    }

    private var defaultOpenModule: IslandModuleID {
        if let activity = compactActivity, registry.isEnabled(activity.moduleID) {
            return activity.moduleID
        }
        return defaultModuleDescriptor?.id ?? .shelf
    }

    private func activityTint(_ activity: IslandActivity?) -> Color {
        if activity?.id == "timer.running" {
            return timerStore.mode.accentTint
        }
        switch activity?.priority {
        case .criticalBattery: return .red
        case .systemWarning: return .orange
        case .timerFinished: return .orange
        case .transfer, .userDrag: return .accentColor
        default: return .white
        }
    }
}
