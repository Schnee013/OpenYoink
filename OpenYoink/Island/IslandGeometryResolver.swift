import AppKit

/// Controls whether the Island anchors flush to the top edge of the display
/// (notch style, with inward top ears) or floats as a rounded card below the
/// menu bar.
enum IslandDisplayStyle: String, CaseIterable, Sendable {
    /// Follow the display hardware: top-attached on notched screens, floating otherwise.
    case automatic
    /// Always anchor flush to the top edge of the display and unfurl downward.
    case notch
    /// Always float below the menu bar as a rounded capsule/card.
    case floating
}

/// What the floating (no-notch) Island shows while it is collapsed and nothing
/// urgent is happening. A physical notch is always drawn as is: it never
/// covers usable screen space.
enum IslandFloatingIdleStyle: String, CaseIterable, Sendable {
    /// The full pill, always visible (the pre-1.8.9 behaviour).
    case capsule
    /// A small dot; the pill comes back while the pointer is on it.
    case dot
    /// Nothing at all until the pointer touches the top edge of the screen.
    case hidden
}

enum IslandFloatingPresentation: Equatable, Sendable {
    case capsule
    case dot
    case hidden

    /// Pure decision so the reveal rules are unit-testable.
    static func resolve(style: IslandFloatingIdleStyle,
                        hasPhysicalNotch: Bool,
                        isExpanded: Bool,
                        hasUrgentActivity: Bool,
                        hasActiveTimer: Bool = false,
                        isRevealed: Bool) -> Self {
        guard !hasPhysicalNotch, !isExpanded, !hasUrgentActivity, !hasActiveTimer, !isRevealed else {
            return .capsule
        }
        switch style {
        case .capsule: return .capsule
        case .dot: return .dot
        case .hidden: return .hidden
        }
    }
}

enum IslandGeometryResolver {
    struct ScreenGeometry: Equatable, Sendable {
        var frame: CGRect
        var visibleFrame: CGRect
        var safeAreaTop: CGFloat
        var auxiliaryTopLeftArea: CGRect
        var auxiliaryTopRightArea: CGRect
    }

    struct Layout: Equatable, Sendable {
        var hasPhysicalNotch: Bool
        /// Whether the Island visually fuses with the top physical edge of the
        /// display (`screen.frame.maxY`) using inward top ears. True on notched
        /// displays in automatic/notch style, and on non-notch displays when
        /// the user selects notch (top-attached) style.
        var attachedToScreenTop: Bool
        var cameraHousingFrame: CGRect
        var compactFrame: CGRect
        var expandedFrame: CGRect
        var workspaceHeight: CGFloat = 0
        var systemDetailsHeight: CGFloat = 0
        var showsAirDropBar = false
        var strictHitBox: Bool = true
        var activationFrame: CGRect
        /// The full screen, so the floating Island can reveal from its top edge.
        var screenFrame: CGRect = .zero
        /// Leftmost X of visible right-hand menu bar status items on this
        /// screen, used to prevent top-attached pills and hover strips from
        /// covering status icons (such as iBar).
        var rightStatusItemMinX: CGFloat? = nil

        init(
            hasPhysicalNotch: Bool,
            attachedToScreenTop: Bool? = nil,
            cameraHousingFrame: CGRect,
            compactFrame: CGRect,
            expandedFrame: CGRect,
            activationFrame: CGRect,
            screenFrame: CGRect = .zero,
            rightStatusItemMinX: CGFloat? = nil
        ) {
            self.hasPhysicalNotch = hasPhysicalNotch
            self.attachedToScreenTop = attachedToScreenTop ?? hasPhysicalNotch
            self.cameraHousingFrame = cameraHousingFrame
            self.compactFrame = compactFrame
            self.expandedFrame = expandedFrame
            self.activationFrame = activationFrame
            self.screenFrame = screenFrame
            self.rightStatusItemMinX = rightStatusItemMinX
        }

