import AppKit
import XCTest
@testable import OpenYoink

@MainActor
final class ShelfKeyboardNavigationTests: XCTestCase {
    func testNavigatorMovesAcrossRowsAndClampsAtEdges() {
        XCTAssertEqual(ShelfKeyboardNavigator.destinationIndex(
            currentIndex: 4, itemCount: 8, columnCount: 3, direction: .left), 3)
        XCTAssertEqual(ShelfKeyboardNavigator.destinationIndex(
            currentIndex: 4, itemCount: 8, columnCount: 3, direction: .right), 5)
        XCTAssertEqual(ShelfKeyboardNavigator.destinationIndex(
            currentIndex: 4, itemCount: 8, columnCount: 3, direction: .up), 1)
        XCTAssertEqual(ShelfKeyboardNavigator.destinationIndex(
            currentIndex: 4, itemCount: 8, columnCount: 3, direction: .down), 7)
        XCTAssertEqual(ShelfKeyboardNavigator.destinationIndex(
            currentIndex: 0, itemCount: 8, columnCount: 3, direction: .left), 0)
        XCTAssertEqual(ShelfKeyboardNavigator.destinationIndex(
            currentIndex: 7, itemCount: 8, columnCount: 3, direction: .down), 7)
    }

    func testFocusAndSelectionAreIndependentWhenEnteringAndLeavingStack() {
        let children = [
            ShelfItem(kind: .text, displayName: "a", text: "a"),
            ShelfItem(kind: .text, displayName: "b", text: "b")
        ]
        let stack = ShelfItem(kind: .stack, displayName: "Stack", children: children)
        let interaction = ShelfInteractionState()
        interaction.focusedItemID = stack.id
        interaction.childSelection = [children[1].id]

        interaction.enterStack(stack)

        XCTAssertEqual(interaction.expandedStackID, stack.id)
        XCTAssertEqual(interaction.focusedItemID, children[0].id)
        XCTAssertTrue(interaction.childSelection.isEmpty)

        interaction.childSelection = [children[1].id]
        interaction.exitStack()
        XCTAssertEqual(interaction.focusedItemID, stack.id)
        XCTAssertNil(interaction.expandedStackID)
        XCTAssertTrue(interaction.childSelection.isEmpty)
    }

    func testAirDropBarKeepsQuickActionsDuringInternalDragOut() {
        let interaction = ShelfInteractionState()
        let items = [ShelfItem(kind: .text, displayName: "Note", text: "Body")]

        XCTAssertTrue(interaction.showsTopLevelQuickActions(for: items, isDropTargeted: false))
        XCTAssertFalse(interaction.showsTopLevelQuickActions(
            for: items, isDropTargeted: false, showsAirDropBar: true
        ))
        XCTAssertTrue(interaction.showsTopLevelQuickActions(
            for: items, isDropTargeted: false, showsAirDropBar: true, isDraggingOut: true
        ))
        XCTAssertTrue(interaction.showsTopLevelQuickActions(
            for: items, isDropTargeted: true, showsAirDropBar: true, isDraggingOut: true
        ))
    }

    func testNormalizeDropsOnlyInvalidFocusAndChildSelection() {
        let child = ShelfItem(kind: .text, displayName: "a", text: "a")
        let stack = ShelfItem(kind: .stack, displayName: "Stack", children: [child])
        let interaction = ShelfInteractionState()
        interaction.enterStack(stack)
        interaction.childSelection = [child.id, UUID()]

        interaction.normalize(for: [stack])

        XCTAssertEqual(interaction.focusedItemID, child.id)
        XCTAssertEqual(interaction.childSelection, [child.id])

        interaction.normalize(for: [])
        XCTAssertNil(interaction.expandedStackID)
        XCTAssertNil(interaction.focusedItemID)
        XCTAssertTrue(interaction.childSelection.isEmpty)
    }

