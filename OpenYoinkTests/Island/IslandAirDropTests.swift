import AppKit
import XCTest
@testable import OpenYoink

@MainActor
final class IslandAirDropTests: XCTestCase {
    func testImmediateCollapseSupersedesDragAnimationOnlyForCurrentTransition() {
        let activity = IslandActivityCoordinator()
        activity.show()
        activity.collapse()
        let animated = activity.surfaceTransitionID
        activity.collapse(animated: false)
        XCTAssertFalse(activity.animatesSurfaceTransition)
        activity.completeSurfaceTransition(animated)
        XCTAssertTrue(activity.isSurfaceTransitionPending)
        activity.completeSurfaceTransition(activity.surfaceTransitionID)
        XCTAssertFalse(activity.isSurfaceTransitionPending)
        activity.show()
        XCTAssertTrue(activity.animatesSurfaceTransition)
    }

    func testDirectDropPinsSourceAndReusesServiceOutsideDragCallback() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("payload.txt")
        let data = Data("payload".utf8)
        try data.write(to: file)
        let bookmarks = BookmarkService()
        let temp = TempFileService(directoryURL: directory.appendingPathComponent("managed"))
        let airDrop = IslandAirDropCoordinator(bookmarks: bookmarks, tempFiles: temp)
        let favorites = FavoriteFoldersStore(
            persistence: FavoriteFoldersPersistenceController(directoryURL: directory), bookmarkService: bookmarks
        )
        let folders = FavoriteFolderDropCoordinator(folders: favorites, bookmarks: bookmarks)
        airDrop.frame = CGRect(x: 0, y: 0, width: 200, height: 50)
        let target = airDrop.makeDropOverride(
            folders: folders, isDashboardActive: { true }, showsAirDropBar: { true },
            hasFolders: { false }, hasShelf: { false }
        )
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        XCTAssertTrue(pasteboard.writeObjects([file as NSURL]))
        let context = DragContainerDropContext(pasteboard: pasteboard, location: CGPoint(x: 4, y: 4),
                                               isInternal: false, internalItems: nil)
        let performed = expectation(description: "AirDrop dispatched")
        var created = 0
        airDrop.shareServiceFactory = {
            created += 1
            return NSSharingService(title: "Mock", image: NSImage(), alternateImage: nil) { performed.fulfill() }
        }
        airDrop.prewarmIfNeeded()
        XCTAssertEqual(target.evaluate(context), .accepted)
        XCTAssertTrue(target.perform(context))
        XCTAssertEqual(airDrop.retainedActiveShareCount, 0)
        try FileManager.default.removeItem(at: file)
        await fulfillment(of: [performed], timeout: 2)
        XCTAssertEqual(created, 1)
        let copy = URL(fileURLWithPath: try XCTUnwrap(airDrop.protectedPaths.first))
        XCTAssertTrue(copy.isContained(in: temp.directoryURL))
        XCTAssertEqual(copy.lastPathComponent, file.lastPathComponent)
        let contents = try Data(contentsOf: copy)
        XCTAssertEqual(contents, data)
    }

    func testToolbarChecksManagedFileOffMainWithoutRecopying() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let temp = TempFileService(directoryURL: directory)
        let file = try temp.uniquePreservingFilenameURL(suggestedName: "payload.txt")
        try Data("payload".utf8).write(to: file)
        let airDrop = IslandAirDropCoordinator(
            bookmarks: BookmarkService(),
            isReadable: { _ in !Thread.isMainThread }, tempFiles: temp
        )
        let performed = expectation(description: "AirDrop dispatched")
        airDrop.alertHandler = { _ in XCTFail("Validation must run off the main thread") }
        airDrop.shareServiceFactory = {
            NSSharingService(title: "Mock", image: NSImage(), alternateImage: nil) { performed.fulfill() }
        }
        airDrop.send(items: [ShelfItem(kind: .file, path: file.path, displayName: "payload")])
        await fulfillment(of: [performed], timeout: 2)
        XCTAssertEqual(airDrop.protectedPaths, [file.standardizedFileURL.path])
    }

    func testAirDropTakesPriorityOverFoldersAndShelfAndResetsTargets() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let bookmarks = BookmarkService()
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
        let bookmarks = BookmarkService()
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

        func evaluate(_ items: [ShelfItem]) -> DragOverrideEvaluation {
            override.evaluate(.init(pasteboard: pasteboard,
                                     location: CGPoint(x: 100, y: 156), isInternal: true, internalItems: items))
        }
        XCTAssertEqual(evaluate([image]), .untargeted)
        visible = true
        XCTAssertEqual(evaluate([text, image]), .accepted)
        XCTAssertTrue(airDrop.isTargeted)
        XCTAssertEqual(evaluate([missing, offline, text]), .rejected)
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
        let airDrop = IslandAirDropCoordinator(bookmarks: BookmarkService())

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

        let bookmarks = BookmarkService()
        let folderStore = FavoriteFoldersStore(
            persistence: FavoriteFoldersPersistenceController(directoryURL: directory),
            bookmarkService: bookmarks
        )
        let folders = FavoriteFolderDropCoordinator(folders: folderStore, bookmarks: bookmarks)
        let airDrop = IslandAirDropCoordinator(
            bookmarks: bookmarks, tempFiles: TempFileService(directoryURL: directory)
        )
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

        XCTAssertEqual(override.evaluate(context), .accepted)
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
        // Reject a duplicate while the first share is being prepared.
        XCTAssertEqual(override.evaluate(context), .rejected)

        // Allow the background preparation and main-actor handoff to finish.
        await Task.yield()
        try await Task.sleep(for: .milliseconds(30))

        XCTAssertEqual(prepareCount, 1)
        XCTAssertEqual(performedServices.count, 1)
        XCTAssertFalse(airDrop.isShareDispatchPending)
        XCTAssertEqual(airDrop.retainedActiveShareCount, 1)

        // Even though the first session never called didShareItems / didFailToShareItems,
        // a second AirDrop invocation must NOT be wedged!
        XCTAssertEqual(override.evaluate(context), .accepted)
        XCTAssertTrue(override.perform(context))
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(performedServices.count, 2)
        XCTAssertEqual(airDrop.retainedActiveShareCount, 2)

        // Delivering delegate completion releases the corresponding share slot.
        airDrop.sharingService(performedServices[0], didShareItems: [file as NSURL])
        XCTAssertEqual(airDrop.retainedActiveShareCount, 1)
    }

    func testDeniedResolvedFileShowsPermissionDiagnosticAndRefreshesRecovery() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("private.txt")
        try Data("private".utf8).write(to: file)
        let bookmarks = BookmarkService()
        let item = ShelfItem(kind: .file, path: file.path,
                             bookmark: try bookmarks.createBookmark(for: file), displayName: "private")
        let store = ShelfStore(items: [item])
        let recovery = ItemRecoveryController(
            store: store, bookmarkService: bookmarks, notices: ShelfNoticeModel(), openStorageRecovery: {}
        )
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: file.path)
        let airDrop = IslandAirDropCoordinator(bookmarks: bookmarks)
        let alert = expectation(description: "Permission alert")
        airDrop.shareServiceFactory = {
            XCTFail("ShareKit must only receive readable files")
            return nil
        }
        airDrop.onReadAccessDenied = { recovery.refreshAll() }
        airDrop.alertHandler = { message in
            XCTAssertEqual(message, String(localized: "OpenYoink no longer has permission to read these files. Click “Authorize…” on the item or drag it from the original app again."))
            alert.fulfill()
        }

        let files = airDrop.filesForSharing(items: [item])
        XCTAssertEqual(files.skippedUnreadableCount, 1)
        XCTAssertTrue(files.urls.isEmpty)
        XCTAssertFalse(airDrop.send(files))
        await fulfillment(of: [alert], timeout: 2)

        XCTAssertEqual(store.items.first?.availability, .externalFileAccessDenied)
        XCTAssertTrue(airDrop.protectedPaths.isEmpty)
    }

    func testMixedBatchSharesReadableFilesAndReportsEverySkip() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let valid = directory.appendingPathComponent("valid.txt")
        let denied = directory.appendingPathComponent("denied.txt")
        let missing = directory.appendingPathComponent("missing.txt")
        try Data().write(to: valid)
        try Data().write(to: denied)
        let bookmarks = BookmarkService()
        let airDrop = IslandAirDropCoordinator(bookmarks: bookmarks, isReadable: { $0 != denied })
        let performed = expectation(description: "AirDrop dispatched")
        airDrop.shareServiceFactory = {
            NSSharingService(title: "MockAirDrop", image: NSImage(), alternateImage: nil) {
                performed.fulfill()
            }
        }
        let notices = ShelfNoticeModel()
        airDrop.onPartialShare = { notices.show($0) }
        var refreshCount = 0
        airDrop.onReadAccessDenied = { refreshCount += 1 }

        let files = airDrop.filesForSharing([valid, denied, missing])
        XCTAssertEqual(files.urls, [valid])
        XCTAssertEqual(files.skippedUnreadableCount, 1)
        XCTAssertEqual(files.skippedMissingOrUnsupportedCount, 1)
        XCTAssertTrue(airDrop.send(files))
        await fulfillment(of: [performed], timeout: 2)

        let count = 2
        XCTAssertEqual(notices.message, String(localized: "\(count) unavailable or unreadable items were skipped."))
        XCTAssertEqual(refreshCount, 1)
        XCTAssertEqual(airDrop.protectedPaths, [valid.standardizedFileURL.path])
    }

    func testRejectedAirDropZonePreventsImportAndInternalShelfReorder() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("denied.txt")
        try Data().write(to: file)
        let bookmarks = BookmarkService()
        let airDrop = IslandAirDropCoordinator(bookmarks: bookmarks, isReadable: { _ in false })
        airDrop.frame = CGRect(x: 14, y: 140, width: 300, height: 52)
        let favorites = FavoriteFoldersStore(
            persistence: FavoriteFoldersPersistenceController(directoryURL: directory), bookmarkService: bookmarks
        )
        let folders = FavoriteFolderDropCoordinator(folders: favorites, bookmarks: bookmarks)
        folders.addFrame = airDrop.frame
        let override = airDrop.makeDropOverride(
            folders: folders, isDashboardActive: { true }, showsAirDropBar: { true },
            hasFolders: { true }, hasShelf: { true }
        )
        let first = ShelfItem(kind: .file, path: file.path, displayName: "Denied")
        let second = ShelfItem(kind: .text, displayName: "Second", text: "Second")
        let store = ShelfStore(items: [first, second])
        let notices = ShelfNoticeModel()
        let importer = DropImportCoordinator(bookmarkService: bookmarks,
                                              tempFileService: TempFileService(directoryURL: directory))
        let target = DropTargetState()
        let container = DragContainerView(
            store: store, dropHandler: ShelfDropHandler(store: store, coordinator: importer, notices: notices),
            dropTargetState: target, gridGeometry: ShelfGridGeometry(), dropOverride: override,
            contentViewController: NSViewController()
        )
        container.frame = CGRect(x: 0, y: 0, width: 340, height: 250)
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let sender = DraggingInfo(pasteboard: pasteboard)
        sender.draggingLocation = CGPoint(x: 100, y: 94)
        let shelfPoint = CGPoint(x: 100, y: 156)
        let externalPayloads: [[NSPasteboardWriting]] = [
            ["Text only" as NSString], [file as NSURL], [file.appendingPathExtension("missing") as NSURL]
        ]
        for payload in externalPayloads {
            pasteboard.clearContents()
            XCTAssertTrue(pasteboard.writeObjects(payload))
            XCTAssertEqual(override.evaluate(.init(
                pasteboard: pasteboard, location: shelfPoint, isInternal: false, internalItems: nil
            )), .rejected)
            XCTAssertEqual(container.draggingEntered(sender), [])
            XCTAssertFalse(container.performDragOperation(sender))
            XCTAssertFalse(target.isTargeted)
            XCTAssertNil(folders.target)
            XCTAssertEqual(store.items, [first, second])
        }

        pasteboard.clearContents()
        XCTAssertTrue(pasteboard.writeObjects([file as NSURL]))
        let suite = "IslandAirDropReorder-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let source = DragSessionController(
            contents: .init(items: [first], topLevelIDs: [first.id]),
            store: store, settings: SettingsStore(defaults: defaults),
            recents: RecentItemsService(directoryURL: directory)
        )
        sender.draggingSource = source
        XCTAssertEqual(container.draggingEntered(sender), [])
        XCTAssertFalse(container.performDragOperation(sender))
        XCTAssertFalse(source.acceptedByShelfReorder)
        XCTAssertEqual(store.items, [first, second])

        // The same source still reorders through AppKit outside the AirDrop zone.
        sender.draggingLocation = CGPoint(x: 100, y: 35)
        XCTAssertEqual(container.draggingEntered(sender), .copy)
        XCTAssertTrue(container.performDragOperation(sender))
        XCTAssertEqual(store.items, [second, first])
    }

    func testOrphanedShareReleasesLeaseAndProtectedPathsWithoutAnotherSend() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let tempFiles = TempFileService(directoryURL: directory)
        let file = try tempFiles.uniquePreservingFilenameURL(suggestedName: "working-copy.pdf")
        try Data().write(to: file)
        let airDrop = IslandAirDropCoordinator(
            bookmarks: BookmarkService(),
            staleShareRetentionLimit: .milliseconds(120)
        )
        let performed = expectation(description: "Active share without delegate completion")
        airDrop.shareServiceFactory = {
            NSSharingService(title: "MockAirDrop", image: NSImage(), alternateImage: nil) {
                performed.fulfill()
            }
        }

        weak var lease: BookmarkAccessLease?
        do {
            let files = airDrop.filesForSharing([file])
            lease = files.access
            XCTAssertTrue(airDrop.send(files))
        }
        XCTAssertEqual(airDrop.protectedPaths, [file.standardizedFileURL.path])
        XCTAssertEqual(tempFiles.cleanupOrphans(keepingPaths: airDrop.protectedPaths).removedItemCount, 0)
        await fulfillment(of: [performed], timeout: 2)
        XCTAssertEqual(airDrop.retainedActiveShareCount, 1)
        XCTAssertNotNil(lease)
        XCTAssertEqual(airDrop.protectedPaths, [file.standardizedFileURL.path])

        let deadline = ContinuousClock.now + .seconds(2)
        while !airDrop.protectedPaths.isEmpty && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(airDrop.retainedActiveShareCount, 0)
        XCTAssertTrue(airDrop.protectedPaths.isEmpty)
        XCTAssertNil(lease)
        XCTAssertEqual(tempFiles.cleanupOrphans(keepingPaths: airDrop.protectedPaths).removedItemCount, 1)
    }

    @MainActor
    private final class DraggingInfo: NSObject, NSDraggingInfo {
        let draggingPasteboard: NSPasteboard
        let draggingDestinationWindow: NSWindow? = nil
        let draggingSourceOperationMask: NSDragOperation = .copy
        var draggingLocation = NSPoint.zero
        let draggedImageLocation = NSPoint.zero
        let draggedImage: NSImage? = nil
        var draggingSource: Any?
        let draggingSequenceNumber = 1
        var draggingFormation: NSDraggingFormation = .default
        var animatesToDestination = false
        var numberOfValidItemsForDrop = 0
        let springLoadingHighlight: NSSpringLoadingHighlight = .none

        init(pasteboard: NSPasteboard) { draggingPasteboard = pasteboard }
        func slideDraggedImage(to screenPoint: NSPoint) {}
        func resetSpringLoading() {}
        func enumerateDraggingItems(
            options enumOpts: NSDraggingItemEnumerationOptions, for view: NSView?,
            classes classArray: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any],
            using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
        ) {}
    }

    private func makeDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}
