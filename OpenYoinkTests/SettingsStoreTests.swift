import XCTest
@testable import OpenYoink

/// SettingsStore: general settings round-trips, clearable shortcuts
/// (Optional: missing key → default; persisted null → cleared), and the
/// ignore-list helpers (dedupe, trim, remove).
@MainActor
final class SettingsStoreTests: XCTestCase {
    /// A separate UserDefaults suite, so the app's own settings stay clean.
    private func makeSuite() throws -> (defaults: UserDefaults, name: String) {
        let name = "OpenYoinkTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        return (defaults, name)
    }

    func testStoreDeliversOneChangeForASettingsBurst() async throws {
        let (defaults, name) = try makeSuite()
        defer { defaults.removePersistentDomain(forName: name) }
        let store = SettingsStore(defaults: defaults)
        let delivered = expectation(description: "Settings writes were delivered")
        delivered.assertForOverFulfill = true
        var count = 0
        store.observeChanges {
            count += 1
            XCTAssertEqual(store.shelfWidth, 360)
            XCTAssertFalse(store.edgeTabEnabled)
            delivered.fulfill()
        }

        store.shelfWidth = 360
        store.edgeTabEnabled = false
        XCTAssertEqual(count, 0)
        await fulfillment(of: [delivered], timeout: 1)
        XCTAssertEqual(count, 1)
    }

    // MARK: - General settings persistence

    func testIslandCustomizationDefaultsAndClassicPreferencesPersist() throws {
        let (defaults, name) = try makeSuite()
        defer { defaults.removePersistentDomain(forName: name) }
        let store = SettingsStore(defaults: defaults)
        let preferences: [ReferenceWritableKeyPath<SettingsStore, Bool>] = [
            \.islandStrictHitBoxEnabled,
            \.islandAdaptiveWorkspaceHeightEnabled,
            \.islandCompactWidthEnabled,
            \.islandAirDropEnabled,
            \.islandCompactTimerEnabled,
        ]
        for preference in preferences {
            XCTAssertTrue(store[keyPath: preference])
            store[keyPath: preference] = false
        }

        let reloadedDefaults = try XCTUnwrap(UserDefaults(suiteName: name))
        let reloaded = SettingsStore(defaults: reloadedDefaults)
        for preference in preferences {
            XCTAssertFalse(reloaded[keyPath: preference])
        }
    }

    func testResetRestoresCompactIslandWidthInMemoryAndOnReload() throws {
        let (defaults, name) = try makeSuite()
        defer { defaults.removePersistentDomain(forName: name) }
        let store = SettingsStore(defaults: defaults)
        store.islandCompactWidthEnabled = false
        store.shelfWidth = 480
        store.hotKeyShortcut = nil
        defaults.set(1, forKey: SettingsKeys.onboardingVersion)

        store.resetAllSettings()

        XCTAssertTrue(store.islandCompactWidthEnabled)
        let reloaded = SettingsStore(defaults: defaults)
        XCTAssertTrue(reloaded.islandCompactWidthEnabled)
        XCTAssertEqual(reloaded.shelfWidth, 320)
        XCTAssertEqual(reloaded.hotKeyShortcut, .default)
        XCTAssertEqual(defaults.integer(forKey: SettingsKeys.onboardingVersion), 1)
    }

    func testEdgeTabIconPreferencesPersistIndependentlyOfTabVisibility() throws {
        let (defaults, name) = try makeSuite()
        defer { defaults.removePersistentDomain(forName: name) }
        let store = SettingsStore(defaults: defaults)
        XCTAssertTrue(store.edgeTabIconVisible)
        XCTAssertEqual(store.edgeTabIconSize, 10)
        store.edgeTabIconVisible = false
        store.edgeTabIconSize = 6

        let reloaded = SettingsStore(defaults: defaults)
        XCTAssertFalse(reloaded.edgeTabIconVisible)
        XCTAssertEqual(reloaded.edgeTabIconSize, 6)
        XCTAssertTrue(reloaded.edgeTabEnabled, "Hiding the icon must not disable its handle")

        reloaded.edgeTabIconVisible = true
        XCTAssertEqual(SettingsStore(defaults: defaults).edgeTabIconSize, 6)
    }