    func testKeyboardRouterSpaceInFavoriteFoldersAndShelfAndReturnCollapse() throws {
        let suiteName = "OpenYoink.ShelfKeyboardRouterTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("OpenYoink-RouterTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let settings = SettingsStore(defaults: defaults)
        let note = ShelfItem(kind: .text, displayName: "Note", text: "body")
        let stack = ShelfItem(kind: .stack, displayName: "Stack", children: [note])
        let store = ShelfStore(items: [note, stack])
        let interaction = ShelfInteractionState()
        interaction.focusedItemID = note.id

        let bookmarks = BookmarkService()
        defer { bookmarks.stopAccessingAll() }
        let tempFiles = TempFileService()
        let notices = ShelfNoticeModel()
        let favorites = FavoriteFoldersStore(bookmarkService: bookmarks)
        _ = favorites.addFolders([tempDir])
        favorites.select(favorites.items[0].id)

        let panelSpy = QuickLookPanelSpy()
        var clock = ContinuousClock.now
        let quickLook = QuickLookCoordinator(
            store: store,
            bookmarkService: bookmarks,
            tempFileService: tempFiles,
            panelProvider: { panelSpy },
            now: { clock }
        )

        var classicHideCount = 0
        var islandCollapseCount = 0
        var openShouldSucceed = true
        let router = ShelfKeyboardRouter(
            settings: settings,
            store: store,
            interaction: interaction,
            favoriteFoldersStore: favorites,
            bookmarkService: bookmarks,
            notices: notices,
            shelfActionRunner: ShelfActionRunner(bookmarkService: bookmarks, notices: notices),
            itemRecoveryController: ItemRecoveryController(
                store: store, bookmarkService: bookmarks, notices: notices, openStorageRecovery: {}
            ),
            quickLookCoordinator: quickLook,
            tempFileService: tempFiles,
            hideShelf: { _ in classicHideCount += 1 },
            collapseIsland: { _ in islandCollapseCount += 1 },
            withUserRemoval: { $0() },
            openItem: { _, _, _ in openShouldSucceed }
        )

        let window = ShelfPanel(
            contentRect: NSRect(x: 0, y: 0, width: 300, height: 300),
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: false
        )

        let repeatSpace = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, characters: " ", charactersIgnoringModifiers: " ",
            isARepeat: true, keyCode: 49
        ))
        let space = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, characters: " ", charactersIgnoringModifiers: " ",
            isARepeat: false, keyCode: 49
        ))
        let enter = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
            isARepeat: false, keyCode: 36
        ))

        // Repeat Space is swallowed in Quick Access without opening Quick Look.
        XCTAssertTrue(router.handle(repeatSpace, in: window, isIsland: true, module: .folders))
        XCTAssertFalse(quickLook.isPreviewing)

        // Plain Space in Quick Access opens Quick Look with .island origin and .favoriteFolders kind.
        XCTAssertTrue(router.handle(space, in: window, isIsland: true, module: .folders))
        XCTAssertTrue(quickLook.isPreviewing)
        XCTAssertEqual(quickLook.activeOrigin, .island)
        XCTAssertEqual(quickLook.activeKind, .favoriteFolders)

        // Pressing Space again dismisses; immediate bounce inside cooldown does not reopen.
        XCTAssertTrue(router.handle(space, in: window, isIsland: true, module: .folders))
        XCTAssertFalse(quickLook.isPreviewing)
        XCTAssertTrue(router.handle(space, in: window, isIsland: true, module: .folders))
        XCTAssertFalse(quickLook.isPreviewing)

        // Shelf Space after cooldown records .classic vs .island origin and ignores repeats.
        clock += QuickLookCoordinator.reopenCooldown + .milliseconds(10)
        XCTAssertTrue(router.handle(repeatSpace, in: window, isIsland: false, module: .shelf))
        XCTAssertFalse(quickLook.isPreviewing)
        XCTAssertTrue(router.handle(space, in: window, isIsland: false, module: .shelf))
        XCTAssertEqual(quickLook.activeOrigin, .classic)
        quickLook.closeForShelfHide()

        // Return on an openable item collapses Island iff open succeeded; Classic stays open.
        XCTAssertTrue(router.handle(enter, in: window, isIsland: true, module: .shelf))
        XCTAssertEqual(islandCollapseCount, 1)

        openShouldSucceed = false
        XCTAssertTrue(router.handle(enter, in: window, isIsland: true, module: .shelf))
        XCTAssertEqual(islandCollapseCount, 1)

        openShouldSucceed = true
        XCTAssertTrue(router.handle(enter, in: window, isIsland: false, module: .shelf))
        XCTAssertEqual(classicHideCount, 0)

        // Return on a stack expands it without collapsing Island.
        interaction.focusedItemID = stack.id
        XCTAssertTrue(router.handle(enter, in: window, isIsland: true, module: .shelf))
        XCTAssertEqual(interaction.expandedStackID, stack.id)
        XCTAssertEqual(islandCollapseCount, 1)
    }

    func testKeyboardRouterCommandRRevealsInFinderForQuickAccessAndShelf() throws {
        let suiteName = "OpenYoink.ShelfKeyboardRouterRevealTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("OpenYoink-RevealTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let tempFile = tempDir.appendingPathComponent("sample.txt")
        try "hello".write(to: tempFile, atomically: true, encoding: .utf8)

        let settings = SettingsStore(defaults: defaults)
        let fileItem = ShelfItem(kind: .file, path: tempFile.path, displayName: "sample.txt")
        let store = ShelfStore(items: [fileItem])
        let interaction = ShelfInteractionState()
        interaction.focusedItemID = fileItem.id

        let bookmarks = BookmarkService()
        defer { bookmarks.stopAccessingAll() }
        let tempFiles = TempFileService()
        let notices = ShelfNoticeModel()

        var revealedFavorites: [[URL]] = []
        let favorites = FavoriteFoldersStore(
            bookmarkService: bookmarks,
            revealer: { revealedFavorites.append($0) }
        )
        _ = favorites.addFolders([tempFile])
        favorites.select(favorites.items[0].id)

        var revealedShelf: [[URL]] = []
        let runner = ShelfActionRunner(
            bookmarkService: bookmarks,
            notices: notices,
            revealFiles: { revealedShelf.append($0) }
        )
        let quickLook = QuickLookCoordinator(
            store: store,
            bookmarkService: bookmarks,
            tempFileService: tempFiles,
            panelProvider: { QuickLookPanelSpy() }
        )

        var islandCollapseCount = 0
        let router = ShelfKeyboardRouter(
            settings: settings,
            store: store,
            interaction: interaction,
            favoriteFoldersStore: favorites,
            bookmarkService: bookmarks,
            notices: notices,
            shelfActionRunner: runner,
            itemRecoveryController: ItemRecoveryController(
                store: store, bookmarkService: bookmarks, notices: notices, openStorageRecovery: {}
            ),
            quickLookCoordinator: quickLook,
            tempFileService: tempFiles,
            hideShelf: { _ in },
            collapseIsland: { _ in islandCollapseCount += 1 },
            withUserRemoval: { $0() }
        )
        let window = ShelfPanel(
            contentRect: NSRect(x: 0, y: 0, width: 300, height: 300),
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: false
        )
        let cmdR = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.command], timestamp: 0,
            windowNumber: 0, context: nil, characters: "r", charactersIgnoringModifiers: "r",
            isARepeat: false, keyCode: 15
        ))

        // Quick Access Cmd+R reveals selected favorite and collapses Island.
        XCTAssertTrue(router.handle(cmdR, in: window, isIsland: true, module: .folders))
        XCTAssertEqual(revealedFavorites.count, 1)
        XCTAssertEqual(revealedFavorites[0].first?.standardizedFileURL, tempFile.standardizedFileURL)
        XCTAssertEqual(islandCollapseCount, 1)

        // Island Shelf Cmd+R reveals focused shelf file and collapses Island.
        XCTAssertTrue(router.handle(cmdR, in: window, isIsland: true, module: .shelf))
        XCTAssertEqual(revealedShelf.count, 1)
        XCTAssertEqual(revealedShelf[0].first?.standardizedFileURL, tempFile.standardizedFileURL)
        XCTAssertEqual(islandCollapseCount, 2)

        // Classic Side Shelf Cmd+R reveals without collapsing Island.
        XCTAssertTrue(router.handle(cmdR, in: window, isIsland: false, module: .shelf))
        XCTAssertEqual(revealedShelf.count, 2)
        XCTAssertEqual(islandCollapseCount, 2)
    }
}

