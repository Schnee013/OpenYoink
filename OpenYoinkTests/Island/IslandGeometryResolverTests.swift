import AppKit
import XCTest
@testable import OpenYoink

final class IslandGeometryResolverTests: XCTestCase {
    func testPhysicalNotchWidthsForIdleLiveAndClassic() {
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
        XCTAssertEqual(layout.compactFrame, layout.cameraHousingFrame)
        XCTAssertEqual(layout.physicalNotchWingWidth, 0)
        XCTAssertEqual(layout.compactFrame.height, 38)
        XCTAssertEqual(layout.compactFrame.midX, screen.frame.midX)
        XCTAssertEqual(layout.compactFrame.maxY, screen.frame.maxY)
        XCTAssertEqual(layout.expandedFrame.maxY, screen.frame.maxY)
        XCTAssertEqual(layout.expandedFrame.width, 476)
        XCTAssertEqual(layout.activationFrame.width, layout.expandedFrame.width)
        XCTAssertEqual(IslandGeometryResolver.shelfGridColumnCount(
            panelWidth: layout.expandedFrame.width, hasFolders: true
        ), 2)
        let bezel = CGPoint(x: layout.cameraHousingFrame.midX, y: screen.frame.maxY)
        XCTAssertTrue(layout.containsCompactClickPoint(bezel, floatingPresentation: .capsule))
        XCTAssertTrue(layout.containsHoverActivationPoint(bezel, floatingPresentation: .capsule))

        let live = IslandGeometryResolver.resolve(screen: screen, showsLiveNotchStatus: true)
        XCTAssertEqual(live.physicalNotchWingWidth, 36)
        XCTAssertEqual(live.compactFrame.minX, live.cameraHousingFrame.minX - 36)
        XCTAssertEqual(live.compactFrame.maxX, live.cameraHousingFrame.maxX + 36)
        XCTAssertEqual(live.expandedFrame, layout.expandedFrame)

        let classic = IslandGeometryResolver.resolve(screen: screen, compactWidth: false)
        XCTAssertEqual(classic.physicalNotchWingWidth, 40)
        XCTAssertEqual(classic.compactFrame.width, 302)
        XCTAssertEqual(classic.expandedFrame.width, 580)
        XCTAssertEqual(classic.activationFrame.width, 580)
        let classicLive = IslandGeometryResolver.resolve(
            screen: screen, compactWidth: false, showsLiveNotchStatus: true
        )
        XCTAssertEqual(classicLive.compactFrame, classic.compactFrame)
    }