    func testEdgeTabIconSizeNormalizesEditsAndPersistedValues() throws {
        let (defaults, name) = try makeSuite()
        defer { defaults.removePersistentDomain(forName: name) }
        let store = SettingsStore(defaults: defaults)
        for (input, expected) in [(-10.0, 6.0), (100, 10), (.infinity, 10), (.nan, 10)] {
            store.edgeTabIconSize = input
            XCTAssertEqual(store.edgeTabIconSize, expected)
            XCTAssertEqual(SettingsStore(defaults: defaults).edgeTabIconSize, expected)
        }
        defaults.set(100, forKey: "OpenYoink.edgeTabIconSize")
        XCTAssertEqual(SettingsStore(defaults: defaults).edgeTabIconSize, 10)
    }

    func testGeneralSettings_persistAcrossInstances() throws {
        let (defaults, name) = try makeSuite()
        defer { defaults.removePersistentDomain(forName: name) }

        let store = SettingsStore(defaults: defaults)
        store.shelfPosition = .left
        store.shelfWidth = 420
        store.autoHide = true
        store.keepShelfOpenAfterDrop = true
        store.dragOutRemovalPolicy = .ask
        store.language = .chinese
        store.systemExitIPProbeEnabled = false
        store.islandDisplayStyle = .floating

        let reloaded = SettingsStore(defaults: defaults)
        XCTAssertEqual(reloaded.shelfPosition, .left)
        XCTAssertEqual(reloaded.shelfWidth, 420)
        XCTAssertTrue(reloaded.autoHide)
        XCTAssertTrue(reloaded.keepShelfOpenAfterDrop)
        XCTAssertEqual(reloaded.dragOutRemovalPolicy, .ask)
        XCTAssertEqual(reloaded.language, .chinese)
        XCTAssertFalse(reloaded.systemExitIPProbeEnabled)
        XCTAssertEqual(reloaded.islandDisplayStyle, .floating)
    }

    func testGeneralSettings_defaults() throws {
        let (defaults, name) = try makeSuite()
        defer { defaults.removePersistentDomain(forName: name) }

        let store = SettingsStore(defaults: defaults)
        XCTAssertEqual(store.shelfPosition, .right)
        XCTAssertEqual(store.shelfWidth, 320)
        XCTAssertFalse(store.autoHide)
        XCTAssertTrue(store.keepShelfOpenAfterDrop)
        XCTAssertEqual(store.dragOutRemovalPolicy, .remove)
        XCTAssertEqual(store.language, .system)
        XCTAssertEqual(store.shelfPresentationMode, .classic)
        XCTAssertEqual(store.shelfPlacement, .right)
        XCTAssertTrue(store.classicShelfEnabled)
        XCTAssertTrue(store.islandEnabled)
        XCTAssertEqual(store.islandDisplayTarget, .main)
        XCTAssertTrue(store.islandShelfEnabled)
        XCTAssertEqual(store.preferredShelfSurface, .island)
        XCTAssertEqual(store.effectivePreferredShelfSurface, .classic)
        XCTAssertTrue(store.islandHoverRevealEnabled)
        XCTAssertEqual(store.islandHoverRevealDelay, 0.3)
        XCTAssertEqual(store.islandHoverCollapseDelay, 0.2)
        XCTAssertTrue(store.islandDragApproachEnabled)
        XCTAssertTrue(store.islandTimerEnabled)
        XCTAssertTrue(store.systemExitIPProbeEnabled)
        XCTAssertEqual(store.islandDisplayStyle, .notch)
        XCTAssertTrue(store.isIslandModuleEnabled(.folders))
        XCTAssertTrue(store.isIslandModulePinned(.folders))
        XCTAssertEqual(store.islandModuleConfiguration.enabledModuleIDs,
                       [.shelf, .folders, .timer, .system])
        XCTAssertEqual(store.islandModuleConfiguration.pinnedModuleIDs,
                       [.shelf, .folders, .timer, .system])
    }

    func testExistingUserKeepsSuccessfulDropBehaviorWithoutNewPreference() throws {
        let (defaults, name) = try makeSuite()
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(1, forKey: "OpenYoink.onboardingVersion")
        defaults.set(true, forKey: "OpenYoink.autoHide")
        let store = SettingsStore(defaults: defaults)
        XCTAssertTrue(store.keepShelfOpenAfterDrop)
        XCTAssertTrue(store.autoHide, "Drag-out preference remains independent")
    }

