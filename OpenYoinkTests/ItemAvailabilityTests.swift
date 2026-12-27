import XCTest
@testable import OpenYoink

final class ItemAvailabilityTests: XCTestCase {
    private let bookmarks = BookmarkService()

    override func tearDown() {
        bookmarks.stopAccessingAll()
    }

    func testMissingExternalReferenceAllowsRelocation() {
        let item = ShelfItem(kind: .file,
                             path: "/Volumes/Offline/report.pdf",
                             displayName: "report.pdf")

        let result = ItemAvailabilityResolver.refresh(
            item,
            bookmarkService: bookmarks,
            fileExists: { _ in false }
        )

        XCTAssertEqual(result.item.availability, .externalFileOffline)
        XCTAssertFalse(result.requiresPersistence)
    }

    func testMissingManagedCopyUsesRecoveryInsteadOfRelocation() {
        let item = ShelfItem(kind: .file,
                             path: "/managed/archive.zip",
                             displayName: "archive.zip",
                             isCut: true)

        let result = ItemAvailabilityResolver.refresh(
            item,
            bookmarkService: bookmarks,
            fileExists: { _ in false }
        )

        XCTAssertEqual(result.item.availability, .managedCopyMissing)
        XCTAssertNil(ItemRelocationPlanner.relocatedItem(
            from: result.item,
            to: URL(fileURLWithPath: "/tmp/replacement.zip"),
            bookmark: Data([1])
        ))
    }

    func testExistingFileClearsPreviousUnavailableState() {
        var item = ShelfItem(kind: .file,
                             path: "/Volumes/Drive/report.pdf",
                             displayName: "report.pdf")
        item.availability = .externalFileOffline

        let result = ItemAvailabilityResolver.refresh(
            item,
            bookmarkService: bookmarks,
            fileExists: { $0 == "/Volumes/Drive/report.pdf" },
            isReadable: { $0 == "/Volumes/Drive/report.pdf" }
        )

        XCTAssertEqual(result.item.availability, .available)
    }

    func testExistingResolvedBookmarkCanHaveExpiredAccess() throws {
        let bookmarks = BookmarkService()
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data("file".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let bookmark = try bookmarks.createBookmark(for: file)
        let resolved = try bookmarks.resolve(bookmark)
        let item = ShelfItem(kind: .file, path: resolved.url.path, bookmark: bookmark, displayName: "File")
        let stack = ShelfItem(kind: .stack, displayName: "Files", children: [item])

        let result = ItemAvailabilityResolver.refresh(stack, bookmarkService: bookmarks, isReadable: { _ in false })

        XCTAssertEqual(result.item.availability, .externalFileAccessDenied)
        XCTAssertEqual(result.item.children?.first?.availability, .externalFileAccessDenied)
        XCTAssertFalse(result.requiresPersistence)
    }

    func testKernelReadProbeDistinguishesAccessDeniedFromMissing() throws {
        let fileManager = FileManager.default
        let url = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data("file".utf8).write(to: url)
        defer { try? fileManager.removeItem(at: url) }
        XCTAssertEqual(FileReadAccessProbe.check(url), .readable)
        try fileManager.setAttributes([.posixPermissions: 0o000], ofItemAtPath: url.path)

        XCTAssertTrue(fileManager.fileExists(atPath: url.path))
        XCTAssertEqual(FileReadAccessProbe.check(url), .accessDenied)
        try fileManager.removeItem(at: url)
        XCTAssertEqual(FileReadAccessProbe.check(url), .missingOrUnsupported)
    }

    @MainActor
    func testReauthorizingStagedFilePersistsManagedCopy() throws {
        let fileManager = FileManager.default
        let directory = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: directory) }
        let file = directory.appendingPathComponent("staged.txt")
        let content = Data("Staged".utf8)
        try content.write(to: file)
        let bookmarks = BookmarkService()
        let temp = TempFileService(directoryURL: directory.appendingPathComponent("managed"))
        let persistence = PersistenceController(directoryURL: directory)
        var item = ShelfItem(kind: .file, path: file.path, displayName: file.lastPathComponent)
        item.availability = .externalFileAccessDenied
        let store = ShelfStore(items: [item], persistence: persistence)
        let recovery = ItemRecoveryController(
            store: store, bookmarkService: bookmarks, notices: ShelfNoticeModel(),
            tempFileService: temp, openStorageRecovery: {}
        )

        recovery.finishRelocation(itemID: item.id, to: file)

