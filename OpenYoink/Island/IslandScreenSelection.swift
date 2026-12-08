import AppKit
import ColorSync

struct IslandScreenSelectionCandidate: Equatable {
    let id: String
    let frame: CGRect
    let isMain: Bool
}

enum ScreenGeometryHitTest {
    /// Selects the screen owning `point`, handling pointers pinned to a
    /// display's outer top (`y == maxY`) or right (`x == maxX`) boundary,
    /// which CoreGraphics' half-open `CGRect.contains(_:)` excludes.
    static func match<Screen>(
        at point: CGPoint,
        in screens: [Screen],
        frame: (Screen) -> CGRect
    ) -> Screen? {
        if let interior = screens.first(where: { frame($0).contains(point) }) {
            return interior
        }
        // Pinned to top edge (`y == maxY`): keep X half-open so adjacent
        // side-by-side monitors don't steal each other's top-left corner.
        if let topEdge = screens.first(where: {
            let rect = frame($0)
            return point.x >= rect.minX && point.x < rect.maxX
                && point.y >= rect.minY && point.y <= rect.maxY
        }) {
            return topEdge
        }
        // Pinned to outer right edge (`x == maxX`) or top-right corner.
        if let closed = screens.first(where: {
            let rect = frame($0)
            return point.x >= rect.minX && point.x <= rect.maxX
                && point.y >= rect.minY && point.y <= rect.maxY
        }) {
            return closed
        }
        // Scaled/HiDPI displays can occasionally report a pinned edge pointer
        // a fraction of a point outside `frame` (e.g. `maxY + 0.5`). Match the
        // nearest display within 2 pt before falling back to the main screen.
        let maxSquaredDistance: CGFloat = 4
        var nearest: (screen: Screen, distanceSquared: CGFloat)?
        for screen in screens {
            let rect = frame(screen)
            let clampedX = min(max(point.x, rect.minX), rect.maxX)
            let clampedY = min(max(point.y, rect.minY), rect.maxY)
            let dx = point.x - clampedX
            let dy = point.y - clampedY
            let distSq = dx * dx + dy * dy
            guard distSq <= maxSquaredDistance else { continue }
            if nearest == nil || distSq < nearest!.distanceSquared {
                nearest = (screen, distSq)
            }
        }
        return nearest?.screen
    }
}

enum IslandScreenSelectionPolicy {
    static func selectedID(
        for target: SettingsStore.IslandDisplayTarget,
        pointerPoint: CGPoint,
        screens: [IslandScreenSelectionCandidate]
    ) -> String? {
        guard !screens.isEmpty else { return nil }

        switch target {
        case .main:
            return screens.first(where: \.isMain)?.id ?? screens[0].id
        case .automatic:
            return ScreenGeometryHitTest.match(at: pointerPoint, in: screens, frame: \.frame)?.id
                ?? screens.first(where: \.isMain)?.id
                ?? screens[0].id
        case let .display(id):
            // Keep the stored physical-display choice when it is disconnected.
            // Runtime placement temporarily falls back to the main display;
            // reconnecting the display makes the same ID resolve again.
            return screens.contains(where: { $0.id == id })
                ? id
                : screens.first(where: \.isMain)?.id ?? screens[0].id
        }
    }
}

@MainActor
enum IslandScreenCatalog {
    struct Option: Identifiable, Equatable {
        let id: String
        let name: String
        let isMain: Bool
    }

    static func options() -> [Option] {
        NSScreen.screens.enumerated().map { index, screen in
            Option(id: identifier(for: screen),
                   name: screen.localizedName,
                   isMain: index == 0)
        }
    }

    static func selectedScreen(
        for target: SettingsStore.IslandDisplayTarget,
        pointerPoint: CGPoint
    ) -> NSScreen? {
        let allScreens = NSScreen.screens
        let usable = allScreens.filter { $0.frame.width >= 200 && $0.frame.height >= 200 }
        let screens = usable.isEmpty ? allScreens : usable
        let candidates = screens.enumerated().map { index, screen in
            IslandScreenSelectionCandidate(
                id: identifier(for: screen),
                frame: screen.frame,
                isMain: index == 0
            )
        }
        guard let selectedID = IslandScreenSelectionPolicy.selectedID(
            for: target,
            pointerPoint: pointerPoint,
            screens: candidates
        ) else { return nil }
        return screens.first { identifier(for: $0) == selectedID }
            ?? screens.first
    }

    static func geometry(for screen: NSScreen)
        -> IslandGeometryResolver.ScreenGeometry {
        // Lets a notched Mac exercise the floating (no-notch) Island:
        // `open OpenYoink.app --args -OpenYoinkSimulateNoNotch YES`
        // or `defaults write com.weijue.OpenYoink OpenYoinkSimulateNoNotch -bool YES`.
        if UserDefaults.standard.bool(forKey: "OpenYoinkSimulateNoNotch") {
            return IslandGeometryResolver.ScreenGeometry(
                frame: screen.frame,
                visibleFrame: screen.visibleFrame,
                safeAreaTop: 0,
                auxiliaryTopLeftArea: .zero,
                auxiliaryTopRightArea: .zero
            )
        }
        return IslandGeometryResolver.ScreenGeometry(
            frame: screen.frame,
            visibleFrame: screen.visibleFrame,
            safeAreaTop: screen.safeAreaInsets.top,
            auxiliaryTopLeftArea: screen.auxiliaryTopLeftArea ?? .zero,
            auxiliaryTopRightArea: screen.auxiliaryTopRightArea ?? .zero
        )
    }

    static func identifier(for screen: NSScreen) -> String {
        let key = NSDeviceDescriptionKey("NSScreenNumber")
        guard let number = screen.deviceDescription[key] as? NSNumber else {
            return "frame:\(Int(screen.frame.minX)):\(Int(screen.frame.minY)):"
                + "\(Int(screen.frame.width))x\(Int(screen.frame.height))"
        }
        let displayID = CGDirectDisplayID(number.uint32Value)
        if let uuid = CGDisplayCreateUUIDFromDisplayID(displayID)?.takeRetainedValue() {
            return CFUUIDCreateString(nil, uuid) as String
        }
        return "display:\(displayID)"
    }
}