@MainActor
final class ClipboardControllerTests: XCTestCase {
    private let bookmarks = BookmarkService()

    override func tearDown() {
        bookmarks.stopAccessingAll()
    }

    private func makePasteboard() -> NSPasteboard {
        NSPasteboard(name: NSPasteboard.Name("OpenYoinkTests.\(UUID().uuidString)"))
    }

    private func makeFile() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("OpenYoinkClipboard-\(UUID().uuidString).txt")
        try "hello".write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    func testCopyTextAndURLWritesOnePasteboardItemPerShelfItem() throws {
        let pasteboard = makePasteboard()
        let items = [
            ShelfItem(kind: .text, displayName: "Text", text: "hello"),
            ShelfItem(kind: .url, displayName: "Example", urlString: "https://example.com")
        ]

        let result = ClipboardController.copy(items,
                                              to: pasteboard,
                                              bookmarkService: bookmarks)

        XCTAssertEqual(result, .init(copiedCount: 2, skippedCount: 0, didWrite: true))
        XCTAssertEqual(pasteboard.pasteboardItems?.count, 2)
        XCTAssertEqual(pasteboard.pasteboardItems?[0].string(forType: PasteboardTypes.plainText),
                       "hello")
        XCTAssertEqual(pasteboard.pasteboardItems?[1].string(forType: PasteboardTypes.url),
                       "https://example.com")
    }