    func testKeepShelfOpenAfterDrop_explicitFalseSurvivesReload() throws {
        let (defaults, name) = try makeSuite()
        defer { defaults.removePersistentDomain(forName: name) }
        let store = SettingsStore(defaults: defaults)
        store.keepShelfOpenAfterDrop = false
        let reloaded = SettingsStore(defaults: defaults)
        XCTAssertFalse(reloaded.keepShelfOpenAfterDrop)
        XCTAssertFalse(reloaded.autoHide)
        XCTAssertTrue(reloaded.autoHideWhenEmpty)
    }

    func testExistingUserMigratesLegacyModulesToSlimCatalog() throws {
        let (defaults, name) = try makeSuite()
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(1, forKey: "OpenYoink.onboardingVersion")
        defaults.set(true, forKey: "OpenYoink.islandShelfEnabled")
        defaults.set(true, forKey: "OpenYoink.islandTimerEnabled")

        let store = SettingsStore(defaults: defaults)
        XCTAssertEqual(store.islandModuleConfiguration.enabledModuleIDs,
                       [.shelf, .folders, .timer, .system])
        XCTAssertEqual(store.islandModuleConfiguration.pinnedModuleIDs,
                       [.shelf, .folders, .timer, .system])
    }

    func testRetiredBuiltInModulesArePrunedOnLoad() throws {
        let (defaults, name) = try makeSuite()
        defer { defaults.removePersistentDomain(forName: name) }
        let configuration = IslandModuleConfiguration(
            enabledModuleIDs: [.shelf, "transfers", "battery", "media", "clipboard", "aiUsage", .timer],
            pinnedModuleIDs: [.shelf, "media", "clipboard", .timer]
        )
        defaults.set(try JSONEncoder().encode(configuration),
                     forKey: "OpenYoink.islandModuleConfiguration")

        let store = SettingsStore(defaults: defaults)
        XCTAssertEqual(store.islandModuleConfiguration.enabledModuleIDs, [.shelf, .timer])
        XCTAssertEqual(store.islandModuleConfiguration.pinnedModuleIDs, [.shelf, .timer])
    }

    func testUnknownModuleIDsSurviveReloadAndRuntimeEdits() throws {
        let (defaults, name) = try makeSuite()
        defer { defaults.removePersistentDomain(forName: name) }
        let unknown = IslandModuleID(rawValue: "future.weather")
        let configuration = IslandModuleConfiguration(
            enabledModuleIDs: [.shelf, unknown],
            pinnedModuleIDs: [unknown, .shelf]
        )
        defaults.set(try JSONEncoder().encode(configuration),
                     forKey: "OpenYoink.islandModuleConfiguration")

        let store = SettingsStore(defaults: defaults)
        store.setIslandModuleEnabled(true, id: .timer)
        let reloaded = SettingsStore(defaults: defaults)
        XCTAssertTrue(reloaded.isIslandModuleEnabled(unknown))
        XCTAssertTrue(reloaded.isIslandModulePinned(unknown))
    }

    func testPrimaryConfigurationShadowWritesLegacyBooleans() throws {
        let (defaults, name) = try makeSuite()
        defer { defaults.removePersistentDomain(forName: name) }
        let store = SettingsStore(defaults: defaults)

        store.setIslandModuleEnabled(false, id: .timer)
        store.setIslandModuleEnabled(false, id: .shelf)

        XCTAssertFalse(defaults.bool(forKey: "OpenYoink.islandTimerEnabled"))
        XCTAssertFalse(defaults.bool(forKey: "OpenYoink.islandShelfEnabled"))
    }

    func testLoadingPrimaryConfigurationRefreshesLegacyShadowKeys() throws {
        let (defaults, name) = try makeSuite()
        defer { defaults.removePersistentDomain(forName: name) }
        let configuration = IslandModuleConfiguration(
            enabledModuleIDs: [.folders, .system], pinnedModuleIDs: [.folders]
        )
        defaults.set(try JSONEncoder().encode(configuration),
                     forKey: "OpenYoink.islandModuleConfiguration")
        defaults.set(true, forKey: "OpenYoink.islandTimerEnabled")
        defaults.set(true, forKey: "OpenYoink.islandShelfEnabled")

        _ = SettingsStore(defaults: defaults)

        XCTAssertFalse(defaults.bool(forKey: "OpenYoink.islandTimerEnabled"))
        XCTAssertFalse(defaults.bool(forKey: "OpenYoink.islandShelfEnabled"))
    }