    func testWidthModeControlsActivationOnAConstrainedDisplay() {
        let screen = IslandGeometryResolver.ScreenGeometry(
            frame: CGRect(x: 0, y: 0, width: 480, height: 900),
            visibleFrame: CGRect(x: 0, y: 0, width: 480, height: 876),
            safeAreaTop: 0, auxiliaryTopLeftArea: .zero, auxiliaryTopRightArea: .zero
        )
        let compact = IslandGeometryResolver.resolve(at: .zero, screens: [screen])
        XCTAssertEqual(compact?.expandedFrame.width, 456)
        XCTAssertEqual(compact?.activationFrame.width, 456)
        let classic = IslandGeometryResolver.resolve(at: .zero, screens: [screen], compactWidth: false)
        XCTAssertEqual(classic?.expandedFrame.width, 456)
        XCTAssertEqual(classic?.activationFrame.width, 560)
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

    func testClassicPhysicalNotchExtendsWindowAndPadsClicksAndHover() {
        let screen = IslandGeometryResolver.ScreenGeometry(
            frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
            visibleFrame: CGRect(x: 0, y: 0, width: 1512, height: 944),
            safeAreaTop: 38,
            auxiliaryTopLeftArea: CGRect(x: 0, y: 944, width: 645, height: 38),
            auxiliaryTopRightArea: CGRect(x: 867, y: 944, width: 645, height: 38)
        )
        let strict = IslandGeometryResolver.resolve(screen: screen)
        let classic = IslandGeometryResolver.resolve(screen: screen, strictHitBox: false)
        XCTAssertTrue(strict.strictHitBox)
        XCTAssertFalse(classic.strictHitBox)
        XCTAssertEqual(strict.compactFrame.height, 38)
        XCTAssertEqual(classic.compactFrame.height, 48)
        XCTAssertEqual(classic.compactFrame.maxY, strict.compactFrame.maxY)
        XCTAssertEqual(classic.cameraHousingFrame, strict.cameraHousingFrame)
        XCTAssertEqual(classic.compactHitFrame.minX, classic.compactFrame.minX - 6)
        XCTAssertEqual(classic.compactHitFrame.maxX, classic.compactFrame.maxX + 6)
        XCTAssertEqual(classic.compactHitFrame.minY, classic.compactFrame.minY - 4)
        XCTAssertEqual(classic.compactHitFrame.maxY, screen.frame.maxY + 4)
        let paddedCorner = CGPoint(x: classic.compactHitFrame.minX + 1, y: classic.compactHitFrame.minY + 1)
        XCTAssertTrue(classic.containsCompactClickPoint(paddedCorner, floatingPresentation: .capsule))
        XCTAssertTrue(classic.containsHoverActivationPoint(paddedCorner, floatingPresentation: .capsule))
        XCTAssertFalse(strict.containsCompactClickPoint(paddedCorner, floatingPresentation: .capsule))
        XCTAssertFalse(strict.containsHoverActivationPoint(paddedCorner, floatingPresentation: .capsule))
    }

    func testClassicFloatingHoverUsesPaddedEdgeCapsuleAndDot() {
        let screen = geometry(x: 0, width: 1920, height: 1080)
        let strict = IslandGeometryResolver.resolve(screen: screen)
        let classic = IslandGeometryResolver.resolve(screen: screen, strictHitBox: false)
        XCTAssertEqual(strict.floatingEdgeRevealFrame.minX, strict.compactFrame.minX)
        XCTAssertEqual(strict.floatingEdgeRevealFrame.maxX, strict.compactFrame.maxX)
        XCTAssertEqual(classic.floatingEdgeRevealFrame.minX, classic.compactFrame.minX - 24)
        XCTAssertEqual(classic.floatingEdgeRevealFrame.maxX, classic.compactFrame.maxX + 24)
        let edgePoint = CGPoint(x: classic.compactFrame.maxX + 23, y: screen.frame.maxY - 3)
        XCTAssertTrue(classic.containsHoverActivationPoint(edgePoint, floatingPresentation: .capsule))
        XCTAssertTrue(classic.containsHoverActivationPoint(edgePoint, floatingPresentation: .hidden))
        XCTAssertFalse(strict.containsHoverActivationPoint(edgePoint, floatingPresentation: .hidden))
        XCTAssertEqual(classic.floatingEdgeRevealFrame.minY, screen.frame.maxY - 4)

        let capsulePoint = CGPoint(x: classic.compactFrame.minX - 3, y: classic.compactFrame.minY - 3)
        XCTAssertTrue(classic.containsHoverActivationPoint(capsulePoint, floatingPresentation: .capsule))
        XCTAssertFalse(classic.containsCompactClickPoint(capsulePoint, floatingPresentation: .capsule))
        XCTAssertFalse(strict.containsHoverActivationPoint(capsulePoint, floatingPresentation: .capsule))

        let dot = classic.floatingDotFrame
        let dotPoint = CGPoint(x: dot.minX - 5, y: dot.midY)
        XCTAssertTrue(classic.containsHoverActivationPoint(dotPoint, floatingPresentation: .dot))
        XCTAssertFalse(strict.containsHoverActivationPoint(dotPoint, floatingPresentation: .dot))
        XCTAssertFalse(classic.containsCompactClickPoint(dotPoint, floatingPresentation: .dot))
        XCTAssertEqual(classic.floatingDotHitFrame(classicPadding: 4), dot.insetBy(dx: -4, dy: -4))
        XCTAssertEqual(strict.floatingDotHitFrame(classicPadding: 4).size, CGSize(width: 12, height: 12))
    }

    func testStrictDotRejectsPointEighteenPointsFromItsCenter() {
        let screen = geometry(x: 0, width: 1920, height: 1080)
        let strict = IslandGeometryResolver.resolve(screen: screen)
        let classic = IslandGeometryResolver.resolve(screen: screen, strictHitBox: false)
        let center = strict.floatingDotFrame.center
        let outsideDot = CGPoint(x: center.x + 18, y: center.y)
        XCTAssertTrue(strict.containsCompactClickPoint(center, floatingPresentation: .dot))
        XCTAssertTrue(strict.containsHoverActivationPoint(center, floatingPresentation: .dot))
        XCTAssertFalse(strict.containsCompactClickPoint(outsideDot, floatingPresentation: .dot))
        XCTAssertFalse(strict.containsHoverActivationPoint(outsideDot, floatingPresentation: .dot))
        XCTAssertTrue(classic.containsCompactClickPoint(outsideDot, floatingPresentation: .dot))
        XCTAssertTrue(classic.containsHoverActivationPoint(outsideDot, floatingPresentation: .dot))
    }

    func testShortScreenPreservesWorkspaceWithSystemDetailsClassicFocusAndAirDrop() {
        let screen = geometry(x: 0, width: 1280, height: 500)
        var layout = IslandGeometryResolver.resolve(screen: screen)
        let workspaceHeight = IslandGeometryResolver.workspaceZoneHeight(
            .init(shelfCount: 0), panelWidth: layout.expandedFrame.width
        )

        layout.fitDashboardHeight(
            chromeHeight: 28, visibleHeight: 500, workspaceHeight: workspaceHeight,
            hasSystem: true, isSystemDetailsExpanded: true, hasTimer: true,
            isTimerCompact: false, showsAirDropBar: true
        )

        XCTAssertEqual(layout.expandedFrame.height, 430)
        XCTAssertEqual(layout.workspaceHeight, 112)
        XCTAssertGreaterThan(layout.systemDetailsHeight, 0)
        XCTAssertLessThan(layout.systemDetailsHeight, IslandGeometryResolver.systemDetailsExtraHeight)

        // Even below the fixed dashboard chrome budget, keep the source view mounted.
        layout.fitDashboardHeight(
            chromeHeight: 28, visibleHeight: 260, workspaceHeight: workspaceHeight,
            hasSystem: true, isSystemDetailsExpanded: true, hasTimer: true,
            isTimerCompact: false, showsAirDropBar: true
        )
        XCTAssertEqual(layout.workspaceHeight, 112)
        XCTAssertEqual(layout.systemDetailsHeight, 0)
    }

    func testClassicTopAttachedRevealStopsBeforeStatusItems() {
        let screen = geometry(x: 0, width: 1920, height: 1080)
        let rightLimit: CGFloat = 1_060
        let layout = IslandGeometryResolver.resolve(
            screen: screen, displayStyle: .notch, rightStatusItemMinX: rightLimit, strictHitBox: false
        )
        XCTAssertEqual(layout.floatingEdgeRevealFrame.maxX, rightLimit - 4)
        XCTAssertEqual(layout.floatingEdgeRevealFrame.minX, layout.compactFrame.minX - 24)
        XCTAssertFalse(layout.containsHoverActivationPoint(
            CGPoint(x: rightLimit, y: screen.frame.maxY), floatingPresentation: .capsule
        ))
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
            XCTAssertEqual(layout.compactFrame, layout.cameraHousingFrame)
            XCTAssertEqual(layout.compactWindowFrame, layout.compactFrame.integral)
            XCTAssertEqual(layout.expandedFrame, layout.expandedFrame.integral)
            XCTAssertEqual(layout.compactFrame.midX, layout.expandedFrame.midX)
            XCTAssertEqual(layout.compactFrame.maxY, screen.frame.maxY)
            var transition = ShelfFrameTransitionState()
            XCTAssertFalse(transition.request(layout.compactWindowFrame,
                                               currentFrame: layout.compactFrame.integral))
            transition.reset()
            XCTAssertFalse(transition.request(layout.compactWindowFrame,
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
        XCTAssertEqual(layout.expandedFrame.midX, layout.cameraHousingFrame.midX, accuracy: 0.5)
        XCTAssertEqual(layout.expandedFrame.width, 476)
        XCTAssertEqual(layout.activationFrame.width, layout.expandedFrame.width)
        XCTAssertEqual(layout.compactFrame.height, 32)
        XCTAssertEqual(layout.compactFrame.maxY, screen.frame.maxY)

        let classic = IslandGeometryResolver.resolve(screen: screen, compactWidth: false)
        XCTAssertEqual(classic.physicalNotchWingWidth, 40)
        XCTAssertEqual(classic.expandedFrame.width, 580)
        XCTAssertEqual(classic.activationFrame.width, classic.expandedFrame.width)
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

    func testDynamicExpandedHeightKeepsTopAnchorAndCompactWidthFixed() {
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
        XCTAssertEqual(empty.expandedFrame.width, 476)
        XCTAssertEqual(withTimer.expandedFrame.width, 476)
        XCTAssertLessThan(empty.expandedFrame.height, withTimer.expandedFrame.height)
        XCTAssertEqual(empty.expandedFrame.maxY, withTimer.expandedFrame.maxY)
        XCTAssertEqual(withTimer.expandedFrame.maxY, screen.frame.maxY)
    }

    @MainActor
    func testDashboardWorkspaceAndHorizontalFocusMetrics() {
        let workspaceHeight = IslandGeometryResolver.workspaceZoneHeight(
            .init(folderCount: 0, shelfCount: 0), panelWidth: 580
        )
        XCTAssertEqual(workspaceHeight, 112)
        XCTAssertEqual(IslandGeometryResolver.workspaceZoneHeight(.init(), panelWidth: 580), 0)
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
            workspaceHeight: workspaceHeight, hasTimer: false
        )
        let withFocus = IslandGeometryResolver.preferredDashboardContentHeight(
            hasSystem: true, isSystemDetailsExpanded: false,
            workspaceHeight: workspaceHeight, hasTimer: true
        )
        XCTAssertEqual(
            withoutFocus,
            IslandGeometryResolver.systemBarHeight
                + IslandGeometryResolver.dashboardSectionSpacing
                + workspaceHeight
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

    func testClassicWorkspaceUsesFixedHeightWheneverEitherModuleIsVisible() {
        let emptyFolders = IslandGeometryResolver.WorkspaceContent(folderCount: 0)
        let emptyShelf = IslandGeometryResolver.WorkspaceContent(shelfCount: 0)
        let populated = IslandGeometryResolver.WorkspaceContent(folderCount: 9, shelfCount: 12)
        for content in [emptyFolders, emptyShelf, populated] {
            XCTAssertEqual(IslandGeometryResolver.workspaceZoneHeight(
                content, panelWidth: 580, isAdaptive: false
            ), 296)
        }
        XCTAssertEqual(IslandGeometryResolver.workspaceZoneHeight(.init(), panelWidth: 580, isAdaptive: false), 0)
        XCTAssertEqual(IslandGeometryResolver.workspaceZoneHeight(emptyFolders, panelWidth: 580), 112)
        XCTAssertGreaterThan(IslandGeometryResolver.workspaceZoneHeight(populated, panelWidth: 580), 112)
    }

    func testClassicTimerUsesFullCardHeightOnlyWhenVisible() {
        XCTAssertEqual(IslandGeometryResolver.timerZoneHeight(hasTimer: true), 44)
        XCTAssertEqual(IslandGeometryResolver.timerZoneHeight(hasTimer: true, isCompact: false), 120)
        XCTAssertEqual(IslandGeometryResolver.timerZoneHeight(hasTimer: false, isCompact: false), 0)
        let compact = IslandGeometryResolver.preferredDashboardContentHeight(
            hasSystem: false, isSystemDetailsExpanded: false, workspaceHeight: 112, hasTimer: true
        )
        let classic = IslandGeometryResolver.preferredDashboardContentHeight(
            hasSystem: false, isSystemDetailsExpanded: false, workspaceHeight: 112,
            hasTimer: true, isTimerCompact: false
        )
        XCTAssertEqual(classic - compact, 76)
    }

    func testWorkspaceHeightFollowsFolderAndShelfRowsAndCapsOverflow() {
        func height(folders: Int? = nil, shelf: Int? = nil) -> CGFloat {
            IslandGeometryResolver.workspaceZoneHeight(.init(folderCount: folders, shelfCount: shelf),
                                                       panelWidth: 580)
        }
        XCTAssertEqual(height(folders: 0), 112)
        XCTAssertEqual(height(folders: 1), 114)
        XCTAssertEqual(height(folders: 3), 114)
        XCTAssertEqual(height(folders: 4), 170)
        XCTAssertEqual(height(folders: 7), 226)
        XCTAssertEqual(height(folders: 10), 282)
        XCTAssertEqual(height(folders: 13), 296)

        XCTAssertEqual(height(shelf: 0), 112)
        XCTAssertEqual(height(shelf: 1), 196)
        XCTAssertEqual(height(shelf: 5), 196)
        XCTAssertEqual(height(shelf: 6), 296)
        XCTAssertEqual(height(folders: 5, shelf: 0), 226)
        XCTAssertEqual(height(folders: 0, shelf: 2), 196)
        XCTAssertEqual(height(folders: 0, shelf: 3), 296)
    }

    func testWorkspaceHeightIncludesOnlyVisibleAccessoryRows() {
        func height(_ content: IslandGeometryResolver.WorkspaceContent) -> CGFloat {
            IslandGeometryResolver.workspaceZoneHeight(content, panelWidth: 580)
        }
        XCTAssertEqual(height(.init(folderCount: 0, showsFolderNotice: true,
                                    showsFolderCopyStatus: true)), 188)
        XCTAssertEqual(height(.init(shelfCount: 0, showsShelfSearch: true)), 138)
        XCTAssertEqual(height(.init(shelfCount: 1, showsShelfQuickActions: true)), 242)
        XCTAssertEqual(height(.init(shelfCount: 0, showsShelfActivity: true)), 198)
        XCTAssertEqual(height(.init(shelfCount: 1, showsShelfSearch: true,
                                    showsShelfActivity: true, showsShelfQuickActions: true)), 296)
    }

    func testAirDropAddsOneDashboardSectionOnlyDuringFileDrag() {
        func height(workspace: CGFloat, timer: Bool, drag: Bool) -> CGFloat {
            IslandGeometryResolver.preferredDashboardContentHeight(
                hasSystem: false, isSystemDetailsExpanded: false,
                workspaceHeight: workspace, hasTimer: timer, showsAirDropBar: drag
            )
        }
        for workspace: CGFloat in [112, 114, 226, 296] {
            XCTAssertEqual(height(workspace: workspace, timer: false, drag: false), workspace)
            XCTAssertEqual(height(workspace: workspace, timer: false, drag: true), workspace + 64)
            XCTAssertEqual(height(workspace: workspace, timer: true, drag: true), workspace + 120)
        }
        XCTAssertEqual(height(workspace: 0, timer: false, drag: false), 0)
        XCTAssertEqual(height(workspace: 0, timer: false, drag: true), 52)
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

    func testClosedCapsuleHoverAndClicksHaveNoSideOrBottomMargin() {
        let physical = IslandGeometryResolver.ScreenGeometry(
            frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
            visibleFrame: CGRect(x: 0, y: 0, width: 1512, height: 944),
            safeAreaTop: 38,
            auxiliaryTopLeftArea: CGRect(x: 0, y: 944, width: 645, height: 38),
            auxiliaryTopRightArea: CGRect(x: 867, y: 944, width: 645, height: 38)
        )
        let external = geometry(x: -1920, width: 1920, height: 1080)
        let layouts = [
            IslandGeometryResolver.resolve(screen: physical),
            IslandGeometryResolver.resolve(screen: external, displayStyle: .notch),
            IslandGeometryResolver.resolve(screen: external, displayStyle: .floating),
        ]
        for layout in layouts {
            let frame = layout.compactFrame
            let top = layout.screenFrame.maxY
            for point in [
                CGPoint(x: frame.minX - 1, y: frame.midY),
                CGPoint(x: frame.maxX + 1, y: frame.midY),
                CGPoint(x: frame.midX, y: frame.minY - 1),
                CGPoint(x: frame.minX - 1, y: top),
                CGPoint(x: frame.maxX + 1, y: top),
            ] {
                XCTAssertFalse(layout.containsHoverActivationPoint(point, floatingPresentation: .capsule))
                XCTAssertFalse(layout.containsCompactClickPoint(point, floatingPresentation: .capsule))
            }
            for point in [
                frame.center,
                CGPoint(x: frame.minX + 1, y: frame.minY + 1),
                CGPoint(x: frame.maxX - 1, y: frame.minY + 1),
            ] {
                XCTAssertTrue(layout.containsHoverActivationPoint(point, floatingPresentation: .capsule))
                XCTAssertTrue(layout.containsCompactClickPoint(point, floatingPresentation: .capsule))
            }
            let bezel = CGPoint(x: frame.midX, y: top)
            XCTAssertEqual(layout.containsHoverActivationPoint(bezel, floatingPresentation: .capsule),
                           layout.attachedToScreenTop)
            XCTAssertEqual(layout.containsCompactClickPoint(bezel, floatingPresentation: .capsule),
                           layout.attachedToScreenTop)
        }
    }

    func testDotAndHiddenRevealStayWithinTheirFrames() {
        let screen = geometry(x: 0, width: 1920, height: 1080)
        let layout = IslandGeometryResolver.resolve(screen: screen)
        let dot = layout.floatingDotFrame
        for point in [
            CGPoint(x: dot.minX - 1, y: dot.midY),
            CGPoint(x: dot.maxX + 1, y: dot.midY),
            CGPoint(x: dot.midX, y: dot.minY - 1),
        ] {
            XCTAssertFalse(layout.containsHoverActivationPoint(point, floatingPresentation: .dot))
            XCTAssertFalse(layout.containsCompactClickPoint(point, floatingPresentation: .dot))
        }
        for x in [layout.compactFrame.minX - 1, layout.compactFrame.maxX + 1] {
            let point = CGPoint(x: x, y: screen.frame.maxY)
            XCTAssertFalse(layout.containsHoverActivationPoint(point, floatingPresentation: .hidden))
            XCTAssertFalse(layout.containsHoverActivationPoint(point, floatingPresentation: .dot))
        }
        XCTAssertTrue(layout.containsCompactClickPoint(dot.center, floatingPresentation: .dot))
        XCTAssertFalse(layout.containsCompactClickPoint(dot.center, floatingPresentation: .hidden))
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
        XCTAssertEqual(timerLayout.floatingEdgeRevealFrame.maxX, timerLayout.compactFrame.maxX)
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
        XCTAssertEqual(standardLayout.floatingEdgeRevealFrame.maxX, 781)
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
