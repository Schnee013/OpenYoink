import XCTest
@testable import OpenYoink

final class IslandScreenSelectionPolicyTests: XCTestCase {
    private let main = IslandScreenSelectionCandidate(
        id: "main",
        frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
        isMain: true
    )
    private let external = IslandScreenSelectionCandidate(
        id: "external",
        frame: CGRect(x: 1512, y: -200, width: 2560, height: 1440),
        isMain: false
    )

    func testMainTargetIgnoresPointerOnExternalDisplay() {
        XCTAssertEqual(IslandScreenSelectionPolicy.selectedID(
            for: .main,
            pointerPoint: CGPoint(x: 2_000, y: 500),
            screens: [main, external]
        ), "main")
    }

    func testAutomaticTargetFollowsPointer() {
        XCTAssertEqual(IslandScreenSelectionPolicy.selectedID(
            for: .automatic,
            pointerPoint: CGPoint(x: 2_000, y: 500),
            screens: [main, external]
        ), "external")
    }

    func testAutomaticTargetMatchesPointerPinnedToExternalTopAndRightEdges() {
        let sameTopExternal = IslandScreenSelectionCandidate(
            id: "external",
            frame: CGRect(x: 1440, y: -180, width: 1920, height: 1080),
            isMain: false
        )
        let builtIn = IslandScreenSelectionCandidate(
            id: "main",
            frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            isMain: true
        )
        // Pinned to top edge (y == maxY == 900) of external monitor.
        XCTAssertEqual(IslandScreenSelectionPolicy.selectedID(
            for: .automatic,
            pointerPoint: CGPoint(x: 2400, y: 900),
            screens: [builtIn, sameTopExternal]
        ), "external")
        // Top-left seam corner (x == 1440, y == 900) belongs to the right-hand external display.
        XCTAssertEqual(IslandScreenSelectionPolicy.selectedID(
            for: .automatic,
            pointerPoint: CGPoint(x: 1440, y: 900),
            screens: [builtIn, sameTopExternal]
        ), "external")
        // Pinned to outer right edge & top-right corner of external monitor.
        XCTAssertEqual(IslandScreenSelectionPolicy.selectedID(
            for: .automatic,
            pointerPoint: CGPoint(x: 3360, y: 900),
            screens: [builtIn, sameTopExternal]
        ), "external")
        // Fractional HiDPI overshoot (e.g. 0.5 pt past maxY) still matches external display.
        XCTAssertEqual(IslandScreenSelectionPolicy.selectedID(
            for: .automatic,
            pointerPoint: CGPoint(x: 2400, y: 900.5),
            screens: [builtIn, sameTopExternal]
        ), "external")
        // Vertically stacked upper external display (top edge y == 1980).
        let upperExternal = IslandScreenSelectionCandidate(
            id: "upper",
            frame: CGRect(x: -240, y: 900, width: 1920, height: 1080),
            isMain: false
        )
        XCTAssertEqual(IslandScreenSelectionPolicy.selectedID(
            for: .automatic,
            pointerPoint: CGPoint(x: 720, y: 1980),
            screens: [builtIn, upperExternal]
        ), "upper")
    }

    func testPhysicalDisplayTargetIgnoresPointer() {
        XCTAssertEqual(IslandScreenSelectionPolicy.selectedID(
            for: .display("external"),
            pointerPoint: CGPoint(x: 300, y: 500),
            screens: [main, external]
        ), "external")
    }

    func testDisconnectedDisplayFallsBackWithoutChangingPreference() {
        XCTAssertEqual(IslandScreenSelectionPolicy.selectedID(
            for: .display("external"),
            pointerPoint: CGPoint(x: 300, y: 500),
            screens: [main]
        ), "main")
        XCTAssertEqual(IslandScreenSelectionPolicy.selectedID(
            for: .display("external"),
            pointerPoint: CGPoint(x: 300, y: 500),
            screens: [main, external]
        ), "external")
    }
}