    func testCorruptModuleConfigurationIsBackedUpWithoutBeingOverwritten() throws {
        let (defaults, name) = try makeSuite()
        defer { defaults.removePersistentDomain(forName: name) }
        let corrupt = Data([0x00, 0xCA, 0xFE])
        defaults.set(corrupt, forKey: "OpenYoink.islandModuleConfiguration")

        let store = SettingsStore(defaults: defaults)

        XCTAssertFalse(store.islandModuleConfiguration.enabledModuleIDs.isEmpty)
        XCTAssertEqual(defaults.data(forKey: "OpenYoink.islandModuleConfiguration"), corrupt)
        XCTAssertEqual(defaults.data(forKey: "OpenYoink.islandModuleConfigurationCorruptBackup"),
                       corrupt)
    }

    func testIslandPlacementPreservesLastClassicPosition() throws {
        let (defaults, name) = try makeSuite()
        defer { defaults.removePersistentDomain(forName: name) }

        let store = SettingsStore(defaults: defaults)
        store.shelfPosition = .left
        store.shelfPlacement = .island
        XCTAssertEqual(store.shelfPresentationMode, .island)
        XCTAssertEqual(store.shelfPosition, .left)

        store.shelfPlacement = .right
        XCTAssertEqual(store.shelfPresentationMode, .classic)
        XCTAssertEqual(store.shelfPosition, .right)
    }

    func testIslandSettingsPersistAcrossInstances() throws {
        let (defaults, name) = try makeSuite()
        defer { defaults.removePersistentDomain(forName: name) }

        let store = SettingsStore(defaults: defaults)
        store.shelfPlacement = .island
        store.islandDisplayTarget = .display("display-uuid")
        store.islandHoverRevealEnabled = false
        store.islandHoverRevealDelay = 0.0
        store.islandHoverCollapseDelay = 0.4
        store.islandDragApproachEnabled = false
        store.islandTimerEnabled = false

        let reloaded = SettingsStore(defaults: defaults)
        XCTAssertEqual(reloaded.shelfPresentationMode, .island)
        XCTAssertEqual(reloaded.islandDisplayTarget, .display("display-uuid"))
        XCTAssertFalse(reloaded.islandHoverRevealEnabled)
        XCTAssertEqual(reloaded.islandHoverRevealDelay, 0.0)
        XCTAssertEqual(reloaded.islandHoverCollapseDelay, 0.4)
        XCTAssertFalse(reloaded.islandDragApproachEnabled)
        XCTAssertFalse(reloaded.islandTimerEnabled)

        reloaded.islandHoverRevealDelay = 99
        XCTAssertEqual(reloaded.islandHoverRevealDelay, 1.0)
        reloaded.islandHoverRevealDelay = -1
        XCTAssertEqual(reloaded.islandHoverRevealDelay, 0.0)
        reloaded.islandHoverCollapseDelay = -0.5
        XCTAssertEqual(reloaded.islandHoverCollapseDelay, 0.0)
        reloaded.islandHoverCollapseDelay = 10
        XCTAssertEqual(reloaded.islandHoverCollapseDelay, 0.5)
        XCTAssertEqual(SettingsStore.normalizedIslandHoverRevealDelay(.nan), 0.3)
        XCTAssertEqual(SettingsStore.normalizedIslandHoverCollapseDelay(.infinity), 0.2)
    }

    func testIslandDisplayTargetCanSwitchBackToAutomatic() throws {
        let (defaults, name) = try makeSuite()
        defer { defaults.removePersistentDomain(forName: name) }

        let store = SettingsStore(defaults: defaults)
        store.islandDisplayTarget = .display("external-display")
        XCTAssertEqual(SettingsStore(defaults: defaults).islandDisplayTarget,
                       .display("external-display"))

        store.islandDisplayTarget = .automatic
        XCTAssertEqual(SettingsStore(defaults: defaults).islandDisplayTarget,
                       .automatic)
    }