        /// Window frame for the idle dot: centred on the pill's top edge. The
        /// hit area is larger than the drawn dot so it stays easy to point at.
        var floatingDotFrame: CGRect {
            CGRect(x: compactFrame.midX - IslandGeometryResolver.floatingDotHitSize.width / 2,
                   y: compactFrame.maxY - IslandGeometryResolver.floatingDotHitSize.height,
                   width: IslandGeometryResolver.floatingDotHitSize.width,
                   height: IslandGeometryResolver.floatingDotHitSize.height).integral
        }

        /// Touching the very top of the screen above the pill reveals it.
        /// The pointer pinned to the top edge reports `y == screenFrame.maxY`,
        /// which `CGRect.contains` excludes, so the zone reaches past it.
        var floatingEdgeRevealFrame: CGRect {
            let padding: CGFloat = strictHitBox ? 0 : 24
            let minX = compactFrame.minX - padding
            var maxX = compactFrame.maxX + padding
            if let rightLimit = rightStatusItemMinX, strictHitBox || attachedToScreenTop {
                let clearance = strictHitBox ? IslandGeometryResolver.topAttachedStatusItemClearance : 4
                maxX = min(maxX, rightLimit - clearance)
            }
            return CGRect(x: minX,
                          y: screenFrame.maxY - 4,
                          width: max(0, maxX - minX),
                          height: 8)
        }

        /// Once revealed, the pill stays while the pointer is on it or in the
        /// strip between it and the top of the screen.
        var floatingKeepRevealedFrame: CGRect {
            CGRect(x: compactFrame.minX - 12,
                   y: compactFrame.minY - 10,
                   width: compactFrame.width + 24,
                   height: max(screenFrame.maxY, compactFrame.maxY) - compactFrame.minY + 10)
        }

        /// The offscreen extension includes pointers pinned against the bezel.
        var compactHitFrame: CGRect {
            guard attachedToScreenTop, strictHitBox || hasPhysicalNotch else { return compactFrame }
            let sidePadding: CGFloat = strictHitBox ? 0 : 6
            let minY = compactFrame.minY - (strictHitBox ? 0 : 4)
            let top = max(screenFrame.maxY, compactFrame.maxY) + (hasPhysicalNotch ? 4 : 2)
            return CGRect(x: compactFrame.minX - sidePadding, y: minY,
                          width: compactFrame.width + 2 * sidePadding, height: top - minY)
        }

        func floatingDotHitFrame(classicPadding: CGFloat) -> CGRect {
            let frame = floatingDotFrame
            guard strictHitBox else {
                return frame.insetBy(dx: -classicPadding, dy: -classicPadding)
            }
            let diameter = IslandGeometryResolver.floatingDotDiameter
            let radius = diameter / 2 + 1
            return CGRect(x: frame.midX - radius, y: frame.midY - radius,
                          width: radius * 2, height: radius * 2).integral
        }

        func containsCompactClickPoint(
            _ point: CGPoint,
            floatingPresentation: IslandFloatingPresentation
        ) -> Bool {
            if hasPhysicalNotch || floatingPresentation == .capsule {
                return compactHitFrame.contains(point)
            }
            return floatingPresentation == .dot && floatingDotHitFrame(classicPadding: 0).contains(point)
        }

        func containsHoverActivationPoint(
            _ point: CGPoint,
            floatingPresentation: IslandFloatingPresentation
        ) -> Bool {
            if hasPhysicalNotch || strictHitBox {
                if containsCompactClickPoint(point, floatingPresentation: floatingPresentation) {
                    return true
                }
                return !hasPhysicalNotch && floatingPresentation != .capsule
                    && floatingEdgeRevealFrame.contains(point)
            }
            if floatingEdgeRevealFrame.contains(point) { return true }
            switch floatingPresentation {
            case .capsule: return compactFrame.insetBy(dx: -4, dy: -4).contains(point)
            case .dot: return floatingDotHitFrame(classicPadding: 6).contains(point)
            case .hidden: return false
            }
        }

