import AppKit
import Synchronization
import XCTest
@testable import OpenYoink

@MainActor
final class CutMoveServiceTests: XCTestCase {
    /// Per-test fixtures, built in place and cleaned up with defer (like
    /// DropImportCoordinatorTests, no setUp/tearDown).
    @MainActor
    private struct Context {
        let bookmarkService = BookmarkService()
        let tempFileService: TempFileService
        /// The simulated app container (moves from inside it are refused).
        let containerURL: URL
        var temporaryURLs: [URL] = []

        init() {
            let root = FileManager.default.temporaryDirectory
                .appendingPathComponent("OpenYoinkTests-CutMove-\(UUID().uuidString)", isDirectory: true)
            tempFileService = TempFileService(directoryURL: root.appendingPathComponent("Materialized", isDirectory: true))
            containerURL = root.appendingPathComponent("Container", isDirectory: true)
            temporaryURLs.append(root)
        }

        func cleanup() {
            bookmarkService.stopAccessingAll()
            for url in temporaryURLs {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }

    // MARK: - Helpers

    private func makeContext() -> Context { Context() }

    /// A source file or folder outside the container (in the temporary directory).
    private func makeSourceFile(in context: inout Context, named name: String = "sample.txt") throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("OpenYoinkTests-\(UUID().uuidString)-\(name)")
        try "sample content".write(to: url, atomically: true, encoding: .utf8)
        context.temporaryURLs.append(url)
        return url
    }

    private func makeService(context: Context,
                             trashOriginal: @escaping @Sendable (URL) throws -> Void) -> CutMoveService {
        CutMoveService(
            tempFileService: context.tempFileService,
            bookmarkService: context.bookmarkService,
            containerURL: context.containerURL,
            trashOriginal: trashOriginal
        )
    }

    private func managedDirectoryContents(_ context: Context) throws -> [String] {
        let directory = context.tempFileService.directoryURL
        guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(atPath: directory.path)
    }