    func testSideShelfAndIslandPersistIndependently() throws {
        let (defaults, name) = try makeSuite()
        defer { defaults.removePersistentDomain(forName: name) }

        let store = SettingsStore(defaults: defaults)
        store.classicShelfEnabled = true
        store.islandEnabled = true
        store.islandShelfEnabled = true
        store.preferredShelfSurface = .island

        let reloaded = SettingsStore(defaults: defaults)
        XCTAssertTrue(reloaded.classicShelfEnabled)
        XCTAssertTrue(reloaded.islandEnabled)
        XCTAssertTrue(reloaded.islandShelfEnabled)
        XCTAssertEqual(reloaded.preferredShelfSurface, .island)
        XCTAssertEqual(reloaded.effectivePreferredShelfSurface, .classic)

        reloaded.islandShelfEnabled = false
        XCTAssertTrue(reloaded.classicShelfEnabled)
        XCTAssertTrue(reloaded.islandEnabled)
        XCTAssertEqual(reloaded.preferredShelfSurface, .island)
        XCTAssertEqual(reloaded.effectivePreferredShelfSurface, .classic)
    }

    func testLegacyIslandModeMigratesToIndependentSurfaceSettings() throws {
        let (defaults, name) = try makeSuite()
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set("island", forKey: "OpenYoink.shelfPresentationMode")

        let store = SettingsStore(defaults: defaults)
        XCTAssertFalse(store.classicShelfEnabled)
        XCTAssertTrue(store.islandEnabled)
        XCTAssertTrue(store.islandShelfEnabled)
        XCTAssertEqual(store.preferredShelfSurface, .island)
        XCTAssertEqual(store.effectivePreferredShelfSurface, .island)

        let reloaded = SettingsStore(defaults: defaults)
        XCTAssertFalse(reloaded.classicShelfEnabled)
        XCTAssertTrue(reloaded.islandEnabled)
        XCTAssertTrue(reloaded.islandShelfEnabled)
        XCTAssertEqual(reloaded.preferredShelfSurface, .island)
    }

    func testExistingClassicUserDoesNotInheritFreshInstallIslandDefault() throws {
        let (defaults, name) = try makeSuite()
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(1, forKey: "OpenYoink.onboardingVersion")

        let store = SettingsStore(defaults: defaults)

        XCTAssertTrue(store.classicShelfEnabled)
        XCTAssertFalse(store.islandEnabled)
        XCTAssertEqual(store.preferredShelfSurface, .classic)
    }

    func testEffectivePreferredSurfaceFallsBackWithoutOverwritingPreference() throws {
        let (defaults, name) = try makeSuite()
        defer { defaults.removePersistentDomain(forName: name) }

        let store = SettingsStore(defaults: defaults)
        store.classicShelfEnabled = true
        store.islandEnabled = true
        store.islandShelfEnabled = true
        store.preferredShelfSurface = .island
        XCTAssertEqual(store.effectivePreferredShelfSurface, .classic)

        store.islandEnabled = false
        XCTAssertEqual(store.effectivePreferredShelfSurface, .classic)
        XCTAssertEqual(store.preferredShelfSurface, .island)

        store.classicShelfEnabled = false
        XCTAssertNil(store.effectivePreferredShelfSurface)

        store.islandEnabled = true
        XCTAssertEqual(store.effectivePreferredShelfSurface, .island)
    }

    // MARK: - Custom shelf frame

    func testCustomShelfFrame_defaultsToNil() throws {
        let (defaults, name) = try makeSuite()
        defer { defaults.removePersistentDomain(forName: name) }

        XCTAssertNil(SettingsStore(defaults: defaults).customShelfFrame)
    }

    func testCustomShelfFrame_persistsAcrossInstances() throws {
        let (defaults, name) = try makeSuite()
        defer { defaults.removePersistentDomain(forName: name) }

        let store = SettingsStore(defaults: defaults)
        let frame = CGRect(x: 120, y: 240, width: 360, height: 800)
        store.customShelfFrame = frame

        XCTAssertEqual(SettingsStore(defaults: defaults).customShelfFrame, frame)
    }

    func testCustomShelfFrame_clearedRemovesPersistedValue() throws {
        let (defaults, name) = try makeSuite()
        defer { defaults.removePersistentDomain(forName: name) }

        let store = SettingsStore(defaults: defaults)
        store.customShelfFrame = CGRect(x: 0, y: 0, width: 320, height: 600)
        store.customShelfFrame = nil

        XCTAssertNil(SettingsStore(defaults: defaults).customShelfFrame)
    }

    func testCustomShelfFrame_corruptDataFallsBackToNil() throws {
        let (defaults, name) = try makeSuite()
        defer { defaults.removePersistentDomain(forName: name) }

        defaults.set(Data([0x00, 0x01]), forKey: "OpenYoink.customShelfFrame")
        XCTAssertNil(SettingsStore(defaults: defaults).customShelfFrame)
    }

