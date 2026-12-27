import AppKit
import Observation

enum FavoriteFolderDropTarget: Equatable { case folder(UUID), addFavorite }
enum FavoriteFolderDropLocator {
    static func target(at point: CGPoint, tiles: [UUID: CGRect], viewport: CGRect,
                       addFrame: CGRect) -> FavoriteFolderDropTarget? {
        if viewport.contains(point),
           let hit = tiles.first(where: { $0.value.intersection(viewport).contains(point) }) {
            return .folder(hit.key)
        }
        if !addFrame.isEmpty && addFrame.contains(point) { return .addFavorite }
        return nil
    }
}

@MainActor
@Observable
final class FavoriteFolderDropCoordinator {
    private(set) var target: FavoriteFolderDropTarget?
    private(set) var isCopying = false
    private(set) var completed = 0
    private(set) var total = 0
    private(set) var message: String?
    private(set) var conflictName: String?
    @ObservationIgnored var tileFrames: [UUID: CGRect] = [:]
    @ObservationIgnored var viewport: CGRect = .zero
    @ObservationIgnored var addFrame: CGRect = .zero
    @ObservationIgnored private let folders: FavoriteFoldersStore
    @ObservationIgnored private let bookmarks: BookmarkService
    @ObservationIgnored private let copier: FavoriteFolderCopyService
    @ObservationIgnored private var copyTask: Task<Void, Never>?
    @ObservationIgnored private var conflictContinuation: CheckedContinuation<FolderCopyConflictDecision, Never>?
    @ObservationIgnored var onActivity: (@MainActor (IslandActivity?) -> Void)?
    @ObservationIgnored private(set) var protectedPaths: Set<String> = []

    init(folders: FavoriteFoldersStore, bookmarks: BookmarkService) {
        self.folders = folders
        self.bookmarks = bookmarks
        copier = FavoriteFolderCopyService(bookmarks: bookmarks)
    }
    func evaluate(_ context: DragContainerDropContext) -> DragOverrideEvaluation {
        target = nil
        guard let hit = FavoriteFolderDropLocator.target(
            at: context.location, tiles: tileFrames, viewport: viewport, addFrame: addFrame
        ) else { return .untargeted }
        guard !isCopying else { return .rejected }

        if case .folder(let id) = hit,
           !folders.isUnavailable(id), folders.isCopyDestination(id), Self.hasFiles(context) {
            target = hit
            return .accepted
        }
        // A drop on a pinned file or unavailable tile can still pin a favorite
        // if the tile is inside the add zone.
        if addFrame.contains(context.location),
           !context.isInternal, folders.canImportFolders(from: context.pasteboard) {
            target = .addFavorite
            return .accepted
        }
        return .rejected
    }

    func perform(_ context: DragContainerDropContext) -> Bool {
        guard evaluate(context) == .accepted, let target else { return false }
        defer { resetTarget() }
        if target == .addFavorite { return folders.importFolders(from: context.pasteboard) }
        guard case .folder(let id) = target, let destination = folders.copyDestinationBookmark(for: id) else { return false }
        let sources = fileBookmarks(context)
        guard !sources.isEmpty else { return false }
        isCopying = true
        completed = 0
        total = sources.count
        message = nil
        protectedPaths = Set(sources.compactMap { try? bookmarks.resolve($0).url.path })
        onActivity?(.init(id: "folders.copy", moduleID: .folders, priority: .transfer,
                          title: String(localized: "Copying files…"), detail: nil,
                          systemImage: "doc.on.doc", expiresAt: nil))
        copyTask = Task { [self] in
            let result = await copier.copy(sources, to: destination, conflict: { [weak self] name in
                await self?.resolveConflict(name) ?? .cancel
            }, progress: { [weak self] done, count in await self?.updateProgress(done, total: count) })
            isCopying = false
            protectedPaths = []
            copyTask = nil
            message = String(localized: "Copied: \(result.copied) · Skipped: \(result.skipped) · Failed: \(result.failed) · Cancelled: \(result.cancelled)")
            onActivity?(.init(id: "folders.copy", moduleID: .folders, priority: .transfer,
                              title: String(localized: "Folder copy complete"), detail: message,
                              systemImage: result.failed > 0 ? "exclamationmark.triangle" : "checkmark.circle",
                              expiresAt: Date().addingTimeInterval(8)))
        }
        return true
    }
    private func fileBookmarks(_ context: DragContainerDropContext) -> [Data] {
        if let items = context.internalItems {
            let leaves = items.flattened
            guard !leaves.isEmpty, leaves.allSatisfy({ [.file, .folder, .image].contains($0.kind)
                && $0.availability == .available && $0.bookmark != nil }) else { return [] }
            return leaves.compactMap(\.bookmark)
        }
        if context.isInternal { return [] }
        let urls = context.pasteboard.droppedFileURLs()
        let data = urls.compactMap { try? bookmarks.createBookmark(for: $0) }
        return data.count == urls.count ? data : []
    }
    static func hasFiles(_ context: DragContainerDropContext) -> Bool {
        if let items = context.internalItems {
            let leaves = items.flattened
            return !leaves.isEmpty && leaves.allSatisfy {
                [.file, .folder, .image].contains($0.kind) && $0.availability == .available && $0.bookmark != nil
            }
        }
        guard !context.isInternal else { return false }
        if context.pasteboard.defersFileReadUntilDrop {
            return PasteboardTypes.supports(.fileURL, types: context.pasteboard.types ?? [])
        }
        return !context.pasteboard.fileURLs().isEmpty
    }
    private func updateProgress(_ done: Int, total: Int) { completed = done; self.total = total }
    private func resolveConflict(_ name: String) async -> FolderCopyConflictDecision {
        guard !Task.isCancelled else { return .cancel }
        return await withCheckedContinuation { continuation in
            conflictContinuation = continuation
            conflictName = name
        }
    }
    func decideConflict(_ decision: FolderCopyConflictDecision) {
        conflictName = nil
        let continuation = conflictContinuation
        conflictContinuation = nil
        continuation?.resume(returning: decision)
    }
    func cancelCopy() { copyTask?.cancel(); decideConflict(.cancel) }
    func resetTarget() { target = nil }
}
