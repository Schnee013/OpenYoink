import AppKit
import XCTest
@testable import OpenYoink

final class IslandGeometryResolverTests: XCTestCase {
    func testPhysicalNotchUsesAuxiliaryGapAndWings() {
        let screen = IslandGeometryResolver.ScreenGeometry(
            frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
            visibleFrame: CGRect(x: 0, y: 0, width: 1512, height: 944),
            safeAreaTop: 38,
            auxiliaryTopLeftArea: CGRect(x: 0, y: 944, width: 645, height: 38),
            auxiliaryTopRightArea: CGRect(x: 867, y: 944, width: 645, height: 38)
        )
        let layout = IslandGeometryResolver.resolve(screen: screen)
        XCTAssertTrue(layout.hasPhysicalNotch)
        XCTAssertEqual(layout.cameraHousingFrame,
                       CGRect(x: 645, y: 944, width: 222, height: 38))
        XCTAssertEqual(layout.compactFrame.width,
                       222 + IslandGeometryResolver.compactWingWidth * 2)
        XCTAssertEqual(layout.compactFrame.height,
                       38 + IslandGeometryResolver.physicalNotchClickExtension)
        XCTAssertEqual(layout.compactFrame.midX, screen.frame.midX)
        XCTAssertEqual(layout.compactFrame.maxY, screen.frame.maxY)
        XCTAssertEqual(layout.expandedFrame.maxY, screen.frame.maxY)
    }