    func testShelfPosition_customPersistsAcrossInstances() throws {
        let (defaults, name) = try makeSuite()
        defer { defaults.removePersistentDomain(forName: name) }

        let store = SettingsStore(defaults: defaults)
        store.shelfPosition = .custom

        XCTAssertEqual(SettingsStore(defaults: defaults).shelfPosition, .custom)
    }

    // MARK: - Clearable hot key shortcut

    func testHotKeyShortcut_absentKeyFallsBackToDefault() throws {
        let (defaults, name) = try makeSuite()
        defer { defaults.removePersistentDomain(forName: name) }

        XCTAssertEqual(SettingsStore(defaults: defaults).hotKeyShortcut, .default)
    }

    func testHotKeyShortcut_clearedStateSurvivesReload() throws {
        let (defaults, name) = try makeSuite()
        defer { defaults.removePersistentDomain(forName: name) }

        let store = SettingsStore(defaults: defaults)
        store.hotKeyShortcut = nil

        // "Clear" must persist as an explicit state (JSON null), not fall back to
        // the default shortcut.
        let reloaded = SettingsStore(defaults: defaults)
        XCTAssertNil(reloaded.hotKeyShortcut)
    }

    func testHotKeyShortcut_recordingAfterClearRoundTrips() throws {
        let (defaults, name) = try makeSuite()
        defer { defaults.removePersistentDomain(forName: name) }

        let store = SettingsStore(defaults: defaults)
        store.hotKeyShortcut = nil
        store.hotKeyShortcut = SettingsStore.HotKeyShortcut(
            keyCode: 8, command: true, shift: false, option: true, control: false
        )

        let reloaded = SettingsStore(defaults: defaults)
        XCTAssertEqual(reloaded.hotKeyShortcut,
                       SettingsStore.HotKeyShortcut(keyCode: 8, command: true,
                                                    shift: false, option: true, control: false))
    }

    // MARK: - EdgeTab settings

    func testEdgeTabSettings_defaults() throws {
        let (defaults, name) = try makeSuite()
        defer { defaults.removePersistentDomain(forName: name) }

        let store = SettingsStore(defaults: defaults)
        // Centered by default (the old look); the tab is on by default.
        XCTAssertEqual(store.shelfEdgeOffset, 0.5)
        XCTAssertTrue(store.edgeTabEnabled)
    }

    func testEdgeTabSettings_persistAcrossInstances() throws {
        let (defaults, name) = try makeSuite()
        defer { defaults.removePersistentDomain(forName: name) }

        let store = SettingsStore(defaults: defaults)
        store.shelfEdgeOffset = 0.2
        store.edgeTabEnabled = false

        let reloaded = SettingsStore(defaults: defaults)
        XCTAssertEqual(reloaded.shelfEdgeOffset, 0.2)
        XCTAssertFalse(reloaded.edgeTabEnabled)
    }

    // MARK: - Ignore list editing

    func testAddIgnoredApp_appendsNewBundleID() throws {
        let (defaults, name) = try makeSuite()
        defer { defaults.removePersistentDomain(forName: name) }

        let store = SettingsStore(defaults: defaults)
        store.addIgnoredApp(bundleID: "com.apple.safari")
        store.addIgnoredApp(bundleID: "com.google.Chrome")

        XCTAssertEqual(store.ignoredAppBundleIDs, ["com.apple.safari", "com.google.Chrome"])
    }

    func testAddIgnoredApp_dedupesCaseInsensitively() throws {
        let (defaults, name) = try makeSuite()
        defer { defaults.removePersistentDomain(forName: name) }

        let store = SettingsStore(defaults: defaults)
        store.addIgnoredApp(bundleID: "com.apple.safari")
        store.addIgnoredApp(bundleID: "COM.APPLE.SAFARI")

        XCTAssertEqual(store.ignoredAppBundleIDs, ["com.apple.safari"])
    }

    func testAddIgnoredApp_trimsWhitespaceAndRejectsEmpty() throws {
        let (defaults, name) = try makeSuite()
        defer { defaults.removePersistentDomain(forName: name) }

        let store = SettingsStore(defaults: defaults)
        store.addIgnoredApp(bundleID: "  com.apple.safari  ")
        store.addIgnoredApp(bundleID: "   ")
        store.addIgnoredApp(bundleID: "")

        XCTAssertEqual(store.ignoredAppBundleIDs, ["com.apple.safari"])
    }