        /// Region that keeps the expanded Island open while hovered: covers the
        /// expanded panel itself, a small edge tolerance, and the vertical strip
        /// between the panel and the top edge of the screen so moving down from
        /// the notch or top-edge menu bar does not collapse the panel mid-path.
        func keepExpandedFrame(panelFrame: CGRect, margin: CGFloat = 12) -> CGRect {
            let minX = min(panelFrame.minX, compactFrame.minX) - margin
            let maxX = max(panelFrame.maxX, compactFrame.maxX) + margin
            let minY = panelFrame.minY - margin
            let maxY = max(screenFrame.maxY, panelFrame.maxY) + 4
            return CGRect(x: minX,
                          y: minY,
                          width: maxX - minX,
                          height: maxY - minY)
        }

        mutating func fitExpandedHeight(_ preferredHeight: CGFloat, visibleHeight: CGFloat) {
            let cap = max(260, visibleHeight * IslandGeometryResolver.maximumExpandedHeightFraction)
            let height = min(max(120, preferredHeight), cap)
            expandedFrame = CGRect(x: expandedFrame.minX, y: expandedFrame.maxY - height,
                                   width: expandedFrame.width, height: height).integral
        }

        mutating func fitDashboardHeight(
            chromeHeight: CGFloat,
            visibleHeight: CGFloat,
            workspaceHeight: CGFloat,
            hasSystem: Bool,
            isSystemDetailsExpanded: Bool,
            hasTimer: Bool,
            isTimerCompact: Bool,
            showsAirDropBar: Bool
        ) {
            let preferredHeight = chromeHeight + IslandGeometryResolver.preferredDashboardContentHeight(
                hasSystem: hasSystem, isSystemDetailsExpanded: isSystemDetailsExpanded,
                workspaceHeight: workspaceHeight, hasTimer: hasTimer,
                isTimerCompact: isTimerCompact, showsAirDropBar: showsAirDropBar
            )
            fitExpandedHeight(preferredHeight, visibleHeight: visibleHeight)
            let overflow = max(0, preferredHeight - expandedFrame.height)
            let preferredDetails = hasSystem && isSystemDetailsExpanded
                ? IslandGeometryResolver.systemDetailsExtraHeight : 0
            systemDetailsHeight = max(0, preferredDetails - overflow)
            let remainingOverflow = max(0, overflow - preferredDetails)
            let workspaceFloor = min(workspaceHeight, IslandGeometryResolver.minimumWorkspaceZoneHeight)
            self.workspaceHeight = max(workspaceFloor, workspaceHeight - remainingOverflow)
        }

        var cameraHousingWidth: CGFloat { cameraHousingFrame.width }
        var physicalNotchWingWidth: CGFloat {
            hasPhysicalNotch ? (compactFrame.width - cameraHousingWidth) / 2 : 0
        }
        var topInset: CGFloat { cameraHousingFrame.height }

        /// AppKit aligns window edges to whole points. Keep that adjustment out
        /// of the rendered notch width and pointer hit area.
        var compactWindowFrame: CGRect {
            let aligned = compactFrame.integral
            return CGRect(x: aligned.minX, y: compactFrame.minY,
                          width: aligned.width, height: compactFrame.height)
        }
    }

