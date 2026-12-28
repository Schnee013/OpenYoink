import OpenYoinkModuleCore

enum SettingsKeys {
    private static let prefix = "OpenYoink."
    static let appearance = prefix + "appearance.v1"
    static let shelfPosition = prefix + "shelfPosition"
    static let shelfPresentationMode = prefix + "shelfPresentationMode"
    static let shelfSurfaceSettingsVersion = prefix + "shelfSurfaceSettingsVersion"
    static let classicShelfEnabled = prefix + "classicShelfEnabled"
    static let islandEnabled = prefix + "islandEnabled"
    static let islandDisplayTarget = prefix + "islandDisplayTarget"
    static let islandShelfEnabled = prefix + "islandShelfEnabled"
    static let preferredShelfSurface = prefix + "preferredShelfSurface"
    static let islandHoverRevealEnabled = prefix + "islandHoverRevealEnabled"
    static let islandStrictHitBoxEnabled = prefix + "islandStrictHitBoxEnabled"
    static let islandHoverRevealDelay = prefix + "islandHoverRevealDelay"
    static let islandHoverCollapseDelay = prefix + "islandHoverCollapseDelay"
    static let islandDragApproachEnabled = prefix + "islandDragApproachEnabled"
    static let islandTimerEnabled = prefix + "islandTimerEnabled"
    static let islandAdaptiveWorkspaceHeightEnabled = prefix + "islandAdaptiveWorkspaceHeightEnabled"
    static let islandCompactWidthEnabled = prefix + "islandCompactWidthEnabled"
    static let islandAirDropEnabled = prefix + "islandAirDropEnabled"
    static let islandCompactTimerEnabled = prefix + "islandCompactTimerEnabled"
    static let systemExitIPProbeEnabled = prefix + "systemExitIPProbeEnabled"
    static let islandDisplayStyle = prefix + "islandDisplayStyle"
    static let islandFloatingIdleStyle = prefix + "islandFloatingIdleStyle"
    static let islandModuleConfiguration = prefix + "islandModuleConfiguration"
    static let islandModuleConfigurationCorruptBackup =
        prefix + "islandModuleConfigurationCorruptBackup"
    static let shelfWidth = prefix + "shelfWidth"
    static let shelfEdgeOffset = prefix + "shelfEdgeOffset"
    static let edgeTabEnabled = prefix + "edgeTabEnabled"
    static let edgeTabIconVisible = prefix + "edgeTabIconVisible"
    static let edgeTabIconSize = prefix + "edgeTabIconSize"
    static let classicHoverRevealEnabled = prefix + "classicHoverRevealEnabled"
    static let classicHoverCollapseEnabled = prefix + "classicHoverCollapseEnabled"
    static let classicHoverRevealDelay = prefix + "classicHoverRevealDelay"
    static let classicHoverCollapseDelay = prefix + "classicHoverCollapseDelay"
    static let autoHide = prefix + "autoHide"
    static let keepShelfOpenAfterDrop = prefix + "keepShelfOpenAfterDrop"
    static let autoHideWhenEmpty = prefix + "autoHideWhenEmpty"
    static let dragOutRemovalPolicy = prefix + "dragOutRemovalPolicy"
    static let language = prefix + "language"
    static let onboardingVersion = prefix + "onboardingVersion"
    static let customShelfFrame = prefix + "customShelfFrame"
    static let hotKeyEnabled = prefix + "hotKeyEnabled"
    static let edgeTriggerEnabled = prefix + "edgeTriggerEnabled"
    static let dragAutoAppearMode = prefix + "dragAutoAppearMode"
    static let edgeTriggerSensitivity = prefix + "edgeTriggerSensitivity"
    static let hotKeyShortcut = prefix + "hotKeyShortcut"
    static let ignoredAppBundleIDs = prefix + "ignoredAppBundleIDs"
    static let legacyModules: [(String, IslandModuleID)] = [
        (islandShelfEnabled, .shelf),
        (islandTimerEnabled, .timer),
    ]

    @MainActor
    static var registeredDefaults: [String: Any] { [
            shelfPosition: SettingsStore.ShelfPosition.right.rawValue,
            shelfPresentationMode: SettingsStore.ShelfPresentationMode.classic.rawValue,
            classicShelfEnabled: true,
            islandEnabled: true,
            islandDisplayTarget: SettingsStore.IslandDisplayTarget.main.persistedValue,
            islandShelfEnabled: true,
            preferredShelfSurface: SettingsStore.PreferredShelfSurface.island.rawValue,
            islandHoverRevealEnabled: true,
            islandStrictHitBoxEnabled: true,
            islandHoverRevealDelay: SettingsStore.defaultIslandHoverRevealDelay,
            islandHoverCollapseDelay: SettingsStore.defaultIslandHoverCollapseDelay,
            islandDragApproachEnabled: true,
            islandTimerEnabled: true,
            islandAdaptiveWorkspaceHeightEnabled: true,
            islandCompactWidthEnabled: true,
            islandAirDropEnabled: true,
            islandCompactTimerEnabled: true,
            systemExitIPProbeEnabled: true,
            islandDisplayStyle: IslandDisplayStyle.notch.rawValue,
            islandFloatingIdleStyle: IslandFloatingIdleStyle.dot.rawValue,
            shelfWidth: 320.0,
            shelfEdgeOffset: 0.5,
            edgeTabEnabled: true,
            edgeTabIconVisible: true,
            edgeTabIconSize: SettingsStore.defaultEdgeTabIconSize,
            classicHoverRevealEnabled: true,
            classicHoverCollapseEnabled: true,
            classicHoverRevealDelay: SettingsStore.defaultClassicHoverRevealDelay,
            classicHoverCollapseDelay: SettingsStore.defaultClassicHoverCollapseDelay,
            autoHide: false,
            keepShelfOpenAfterDrop: true,
            autoHideWhenEmpty: true,
            dragOutRemovalPolicy: SettingsStore.DragOutRemovalPolicy.remove.rawValue,
            language: SettingsStore.LanguagePreference.system.rawValue,
            hotKeyEnabled: true,
            edgeTriggerEnabled: false,
            edgeTriggerSensitivity: TriggerSensitivity.medium.rawValue,
            ignoredAppBundleIDs: [String](),
    ] }
}
