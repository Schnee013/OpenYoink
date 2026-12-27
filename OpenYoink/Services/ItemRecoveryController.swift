import AppKit
import Foundation
import SwiftUI
import UniformTypeIdentifiers

/// User-driven recovery for unavailable shelf items.
///
/// External references use NSOpenPanel and only publish the replacement after
/// a new bookmark and the complete shelf snapshot are durably written.
/// Managed copies never enter this flow; they route to Storage & Recovery.
@MainActor
final class ItemRecoveryController {
    private let store: ShelfStore
    private let bookmarkService: BookmarkService
    private let notices: ShelfNoticeModel
    private let tempFileService: TempFileService
    var onPanelWillPresent: (@MainActor () -> Void)?
    private let openStorageRecovery: @MainActor () -> Void
    private var activePanel: NSOpenPanel?

    init(store: ShelfStore,
         bookmarkService: BookmarkService,
         notices: ShelfNoticeModel,
         tempFileService: TempFileService = TempFileService(),
         openStorageRecovery: @escaping @MainActor () -> Void) {
        self.store = store
        self.bookmarkService = bookmarkService
        self.notices = notices
        self.tempFileService = tempFileService
        self.openStorageRecovery = openStorageRecovery
    }

    /// Re-evaluates paths whenever the shelf opens, so a file removed or an
    /// external disk disconnected during the current app session is reflected.
    func refreshAll() {
        for item in store.items {
            let result = ItemAvailabilityResolver.refresh(
                item,
                bookmarkService: bookmarkService
            )
            let migrated = tempFileService.migrateReadableEphemeralItems(
                in: result.item,
                bookmarkService: bookmarkService
            )
            if migrated.didMaterialize {
                if (try? store.updateRecursivelyAndPersistNow(migrated.item)) != true {
                    store.update(migrated.item)
                }
                continue
            }
            guard result.item != item else { continue }
            if result.requiresPersistence {
                store.update(result.item)
            } else {
                store.updateRuntime(result.item)
            }
        }
    }

    func recover(_ item: ShelfItem) {
        switch item.availability {
        case .available:
            return
        case .managedCopyMissing:
            openStorageRecovery()
        case .externalFileOffline, .externalFileAccessDenied:
            beginRelocation(for: item)
        }
    }

    /// Executes recovery actions that are backed by durable application state.
    /// Drag-session retries are intentionally handled by ShelfView because
    /// selecting a retained card is the only honest next step.
    func perform(_ action: RecoveryAction) {
        switch action {
        case .openStorageRecovery:
            openStorageRecovery()
        case .locateExternalFile(let itemID):
            guard let item = store.itemRecursively(withID: itemID) else { return }
            recover(item)
        case .retryByDraggingOut, .dragAgainFromSource, .dismiss:
            break
        }
    }

    private func beginRelocation(for item: ShelfItem) {
        guard activePanel == nil, !item.isCut else { return }
        let panel = NSOpenPanel()
        let needsAuthorization = item.availability == .externalFileAccessDenied
        if needsAuthorization {
            panel.title = String(localized: "Authorize File Access")
            panel.message = String(localized: "Select the original file or folder to restore access.")
            panel.prompt = String(localized: "Authorize")
        } else {
            panel.title = String(localized: "Locate Original File")
            panel.message = String(localized: "Choose the file or folder that this shelf item should reference.")
            panel.prompt = String(localized: "Reconnect")
        }
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.canChooseDirectories = item.kind == .folder
        panel.canChooseFiles = item.kind != .folder
        if item.kind == .image {
            panel.allowedContentTypes = [.image]
        }
        if let path = item.path {
            let url = URL(fileURLWithPath: path)
            panel.directoryURL = url.deletingLastPathComponent()
            if needsAuthorization {
                panel.nameFieldStringValue = url.lastPathComponent
            }
        }

        activePanel = panel
        onPanelWillPresent?()
        NSApp.activate(ignoringOtherApps: true)
        panel.begin { [weak self] response in
            Task { @MainActor in
                guard let self else { return }
                self.activePanel = nil
                guard response == .OK, let url = panel.url else { return }
                self.finishRelocation(itemID: item.id, to: url)
            }
        }
    }

    func finishRelocation(itemID: UUID, to url: URL) {
        guard let current = store.itemRecursively(withID: itemID),
              current.availability.canReconnect,
              !current.isCut else { return }
        let started = url.startAccessingSecurityScopedResource()
        defer {
            if started { url.stopAccessingSecurityScopedResource() }
        }
        var managedCopy: URL?
        var didPersist = false
        defer {
            if let managedCopy, !didPersist {
                try? tempFileService.removeMaterializedFile(at: managedCopy)
            }
        }
        do {
            managedCopy = try tempFileService.materializeTransientSource(url, hasBookmark: true)
            let destination = managedCopy ?? url
            guard FileReadAccessProbe.isReadable(at: destination) else {
                throw CocoaError(.fileReadNoPermission)
            }
            let bookmark = try bookmarkService.createBookmark(for: destination)
            guard let relocated = ItemRelocationPlanner.relocatedItem(
                from: current, to: destination, bookmark: bookmark
            ) else { return }
            didPersist = try store.updateRecursivelyAndPersistNow(relocated)
            if didPersist {
                notices.show(String(localized: "The shelf item was reconnected."))
            }
        } catch {
            notices.show(String(localized: "The file could not be reconnected. The original shelf item was kept."))
        }
    }
}

private struct ItemRecoveryControllerEnvironmentKey: EnvironmentKey {
    static let defaultValue: ItemRecoveryController? = nil
}

extension EnvironmentValues {
    var itemRecoveryController: ItemRecoveryController? {
        get { self[ItemRecoveryControllerEnvironmentKey.self] }
        set { self[ItemRecoveryControllerEnvironmentKey.self] = newValue }
    }
}