    /// Keep the visual wings and their hit targets narrow: these overlays share
    /// the menu-bar row with status items, which macOS does not move aside for us.
    static let compactWingWidth: CGFloat = 40
    static let liveNotchWingWidth: CGFloat = 36
    static let classicPhysicalNotchClickExtension: CGFloat = 10
    static let floatingCompactSize = CGSize(width: 224, height: 38)
    /// Slim top-attached pill width for active Focus/Break countdown
    /// (colored icon + countdown only) so it stays centered without colliding
    /// with right-hand menu bar icons or iBar.
    static let topAttachedTimerCompactWidth: CGFloat = 104
    /// Minimum horizontal gap kept between a top-attached non-notch pill and
    /// the leftmost right-hand status item.
    static let topAttachedStatusItemClearance: CGFloat = 8
    static let floatingDotHitSize = CGSize(width: 44, height: 22)
    static let floatingDotDiameter: CGFloat = 10
    static let maximumExpandedWidth: CGFloat = 580
    static let compactMaximumExpandedWidth: CGFloat = 476
    static let minimumExpandedWidth: CGFloat = 360
    static let expandedHorizontalInset: CGFloat = 14
    static let dashboardSectionSpacing: CGFloat = 12
    static let workspaceCardPadding: CGFloat = 14
    static let expandedPreferredHeight: CGFloat = 360
    static let systemBarHeight: CGFloat = 40
    static let systemDetailsExtraHeight: CGFloat = 184
    static let minimumWorkspaceZoneHeight: CGFloat = 112
    static let maximumWorkspaceZoneHeight: CGFloat = 296
    static let workspaceCardSpacing: CGFloat = 12
    static let workspaceHeaderHeight: CGFloat = 24
    static let workspaceEmptyPromptHeight: CGFloat = 48
    static let foldersTileHeight: CGFloat = 48
    static let foldersGridSpacing: CGFloat = 8
    static let foldersGridVerticalInset: CGFloat = 1
    static let foldersNoticeHeight: CGFloat = 36
    static let foldersCopyStatusHeight: CGFloat = 16
    static let shelfSearchHeight: CGFloat = 26
    static let shelfQuickActionsHeight: CGFloat = 34
    static let shelfActivityHeight: CGFloat = ShelfLayoutEngine.activityStripHeight - workspaceCardSpacing
    static let airDropBarHeight: CGFloat = 52
    /// Full-width single-row horizontal Focus strip rendered below the workspace.
    static let timerStripHeight: CGFloat = 44
    static let classicTimerStripHeight: CGFloat = 120
    static let maximumExpandedHeightFraction: CGFloat = 0.86

    struct WorkspaceContent: Equatable {
        var folderCount: Int? = nil
        var shelfCount: Int? = nil
        var showsFolderNotice = false
        var showsFolderCopyStatus = false
        var showsShelfSearch = false
        var showsShelfActivity = false
        var showsShelfQuickActions = false
    }

    static func workspaceZoneHeight(
        _ content: WorkspaceContent,
        panelWidth: CGFloat,
        isAdaptive: Bool = true
    ) -> CGFloat {
        guard isAdaptive else {
            return content.folderCount != nil || content.shelfCount != nil ? maximumWorkspaceZoneHeight : 0
        }
        let base = workspaceCardPadding * 2 + workspaceHeaderHeight + workspaceCardSpacing
        var foldersHeight: CGFloat = 0
        var shelfHeight: CGFloat = 0
        if let count = content.folderCount {
            let columns = foldersUseWideGrid(hasShelf: content.shelfCount != nil) ? 3 : 2
            foldersHeight = base + (count == 0 ? workspaceEmptyPromptHeight :
                gridHeight(count: count, columns: columns, rowHeight: foldersTileHeight,
                           spacing: foldersGridSpacing) + 2 * foldersGridVerticalInset)
            if content.showsFolderNotice { foldersHeight += foldersNoticeHeight + workspaceCardSpacing }
            if content.showsFolderCopyStatus { foldersHeight += foldersCopyStatusHeight + workspaceCardSpacing }
        }
        if let count = content.shelfCount {
            let columns = shelfGridColumnCount(panelWidth: panelWidth, hasFolders: content.folderCount != nil)
            shelfHeight = base + (count == 0 ? workspaceEmptyPromptHeight :
                gridHeight(count: count, columns: columns, rowHeight: ShelfLayoutEngine.cardRowHeight,
                           spacing: ShelfLayoutEngine.gridSpacing))
            if content.showsShelfSearch { shelfHeight += shelfSearchHeight }
            if content.showsShelfActivity { shelfHeight += shelfActivityHeight + workspaceCardSpacing }
            if content.showsShelfQuickActions { shelfHeight += shelfQuickActionsHeight + workspaceCardSpacing }
        }
        return min(maximumWorkspaceZoneHeight, max(foldersHeight, shelfHeight))
    }

    private static func gridHeight(count: Int, columns: Int, rowHeight: CGFloat, spacing: CGFloat) -> CGFloat {
        let rows = (count + columns - 1) / columns
        return CGFloat(rows) * rowHeight + CGFloat(max(0, rows - 1)) * spacing
    }

