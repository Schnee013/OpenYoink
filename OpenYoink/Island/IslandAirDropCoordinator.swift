import AppKit
import Observation
import OSLog

@MainActor
@Observable
final class IslandAirDropCoordinator: NSObject, NSSharingServiceDelegate {
    private(set) var isTargeted = false
    private(set) var isShareDispatchPending = false
    @ObservationIgnored var frame = CGRect.zero
    @ObservationIgnored var willScheduleShare: (@MainActor () -> Void)?
    @ObservationIgnored var prepareToShare: (@MainActor () -> Void)?

    @ObservationIgnored var onReadAccessDenied: (@MainActor () -> Void)?
    @ObservationIgnored var onPartialShare: (@MainActor (String) -> Void)?
    @ObservationIgnored var alertHandler: (@MainActor (String) -> Void)?

    private let logger = Log.make(category: "AirDropHandoff")
    private let bookmarks: BookmarkService
    private let isReadable: (@Sendable (URL) -> Bool)?
    private let tempFiles: TempFileService
    private let staleShareRetentionLimit: Duration
    private let clock = ContinuousClock()
    @ObservationIgnored private var warmedService: NSSharingService?
    @ObservationIgnored private var cachedHoverValidation: (key: HoverValidationKey, hasFiles: Bool)?
    @ObservationIgnored private var preparingPaths: Set<String> = []
    @ObservationIgnored private var activeShares: [ObjectIdentifier: ActiveShare] = [:]
    @ObservationIgnored private var shareCleanupTask: Task<Void, Never>?
    @ObservationIgnored var shareServiceFactory: @MainActor () -> NSSharingService? = {
        NSSharingService(named: .sendViaAirDrop)
    }

    private struct HoverValidationKey: Equatable {
        let pasteboardName: String
        let changeCount: Int
        let isInternal: Bool
        let internalItemIDs: [UUID]
    }

    struct Files: Sendable {
        let urls: [URL]
        let access: BookmarkAccessLease
        let skippedUnreadableCount: Int
        let skippedMissingOrUnsupportedCount: Int

        var skippedCount: Int { skippedUnreadableCount + skippedMissingOrUnsupportedCount }
    }

    private struct Share {
        let service: NSSharingService
        let files: Files
    }

    private struct ActiveShare {
        let share: Share
        let deadline: ContinuousClock.Instant
    }

    init(
        bookmarks: BookmarkService,
        isReadable: (@Sendable (URL) -> Bool)? = nil,
        tempFiles: TempFileService = TempFileService(),
        staleShareRetentionLimit: Duration = .seconds(900)
    ) {
        self.bookmarks = bookmarks
        self.isReadable = isReadable
        self.tempFiles = tempFiles
        self.staleShareRetentionLimit = staleShareRetentionLimit
    }

    deinit {
        shareCleanupTask?.cancel()
    }

    nonisolated static func isShareableItem(_ item: ShelfItem) -> Bool {
        item.availability == .available
            && [.file, .folder, .image].contains(item.kind)
            && (item.bookmark != nil || item.fileURL?.isFileURL == true)
    }

    func makeDropOverride(
        folders: FavoriteFolderDropCoordinator,
        isDashboardActive: @escaping @MainActor () -> Bool,
        showsAirDropBar: @escaping @MainActor () -> Bool,
        hasFolders: @escaping @MainActor () -> Bool,
        hasShelf: @escaping @MainActor () -> Bool
    ) -> DragContainerDropOverride {
        DragContainerDropOverride(
            isActive: isDashboardActive,
            evaluate: { [self] context in
                if showsAirDropBar(), frame.contains(context.location) {
                    folders.resetTarget()
                    isTargeted = !isShareDispatchPending && hasValidFilesForHover(context)
                    return isTargeted ? .accepted : .rejected
                }
                resetTarget()
                guard hasFolders() else {
                    folders.resetTarget()
                    return .untargeted
                }
                return folders.evaluate(context)
            },
            perform: { [self] context in
                // DragContainerView evaluates the destination again at the drop location
                // before invoking perform.
                if isTargeted {
                    resetTarget()
                    if let items = context.internalItems {
                        return send(items: items)
                    }
                    guard !context.isInternal else { return false }
                    logger.info("direct drop committed")
                    return sendDrop(context.pasteboard.droppedFileURLs(restoringFocus: false))
                }
                return folders.perform(context)
            },
            reset: { [self] in
                resetTarget()
                folders.resetTarget()
            },
            fallsThroughWhenUnhandled: hasShelf
        )
    }

