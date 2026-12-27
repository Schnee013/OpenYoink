import AppKit
import Observation

@MainActor
@Observable
final class IslandAirDropCoordinator: NSObject, NSSharingServiceDelegate {
    private(set) var isTargeted = false
    private(set) var isShareDispatchPending = false
    @ObservationIgnored var frame = CGRect.zero
    @ObservationIgnored var willScheduleShare: (@MainActor () -> Void)?
    @ObservationIgnored var prepareToShare: (@MainActor () -> Void)?

    private static let staleShareRetentionLimit: TimeInterval = 900
    private let bookmarks: BookmarkService
    @ObservationIgnored private var didPrewarmService = false
    @ObservationIgnored private var cachedHoverValidation: (key: HoverValidationKey, hasFiles: Bool)?
    @ObservationIgnored private var pendingShare: Share?
    @ObservationIgnored private var activeShares: [ObjectIdentifier: Share] = [:]
    @ObservationIgnored var shareServiceFactory: @MainActor () -> NSSharingService? = {
        NSSharingService(named: .sendViaAirDrop)
    }
    @ObservationIgnored var unavailableNoticeHandler: (@MainActor () -> Void)?

    private struct HoverValidationKey: Equatable {
        let pasteboardName: String
        let changeCount: Int
        let isInternal: Bool
        let internalItemIDs: [UUID]
    }

    struct Files {
        let urls: [URL]
        let access: BookmarkAccessLease
    }

    private struct Share {
        let service: NSSharingService
        let files: Files
        let startedAt: TimeInterval
    }

    init(bookmarks: BookmarkService) {
        self.bookmarks = bookmarks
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
            canHandle: { [self] context in
                if !isShareDispatchPending,
                   showsAirDropBar(), frame.contains(context.location),
                   hasValidFilesForHover(context) {
                    isTargeted = true
                    folders.resetTarget()
                    return true
                }
                resetTarget()
                guard hasFolders() else {
                    folders.resetTarget()
                    return false
                }
                return folders.update(context)
            },
            perform: { [self] context in
                // DragContainerView calls canHandle again at the drop location
                // before invoking perform.
                if isTargeted {
                    resetTarget()
                    return send(files(for: context))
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

    /// Pre-warms ShareKit's AirDrop extension lookup while a file drag is still
    /// approaching the Island so releasing the mouse does not pay cold lookup cost.
    func prewarmIfNeeded() {
        guard !didPrewarmService else { return }
        didPrewarmService = true
        _ = shareServiceFactory()
    }

    private func hasValidFilesForHover(_ context: DragContainerDropContext) -> Bool {
        let key = HoverValidationKey(
            pasteboardName: context.pasteboard.name.rawValue,
            changeCount: context.pasteboard.changeCount,
            isInternal: context.isInternal,
            internalItemIDs: context.internalItems?.map(\.id) ?? []
        )
        if let cached = cachedHoverValidation, cached.key == key {
            return cached.hasFiles
        }
        let hasFiles = !files(for: context).urls.isEmpty
        cachedHoverValidation = (key, hasFiles)
        return hasFiles
    }

    func send(items: [ShelfItem]) {
        _ = send(filesForSharing(resolvedURLs(for: items)))
    }

    private func files(for context: DragContainerDropContext) -> Files {
        if let items = context.internalItems {
            return filesForSharing(resolvedURLs(for: items))
        }
        return filesForSharing(context.isInternal ? [] : context.pasteboard.fileURLs())
    }

    private func resolvedURLs(for items: [ShelfItem]) -> [URL] {
        items.flattened.filter(Self.isShareableItem).compactMap {
            ItemActions.resolveFileURL(for: $0, bookmarkService: bookmarks)
        }
    }

    func filesForSharing(_ candidates: [URL]) -> Files {
        var urls: [URL] = []
        var accessed: [URL] = []
        var seen: Set<String> = []
        for url in candidates where url.isFileURL {
            if let host = url.host, !host.isEmpty, host.lowercased() != "localhost" { continue }
            let path = url.standardizedFileURL.path
            guard !seen.contains(path) else { continue }
            let started = bookmarks.startAccessing(url)
            let values = try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey])
            guard values?.isRegularFile == true || values?.isDirectory == true else {
                if started { bookmarks.stopAccessing(url) }
                continue
            }
            seen.insert(path)
            urls.append(url)
            if started { accessed.append(url) }
        }
        return Files(urls: urls, access: BookmarkAccessLease(accessedURLs: accessed, service: bookmarks))
    }

    @discardableResult
    func send(_ files: Files) -> Bool {
        guard !isShareDispatchPending else { return false }
        pruneStaleShares()
        let items = files.urls.map { $0 as NSURL }
        guard !items.isEmpty,
              let service = shareServiceFactory(),
              service.canPerform(withItems: items) else {
            willScheduleShare?()
            isShareDispatchPending = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.prepareToShare?()
                self.isShareDispatchPending = false
                self.showUnavailableNotice()
            }
            return false
        }

        service.delegate = self
        let share = Share(
            service: service,
            files: files,
            startedAt: ProcessInfo.processInfo.systemUptime
        )
        pendingShare = share
        isShareDispatchPending = true
        willScheduleShare?()
        // Collapse immediately on the next main-loop turn after performDragOperation
        // unwinds, activate, and invoke AirDrop in a single hop without re-querying
        // ShareKit's `canPerform(withItems:)`.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.prepareToShare?()
            self.performShare()
        }
        return true
    }

    private func performShare() {
        defer { isShareDispatchPending = false }
        guard let share = pendingShare else { return }
        pendingShare = nil
        let items = share.files.urls.map { $0 as NSURL }
        NSApp.activate()
        activeShares[ObjectIdentifier(share.service)] = share
        share.service.perform(withItems: items)
    }

    var retainedActiveShareCount: Int { activeShares.count }

    private func pruneStaleShares() {
        let now = ProcessInfo.processInfo.systemUptime
        for (id, share) in activeShares where now - share.startedAt >= Self.staleShareRetentionLimit {
            share.service.delegate = nil
            activeShares.removeValue(forKey: id)
        }
    }

    private func showUnavailableNotice() {
        if let unavailableNoticeHandler {
            unavailableNoticeHandler()
            return
        }
        showNotice(String(localized: "AirDrop is unavailable for these files."))
    }

    private func showNotice(_ message: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = message
        alert.runModal()
    }

    func sharingService(_ sharingService: NSSharingService, didShareItems items: [Any]) {
        activeShares.removeValue(forKey: ObjectIdentifier(sharingService))
    }

    func sharingService(
        _ sharingService: NSSharingService,
        didFailToShareItems items: [Any],
        error: any Error
    ) {
        guard activeShares.removeValue(forKey: ObjectIdentifier(sharingService)) != nil else { return }
        let cocoaError = error as NSError
        guard cocoaError.domain != NSCocoaErrorDomain || cocoaError.code != CocoaError.Code.userCancelled.rawValue else { return }
        DispatchQueue.main.async { [weak self] in
            self?.showNotice(String(localized: "AirDrop could not send these files."))
        }
    }
}
