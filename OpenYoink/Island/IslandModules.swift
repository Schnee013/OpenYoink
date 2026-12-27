import SwiftUI

@MainActor
final class IslandModules {
    private let settings: SettingsStore
    let islandActivityCoordinator: IslandActivityCoordinator
    let islandModuleRegistry: IslandModuleRegistry
    let islandTimerStore: IslandTimerStore
    let systemStatusModuleStore: SystemStatusModuleStore
    let exitIPLocationService: ExitIPLocationService
    let favoriteFoldersStore: FavoriteFoldersStore
    let favoriteFolderDropCoordinator: FavoriteFolderDropCoordinator
    let airDropCoordinator: IslandAirDropCoordinator
    let islandModuleContainer: IslandModuleContainer
    let timerModuleRuntime: CallbackIslandModuleRuntime
    let favoriteFoldersModuleRuntime: CallbackIslandModuleRuntime

    init(settings: SettingsStore, bookmarkService: BookmarkService) {
        self.settings = settings
        let islandActivityCoordinator = IslandActivityCoordinator()
        let islandModuleRegistry = IslandModuleRegistry()
        let islandTimerStore = IslandTimerStore(defaults: settings.defaultsStore)
        let systemStatusModuleStore = SystemStatusModuleStore(
            isSelectedAndExpanded: {
                islandActivityCoordinator.surfaceState.isExpanded
            }
        )
        let exitIPLocationService = ExitIPLocationService()
        let favoriteFoldersStore = FavoriteFoldersStore(
            persistence: FavoriteFoldersPersistenceController(),
            bookmarkService: bookmarkService
        )
        let favoriteFolderDropCoordinator = FavoriteFolderDropCoordinator(folders: favoriteFoldersStore,
                                                                          bookmarks: bookmarkService)
        let shelfRuntime = CallbackIslandModuleRuntime(
            descriptor: islandModuleRegistry.descriptor(for: .shelf)!
        )
        let timerModuleRuntime = CallbackIslandModuleRuntime(
            descriptor: islandTimerStore.descriptor,
            start: { islandTimerStore.start() },
            stop: { islandTimerStore.stop() }
        )
        let favoriteFoldersModuleRuntime = CallbackIslandModuleRuntime(
            descriptor: islandModuleRegistry.descriptor(for: .folders)!,
            start: { favoriteFoldersStore.start() },
            stop: { favoriteFoldersStore.stop(); favoriteFolderDropCoordinator.cancelCopy() }
        )
        self.islandActivityCoordinator = islandActivityCoordinator
        self.islandModuleRegistry = islandModuleRegistry
        self.islandTimerStore = islandTimerStore
        self.systemStatusModuleStore = systemStatusModuleStore
        self.exitIPLocationService = exitIPLocationService
        self.favoriteFoldersStore = favoriteFoldersStore
        self.favoriteFolderDropCoordinator = favoriteFolderDropCoordinator
        self.airDropCoordinator = IslandAirDropCoordinator(bookmarks: bookmarkService)
        self.timerModuleRuntime = timerModuleRuntime
        self.favoriteFoldersModuleRuntime = favoriteFoldersModuleRuntime
        self.islandModuleContainer = IslandModuleContainer(
            registrations: [
                IslandModuleRegistration(
                    descriptor: shelfRuntime.descriptor,
                    runtime: shelfRuntime,
                    makeContentView: { _ in AnyView(IslandShelfModuleView()) }
                ),
                IslandModuleRegistration(
                    descriptor: favoriteFoldersModuleRuntime.descriptor,
                    runtime: favoriteFoldersModuleRuntime,
                    makeContentView: { _ in AnyView(FavoriteFoldersModuleView()) }
                ),
                IslandModuleRegistration(
                    descriptor: timerModuleRuntime.descriptor,
                    runtime: timerModuleRuntime,
                    makeContentView: { _ in AnyView(IslandModuleScrollView { IslandTimerView() }) }
                ),
                IslandModuleRegistration(
                    descriptor: systemStatusModuleStore.descriptor,
                    runtime: systemStatusModuleStore,
                    makeContentView: { _ in AnyView(IslandSystemStatusView()) }
                ),
            ],
            coordinator: islandActivityCoordinator
        )
        islandTimerStore.onActivity = { [weak self] activity in
            self?.timerModuleRuntime.replaceActivity(activity)
            if activity?.priority == .timerFinished,
               let self,
               self.settings.islandEnabled,
               self.islandModuleRegistry.isEnabled(.timer),
               self.islandActivityCoordinator.surfaceState != .pinned {
                self.islandActivityCoordinator.show(module: .timer)
            }
        }
        favoriteFolderDropCoordinator.onActivity = { [weak self] activity in
            self?.favoriteFoldersModuleRuntime.replaceActivity(activity)
        }
    }
}