    func testNoNotchUsesFloatingPillBelowVisibleTop() {
        let screen = IslandGeometryResolver.ScreenGeometry(
            frame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
            visibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1055),
            safeAreaTop: 0, auxiliaryTopLeftArea: .zero,
            auxiliaryTopRightArea: .zero
        )
        let layout = IslandGeometryResolver.resolve(screen: screen)
        XCTAssertFalse(layout.hasPhysicalNotch)
        XCTAssertEqual(layout.compactFrame.size,
                       IslandGeometryResolver.floatingCompactSize)
        XCTAssertEqual(layout.compactFrame.maxY, screen.visibleFrame.maxY - 8)
        XCTAssertEqual(layout.expandedFrame.maxY, layout.compactFrame.maxY)
    }

    func testFloatingIdleDotSitsOnThePillsTopCentreAndRevealsFromScreenEdge() {
        let screen = IslandGeometryResolver.ScreenGeometry(
            frame: CGRect(x: 0, y: 0, width: 1280, height: 800),
            visibleFrame: CGRect(x: 0, y: 0, width: 1280, height: 800),
            safeAreaTop: 0, auxiliaryTopLeftArea: .zero,
            auxiliaryTopRightArea: .zero
        )
        let layout = IslandGeometryResolver.resolve(screen: screen)
        let dot = layout.floatingDotFrame
        XCTAssertEqual(dot.size, IslandGeometryResolver.floatingDotHitSize)
        XCTAssertEqual(dot.midX, layout.compactFrame.midX)
        XCTAssertEqual(dot.maxY, layout.compactFrame.maxY)
        // Most of the pill's area is free for the app underneath.
        XCTAssertLessThan(dot.width * dot.height,
                          layout.compactFrame.width * layout.compactFrame.height / 8)
        // The top pixel row above the pill reveals it; the middle of the
        // pill's former area does not.
        XCTAssertTrue(layout.floatingEdgeRevealFrame.contains(CGPoint(x: 640, y: 799)))
        // The pointer pinned to the top edge reports y == screen maxY.
        XCTAssertTrue(layout.floatingEdgeRevealFrame.contains(CGPoint(x: 640, y: 800)))
        XCTAssertFalse(layout.floatingEdgeRevealFrame.contains(CGPoint(x: 640, y: layout.compactFrame.midY)))
        XCTAssertFalse(layout.floatingEdgeRevealFrame.contains(CGPoint(x: 100, y: 799)))
        XCTAssertTrue(layout.floatingKeepRevealedFrame.contains(layout.compactFrame.center))
        XCTAssertTrue(layout.floatingKeepRevealedFrame.contains(CGPoint(x: 640, y: 799)))
    }

    func testFloatingPresentationOnlyShrinksAnIdleCollapsedFloatingIsland() {
        func resolve(_ style: IslandFloatingIdleStyle, notch: Bool = false, expanded: Bool = false,
                     urgent: Bool = false, activeTimer: Bool = false, revealed: Bool = false) -> IslandFloatingPresentation {
            .resolve(style: style, hasPhysicalNotch: notch, isExpanded: expanded,
                     hasUrgentActivity: urgent, hasActiveTimer: activeTimer, isRevealed: revealed)
        }
        XCTAssertEqual(resolve(.capsule), .capsule)
        XCTAssertEqual(resolve(.dot), .dot)
        XCTAssertEqual(resolve(.hidden), .hidden)
        XCTAssertEqual(resolve(.dot, notch: true), .capsule)
        XCTAssertEqual(resolve(.hidden, expanded: true), .capsule)
        XCTAssertEqual(resolve(.hidden, urgent: true), .capsule)
        XCTAssertEqual(resolve(.hidden, activeTimer: true), .capsule)
        XCTAssertEqual(resolve(.dot, activeTimer: true), .capsule)
        XCTAssertEqual(resolve(.dot, revealed: true), .capsule)
    }

    func testHalfPointNotchAreasDoNotCreateAnUnreachableWindowDestination() {
        for screenX in [CGFloat(0), CGFloat(-1512)] {
            let screen = IslandGeometryResolver.ScreenGeometry(
                frame: CGRect(x: screenX, y: 0, width: 1512, height: 982),
                visibleFrame: CGRect(x: screenX, y: 0, width: 1512, height: 949),
                safeAreaTop: 32,
                auxiliaryTopLeftArea: CGRect(x: 0, y: 950, width: 663.5, height: 32),
                auxiliaryTopRightArea: CGRect(x: 848.5, y: 950, width: 663.5, height: 32)
            )
            let layout = IslandGeometryResolver.resolve(screen: screen)
            XCTAssertEqual(layout.cameraHousingFrame.minX, screenX + 663.5)
            XCTAssertEqual(layout.compactFrame, layout.compactFrame.integral)
            XCTAssertEqual(layout.expandedFrame, layout.expandedFrame.integral)
            XCTAssertEqual(layout.compactFrame.midX, layout.expandedFrame.midX)
            XCTAssertEqual(layout.compactFrame.maxY, screen.frame.maxY)
            var transition = ShelfFrameTransitionState()
            XCTAssertFalse(transition.request(layout.compactFrame,
                                               currentFrame: layout.compactFrame.integral))
            transition.reset()
            XCTAssertFalse(transition.request(layout.compactFrame,
                                               currentFrame: layout.compactFrame.integral))
        }
    }

    func testNotchHousingUsesAuxiliaryWidthsAcrossCoordinateSpaces() {
        let screen = IslandGeometryResolver.ScreenGeometry(
            frame: CGRect(x: -1512, y: 0, width: 1512, height: 982),
            visibleFrame: CGRect(x: -1512, y: 0, width: 1512, height: 949),
            safeAreaTop: 32,
            // Some screen snapshots expose these rects in screen-local coordinates.
            auxiliaryTopLeftArea: CGRect(x: 0, y: 950, width: 663, height: 32),
            auxiliaryTopRightArea: CGRect(x: 848, y: 950, width: 664, height: 32)
        )

        let layout = IslandGeometryResolver.resolve(screen: screen)

        XCTAssertTrue(layout.hasPhysicalNotch)
        XCTAssertEqual(layout.cameraHousingFrame,
                       CGRect(x: -849, y: 950, width: 185, height: 32))
        XCTAssertEqual(layout.compactFrame.midX, layout.cameraHousingFrame.midX)
        XCTAssertEqual(layout.expandedFrame.midX, layout.cameraHousingFrame.midX)
        XCTAssertEqual(layout.compactFrame.height,
                       32 + IslandGeometryResolver.physicalNotchClickExtension)
        XCTAssertEqual(layout.compactFrame.maxY, screen.frame.maxY)
    }

    func testNegativeCoordinateExternalScreenStaysOnThatScreen() {
        let screen = IslandGeometryResolver.ScreenGeometry(
            frame: CGRect(x: -2560, y: -200, width: 2560, height: 1440),
            visibleFrame: CGRect(x: -2560, y: -200, width: 2560, height: 1415),
            safeAreaTop: 0, auxiliaryTopLeftArea: .zero,
            auxiliaryTopRightArea: .zero
        )
        let layout = IslandGeometryResolver.resolve(screen: screen)
        XCTAssertEqual(layout.compactFrame.midX, screen.visibleFrame.midX)
        XCTAssertTrue(screen.frame.contains(layout.activationFrame.center))
        XCTAssertLessThanOrEqual(layout.expandedFrame.height,
                                 screen.visibleFrame.height * 0.6)
    }

    func testNarrowDisplayClampsExpandedWidthToAvailableSpace() {
        let screen = IslandGeometryResolver.ScreenGeometry(
            frame: CGRect(x: 0, y: 0, width: 340, height: 800),
            visibleFrame: CGRect(x: 0, y: 0, width: 340, height: 775),
            safeAreaTop: 0, auxiliaryTopLeftArea: .zero,
            auxiliaryTopRightArea: .zero
        )
        let layout = IslandGeometryResolver.resolve(screen: screen)
        XCTAssertEqual(layout.expandedFrame.width, 360)
        XCTAssertEqual(layout.expandedFrame.midX, screen.visibleFrame.midX)
    }

    func testDisplayRemovalFallsBackToRemainingScreen() throws {
        let main = geometry(x: 0, width: 1512, height: 982)
        let removed = geometry(x: 1512, width: 1920, height: 1080)
        let point = CGPoint(x: removed.frame.midX, y: removed.frame.midY)
        XCTAssertEqual(try XCTUnwrap(IslandGeometryResolver.resolve(
            at: point, screens: [main, removed]
        )).compactFrame.midX, removed.visibleFrame.midX)
        XCTAssertEqual(try XCTUnwrap(IslandGeometryResolver.resolve(
            at: point, screens: [main]
        )).compactFrame.midX, main.visibleFrame.midX)
    }

    func testResolutionChangeRecomputesFrames() throws {
        let before = geometry(x: 0, width: 1512, height: 982)
        let after = geometry(x: 0, width: 1280, height: 800)
        let point = CGPoint(x: 600, y: 700)
        let first = try XCTUnwrap(IslandGeometryResolver.resolve(at: point,
                                                                  screens: [before]))
        let second = try XCTUnwrap(IslandGeometryResolver.resolve(at: point,
                                                                   screens: [after]))
        XCTAssertNotEqual(first.compactFrame, second.compactFrame)
        XCTAssertLessThanOrEqual(second.expandedFrame.height,
                                 after.visibleFrame.height * 0.6)
    }

    func testDynamicExpandedHeightKeepsTopAnchorFixedAndWidensTo580() {
        let screen = IslandGeometryResolver.ScreenGeometry(
            frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
            visibleFrame: CGRect(x: 0, y: 0, width: 1512, height: 944),
            safeAreaTop: 38,
            auxiliaryTopLeftArea: CGRect(x: 0, y: 944, width: 645, height: 38),
            auxiliaryTopRightArea: CGRect(x: 867, y: 944, width: 645, height: 38)
        )
        let empty = IslandGeometryResolver.resolve(
            screen: screen,
            preferredExpandedHeight: IslandGeometryResolver.expandedPreferredHeight
        )
        let withTimer = IslandGeometryResolver.resolve(
            screen: screen,
            preferredExpandedHeight: IslandGeometryResolver.expandedPreferredHeight
                + IslandGeometryResolver.dashboardSectionSpacing
                + IslandGeometryResolver.timerStripHeight
        )
        XCTAssertEqual(empty.expandedFrame.width, 580)
        XCTAssertEqual(withTimer.expandedFrame.width, 580)
        XCTAssertLessThan(empty.expandedFrame.height, withTimer.expandedFrame.height)
        XCTAssertEqual(empty.expandedFrame.maxY, withTimer.expandedFrame.maxY)
        XCTAssertEqual(withTimer.expandedFrame.maxY, screen.frame.maxY)
    }

    @MainActor
    func testDashboardWorkspaceAndHorizontalFocusMetrics() {
        XCTAssertEqual(
            IslandGeometryResolver.workspaceZoneHeight(hasFolders: true, hasShelf: true),
            IslandGeometryResolver.workspaceZoneHeight
        )
        XCTAssertEqual(
            IslandGeometryResolver.workspaceZoneHeight(hasFolders: true, hasShelf: false),
            IslandGeometryResolver.workspaceZoneHeight
        )
        XCTAssertEqual(
            IslandGeometryResolver.workspaceZoneHeight(hasFolders: false, hasShelf: true),
            IslandGeometryResolver.workspaceZoneHeight
        )
        XCTAssertEqual(
            IslandGeometryResolver.workspaceZoneHeight(hasFolders: false, hasShelf: false),
            0
        )
        XCTAssertEqual(
            IslandGeometryResolver.timerZoneHeight(hasTimer: true),
            IslandGeometryResolver.timerStripHeight
        )
        XCTAssertEqual(IslandGeometryResolver.timerZoneHeight(hasTimer: false), 0)

        // Side-by-side Quick Access + Shelf gives Quick Access 2 columns and Shelf 2 columns;
        // disabling either expands the remaining pane to full width.
        XCTAssertFalse(IslandGeometryResolver.foldersUseWideGrid(hasShelf: true))
        XCTAssertTrue(IslandGeometryResolver.foldersUseWideGrid(hasShelf: false))
        XCTAssertEqual(FavoriteFoldersModuleView.columnCount(usesWideGrid: false), 2)
        XCTAssertEqual(FavoriteFoldersModuleView.columnCount(usesWideGrid: true), 3)
        XCTAssertEqual(IslandGeometryResolver.shelfGridColumnCount(panelWidth: 580, hasFolders: true), 2)
        XCTAssertEqual(IslandGeometryResolver.shelfGridColumnCount(panelWidth: 580, hasFolders: false), 5)

        // Content height adds horizontal Focus strip independently below the workspace.
        let withoutFocus = IslandGeometryResolver.preferredDashboardContentHeight(
            hasSystem: true, isSystemDetailsExpanded: false,
            hasFolders: true, hasShelf: true, hasTimer: false
        )
        let withFocus = IslandGeometryResolver.preferredDashboardContentHeight(
            hasSystem: true, isSystemDetailsExpanded: false,
            hasFolders: true, hasShelf: true, hasTimer: true
        )
        XCTAssertEqual(
            withoutFocus,
            IslandGeometryResolver.systemBarHeight
                + IslandGeometryResolver.dashboardSectionSpacing
                + IslandGeometryResolver.workspaceZoneHeight
        )
        XCTAssertEqual(
            withFocus,
            withoutFocus
                + IslandGeometryResolver.dashboardSectionSpacing
                + IslandGeometryResolver.timerStripHeight
        )

        XCTAssertEqual(IslandSurfaceController.defaultHoverRevealDelay, .milliseconds(300))
        XCTAssertEqual(IslandSurfaceController.defaultHoverCollapseDelay, .milliseconds(200))
    }

    func testKeepExpandedFrameBridgesMenuBarStripAboveFloatingPanel() {
        let screen = IslandGeometryResolver.ScreenGeometry(
            frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 869),
            safeAreaTop: 0,
            auxiliaryTopLeftArea: .zero,
            auxiliaryTopRightArea: .zero
        )
        let layout = IslandGeometryResolver.resolve(screen: screen)
        let keep = layout.keepExpandedFrame(panelFrame: layout.expandedFrame)
        // Pointer pinned to screen top edge or moving across menu bar stays inside.
        XCTAssertTrue(keep.contains(CGPoint(x: 720, y: 900)))
        XCTAssertTrue(keep.contains(CGPoint(x: 720, y: 880)))
        XCTAssertTrue(keep.contains(layout.expandedFrame.center))
        // Moving outside horizontally or below bottom margin triggers auto-collapse.
        XCTAssertFalse(keep.contains(CGPoint(x: layout.expandedFrame.minX - 20, y: 700)))
        XCTAssertFalse(keep.contains(CGPoint(x: 720, y: layout.expandedFrame.minY - 20)))
    }

    func testHoverActivationIncludesTopEdgePinnedPointer() {
        let notchScreen = IslandGeometryResolver.ScreenGeometry(
            frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
            visibleFrame: CGRect(x: 0, y: 0, width: 1512, height: 944),
            safeAreaTop: 38,
            auxiliaryTopLeftArea: CGRect(x: 0, y: 944, width: 645, height: 38),
            auxiliaryTopRightArea: CGRect(x: 867, y: 944, width: 645, height: 38)
        )
        let notchLayout = IslandGeometryResolver.resolve(screen: notchScreen)
        XCTAssertTrue(notchLayout.containsHoverActivationPoint(
            CGPoint(x: 756, y: 982), floatingPresentation: .capsule
        ))
        XCTAssertTrue(notchLayout.activationFrame.contains(CGPoint(x: 756, y: 982)))

        let externalScreen = geometry(x: 0, width: 1920, height: 1080)
        let externalLayout = IslandGeometryResolver.resolve(screen: externalScreen)
        XCTAssertTrue(externalLayout.containsHoverActivationPoint(
            CGPoint(x: 960, y: 1080), floatingPresentation: .hidden
        ))
        XCTAssertTrue(externalLayout.containsHoverActivationPoint(
            externalLayout.floatingDotFrame.center, floatingPresentation: .dot
        ))
        XCTAssertFalse(externalLayout.containsHoverActivationPoint(
            CGPoint(x: 100, y: 1080), floatingPresentation: .hidden
        ))
    }

    func testNotchDisplayStyleOnNonNotchScreenAttachesFlushToTopEdgeWithoutCameraClearance() {
        let externalScreen = geometry(x: 0, width: 1920, height: 1080)
        let layout = IslandGeometryResolver.resolve(
            screen: externalScreen,
            displayStyle: .notch
        )
        XCTAssertFalse(layout.hasPhysicalNotch)
        XCTAssertTrue(layout.attachedToScreenTop)
        XCTAssertEqual(layout.cameraHousingFrame, .zero)
        XCTAssertEqual(layout.compactFrame.maxY, externalScreen.frame.maxY)
        XCTAssertEqual(layout.expandedFrame.maxY, externalScreen.frame.maxY)
        XCTAssertEqual(layout.floatingDotFrame.maxY, externalScreen.frame.maxY)
        XCTAssertEqual(layout.expandedFrame.midX, externalScreen.frame.midX, accuracy: 1)
    }

    func testFloatingDisplayStyleOnNotchedScreenDetachesBelowMenuBar() {
        let notchScreen = IslandGeometryResolver.ScreenGeometry(
            frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
            visibleFrame: CGRect(x: 0, y: 0, width: 1512, height: 944),
            safeAreaTop: 38,
            auxiliaryTopLeftArea: CGRect(x: 0, y: 944, width: 645, height: 38),
            auxiliaryTopRightArea: CGRect(x: 867, y: 944, width: 645, height: 38)
        )
        let layout = IslandGeometryResolver.resolve(
            screen: notchScreen,
            displayStyle: .floating
        )
        XCTAssertFalse(layout.hasPhysicalNotch)
        XCTAssertFalse(layout.attachedToScreenTop)
        XCTAssertEqual(layout.cameraHousingFrame, .zero)
        XCTAssertEqual(layout.compactFrame.maxY, notchScreen.visibleFrame.maxY - 8)
        XCTAssertEqual(layout.expandedFrame.maxY, notchScreen.visibleFrame.maxY - 8)
    }

    func testTopAttachedTimerPillUsesSlimWidthAndAvoidsRightStatusItems() {
        let screen = IslandGeometryResolver.ScreenGeometry(
            frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 869),
            safeAreaTop: 0,
            auxiliaryTopLeftArea: .zero,
            auxiliaryTopRightArea: .zero
        )
        // With iBarStatusItem at x = 789, a 104 pt slim timer pill stays dead-center
        // (668..772) with 17 pt clearance, and its hover strip stops before x = 789.
        let timerLayout = IslandGeometryResolver.resolve(
            screen: screen,
            displayStyle: .notch,
            preferredTopAttachedCompactWidth: IslandGeometryResolver.topAttachedTimerCompactWidth,
            rightStatusItemMinX: 789
        )
        XCTAssertEqual(timerLayout.compactFrame.width, 104)
        XCTAssertEqual(timerLayout.compactFrame.midX, 720, accuracy: 1)
        XCTAssertLessThanOrEqual(timerLayout.compactFrame.maxX, 789 - 8)
        XCTAssertLessThanOrEqual(timerLayout.floatingEdgeRevealFrame.maxX, 789 - 4)
        XCTAssertFalse(timerLayout.containsHoverActivationPoint(
            CGPoint(x: 795, y: 900),
            floatingPresentation: .capsule
        ))

        // A standard 224 pt pill shifts left to keep an 8 pt gap before x = 789.
        let standardLayout = IslandGeometryResolver.resolve(
            screen: screen,
            displayStyle: .notch,
            rightStatusItemMinX: 789
        )
        XCTAssertEqual(standardLayout.compactFrame.width, 224)
        XCTAssertEqual(standardLayout.compactFrame.maxX, 781)
        XCTAssertEqual(standardLayout.compactFrame.minX, 557)
        XCTAssertLessThanOrEqual(standardLayout.floatingEdgeRevealFrame.maxX, 785)
    }

    func testMenuBarStatusItemLocatorFiltersOverlaysAndWideSpacers() {
        let primary = IslandGeometryResolver.ScreenGeometry(
            frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 869),
            safeAreaTop: 0,
            auxiliaryTopLeftArea: .zero,
            auxiliaryTopRightArea: .zero
        )
        let statusLayer = MenuBarStatusItemLocator.statusWindowLayer
        let windows: [MenuBarStatusItemLocator.WindowInfo] = [
            // Full-width overlay (e.g. iBarmenu at layer 101) — ignored
            .init(bounds: CGRect(x: 0, y: -1, width: 1440, height: 31), layer: 101, alpha: 1),
            // Ultra-wide hidden-icon separator (e.g. Ice / Hidden Bar) — ignored
            .init(bounds: CGRect(x: 100, y: 0, width: 2000, height: 30), layer: statusLayer, alpha: 1),
            // Invisible status item — ignored
            .init(bounds: CGRect(x: 650, y: 0, width: 32, height: 30), layer: statusLayer, alpha: 0),
            // Real iBar status item and clock
            .init(bounds: CGRect(x: 789, y: 0, width: 34, height: 30), layer: statusLayer, alpha: 1),
            .init(bounds: CGRect(x: 1300, y: 0, width: 140, height: 30), layer: statusLayer, alpha: 1),
        ]
        XCTAssertEqual(
            MenuBarStatusItemLocator.leftmostStatusItemX(
                on: primary,
                primaryScreenHeight: 900,
                windows: windows
            ),
            789
        )

        // Secondary display placed above primary (AppKit y = 900..1980 -> CG y = -1080)
        let upperExternal = IslandGeometryResolver.ScreenGeometry(
            frame: CGRect(x: 0, y: 900, width: 1920, height: 1080),
            visibleFrame: CGRect(x: 0, y: 900, width: 1920, height: 1055),
            safeAreaTop: 0,
            auxiliaryTopLeftArea: .zero,
            auxiliaryTopRightArea: .zero
        )
        let externalWindows: [MenuBarStatusItemLocator.WindowInfo] = [
            .init(bounds: CGRect(x: 789, y: 0, width: 34, height: 30), layer: statusLayer, alpha: 1),
            .init(bounds: CGRect(x: 1400, y: -1080, width: 40, height: 25), layer: statusLayer, alpha: 1),
        ]
        XCTAssertEqual(
            MenuBarStatusItemLocator.leftmostStatusItemX(
                on: upperExternal,
                primaryScreenHeight: 900,
                windows: externalWindows
            ),
            1400
        )
    }

    private func geometry(x: CGFloat, width: CGFloat,
                          height: CGFloat) -> IslandGeometryResolver.ScreenGeometry {
        .init(frame: CGRect(x: x, y: 0, width: width, height: height),
              visibleFrame: CGRect(x: x, y: 0, width: width, height: height - 25),
              safeAreaTop: 0,
              auxiliaryTopLeftArea: .zero,
              auxiliaryTopRightArea: .zero)
    }
}

private extension CGRect {
    var center: CGPoint { CGPoint(x: midX, y: midY) }
}