    static func timerZoneHeight(hasTimer: Bool, isCompact: Bool = true) -> CGFloat {
        guard hasTimer else { return 0 }
        return isCompact ? timerStripHeight : classicTimerStripHeight
    }

    /// Quick Access uses a 2-column grid when sharing the horizontal workspace
    /// with Shelf, and expands to 3 columns when Shelf is disabled.
    static func foldersUseWideGrid(hasShelf: Bool) -> Bool {
        !hasShelf
    }

    /// Exact column count for the Island Shelf grid so keyboard arrow navigation
    /// matches `ShelfView.itemGrid` in both side-by-side and full-width layouts.
    static func shelfGridColumnCount(panelWidth: CGFloat, hasFolders: Bool) -> Int {
        let contentWidth = max(0, panelWidth - expandedHorizontalInset * 2)
        let sharedWidth = contentWidth - dashboardSectionSpacing
        let cardWidth = hasFolders ? sharedWidth - (sharedWidth / 2).rounded(.down) : contentWidth
        let gridWidth = max(0, cardWidth - workspaceCardPadding * 2)
        return ShelfLayoutEngine.gridColumnCount(for: gridWidth)
    }

    /// Pure vertical sum of visible dashboard sections (excluding outer top/bottom
    /// panel insets), shared by `IslandSurfaceController` and unit tests.
    static func preferredDashboardContentHeight(
        hasSystem: Bool,
        isSystemDetailsExpanded: Bool,
        workspaceHeight: CGFloat,
        hasTimer: Bool,
        isTimerCompact: Bool = true,
        showsAirDropBar: Bool = false
    ) -> CGFloat {
        var sections: [CGFloat] = []
        if hasSystem {
            var systemHeight = systemBarHeight
            if isSystemDetailsExpanded {
                systemHeight += systemDetailsExtraHeight
            }
            sections.append(systemHeight)
        }
        if workspaceHeight > 0 {
            sections.append(workspaceHeight)
        }
        if showsAirDropBar { sections.append(airDropBarHeight) }
        let timerHeight = timerZoneHeight(hasTimer: hasTimer, isCompact: isTimerCompact)
        if timerHeight > 0 {
            sections.append(timerHeight)
        }
        let gaps = CGFloat(max(0, sections.count - 1)) * dashboardSectionSpacing
        return sections.reduce(0, +) + gaps
    }

    /// Whether `screen` has a physical camera notch that the Island must wrap
    /// around under the selected display style.
    static func hasPhysicalNotch(
        screen: ScreenGeometry,
        displayStyle: IslandDisplayStyle = .automatic
    ) -> Bool {
        guard displayStyle != .floating else { return false }
        let left = screen.auxiliaryTopLeftArea
        let right = screen.auxiliaryTopRightArea
        let notchWidth = max(0, screen.frame.width - left.width - right.width)
        let notchHeight = max(0, screen.safeAreaTop)
        return notchHeight >= 20
            && !left.isEmpty
            && !right.isEmpty
            && notchWidth >= 40
    }

    /// Chooses the screen under the pointer/drag and falls back to the first
    /// remaining screen after a display is unplugged. Keeping this selection
    /// pure makes negative-coordinate and hot-unplug behavior deterministic.
    static func resolve(
        at point: CGPoint,
        screens: [ScreenGeometry],
        preferredExpandedHeight: CGFloat = expandedPreferredHeight,
        displayStyle: IslandDisplayStyle = .automatic,
        strictHitBox: Bool = true,
        compactWidth: Bool = true,
        showsLiveNotchStatus: Bool = false
    ) -> Layout? {
        guard let screen = ScreenGeometryHitTest.match(at: point, in: screens, frame: \.frame)
                ?? screens.first else { return nil }
        return resolve(
            screen: screen,
            preferredExpandedHeight: preferredExpandedHeight,
            displayStyle: displayStyle,
            strictHitBox: strictHitBox,
            compactWidth: compactWidth,
            showsLiveNotchStatus: showsLiveNotchStatus
        )
    }