    func testRemoveIgnoredApps_removesExactlyTheGivenIDs() throws {
        let (defaults, name) = try makeSuite()
        defer { defaults.removePersistentDomain(forName: name) }

        let store = SettingsStore(defaults: defaults)
        store.ignoredAppBundleIDs = ["com.apple.safari", "com.google.Chrome", "com.apple.mail"]
        store.removeIgnoredApps(bundleIDs: ["com.google.Chrome"])
        XCTAssertEqual(store.ignoredAppBundleIDs, ["com.apple.safari", "com.apple.mail"])

        store.removeIgnoredApps(bundleIDs: [])
        XCTAssertEqual(store.ignoredAppBundleIDs, ["com.apple.safari", "com.apple.mail"])
    }

    func testIgnoreListEdits_persistAcrossInstances() throws {
        let (defaults, name) = try makeSuite()
        defer { defaults.removePersistentDomain(forName: name) }

        let store = SettingsStore(defaults: defaults)
        store.addIgnoredApp(bundleID: "com.apple.safari")
        store.addIgnoredApp(bundleID: "com.apple.mail")
        store.removeIgnoredApps(bundleIDs: ["com.apple.safari"])

        XCTAssertEqual(SettingsStore(defaults: defaults).ignoredAppBundleIDs, ["com.apple.mail"])
    }

    func testIslandDragRevealInputReflectsEnabledDropTargets() throws {
        let (defaults, name) = try makeSuite()
        defer { defaults.removePersistentDomain(forName: name) }

        let store = SettingsStore(defaults: defaults)
        store.islandEnabled = true
        store.islandDragApproachEnabled = true
        store.dragAutoAppearMode = .off
        store.islandShelfEnabled = false
        store.setIslandModuleEnabled(true, id: .folders)

        XCTAssertEqual(
            store.islandDragRevealInput,
            IslandDragRevealPolicy.Input(
                islandEnabled: true,
                shelfEnabled: false,
                foldersEnabled: true,
                dragApproachEnabled: true
            )
        )
        XCTAssertTrue(IslandDragRevealPolicy.shouldMonitorDragApproach(store.islandDragRevealInput))

        store.setIslandModuleEnabled(false, id: .folders)
        XCTAssertFalse(store.islandDragRevealInput.foldersEnabled)
        XCTAssertFalse(IslandDragRevealPolicy.shouldMonitorDragApproach(store.islandDragRevealInput))
    }

    func testClassicHoverRevealAndCollapseSettingsClampAndPersist() throws {
        let (defaults, name) = try makeSuite()
        defer { defaults.removePersistentDomain(forName: name) }

        let store = SettingsStore(defaults: defaults)
        XCTAssertTrue(store.classicHoverRevealEnabled)
        XCTAssertTrue(store.classicHoverCollapseEnabled)
        XCTAssertEqual(store.classicHoverRevealDelay, SettingsStore.defaultClassicHoverRevealDelay, accuracy: 0.001)
        XCTAssertEqual(store.classicHoverCollapseDelay, SettingsStore.defaultClassicHoverCollapseDelay, accuracy: 0.001)

        store.classicHoverRevealEnabled = false
        store.classicHoverCollapseEnabled = false
        store.classicHoverRevealDelay = 5.0
        store.classicHoverCollapseDelay = 3.0

        XCTAssertEqual(store.classicHoverRevealDelay, 1.0, accuracy: 0.001)
        XCTAssertEqual(store.classicHoverCollapseDelay, 0.5, accuracy: 0.001)

        let reloaded = SettingsStore(defaults: defaults)
        XCTAssertFalse(reloaded.classicHoverRevealEnabled)
        XCTAssertFalse(reloaded.classicHoverCollapseEnabled)
        XCTAssertEqual(reloaded.classicHoverRevealDelay, 1.0, accuracy: 0.001)
        XCTAssertEqual(reloaded.classicHoverCollapseDelay, 0.5, accuracy: 0.001)

        store.classicHoverRevealDelay = -1.0
        store.classicHoverCollapseDelay = .nan
        XCTAssertEqual(store.classicHoverRevealDelay, 0.0, accuracy: 0.001)
        XCTAssertEqual(store.classicHoverCollapseDelay, SettingsStore.defaultClassicHoverCollapseDelay, accuracy: 0.001)
    }
}
