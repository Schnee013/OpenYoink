import AppKit
import XCTest
@testable import OpenYoink

@MainActor
final class ShelfDropHandlerTests: XCTestCase {
    func testRedropRepairsOnlyMatchingDeniedCardAndExportsManagedCopy() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("sample.txt")
        try Data([1, 2, 3]).write(to: file)
        var denied = ShelfItem(kind: .file, path: file.path, displayName: "Sample")
        denied.availability = .externalFileAccessDenied
        var other = ShelfItem(kind: .file, path: file.path + ".other", displayName: "Sample")
        other.availability = .externalFileAccessDenied
        let stack = ShelfItem(kind: .stack, displayName: "Stack", children: [denied])
        let store = ShelfStore(items: [other, stack])
        let bookmarks = BookmarkService()
        let temp = TempFileService(directoryURL: root.appendingPathComponent("managed"))
        let coordinator = DropImportCoordinator(bookmarkService: bookmarks, tempFileService: temp)
        let handler = ShelfDropHandler(store: store, coordinator: coordinator, notices: ShelfNoticeModel())
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        XCTAssertFalse(pasteboard.defersFileReadUntilDrop)
        XCTAssertTrue(pasteboard.writeObjects([file as NSURL]))
        XCTAssertTrue(handler.performDrop(from: pasteboard, isInternal: false))
        XCTAssertEqual(store.items.map(\.id), [other.id, stack.id])
        XCTAssertEqual(store.items.first, other)
        let repaired = try XCTUnwrap(store.itemRecursively(withID: denied.id))
        XCTAssertEqual(repaired.availability, .available)
        XCTAssertEqual(store.items.last?.availability, .available)
        let copy = try XCTUnwrap(repaired.fileURL)
        XCTAssertTrue(copy.isContained(in: temp.directoryURL))
        try FileManager.default.removeItem(at: file)
        let writer = try XCTUnwrap(DragPayloadBuilder.makePasteboardWriter(for: repaired, bookmarkService: bookmarks))
        pasteboard.clearContents()
        XCTAssertTrue(pasteboard.writeObjects([writer]))
        let exported = try XCTUnwrap(pasteboard.fileURLs().first)
        XCTAssertEqual(try Data(contentsOf: exported), Data([1, 2, 3]))
    }

    func testTutorialTokenAllowsAnInternalDropAndForcesCopy() {
        let notices = ShelfNoticeModel()
        let coordinator = DropImportCoordinator(
            bookmarkService: BookmarkService(), tempFileService: TempFileService(), noticeCenter: notices
        )
        coordinator.isActiveTutorialToken = { $0 == "active" }
        let handler = ShelfDropHandler(store: ShelfStore(), coordinator: coordinator, notices: notices)
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.declareTypes([PasteboardTypes.fileURL, PasteboardTypes.tutorialSession], owner: nil)
        pasteboard.setString("file:///tmp/tutorial.txt", forType: PasteboardTypes.fileURL)
        pasteboard.setString("expired", forType: PasteboardTypes.tutorialSession)

        XCTAssertFalse(handler.accepts(pasteboard, isInternal: true))
        pasteboard.setString("active", forType: PasteboardTypes.tutorialSession)
        XCTAssertTrue(handler.accepts(pasteboard, isInternal: true))
        XCTAssertEqual(handler.mode(for: pasteboard, modifiers: [.command]), .copy)
    }

    func testSynchronousDropInsertsAtTheDestinationIndex() {
        let notices = ShelfNoticeModel()
        let coordinator = DropImportCoordinator(
            bookmarkService: BookmarkService(), tempFileService: TempFileService(), noticeCenter: notices
        )
        let existing = ShelfItem(kind: .text, displayName: "Existing", text: "Existing")
        let store = ShelfStore(items: [existing])
        let handler = ShelfDropHandler(store: store, coordinator: coordinator, notices: notices)
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.setString("New", forType: .string)

        XCTAssertTrue(handler.performDrop(from: pasteboard, isInternal: false, at: 0))
        XCTAssertEqual(store.items.map(\.text), ["New", "Existing"])
    }

    func testDragContainerBlocksShelfFallthroughWhenShelfDropsDisabled() {
        let notices = ShelfNoticeModel()
        let coordinator = DropImportCoordinator(
            bookmarkService: BookmarkService(), tempFileService: TempFileService(), noticeCenter: notices
        )
        let store = ShelfStore()
        let handler = ShelfDropHandler(store: store, coordinator: coordinator, notices: notices)
        let dropTargetState = DropTargetState()
        let container = DragContainerView(
            store: store,
            dropHandler: handler,
            dropTargetState: dropTargetState,
            gridGeometry: ShelfGridGeometry(),
            dropOverride: DragContainerDropOverride(
                isActive: { false },
                evaluate: { _ in .accepted },
                perform: { _ in true },
                fallsThroughWhenUnhandled: { false }
            ),
            acceptsShelfDrops: { false },
            contentViewController: NSViewController()
        )
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.setString("Should not import", forType: .string)

        let context = DragContainerDropContext(
            pasteboard: pasteboard,
            location: CGPoint(x: 40, y: 40),
            isInternal: false,
            internalItems: nil
        )
        XCTAssertEqual(container.evaluateDropOperation(context: context), [])
        XCTAssertFalse(dropTargetState.isTargeted)
        XCTAssertFalse(container.performDropOperation(context: context))
        XCTAssertTrue(store.items.isEmpty)
    }

    func testDragContainerAllowsOverrideButBlocksFallbackWhenShelfDropsDisabled() {
        let notices = ShelfNoticeModel()
        let coordinator = DropImportCoordinator(
            bookmarkService: BookmarkService(), tempFileService: TempFileService(), noticeCenter: notices
        )
        let store = ShelfStore()
        let handler = ShelfDropHandler(store: store, coordinator: coordinator, notices: notices)
        let dropTargetState = DropTargetState()
        let targetRect = CGRect(x: 0, y: 0, width: 100, height: 100)
        var overridePerformed = 0
        let container = DragContainerView(
            store: store,
            dropHandler: handler,
            dropTargetState: dropTargetState,
            gridGeometry: ShelfGridGeometry(),
            dropOverride: DragContainerDropOverride(
                isActive: { true },
                evaluate: { targetRect.contains($0.location) ? .accepted : .untargeted },
                perform: { _ in
                    overridePerformed += 1
                    return true
                },
                fallsThroughWhenUnhandled: { false }
            ),
            acceptsShelfDrops: { false },
            contentViewController: NSViewController()
        )
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.setString("Payload", forType: .string)

        let inside = DragContainerDropContext(
            pasteboard: pasteboard, location: CGPoint(x: 50, y: 50), isInternal: false, internalItems: nil
        )
        let outside = DragContainerDropContext(
            pasteboard: pasteboard, location: CGPoint(x: 150, y: 150), isInternal: false, internalItems: nil
        )

        XCTAssertEqual(container.evaluateDropOperation(context: inside), .copy)
        XCTAssertTrue(container.performDropOperation(context: inside))
        XCTAssertEqual(overridePerformed, 1)
        XCTAssertTrue(store.items.isEmpty)

        XCTAssertEqual(container.evaluateDropOperation(context: outside), [])
        XCTAssertFalse(container.performDropOperation(context: outside))
        XCTAssertEqual(overridePerformed, 1)
        XCTAssertTrue(store.items.isEmpty)
    }
}