    func testMakeCutItem_success_copiesToManagedDirAndTrashesOriginal() throws {
        var context = makeContext()
        defer { context.cleanup() }
        let source = try makeSourceFile(in: &context, named: "notes.txt")
        let trashed = Mutex<[URL]>([])
        let service = makeService(context: context) { url in
            trashed.withLock { $0.append(url) }
            try FileManager.default.removeItem(at: url)
        }

        let outcome = service.makeCutItem(for: source, displayName: "notes.txt")

        guard case .moved(let item) = outcome else {
            return XCTFail("Expected .moved, got \(outcome)")
        }
        XCTAssertTrue(item.isCut)
        XCTAssertEqual(item.displayName, "notes.txt", "displayName keeps the original name (no UUID prefix)")
        XCTAssertEqual(item.kind, .file)
        XCTAssertNotNil(item.bookmark, "the bookmark should point at the managed copy")
        // The copy is in place with identical content.
        let path = try XCTUnwrap(item.path)
        XCTAssertTrue(path.hasPrefix(context.tempFileService.directoryURL.path),
                      "The managed copy should be under Materialized: \(path)")
        XCTAssertEqual(try String(contentsOf: URL(fileURLWithPath: path), encoding: .utf8), "sample content")
        // The original went to the "Trash" (the mock deletes it), trashed once after the copy.
        XCTAssertEqual(trashed.withLock { $0 }, [source])
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.path), "the original location should be gone")
        guard case .loaded(let records) = service.managedMoveJournal.loadResult() else {
            return XCTFail("Keep the recovery record after trashing the original.")
        }
        XCTAssertEqual(records.count, 1)
        XCTAssertEqual(records[0].state, .originalTrashed)
        XCTAssertEqual(records[0].managedItem.id, item.id)
    }

    func testMakeCutItem_folder_movesRecursively() throws {
        var context = makeContext()
        defer { context.cleanup() }
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("OpenYoinkTests-\(UUID().uuidString)-docs", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try "nested".write(to: folder.appendingPathComponent("inner.txt"), atomically: true, encoding: .utf8)
        context.temporaryURLs.append(folder)
        let service = makeService(context: context) { url in
            try FileManager.default.removeItem(at: url)
        }

        let outcome = service.makeCutItem(for: folder, displayName: "docs")

        guard case .moved(let item) = outcome else {
            return XCTFail("Expected .moved, got \(outcome)")
        }
        XCTAssertEqual(item.kind, .folder)
        let path = try XCTUnwrap(item.path)
        XCTAssertEqual(try String(contentsOf: URL(fileURLWithPath: path).appendingPathComponent("inner.txt"),
                                  encoding: .utf8), "nested")
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
    }

    func testMakeCutItem_copyFailure_keepsOriginalAndFallsBack() throws {
        let context = makeContext()
        defer { context.cleanup() }
        // A missing source → copyItem throws.
        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent("OpenYoinkTests-\(UUID().uuidString)-ghost.txt")
        let trashed = Mutex<[URL]>([])
        let service = makeService(context: context) { url in
            trashed.withLock { $0.append(url) }
            try FileManager.default.removeItem(at: url)
        }

        let outcome = service.makeCutItem(for: missing, displayName: "ghost.txt")

        guard case .fallbackToReference(let item, let reason) = outcome else {
            return XCTFail("Expected .fallbackToReference, got \(outcome)")
        }
        XCTAssertEqual(reason, .copyFailed)
        XCTAssertFalse(item.isCut, "the fallback is a plain reference")
        XCTAssertEqual(item.path, missing.path)
        XCTAssertEqual(trashed.withLock { $0 }, [], "A failed copy must leave the original untouched.")
        XCTAssertEqual(try managedDirectoryContents(context), [], "A failed copy must leave no partial managed copy.")
    }

    func testMakeCutItem_trashFailure_removesCopyAndFallsBack() throws {
        var context = makeContext()
        defer { context.cleanup() }
        let source = try makeSourceFile(in: &context, named: "readonly.txt")
        struct TrashRefused: Error {}
        let trashed = Mutex<[URL]>([])
        let service = makeService(context: context) { url in
            trashed.withLock { $0.append(url) }
            throw TrashRefused()
        }

        let outcome = service.makeCutItem(for: source, displayName: "readonly.txt")

        guard case .fallbackToReference(let item, let reason) = outcome else {
            return XCTFail("Expected .fallbackToReference, got \(outcome)")
        }
        XCTAssertEqual(reason, .trashFailed)
        XCTAssertFalse(item.isCut)
        XCTAssertEqual(item.path, source.path, "The fallback reference points to the original.")
        XCTAssertEqual(trashed.withLock { $0 }, [source], "trash was attempted")
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path),
                      "A failed trash operation must leave the original in place.")
        XCTAssertEqual(try managedDirectoryContents(context), [], "The managed copy must be removed.")
        XCTAssertEqual(service.managedMoveJournal.loadResult(), .missing,
                       "A failed trash operation must clear the recovery record.")
    }

    func testMakeCutItem_damagedJournalNeverTrashesOriginal() throws {
        var context = makeContext()
        defer { context.cleanup() }
        let source = try makeSourceFile(in: &context, named: "protected.txt")
        let root = context.tempFileService.directoryURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("damaged".utf8).write(to: root.appendingPathComponent("managed-moves.json"))
        let trashed = Mutex<[URL]>([])
        let service = makeService(context: context) { url in
            trashed.withLock { $0.append(url) }
            try FileManager.default.removeItem(at: url)
        }

        let outcome = service.makeCutItem(for: source, displayName: "protected.txt")

        guard case .fallbackToReference(let item, let reason) = outcome else {
            return XCTFail("Expected .fallbackToReference, got \(outcome)")
        }
        XCTAssertEqual(reason, .transactionFailed)
        XCTAssertEqual(item.path, source.path)
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
        XCTAssertEqual(trashed.withLock { $0 }, [])
        XCTAssertEqual(try managedDirectoryContents(context), [])
    }

    func testMakeCutItem_sourceInsideContainer_rejected() throws {
        let context = makeContext()
        defer { context.cleanup() }
        // The source is inside the "container".
        let container = context.containerURL
        try FileManager.default.createDirectory(at: container, withIntermediateDirectories: true)
        let source = container.appendingPathComponent("already-ours.txt")
        try "inside".write(to: source, atomically: true, encoding: .utf8)
        let trashed = Mutex<[URL]>([])
        let service = makeService(context: context) { url in
            trashed.withLock { $0.append(url) }
            try FileManager.default.removeItem(at: url)
        }

        let outcome = service.makeCutItem(for: source, displayName: "already-ours.txt")

        guard case .fallbackToReference(let item, let reason) = outcome else {
            return XCTFail("Expected .fallbackToReference, got \(outcome)")
        }
        XCTAssertEqual(reason, .sourceInsideContainer)
        XCTAssertFalse(item.isCut)
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path), "The source inside the container stays in place.")
        XCTAssertEqual(trashed.withLock { $0 }, [], "Refusing a managed move must skip trash.")
        XCTAssertEqual(try managedDirectoryContents(context), [], "Refusing a managed move must leave no copy.")
    }

    func testDropMode_commandWithFileURL_remainsCopyBecauseCutDropIsDisabled() {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("OpenYoinkTests-\(UUID().uuidString)"))
        pasteboard.writeObjects([URL(fileURLWithPath: "/tmp/a.txt") as NSURL])
        XCTAssertEqual(DropImportCoordinator.dropMode(for: pasteboard, modifiers: .command), .copy)
        XCTAssertEqual(DropImportCoordinator.dropMode(for: pasteboard, modifiers: [.command, .option]), .copy)
    }

    func testDropMode_withoutCommand_isCopy() {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("OpenYoinkTests-\(UUID().uuidString)"))
        pasteboard.writeObjects([URL(fileURLWithPath: "/tmp/a.txt") as NSURL])
        XCTAssertEqual(DropImportCoordinator.dropMode(for: pasteboard, modifiers: []), .copy)
        XCTAssertEqual(DropImportCoordinator.dropMode(for: pasteboard, modifiers: .option), .copy)
    }

    func testDropMode_commandWithNonFileContent_isCopy() {
        let text = NSPasteboard(name: NSPasteboard.Name("OpenYoinkTests-\(UUID().uuidString)"))
        text.writeObjects(["hello" as NSString])
        XCTAssertEqual(DropImportCoordinator.dropMode(for: text, modifiers: .command), .copy)

        let url = NSPasteboard(name: NSPasteboard.Name("OpenYoinkTests-\(UUID().uuidString)"))
        url.declareTypes([PasteboardTypes.url], owner: nil)
        url.setString("https://www.apple.com", forType: PasteboardTypes.url)
        XCTAssertEqual(DropImportCoordinator.dropMode(for: url, modifiers: .command), .copy)
    }

    func testImport_disabledMoveKeepsTransientOriginal() throws {
        var context = makeContext()
        defer { context.cleanup() }
        let source = try makeSourceFile(in: &context, named: "untouched.txt")
        let trashed = Mutex<[URL]>([])
        let service = makeService(context: context) { url in
            trashed.withLock { $0.append(url) }
            try FileManager.default.removeItem(at: url)
        }
        let coordinator = DropImportCoordinator(
            bookmarkService: context.bookmarkService,
            tempFileService: context.tempFileService,
            cutMoveService: service
        )
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("OpenYoinkTests-\(UUID().uuidString)"))
        pasteboard.writeObjects([source as NSURL])

        let result = coordinator.importItems(from: pasteboard, mode: .move) { _ in }

        let item = try XCTUnwrap(result.items.first)
        XCTAssertEqual(result.pendingMaterializations, 0)
        XCTAssertFalse(item.isCut)
        XCTAssertTrue(try XCTUnwrap(item.fileURL).isContained(in: context.tempFileService.directoryURL))
        XCTAssertEqual(trashed.withLock { $0 }, [], "Cut-move on drop is disabled and must never trash originals.")
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
    }

    func testImport_copyMode_neverCuts() throws {
        var context = makeContext()
        defer { context.cleanup() }
        let source = try makeSourceFile(in: &context, named: "keepme.txt")
        let trashed = Mutex<[URL]>([])
        let service = makeService(context: context) { url in
            trashed.withLock { $0.append(url) }
            try FileManager.default.removeItem(at: url)
        }
        let coordinator = DropImportCoordinator(
            bookmarkService: context.bookmarkService,
            tempFileService: context.tempFileService,
            cutMoveService: service
        )
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("OpenYoinkTests-\(UUID().uuidString)"))
        pasteboard.writeObjects([source as NSURL])

        let result = coordinator.importItems(from: pasteboard, mode: .copy) { _ in }

        let item = try XCTUnwrap(result.items.first)
        XCTAssertFalse(item.isCut)
        XCTAssertTrue(try XCTUnwrap(item.fileURL).isContained(in: context.tempFileService.directoryURL))
        XCTAssertEqual(trashed.withLock { $0 }, [], "Copy mode skips trash.")
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path), "Copy mode leaves the original in place.")
    }
}
