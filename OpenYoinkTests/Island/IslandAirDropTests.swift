import AppKit
import XCTest
@testable import OpenYoink

@MainActor
final class IslandAirDropTests: XCTestCase {
    func testAirDropTakesPriorityOverFoldersAndShelfAndResetsTargets() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let bookmarks = BookmarkService(usesSecurityScopedBookmarks: false)
        let favorites = FavoriteFoldersStore(
            persistence: FavoriteFoldersPersistenceController(directoryURL: directory),
            bookmarkService: bookmarks
        )
        let folders = FavoriteFolderDropCoordinator(folders: favorites, bookmarks: bookmarks)
        let airDrop = IslandAirDropCoordinator(bookmarks: bookmarks)
        airDrop.frame = CGRect(x: 14, y: 140, width: 300, height: 52)
        folders.addFrame = CGRect(x: 14, y: 20, width: 300, height: 172)
        let override = airDrop.makeDropOverride(
            folders: folders, isDashboardActive: { true }, showsAirDropBar: { true },
            hasFolders: { true }, hasShelf: { true }
        )

        let store = ShelfStore()
        let notices = ShelfNoticeModel()
        let importer = DropImportCoordinator(
            bookmarkService: bookmarks,
            tempFileService: TempFileService(directoryURL: directory),
            noticeCenter: notices
        )
        let shelfTarget = DropTargetState()
        let container = DragContainerView(
            store: store, dropHandler: ShelfDropHandler(store: store, coordinator: importer, notices: notices),
            dropTargetState: shelfTarget, gridGeometry: ShelfGridGeometry(), dropOverride: override,
            contentViewController: NSViewController()
        )
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        XCTAssertTrue(pasteboard.writeObjects([directory as NSURL]))

        func evaluate(_ point: CGPoint) -> NSDragOperation {
            container.evaluateDropOperation(context: .init(
                pasteboard: pasteboard, location: point, isInternal: false, internalItems: nil
            ))
        }

        XCTAssertEqual(evaluate(CGPoint(x: 100, y: 80)), .copy)
        XCTAssertEqual(folders.target, .addFavorite)
        XCTAssertFalse(airDrop.isTargeted)
        XCTAssertFalse(shelfTarget.isTargeted)

        XCTAssertEqual(evaluate(CGPoint(x: 100, y: 193)), .copy)
        XCTAssertTrue(shelfTarget.isTargeted)
        XCTAssertNil(folders.target)

        XCTAssertEqual(evaluate(CGPoint(x: 100, y: 141)), .copy)
        XCTAssertTrue(airDrop.isTargeted)
        XCTAssertNil(folders.target)
        XCTAssertFalse(shelfTarget.isTargeted)