    func resetTarget() {
        isTargeted = false
        cachedHoverValidation = nil
    }

    /// Both the toolbar and the drop bar may appear together. Consume one
    /// warmed service per share, never reuse a service with a live delegate.
    func prewarmIfNeeded() {
        guard warmedService == nil, !isShareDispatchPending else { return }
        warmedService = shareServiceFactory()
    }

    private func hasValidFilesForHover(_ context: DragContainerDropContext) -> Bool {
        if !context.isInternal, context.pasteboard.defersFileReadUntilDrop {
            return PasteboardTypes.supports(.fileURL, types: context.pasteboard.types ?? [])
        }
        let key = HoverValidationKey(
            pasteboardName: context.pasteboard.name.rawValue,
            changeCount: context.pasteboard.changeCount,
            isInternal: context.isInternal,
            internalItemIDs: context.internalItems?.map(\.id) ?? []
        )
        if let cached = cachedHoverValidation, cached.key == key {
            return cached.hasFiles
        }
        let hasFiles: Bool
        if let items = context.internalItems {
            hasFiles = !filesForSharing(items: items).urls.isEmpty
        } else {
            hasFiles = !context.isInternal && !filesForSharing(context.pasteboard.fileURLs()).urls.isEmpty
        }
        cachedHoverValidation = (key, hasFiles)
        return hasFiles
    }

    @discardableResult
    func send(items: [ShelfItem]) -> Bool {
        logger.info("shelf share requested")
        return schedule(paths: Set(items.flattened.compactMap(\.path))) { [self] in
            filesForSharing(items: items)
        }
    }

    private func sendDrop(_ urls: [URL]) -> Bool {
        guard !urls.isEmpty, !isShareDispatchPending else { return false }
        // Only a committed external drop can lose the temporary source as
        // soon as performDragOperation returns. Hold its descriptor across
        // that boundary. Managed shelf items never need another copy.
        var pinned: [URL: FileHandle] = [:]
        for url in urls where url.isFileURL && (url.host ?? "").isEmpty {
            guard EphemeralSourceClassifier.requiresDurableCopy(url, resolvedURL: url),
                  !url.isContained(in: tempFiles.directoryURL, resolvingSymlinks: false),
                  pinned[url] == nil else { continue }
            pinned[url] = TempFileService.openRegularFile(url)
        }
        return schedule(paths: Set(urls.map(\.path))) { [self, pinned] in
            filesForSharing(urls, pinned: pinned)
        }
    }

    nonisolated func filesForSharing(items: [ShelfItem]) -> Files {
        var candidates: [URL] = []
        var unreadable = 0
        var missingOrUnsupported = 0
        for item in items.flattened {
            if item.availability == .externalFileAccessDenied {
                unreadable += 1
            } else if Self.isShareableItem(item),
                      let url = ItemActions.resolveFileURL(for: item, bookmarkService: bookmarks) {
                candidates.append(url)
            } else {
                missingOrUnsupported += 1
            }
        }
        return filesForSharing(candidates, unreadable: unreadable, missingOrUnsupported: missingOrUnsupported)
    }

    nonisolated func filesForSharing(
        _ candidates: [URL],
        pinned: [URL: FileHandle] = [:],
        unreadable: Int = 0,
        missingOrUnsupported: Int = 0
    ) -> Files {
        var urls: [URL] = []
        var accessed: [URL] = []
        var seen: Set<URL> = []
        var unreadable = unreadable
        var missingOrUnsupported = missingOrUnsupported
        var staging: TempFileService?
        func stagingDirectory() throws -> TempFileService {
            if let staging { return staging }
            let directory = TempFileService(directoryURL: try tempFiles.createPromiseStagingDirectory())
            staging = directory
            return directory
        }
        for url in candidates {
            let key = url.isFileURL ? url.standardizedFileURL : url
            guard seen.insert(key).inserted else { continue }
            if let source = pinned[url] {
                // The extension can acknowledge selection before transfer ends.
                // Use the existing age-based staging cleanup, never unlink on
                // didShareItems or let an orphan sweep race an in-flight copy.
                do {
                    urls.append(try stagingDirectory().copyData(from: source, named: url.lastPathComponent))
                } catch {
                    missingOrUnsupported += 1
                }
                continue
            }
            let started = url.isFileURL && bookmarks.startAccessing(url)
            switch FileReadAccessProbe.check(url, isReadable: isReadable) {
            case .readable:
                urls.append(url)
                if started { accessed.append(url) }
                continue
            case .accessDenied:
                unreadable += 1
            case .missingOrUnsupported:
                missingOrUnsupported += 1
            }
            if started { bookmarks.stopAccessing(url) }
        }
        return Files(
            urls: urls,
            access: BookmarkAccessLease(accessedURLs: accessed, service: bookmarks),
            skippedUnreadableCount: unreadable,
            skippedMissingOrUnsupportedCount: missingOrUnsupported
        )
    }