    static func resolve(
        screen: ScreenGeometry,
        preferredExpandedHeight: CGFloat = expandedPreferredHeight,
        displayStyle: IslandDisplayStyle = .automatic,
        preferredTopAttachedCompactWidth: CGFloat? = nil,
        rightStatusItemMinX: CGFloat? = nil,
        strictHitBox: Bool = true,
        compactWidth: Bool = true,
        showsLiveNotchStatus: Bool = false
    ) -> Layout {
        let left = screen.auxiliaryTopLeftArea
        let right = screen.auxiliaryTopRightArea
        // auxiliary areas have been observed in both screen-relative and global
        // coordinates. Their widths are stable in either representation, while
        // subtracting minX/maxX can place the housing on the wrong display.
        let notchWidth = max(0, screen.frame.width - left.width - right.width)
        let notchHeight = max(0, screen.safeAreaTop)
        let hasNotch = hasPhysicalNotch(screen: screen, displayStyle: displayStyle)
        let attachedToScreenTop: Bool = switch displayStyle {
        case .automatic: hasNotch
        case .notch: true
        case .floating: false
        }

        let housing: CGRect
        let compact: CGRect
        let topAnchor: CGFloat
        let horizontalAnchor: CGFloat
        if hasNotch {
            housing = CGRect(x: screen.frame.minX + left.width,
                             y: screen.frame.maxY - notchHeight,
                             width: notchWidth,
                             height: notchHeight)
            let wingWidth = compactWidth ? (showsLiveNotchStatus ? liveNotchWingWidth : 0) : compactWingWidth
            let width = notchWidth + wingWidth * 2
            let compactHeight = notchHeight + (strictHitBox ? 0 : classicPhysicalNotchClickExtension)
            compact = CGRect(x: housing.midX - width / 2,
                             y: screen.frame.maxY - compactHeight,
                             width: width,
                             height: compactHeight)
            topAnchor = screen.frame.maxY
            horizontalAnchor = housing.midX
        } else if attachedToScreenTop {
            // Non-notch screen in Notch (top-attached) style: fuse flush to
            // screen.frame.maxY with no wasted physical camera clearance, and
            // shift left if right-hand status items (e.g. iBar) approach center.
            housing = .zero
            let menuBarHeight = max(0, screen.frame.maxY - screen.visibleFrame.maxY)
            let compactHeight = min(34, max(26, menuBarHeight))
            let pillWidth = min(
                max(80, screen.frame.width - 24),
                preferredTopAttachedCompactWidth ?? floatingCompactSize.width
            )
            let centeredX = screen.frame.midX - pillWidth / 2
            let compactX: CGFloat
            if let rightLimit = rightStatusItemMinX {
                let maxAllowedX = rightLimit - topAttachedStatusItemClearance - pillWidth
                let minAllowedX = screen.frame.minX + 12
                compactX = max(minAllowedX, min(centeredX, maxAllowedX))
            } else {
                compactX = centeredX
            }
            compact = CGRect(x: compactX,
                             y: screen.frame.maxY - compactHeight,
                             width: pillWidth,
                             height: compactHeight)
            topAnchor = screen.frame.maxY
            horizontalAnchor = screen.frame.midX
        } else {
            housing = .zero
            compact = CGRect(x: screen.visibleFrame.midX - floatingCompactSize.width / 2,
                             y: screen.visibleFrame.maxY - floatingCompactSize.height - 8,
                             width: floatingCompactSize.width,
                             height: floatingCompactSize.height)
            topAnchor = compact.maxY
            horizontalAnchor = screen.visibleFrame.midX
        }

        let widthLimit = compactWidth ? compactMaximumExpandedWidth : maximumExpandedWidth
        let availableWidth = max(minimumExpandedWidth, screen.visibleFrame.width - 24)
        let expandedWidth = min(widthLimit, availableWidth.rounded(.down))
        let expanded = CGRect(x: (horizontalAnchor - expandedWidth / 2).rounded(),
                              y: topAnchor, width: expandedWidth, height: 0)
        let activationHeight: CGFloat = 110
        let activationWidth = compactWidth ? expandedWidth : max(expandedWidth, 560)
        let activation = CGRect(x: (horizontalAnchor - activationWidth / 2).rounded(),
                                y: screen.frame.maxY - activationHeight,
                                width: activationWidth,
                                height: activationHeight + 4)
        let alignedCompact = hasNotch ? compact : compact.integral
        var layout = Layout(
            hasPhysicalNotch: hasNotch,
            attachedToScreenTop: attachedToScreenTop,
            cameraHousingFrame: housing,
            // Physical-notch content stays aligned to the housing at fractional coordinates.
            compactFrame: CGRect(x: alignedCompact.minX, y: compact.minY,
                                 width: alignedCompact.width, height: compact.height),
            expandedFrame: expanded,
            activationFrame: activation,
            screenFrame: screen.frame,
            rightStatusItemMinX: attachedToScreenTop && !hasNotch ? rightStatusItemMinX : nil
        )
        layout.strictHitBox = strictHitBox
        layout.fitExpandedHeight(preferredExpandedHeight, visibleHeight: screen.visibleFrame.height)
        return layout
    }
}