        let restored = try XCTUnwrap(store.items.first)
        let managed = try XCTUnwrap(restored.fileURL)
        let saved = try XCTUnwrap(persistence.loadResult().contents.first)
        XCTAssertTrue(managed.isContained(in: temp.directoryURL))
        XCTAssertEqual(restored.id, item.id)
        XCTAssertEqual(restored.availability, .available)
        XCTAssertEqual(saved.path, managed.path)
        XCTAssertEqual(saved.bookmark, restored.bookmark)
        try fileManager.removeItem(at: file)
        XCTAssertEqual(try Data(contentsOf: managed), content)
    }

    func testInvalidBookmarkDoesNotFallBackToUntrustedPath() {
        let item = ShelfItem(kind: .file,
                             path: "/tmp/a-path-that-must-not-be-used",
                             bookmark: Data("invalid bookmark".utf8),
                             displayName: "file")

        let result = ItemAvailabilityResolver.refresh(
            item,
            bookmarkService: bookmarks,
            fileExists: { _ in true }
        )

        XCTAssertEqual(result.item.availability, .externalFileOffline)
    }

    func testStackSurfacesStrongestChildIssue() {
        var external = ShelfItem(kind: .file, path: "/missing/a", displayName: "a")
        external.availability = .externalFileOffline
        let managed = ShelfItem(kind: .file,
                                path: "/missing/b",
                                displayName: "b",
                                isCut: true)
        let stack = ShelfItem(kind: .stack,
                              displayName: "Files",
                              children: [external, managed])

        let result = ItemAvailabilityResolver.refresh(
            stack,
            bookmarkService: bookmarks,
            fileExists: { _ in false }
        )

        XCTAssertEqual(result.item.availability, .managedCopyMissing)
        XCTAssertEqual(result.item.children?[0].availability, .externalFileOffline)
        XCTAssertEqual(result.item.children?[1].availability, .managedCopyMissing)
    }

    func testRelocationReplacesOnlyExternalReferenceFields() throws {
        var item = ShelfItem(kind: .file,
                             path: "/old/report.pdf",
                             bookmark: Data([0]),
                             displayName: "report.pdf")
        item.availability = .externalFileOffline
        let newURL = URL(fileURLWithPath: "/new/renamed.pdf")

        let relocated = try XCTUnwrap(ItemRelocationPlanner.relocatedItem(
            from: item,
            to: newURL,
            bookmark: Data([1, 2, 3])
        ))

        XCTAssertEqual(relocated.id, item.id)
        XCTAssertEqual(relocated.path, newURL.path)
        XCTAssertEqual(relocated.bookmark, Data([1, 2, 3]))
        XCTAssertEqual(relocated.displayName, "renamed.pdf")
        XCTAssertEqual(relocated.availability, .available)
    }

    func testAvailabilityIsRuntimeOnly() throws {
        var item = ShelfItem(kind: .file, path: "/missing", displayName: "missing")
        item.availability = .managedCopyMissing

        let data = try JSONEncoder().encode(item)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let decoded = try JSONDecoder().decode(ShelfItem.self, from: data)

        XCTAssertNil(object["availability"])
        XCTAssertEqual(decoded.availability, .available)
    }

    @MainActor
    func testStackParentAvailabilityRefreshesWhenChildIsReauthorized() throws {
        var child = ShelfItem(kind: .file, path: "/restricted/doc.pdf", displayName: "doc.pdf")
        child.availability = .externalFileAccessDenied
        var stack = ShelfItem(kind: .stack, displayName: "Stack", children: [child])
        stack.availability = .externalFileAccessDenied

        let store = ShelfStore(items: [stack])
        var restored = child
        restored.availability = .available
        XCTAssertTrue(try store.updateRecursivelyAndPersistNow(restored))
        XCTAssertEqual(store.items.first?.availability, .available)
    }

    @MainActor
    func testMultiSelectionDragExcludesAccessDeniedItemsFromWritersAndAutoRemoval() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let okFile = dir.appendingPathComponent("ok.txt")
        try Data("ok".utf8).write(to: okFile)
        let okItem = ShelfItem(kind: .file, path: okFile.path, displayName: "ok.txt")
        var deniedItem = ShelfItem(kind: .file, path: dir.appendingPathComponent("denied.txt").path, displayName: "denied.txt")
        deniedItem.availability = .externalFileAccessDenied

        let bookmarks = BookmarkService()
        XCTAssertTrue(DragPayloadBuilder.canMakePasteboardWriter(for: okItem))
        XCTAssertFalse(DragPayloadBuilder.canMakePasteboardWriter(for: deniedItem))
        XCTAssertNotNil(DragPayloadBuilder.makePasteboardWriter(for: okItem, bookmarkService: bookmarks))
        XCTAssertNil(DragPayloadBuilder.makePasteboardWriter(for: deniedItem, bookmarkService: bookmarks))

        let suite = "ItemAvailabilityDragTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults)
        settings.dragOutRemovalPolicy = .remove

        let store = ShelfStore(items: [okItem, deniedItem])
        let session = DragSessionController(
            contents: .init(items: [okItem, deniedItem], topLevelIDs: [okItem.id, deniedItem.id]),
            store: store,
            settings: settings,
            recents: RecentItemsService(directoryURL: dir)
        )
        session.completeDrag(operation: .copy)
        // Delivered available item is removed, while un-exported access-denied item stays on Shelf for recovery.
        XCTAssertEqual(store.items.map(\.id), [deniedItem.id])
    }
}