    @discardableResult
    func send(_ files: Files) -> Bool {
        schedule(paths: Set(files.urls.map { $0.standardizedFileURL.path })) { files }
            && !files.urls.isEmpty
    }

    /// Reserve the drop synchronously, but let AppKit finish the drag before
    /// changing the panel or contacting ShareKit. Resolve and copy concurrently
    /// with the fold. Only NSSharingService and UI work belong on the main actor.
    private func schedule(paths: Set<String>, prepare: @escaping @Sendable () -> Files) -> Bool {
        guard !isShareDispatchPending else { return false }
        isShareDispatchPending = true
        preparingPaths = paths
        willScheduleShare?()
        logger.info("preparing files")
        let work = Task.detached(priority: .userInitiated, operation: prepare)
        Task { @MainActor [self] in
            prepareToShare?()
            logger.info("panel collapsed")
            let files = await work.value
            performShare(files)
        }
        return true
    }

    private func performShare(_ files: Files) {
        defer {
            preparingPaths.removeAll()
            isShareDispatchPending = false
        }
        logger.info("files prepared")
        if files.skippedUnreadableCount > 0 { onReadAccessDenied?() }
        let items = files.urls.map { $0 as NSURL }
        guard !items.isEmpty else {
            let message = files.skippedUnreadableCount > 0
                ? String(localized: "OpenYoink no longer has permission to read these files. Click “Authorize…” on the item or drag it from the original app again.")
                : String(localized: "AirDrop is unavailable for these files.")
            showNotice(message)
            return
        }
        let service = warmedService ?? shareServiceFactory()
        warmedService = nil
        guard let service, service.canPerform(withItems: items) else {
            showNotice(String(localized: "AirDrop is unavailable for these files."))
            return
        }
        if files.skippedCount > 0 {
            onPartialShare?(String(localized: "\(files.skippedCount) unavailable or unreadable items were skipped."))
        }
        service.delegate = self
        activeShares[ObjectIdentifier(service)] = ActiveShare(
            share: Share(service: service, files: files),
            deadline: clock.now.advanced(by: staleShareRetentionLimit)
        )
        scheduleShareCleanup()
        if !NSApp.isActive { NSApp.activate() }
        logger.info("perform begin")
        service.perform(withItems: items)
        logger.info("perform returned")
    }

    var retainedActiveShareCount: Int { activeShares.count }

    var protectedPaths: Set<String> {
        var paths = preparingPaths
        for active in activeShares.values {
            paths.formUnion(active.share.files.urls.map { $0.standardizedFileURL.path })
        }
        return paths
    }

    private func scheduleShareCleanup() {
        shareCleanupTask?.cancel()
        shareCleanupTask = nil
        guard let deadline = activeShares.values.map(\.deadline).min() else { return }
        shareCleanupTask = Task { [weak self, clock] in
            do {
                try await clock.sleep(until: deadline)
            } catch {
                return
            }
            guard let self, !Task.isCancelled else { return }
            self.shareCleanupTask = nil
            let now = clock.now
            for (id, active) in self.activeShares where active.deadline <= now {
                active.share.service.delegate = nil
                self.activeShares.removeValue(forKey: id)
            }
            self.scheduleShareCleanup()
        }
    }

    private func finishShare(_ service: NSSharingService) -> Bool {
        guard activeShares.removeValue(forKey: ObjectIdentifier(service)) != nil else { return false }
        service.delegate = nil
        scheduleShareCleanup()
        return true
    }

    private func showNotice(_ message: String) {
        if let alertHandler {
            alertHandler(message)
            return
        }
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = message
        alert.runModal()
    }

    func sharingService(_ sharingService: NSSharingService, didShareItems items: [Any]) {
        _ = finishShare(sharingService)
    }

    func sharingService(
        _ sharingService: NSSharingService,
        didFailToShareItems items: [Any],
        error: any Error
    ) {
        guard finishShare(sharingService) else { return }
        let cocoaError = error as NSError
        guard cocoaError.domain != NSCocoaErrorDomain || cocoaError.code != CocoaError.Code.userCancelled.rawValue else { return }
        DispatchQueue.main.async { [weak self] in
            self?.showNotice(String(localized: "AirDrop could not send these files."))
        }
    }
}