/// Pure geometry filter for right-hand macOS menu-bar status items (`layer == 25`),
/// keeping multi-monitor coordinate conversion and spacer exclusion unit-testable.
enum MenuBarStatusItemLocator {
    struct WindowInfo: Equatable, Sendable {
        /// CoreGraphics global display coordinates (top-left origin on primary display).
        var bounds: CGRect
        var layer: Int
        var alpha: CGFloat
    }

    static let statusWindowLayer: Int = Int(CGWindowLevelForKey(.statusWindow))
    /// Exclude invisible wide spacer status items used by menu-bar managers
    /// (Hidden Bar, Ice, Bartender, iBar) to push hidden icons off-screen.
    static let maximumNormalStatusItemWidth: CGFloat = 260
    /// Real right-hand status items live in the right portion of the menu bar.
    static let minimumScreenWidthFraction: CGFloat = 0.35

    static func leftmostStatusItemX(
        on screen: IslandGeometryResolver.ScreenGeometry,
        primaryScreenHeight: CGFloat,
        windows: [WindowInfo]
    ) -> CGFloat? {
        let menuBarHeight = max(0, screen.frame.maxY - screen.visibleFrame.maxY)
        guard menuBarHeight > 0 else { return nil }
        let screenTopCGY = primaryScreenHeight - screen.frame.maxY
        let maxHeight = max(44, menuBarHeight + 8)
        let minAllowedX = screen.frame.minX + screen.frame.width * minimumScreenWidthFraction

        var leftmost: CGFloat?
        for window in windows {
            guard window.layer == statusWindowLayer,
                  window.alpha > 0.01,
                  window.bounds.width > 0,
                  window.bounds.width <= maximumNormalStatusItemWidth,
                  window.bounds.height > 0,
                  window.bounds.height <= maxHeight,
                  abs(window.bounds.minY - screenTopCGY) <= 8,
                  window.bounds.minX >= minAllowedX,
                  window.bounds.maxX <= screen.frame.maxX + 2 else {
                continue
            }
            if let existing = leftmost {
                leftmost = min(existing, window.bounds.minX)
            } else {
                leftmost = window.bounds.minX
            }
        }
        return leftmost
    }

    @MainActor
    static func currentLeftmostStatusItemX(
        on screen: IslandGeometryResolver.ScreenGeometry
    ) -> CGFloat? {
        guard let rawList = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID)
                as? [[String: Any]] else {
            return nil
        }
        let primaryHeight = (NSScreen.screens.first { $0.frame.origin == .zero }
            ?? NSScreen.screens.first)?.frame.height ?? screen.frame.height
        let windows: [WindowInfo] = rawList.compactMap { entry in
            guard let layer = entry[kCGWindowLayer as String] as? Int,
                  layer == statusWindowLayer,
                  let boundsDict = entry[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict) else {
                return nil
            }
            let alpha = (entry[kCGWindowAlpha as String] as? Double).map { CGFloat($0) } ?? 1
            return WindowInfo(bounds: bounds, layer: layer, alpha: alpha)
        }
        return leftmostStatusItemX(
            on: screen,
            primaryScreenHeight: primaryHeight,
            windows: windows
        )
    }
}
