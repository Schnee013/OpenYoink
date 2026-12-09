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
        var activationFrame: CGRect
        /// The full screen, so the floating Island can reveal from its top edge.
        var screenFrame: CGRect = .zero

        init(
            hasPhysicalNotch: Bool,
            attachedToScreenTop: Bool? = nil,
            cameraHousingFrame: CGRect,
            compactFrame: CGRect,
            expandedFrame: CGRect,
            activationFrame: CGRect,
            screenFrame: CGRect = .zero
        ) {
            self.hasPhysicalNotch = hasPhysicalNotch
            self.attachedToScreenTop = attachedToScreenTop ?? hasPhysicalNotch
            self.cameraHousingFrame = cameraHousingFrame
            self.compactFrame = compactFrame
            self.expandedFrame = expandedFrame
            self.activationFrame = activationFrame
            self.screenFrame = screenFrame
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
            CGRect(x: compactFrame.minX - 24,
                   y: screenFrame.maxY - 4,
                   width: compactFrame.width + 48,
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

        /// Hit zone for a physical notch, extending past `screenFrame.maxY`
        /// because `CGRect.contains` excludes pointers pinned at `y == maxY`.
        var physicalNotchHoverFrame: CGRect {
            let topEdge = max(screenFrame.maxY, compactFrame.maxY) + 4
            let minY = compactFrame.minY - 4
            return CGRect(x: compactFrame.minX - 6,
                          y: minY,
                          width: compactFrame.width + 12,
                          height: topEdge - minY)
        }

        /// Returns whether moving the pointer to `point` counts as touching the
        /// collapsed Island so hover-reveal can expand straight into the full panel.
        func containsHoverActivationPoint(
            _ point: CGPoint,
            floatingPresentation: IslandFloatingPresentation
        ) -> Bool {
            if hasPhysicalNotch {
                return physicalNotchHoverFrame.contains(point)
            }
            if floatingEdgeRevealFrame.contains(point) { return true }
            switch floatingPresentation {
            case .capsule:
                return compactFrame.insetBy(dx: -4, dy: -4).contains(point)
            case .dot:
                return floatingDotFrame.insetBy(dx: -6, dy: -6).contains(point)
            case .hidden:
                return false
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

        var cameraHousingWidth: CGFloat { cameraHousingFrame.width }
        var topInset: CGFloat { cameraHousingFrame.height }
    }

    /// Keep the visual wings and their hit targets narrow: these overlays share
    /// the menu-bar row with status items, which macOS does not move aside for us.
    static let compactWingWidth: CGFloat = 40
    /// A physical camera housing cannot receive pointer events. Extending the
    /// attached surface slightly below it creates one obvious click target while
    /// keeping the top edge fused to the screen hardware.
    static let physicalNotchClickExtension: CGFloat = 10
    static let floatingCompactSize = CGSize(width: 224, height: 38)
    static let floatingDotHitSize = CGSize(width: 44, height: 22)
    static let floatingDotDiameter: CGFloat = 10
    static let maximumExpandedWidth: CGFloat = 580
    static let minimumExpandedWidth: CGFloat = 360
    static let expandedHorizontalInset: CGFloat = 14
    static let dashboardSectionSpacing: CGFloat = 12
    static let islandShelfCardPadding: CGFloat = 14
    static let expandedPreferredHeight: CGFloat = 360
    static let systemBarHeight: CGFloat = 40
    static let systemDetailsExtraHeight: CGFloat = 148
    /// Main Quick Access / Shelf workspace height (fits 4 rows of Quick Access
    /// tiles and 2 full rows of Shelf cards comfortably).
    static let workspaceZoneHeight: CGFloat = 296
    /// Full-width horizontal Focus strip rendered below the workspace.
    static let timerStripHeight: CGFloat = 120
    static let maximumExpandedHeightFraction: CGFloat = 0.86

    static func workspaceZoneHeight(hasFolders: Bool, hasShelf: Bool) -> CGFloat {
        (hasFolders || hasShelf) ? workspaceZoneHeight : 0
    }

    static func timerZoneHeight(hasTimer: Bool) -> CGFloat {
        hasTimer ? timerStripHeight : 0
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
        let cardWidth = hasFolders
            ? ((contentWidth - dashboardSectionSpacing) * 0.5).rounded(.down)
            : contentWidth
        let gridWidth = max(0, cardWidth - islandShelfCardPadding * 2)
        return ShelfLayoutEngine.gridColumnCount(for: gridWidth)
    }

    /// Pure vertical sum of visible dashboard sections (excluding outer top/bottom
    /// panel insets), shared by `IslandSurfaceController` and unit tests.
    static func preferredDashboardContentHeight(
        hasSystem: Bool,
        isSystemDetailsExpanded: Bool,
        hasFolders: Bool,
        hasShelf: Bool,
        hasTimer: Bool
    ) -> CGFloat {
        var sections: [CGFloat] = []
        if hasSystem {
            var systemHeight = systemBarHeight
            if isSystemDetailsExpanded {
                systemHeight += systemDetailsExtraHeight
            }
            sections.append(systemHeight)
        }
        let workspaceHeight = workspaceZoneHeight(hasFolders: hasFolders, hasShelf: hasShelf)
        if workspaceHeight > 0 {
            sections.append(workspaceHeight)
        }
        let timerHeight = timerZoneHeight(hasTimer: hasTimer)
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
        displayStyle: IslandDisplayStyle = .automatic
    ) -> Layout? {
        guard let screen = ScreenGeometryHitTest.match(at: point, in: screens, frame: \.frame)
                ?? screens.first else { return nil }
        return resolve(
            screen: screen,
            preferredExpandedHeight: preferredExpandedHeight,
            displayStyle: displayStyle
        )
    }

    static func resolve(
        screen: ScreenGeometry,
        preferredExpandedHeight: CGFloat = expandedPreferredHeight,
        displayStyle: IslandDisplayStyle = .automatic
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
            let width = notchWidth + compactWingWidth * 2
            let compactHeight = notchHeight + physicalNotchClickExtension
            compact = CGRect(x: housing.midX - width / 2,
                             y: screen.frame.maxY - compactHeight,
                             width: width,
                             height: compactHeight)
            topAnchor = screen.frame.maxY
            horizontalAnchor = housing.midX
        } else if attachedToScreenTop {
            // Non-notch screen in Notch (top-attached) style: fuse flush to
            // screen.frame.maxY with no wasted physical camera clearance.
            housing = .zero
            let menuBarHeight = max(0, screen.frame.maxY - screen.visibleFrame.maxY)
            let compactHeight = min(34, max(26, menuBarHeight))
            compact = CGRect(x: screen.frame.midX - floatingCompactSize.width / 2,
                             y: screen.frame.maxY - compactHeight,
                             width: floatingCompactSize.width,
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

        let availableWidth = max(240, screen.visibleFrame.width - 24)
        let expandedWidth = min(maximumExpandedWidth,
                                max(minimumExpandedWidth,
                                    min(availableWidth, maximumExpandedWidth)))
        let heightCap = max(260, screen.visibleFrame.height * maximumExpandedHeightFraction)
        let expandedHeight = min(max(120, preferredExpandedHeight), heightCap)
        let expanded = CGRect(x: horizontalAnchor - expandedWidth / 2,
                              y: topAnchor - expandedHeight,
                              width: expandedWidth,
                              height: expandedHeight)
        let activationHeight: CGFloat = 110
        let activationWidth = max(expandedWidth, 560)
        let activation = CGRect(x: horizontalAnchor - activationWidth / 2,
                                y: screen.frame.maxY - activationHeight,
                                width: activationWidth,
                                height: activationHeight + 4)
        return Layout(hasPhysicalNotch: hasNotch,
                      attachedToScreenTop: attachedToScreenTop,
                      cameraHousingFrame: housing,
                      // NSPanel rounds half-point window origins to whole
                      // points, even on Retina displays. Auxiliary notch
                      // areas commonly end in .5; return integral enclosing
                      // frames so layout comparisons use realizable windows.
                      // Keep the hardware housing itself at its real position.
                      compactFrame: compact.integral,
                      expandedFrame: expanded.integral,
                      activationFrame: activation.integral,
                      screenFrame: screen.frame)
    }
}