    func testCopyFileUsesNativeFileURLRepresentation() throws {
        let pasteboard = makePasteboard()
        let url = try makeFile()
        defer { try? FileManager.default.removeItem(at: url) }
        let item = ShelfItem(kind: .file, path: url.path, displayName: url.lastPathComponent)

        let result = ClipboardController.copy([item],
                                              to: pasteboard,
                                              bookmarkService: bookmarks)

        XCTAssertTrue(result.didWrite)
        XCTAssertEqual(result.copiedCount, 1)
        let copied = pasteboard.readObjects(forClasses: [NSURL.self])?.first as? URL
        XCTAssertEqual(copied?.standardizedFileURL, url.standardizedFileURL)
    }

    func testUnavailableOnlySelectionDoesNotDestroyExistingClipboard() {
        let pasteboard = makePasteboard()
        pasteboard.clearContents()
        pasteboard.setString("keep", forType: PasteboardTypes.plainText)
        var item = ShelfItem(kind: .file, path: "/missing", displayName: "missing")
        item.availability = .externalFileOffline

        let result = ClipboardController.copy([item],
                                              to: pasteboard,
                                              bookmarkService: bookmarks)

        XCTAssertEqual(result, .init(copiedCount: 0, skippedCount: 1, didWrite: false))
        XCTAssertEqual(pasteboard.string(forType: PasteboardTypes.plainText), "keep")
    }

    func testCopyFlattensStackAndSkipsMalformedChildren() {
        let pasteboard = makePasteboard()
        let good = ShelfItem(kind: .text, displayName: "Good", text: "content")
        let bad = ShelfItem(kind: .text, displayName: "Bad", text: "")
        let stack = ShelfItem(kind: .stack, displayName: "Stack", children: [good, bad])

        let result = ClipboardController.copy([stack],
                                              to: pasteboard,
                                              bookmarkService: bookmarks)

        XCTAssertEqual(result, .init(copiedCount: 1, skippedCount: 1, didWrite: true))
    }
}