        XCTAssertEqual(evaluate(CGPoint(x: 13, y: 141)), .copy)
        XCTAssertFalse(airDrop.isTargeted)
        XCTAssertTrue(shelfTarget.isTargeted)
        _ = evaluate(CGPoint(x: 100, y: 141))
        container.draggingExited(nil)
        XCTAssertFalse(airDrop.isTargeted)
        XCTAssertNil(folders.target)
        XCTAssertFalse(shelfTarget.isTargeted)
    }

    func testDropBarRequiresVisibilityAndAnExistingFileForInternalDrags() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("image.png")
        try Data().write(to: file)
        let bookmarks = BookmarkService(usesSecurityScopedBookmarks: false)
        let folderStore = FavoriteFoldersStore(
            persistence: FavoriteFoldersPersistenceController(directoryURL: directory),
            bookmarkService: bookmarks
        )
        let folders = FavoriteFolderDropCoordinator(folders: folderStore, bookmarks: bookmarks)
        let airDrop = IslandAirDropCoordinator(bookmarks: bookmarks)
        airDrop.frame = CGRect(x: 14, y: 140, width: 300, height: 52)
        var visible = false
        let override = airDrop.makeDropOverride(
            folders: folders, isDashboardActive: { true }, showsAirDropBar: { visible },
            hasFolders: { false }, hasShelf: { false }
        )
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let image = ShelfItem(kind: .image, bookmark: try bookmarks.createBookmark(for: file), displayName: "image")
        let missing = ShelfItem(kind: .file, path: file.path + ".missing", displayName: "missing")
        let text = ShelfItem(kind: .text, displayName: "text", text: "Only text")
        var offline = image
        offline.availability = .externalFileOffline

        func accepts(_ items: [ShelfItem]) -> Bool {
            override.canHandle(.init(pasteboard: pasteboard,
                                     location: CGPoint(x: 100, y: 156), isInternal: true, internalItems: items))
        }
        XCTAssertFalse(accepts([image]))
        visible = true
        XCTAssertTrue(accepts([text, image]))
        XCTAssertTrue(airDrop.isTargeted)
        XCTAssertFalse(accepts([missing, offline, text]))
        XCTAssertFalse(airDrop.isTargeted)
    }

    func testURLValidationKeepsLocalFilesAndFoldersInOrder() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("note.txt")
        try Data("test".utf8).write(to: file)
        let missing = directory.appendingPathComponent("missing")
        let remoteFile = try XCTUnwrap(URL(string: "file://remote.example" + file.path))
        let website = try XCTUnwrap(URL(string: "https://example.com/note.txt"))
        let airDrop = IslandAirDropCoordinator(bookmarks: BookmarkService(usesSecurityScopedBookmarks: false))

        XCTAssertEqual(airDrop.filesForSharing([website, file, missing, remoteFile, directory, file]).urls,
                       [file, directory])
    }

    func testAcceptedIslandOverrideKeepsDraggedItemWithAutoRemoveEnabled() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let item = ShelfItem(kind: .file, path: directory.appendingPathComponent("note.txt").path, displayName: "note")
        let store = ShelfStore(items: [item])
        let suite = "IslandAirDropTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults)
        settings.dragOutRemovalPolicy = .remove
        let source = DragSessionController(contents: .init(items: [item], topLevelIDs: [item.id]),
                                           store: store, settings: settings,
                                           recents: RecentItemsService(directoryURL: directory))
        source.acceptedByIslandOverride = true
        source.completeDrag(operation: .copy)
        XCTAssertEqual(store.items, [item])
    }

    func testAirDropHandoffDoesNotPermanentlyLockWhenDelegateNeverCompletes() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("report.pdf")
        try Data("pdf".utf8).write(to: file)

        let bookmarks = BookmarkService(usesSecurityScopedBookmarks: false)
        let folderStore = FavoriteFoldersStore(
            persistence: FavoriteFoldersPersistenceController(directoryURL: directory),
            bookmarkService: bookmarks
        )
        let folders = FavoriteFolderDropCoordinator(folders: folderStore, bookmarks: bookmarks)
        let airDrop = IslandAirDropCoordinator(bookmarks: bookmarks)
        airDrop.frame = CGRect(x: 14, y: 140, width: 300, height: 52)

        var willScheduleCount = 0
        var prepareCount = 0
        var performedServices: [NSSharingService] = []
        airDrop.willScheduleShare = { willScheduleCount += 1 }
        airDrop.prepareToShare = { prepareCount += 1 }
        airDrop.shareServiceFactory = {
            NSSharingService(title: "MockAirDrop", image: NSImage(), alternateImage: nil) {
                // Intentionally never fires NSSharingServiceDelegate callbacks
                // (simulating user closing standalone AirDrop window).
            }
        }

        let override = airDrop.makeDropOverride(
            folders: folders, isDashboardActive: { true }, showsAirDropBar: { true },
            hasFolders: { false }, hasShelf: { false }
        )
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        XCTAssertTrue(pasteboard.writeObjects([file as NSURL]))
        let context = DragContainerDropContext(
            pasteboard: pasteboard,
            location: CGPoint(x: 100, y: 156),
            isInternal: false,
            internalItems: nil
        )

        XCTAssertTrue(override.canHandle(context))
        // Override factory right before perform to capture created service instances.
        airDrop.shareServiceFactory = {
            var created: NSSharingService!
            created = NSSharingService(title: "MockAirDrop", image: NSImage(), alternateImage: nil) {
                performedServices.append(created)
            }
            return created
        }
        XCTAssertTrue(override.perform(context))
        // willScheduleShare must fire synchronously before perform returns.
        XCTAssertEqual(willScheduleCount, 1)
        XCTAssertTrue(airDrop.isShareDispatchPending)
        // Duplicate drop during the 2-tick collapse handoff is rejected cleanly.
        XCTAssertFalse(override.canHandle(context))

        // Pump two main-queue hops so prepareToShare + performShare execute.
        await Task.yield()
        try await Task.sleep(for: .milliseconds(30))

        XCTAssertEqual(prepareCount, 1)
        XCTAssertEqual(performedServices.count, 1)
        XCTAssertFalse(airDrop.isShareDispatchPending)
        XCTAssertEqual(airDrop.retainedActiveShareCount, 1)

        // Even though the first session never called didShareItems / didFailToShareItems,
        // a second AirDrop invocation must NOT be wedged!
        XCTAssertTrue(override.canHandle(context))
        XCTAssertTrue(override.perform(context))
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(performedServices.count, 2)
        XCTAssertEqual(airDrop.retainedActiveShareCount, 2)

        // Delivering delegate completion releases the corresponding share slot.
        airDrop.sharingService(performedServices[0], didShareItems: [file as NSURL])
        XCTAssertEqual(airDrop.retainedActiveShareCount, 1)
    }

    private func makeDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}
