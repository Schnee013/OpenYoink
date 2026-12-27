import AppKit
import OSLog
import QuickLookUI
import SwiftUI

enum QuickLookPreviewPlanner {
    /// The final, flattened and filtered set.
    static func previewItems(selection: [ShelfItem], contextItem: ShelfItem?) -> [ShelfItem] {
        baseItems(selection: selection, contextItem: contextItem).flattened
            .filter { !$0.isStale }
    }

    /// Where `contextItem` sits in the flattened set; 0 when absent.
    static func currentIndex(in previewItems: [ShelfItem], contextItem: ShelfItem?) -> Int {
        guard let contextItem,
              let index = previewItems.firstIndex(where: { $0.id == contextItem.id }) else {
            return 0
        }
        return index
    }

    /// Rules 1–3 before flattening and filtering.
    static func baseItems(selection: [ShelfItem], contextItem: ShelfItem?) -> [ShelfItem] {
        if let contextItem, !selection.contains(where: { $0.id == contextItem.id }) {
            return [contextItem]
        }
        if !selection.isEmpty {
            return selection
        }
        return contextItem.map { [$0] } ?? []
    }

}

// MARK: - Item actions (Open / Show in Finder)

/// Item operations (open, show in Finder) and their availability.
///
/// Stateless; `canX` drives both the disabled state of menu items and the
/// tests. Nothing is available for an unavailable item, and no operation
/// ever deletes a user's original file.
@MainActor
enum ItemActions {
    // MARK: Availability

    /// Files, folders and images need an available path; text needs content;
    /// a URL needs its string (previewed as a temporary .txt); a stack needs one
    /// previewable child.
    static func canQuickLook(_ item: ShelfItem) -> Bool {
        switch item.kind {
        case .file, .folder, .image:
            return !item.isStale && item.fileURL != nil
        case .text:
            return !(item.text?.isEmpty ?? true)
        case .url:
            return !(item.urlString?.isEmpty ?? true)
        case .stack:
            return (item.children ?? []).contains(where: canQuickLook)
        }
    }

    /// Files, folders and images open their resolved URL; text opens as a
    /// temporary .txt; a URL opens directly. Stacks can't be opened.
    static func canOpen(_ item: ShelfItem) -> Bool {
        guard !item.isStale else { return false }
        switch item.kind {
        case .file, .folder, .image:
            return item.fileURL != nil
        case .text:
            return !(item.text?.isEmpty ?? true)
        case .url:
            return item.urlString.flatMap(URL.init(string:)) != nil
        case .stack:
            return false
        }
    }

    /// Files, folders and images reveal their resolved URL; text reveals its
    /// temporary .txt. A URL has no local file and a stack no single one.
    static func canRevealInFinder(_ item: ShelfItem) -> Bool {
        guard !item.isStale else { return false }
        switch item.kind {
        case .file, .folder, .image:
            return item.fileURL != nil
        case .text:
            return !(item.text?.isEmpty ?? true)
        case .url, .stack:
            return false
        }
    }

    // MARK: Actions

    /// No-op when `canOpen` is false. Returns whether the item was handed off
    /// to its default handler.
    @discardableResult
    static func open(_ item: ShelfItem,
                     bookmarkService: BookmarkService,
                     tempFileService: TempFileService,
                     opener: (URL) -> Bool = { NSWorkspace.shared.open($0) }) -> Bool {
        guard canOpen(item) else { return false }
        switch item.kind {
        case .file, .folder, .image:
            guard let url = resolveFileURL(for: item, bookmarkService: bookmarkService) else { return false }
            // Take security-scoped access before handing the URL to Launch Services.
            return bookmarkService.withSecurityScopedAccess(to: url) {
                opener(url)
            }
        case .text:
            guard let text = item.text,
                  let url = try? writeTextToTemporaryFile(text, suggestedName: item.displayName,
                                                          tempFileService: tempFileService) else { return false }
            return opener(url)
        case .url:
            guard let urlString = item.urlString, let url = URL(string: urlString) else { return false }
            return opener(url)
        case .stack:
            return false
        }
    }

    /// No-op when `canRevealInFinder` is false.
    static func revealInFinder(_ item: ShelfItem, bookmarkService: BookmarkService, tempFileService: TempFileService) {
        guard canRevealInFinder(item) else { return }
        switch item.kind {
        case .file, .folder, .image:
            guard let url = resolveFileURL(for: item, bookmarkService: bookmarkService) else { return }
            bookmarkService.withSecurityScopedAccess(to: url) {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }
        case .text:
            guard let text = item.text,
                  let url = try? writeTextToTemporaryFile(text, suggestedName: item.displayName,
                                                          tempFileService: tempFileService) else { return }
            NSWorkspace.shared.activateFileViewerSelecting([url])
        case .url, .stack:
            break
        }
    }

    nonisolated static func resolveFileURL(for item: ShelfItem, bookmarkService: BookmarkService) -> URL? {
        if let bookmark = item.bookmark {
            return try? bookmarkService.resolve(bookmark).url
        }
        return item.fileURL
    }

    static func writeTextToTemporaryFile(_ text: String, suggestedName: String, tempFileService: TempFileService) throws -> URL {
        // `uniqueFileURL` sanitizes the name and adds a UUID prefix.
        let url = try tempFileService.uniqueFileURL(suggestedName: suggestedName + ".txt")
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }
}

// MARK: - QuickLookCoordinator

enum QuickLookOrigin: Sendable, Equatable {
    case classic
    case island
}

enum QuickLookSessionKind: Sendable, Equatable {
    case shelf
    case favoriteFolders
}

enum QuickLookSourceID: Hashable, Sendable {
    case shelfItem(UUID)
    case favoriteFolder(UUID)
}

enum QuickLookPreviewContent: Equatable, Sendable {
    case file(URL)
    case text(String)
    case url(String)
}

struct QuickLookPreviewDescriptor: Equatable, Sendable {
    let id: QuickLookSourceID
    let title: String
    let content: QuickLookPreviewContent
}

enum QuickLookToggleBehavior: Sendable {
    /// Keyboard Space: dismiss whenever Quick Look is already visible, even if
    /// the current selection differs from the previewed session.
    case dismissIfVisible
    /// Context menu "Quick Look": toggle off only for the exact same session;
    /// otherwise switch preview to the requested item.
    case switchOrToggle
}

@MainActor
protocol QuickLookPanelControlling: AnyObject {
    var isVisible: Bool { get }
    var windowNumber: Int { get }
    var currentPreviewItemIndex: Int { get set }
    func attach(owner: QuickLookCoordinator)
    func reloadData()
    func makeKeyAndOrderFront()
    func orderOut()
}

@MainActor
private final class SharedQuickLookPanelController: QuickLookPanelControlling {
    let panel: QLPreviewPanel

    init(panel: QLPreviewPanel) {
        self.panel = panel
    }

    var isVisible: Bool { panel.isVisible }
    var windowNumber: Int { panel.windowNumber }
    var currentPreviewItemIndex: Int {
        get { panel.currentPreviewItemIndex }
        set { panel.currentPreviewItemIndex = newValue }
    }

    func attach(owner: QuickLookCoordinator) {
        panel.dataSource = owner
        panel.delegate = owner
    }

    func reloadData() { panel.reloadData() }
    func makeKeyAndOrderFront() { panel.makeKeyAndOrderFront(nil) }
    func orderOut() { panel.orderOut(nil) }
}

@MainActor
final class QuickLookCoordinator: NSObject, @MainActor QLPreviewPanelDataSource, @MainActor QLPreviewPanelDelegate {
    static let reopenCooldown: Duration = .milliseconds(200)

    /// Event-type-safe fingerprint for same-event bounce suppression. Avoids
    /// `NSEvent.eventNumber`, which throws `NSInternalInconsistencyException`
    /// on `.keyDown` events in AppKit.
    private struct DismissEventSignature: Equatable {
        let type: NSEvent.EventType
        let timestamp: TimeInterval
        let keyCode: UInt16?

        init?(_ event: NSEvent?) {
            guard let event, event.timestamp > 0 else { return nil }
            self.type = event.type
            self.timestamp = event.timestamp
            if event.type == .keyDown || event.type == .keyUp {
                self.keyCode = event.keyCode
            } else {
                self.keyCode = nil
            }
        }
    }

    /// One previewed item: its normalized descriptor and its Quick Look item with session resources.
    private struct PreviewEntry {
        let descriptor: QuickLookPreviewDescriptor
        let previewItem: ShelfPreviewItem
    }

    private let store: ShelfStore
    private let bookmarkService: BookmarkService
    private let tempFileService: TempFileService
    private let panelProvider: @MainActor () -> (any QuickLookPanelControlling)?
    private let activateApp: @MainActor () -> Void
    private let currentEvent: @MainActor () -> NSEvent?
    private let now: @MainActor () -> ContinuousClock.Instant
    private let logger = Log.make(category: "QuickLook")

    private var cachedPanel: (any QuickLookPanelControlling)?

    /// The current, flattened session. `session.map(\.descriptor)` tells whether
    /// the same set was triggered again (toggle off in `.switchOrToggle` mode).
    private var session: [PreviewEntry] = []
    private(set) var activeOrigin: QuickLookOrigin?
    private(set) var activeKind: QuickLookSessionKind?
    private var isDismissing = false
    private var lastDismissEventSignature: DismissEventSignature?
    private var suppressReopenUntil: ContinuousClock.Instant?
    /// Installed once, lazily, so launch doesn't create the shared panel.
    private var didInstallCloseObserver = false

    /// Fired right before activating the app and ordering Quick Look front,
    /// only after `session` is confirmed non-empty. Used to collapse the top
    /// Island so its level-33 window never obscures `QLPreviewPanel`.
    var onPanelWillPresent: (@MainActor (QuickLookOrigin) -> Void)?

    /// Fired at most once when the user closes the panel (never on
    /// `closeForShelfHide`). Receivers should defer focus transitions to the
    /// next main run-loop turn so a closing Space keyDown cannot re-enter.
    var onPanelClosed: (@MainActor (QuickLookOrigin) -> Void)?

    convenience init(store: ShelfStore,
                     bookmarkService: BookmarkService,
                     tempFileService: TempFileService) {
        self.init(
            store: store,
            bookmarkService: bookmarkService,
            tempFileService: tempFileService,
            panelProvider: {
                guard let panel = QLPreviewPanel.shared() else { return nil }
                return SharedQuickLookPanelController(panel: panel)
            },
            activateApp: {
                NSApp.activate(ignoringOtherApps: true)
            },
            currentEvent: {
                NSApp?.currentEvent
            },
            now: {
                ContinuousClock.now
            }
        )
    }

    init(store: ShelfStore,
         bookmarkService: BookmarkService,
         tempFileService: TempFileService,
         panelProvider: @escaping @MainActor () -> (any QuickLookPanelControlling)?,
         activateApp: @escaping @MainActor () -> Void = {},
         currentEvent: @escaping @MainActor () -> NSEvent? = { nil },
         now: @escaping @MainActor () -> ContinuousClock.Instant = { ContinuousClock.now }) {
        self.store = store
        self.bookmarkService = bookmarkService
        self.tempFileService = tempFileService
        self.panelProvider = panelProvider
        self.activateApp = activateApp
        self.currentEvent = currentEvent
        self.now = now
        super.init()
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    var isPreviewing: Bool {
        guard !session.isEmpty else { return false }
        return cachedPanel?.isVisible ?? false
    }

    /// Returns true when `windowNumber` belongs to the active Quick Look panel
    /// without lazily creating `QLPreviewPanel.shared()` while idle.
    func ownsWindow(windowNumber: Int) -> Bool {
        guard !session.isEmpty, windowNumber > 0 else { return false }
        return cachedPanel?.windowNumber == windowNumber
    }

    /// True right after a user dismiss when the same keyDown event or a quick
    /// responder bounce would otherwise reopen the panel.
    func shouldSuppressReopen(for event: NSEvent?) -> Bool {
        let effectiveEvent = event ?? currentEvent()
        if let signature = DismissEventSignature(effectiveEvent),
           signature == lastDismissEventSignature {
            return true
        }
        if let suppressReopenUntil, now() < suppressReopenUntil {
            return true
        }
        return false
    }

    // MARK: - Session control

    @discardableResult
    func toggle(contextItem: ShelfItem?,
                origin: QuickLookOrigin = .classic,
                behavior: QuickLookToggleBehavior = .switchOrToggle,
                triggeringEvent: NSEvent? = nil) -> Bool {
        let panelVisible = isPreviewing
        if panelVisible && behavior == .dismissIfVisible {
            dismiss(triggeringEvent: triggeringEvent)
            return true
        }
        if !panelVisible && shouldSuppressReopen(for: triggeringEvent) {
            return true
        }
        let sourceItems = QuickLookPreviewPlanner.previewItems(selection: store.selectedItems,
                                                               contextItem: contextItem)
        let descriptors = sourceItems.compactMap(descriptor(for:))
        let preferredID = contextItem.map { QuickLookSourceID.shelfItem($0.id) }
        return toggleResolved(
            descriptors: descriptors,
            preferredID: preferredID,
            origin: origin,
            kind: .shelf,
            behavior: behavior,
            triggeringEvent: triggeringEvent
        )
    }

    @discardableResult
    func toggle(descriptors: [QuickLookPreviewDescriptor],
                initialIndex: Int = 0,
                origin: QuickLookOrigin,
                kind: QuickLookSessionKind = .favoriteFolders,
                behavior: QuickLookToggleBehavior = .switchOrToggle,
                triggeringEvent: NSEvent? = nil) -> Bool {
        let preferredID = descriptors.indices.contains(initialIndex)
            ? descriptors[initialIndex].id
            : descriptors.first?.id
        return toggleResolved(
            descriptors: descriptors,
            preferredID: preferredID,
            origin: origin,
            kind: kind,
            behavior: behavior,
            triggeringEvent: triggeringEvent
        )
    }

    /// Follows Shelf selection changes while a Shelf preview is open. A
    /// now-empty selection keeps the current session (clearing the selection
    /// shouldn't close what the user is looking at). Never takes keyboard focus
    /// and never clobbers a Quick Access preview.
    func refreshPreview(contextItem: ShelfItem?) {
        guard isPreviewing, activeKind == .shelf, let origin = activeOrigin else { return }
        let sourceItems = QuickLookPreviewPlanner.previewItems(selection: store.selectedItems,
                                                               contextItem: contextItem)
        let descriptors = sourceItems.compactMap(descriptor(for:))
        guard !descriptors.isEmpty, descriptors != session.map(\.descriptor) else { return }
        let preferredID = contextItem.map { QuickLookSourceID.shelfItem($0.id) }
        present(descriptors,
                preferredID: preferredID,
                origin: origin,
                kind: .shelf,
                grabKeyFocus: false)
    }

    /// A user close (Space toggle, Esc): closes the panel, records bounce
    /// suppression, releases the session and notifies `onPanelClosed` once.
    func dismiss(triggeringEvent: NSEvent? = nil) {
        guard !isDismissing, !session.isEmpty else { return }
        recordDismiss(triggeringEvent: triggeringEvent)
        let closedOrigin = activeOrigin
        isDismissing = true
        if let panel = cachedPanel, panel.isVisible {
            panel.orderOut()
        }
        endSession()
        isDismissing = false
        if let closedOrigin {
            onPanelClosed?(closedOrigin)
        }
    }

    /// On shelf hide: closes and releases without restoring focus, since the
    /// panel is sliding out. When `origin` is given, ignores previews started
    /// from the other surface.
    func closeForShelfHide(origin: QuickLookOrigin? = nil) {
        guard !isDismissing, !session.isEmpty else { return }
        if let origin, activeOrigin != origin { return }
        isDismissing = true
        if let panel = cachedPanel, panel.isVisible {
            panel.orderOut()
        }
        endSession()
        isDismissing = false
    }

    /// Handles unhandled keyDown events forwarded by `QLPreviewPanel`. Media
    /// playback views intercept Space first for play/pause; images, PDFs,
    /// folders, and text fall through here for clean dismiss.
    func handlePanelKeyDown(_ event: NSEvent) -> Bool {
        var modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        modifiers.subtract([.capsLock, .function, .numericPad])
        guard modifiers.isEmpty else { return false }
        switch event.keyCode {
        case 49, 53: // Space / Escape
            if event.isARepeat { return true }
            dismiss(triggeringEvent: event)
            return true
        default:
            return false
        }
    }

    func handlePanelWillClose() {
        guard !isDismissing, !session.isEmpty else { return }
        recordDismiss(triggeringEvent: nil)
        let closedOrigin = activeOrigin
        endSession()
        if let closedOrigin {
            onPanelClosed?(closedOrigin)
        }
    }

    // MARK: - Session internals

    private func toggleResolved(
        descriptors: [QuickLookPreviewDescriptor],
        preferredID: QuickLookSourceID?,
        origin: QuickLookOrigin,
        kind: QuickLookSessionKind,
        behavior: QuickLookToggleBehavior,
        triggeringEvent: NSEvent?
    ) -> Bool {
        let panelVisible = isPreviewing
        if panelVisible && behavior == .dismissIfVisible {
            dismiss(triggeringEvent: triggeringEvent)
            return true
        }
        if !panelVisible && shouldSuppressReopen(for: triggeringEvent) {
            return true
        }
        if panelVisible,
           activeKind == kind,
           descriptors == session.map(\.descriptor) {
            let targetIndex = preferredID.flatMap { id in
                session.firstIndex { $0.descriptor.id == id }
            }
            let currentIndex = cachedPanel?.currentPreviewItemIndex
            if targetIndex == nil || targetIndex == currentIndex {
                dismiss(triggeringEvent: triggeringEvent)
                return true
            }
            if let targetIndex, let panel = cachedPanel {
                activeOrigin = origin
                panel.currentPreviewItemIndex = targetIndex
                onPanelWillPresent?(origin)
                activateApp()
                panel.makeKeyAndOrderFront()
                return true
            }
        }
        guard !descriptors.isEmpty else {
            if panelVisible { dismiss(triggeringEvent: triggeringEvent) }
            return false
        }
        present(descriptors,
                preferredID: preferredID,
                origin: origin,
                kind: kind,
                grabKeyFocus: true)
        return !session.isEmpty
    }

    private func present(
        _ descriptors: [QuickLookPreviewDescriptor],
        preferredID: QuickLookSourceID?,
        origin: QuickLookOrigin,
        kind: QuickLookSessionKind,
        grabKeyFocus: Bool
    ) {
        buildSession(from: descriptors)
        guard !session.isEmpty, let panel = resolvePanel() else {
            endSession()
            if let panel = cachedPanel, panel.isVisible {
                isDismissing = true
                panel.orderOut()
                isDismissing = false
            }
            return
        }
        activeOrigin = origin
        activeKind = kind
        lastDismissEventSignature = nil
        suppressReopenUntil = nil
        installCloseObserverIfNeeded(for: panel)
        // The panel is shared; point it at this coordinator for every session.
        panel.attach(owner: self)
        panel.reloadData()
        panel.currentPreviewItemIndex = preferredID.flatMap { id in
            session.firstIndex { $0.descriptor.id == id }
        } ?? 0
        if grabKeyFocus || !panel.isVisible {
            onPanelWillPresent?(origin)
            activateApp()
            panel.makeKeyAndOrderFront()
        }
    }

    private func resolvePanel() -> (any QuickLookPanelControlling)? {
        if let cachedPanel { return cachedPanel }
        let panel = panelProvider()
        cachedPanel = panel
        return panel
    }

    private func recordDismiss(triggeringEvent: NSEvent?) {
        let event = triggeringEvent ?? currentEvent()
        if let signature = DismissEventSignature(event) {
            lastDismissEventSignature = signature
        }
        suppressReopenUntil = now() + Self.reopenCooldown
    }

    /// Releases the previous session first. An item that fails to resolve is
    /// logged and skipped.
    private func buildSession(from descriptors: [QuickLookPreviewDescriptor]) {
        endSession()
        var entries: [PreviewEntry] = []
        for descriptor in descriptors {
            if let previewItem = makePreviewItem(for: descriptor) {
                entries.append(PreviewEntry(descriptor: descriptor, previewItem: previewItem))
            } else {
                logger.error("Skipping Quick Look item '\(descriptor.title, privacy: .public)': could not create preview item")
            }
        }
        session = entries
    }

    /// Balances `stopAccessing` and deletes the session's temporary files.
    /// Deliberately leaves `panel.dataSource` / `delegate` intact; returning 0
    /// from `numberOfPreviewItems` avoids AppKit's controller-less warnings.
    private func endSession() {
        for entry in session {
            if let accessedURL = entry.previewItem.accessedURL {
                bookmarkService.stopAccessing(accessedURL)
            }
            if let temporaryFileURL = entry.previewItem.temporaryFileURL {
                try? tempFileService.removeMaterializedFile(at: temporaryFileURL)
            }
        }
        session = []
        activeOrigin = nil
        activeKind = nil
    }

    private func descriptor(for item: ShelfItem) -> QuickLookPreviewDescriptor? {
        switch item.kind {
        case .file, .folder, .image:
            guard let url = ItemActions.resolveFileURL(for: item, bookmarkService: bookmarkService) else {
                logger.error("Skipping Quick Look item '\(item.displayName, privacy: .public)': could not resolve a preview URL")
                return nil
            }
            return QuickLookPreviewDescriptor(
                id: .shelfItem(item.id),
                title: item.displayName,
                content: .file(url)
            )
        case .text:
            guard let text = item.text, !text.isEmpty else { return nil }
            return QuickLookPreviewDescriptor(
                id: .shelfItem(item.id),
                title: item.displayName,
                content: .text(text)
            )
        case .url:
            guard let urlString = item.urlString, !urlString.isEmpty else { return nil }
            return QuickLookPreviewDescriptor(
                id: .shelfItem(item.id),
                title: item.displayName,
                content: .url(urlString)
            )
        case .stack:
            // Stacks were expanded by QuickLookPreviewPlanner; defensive.
            return nil
        }
    }

    private func makePreviewItem(for descriptor: QuickLookPreviewDescriptor) -> ShelfPreviewItem? {
        switch descriptor.content {
        case .file(let url):
            // Access is held for the session and balanced in `endSession`. When start
            // fails, BookmarkService has already rolled its count back.
            let accessedURL = bookmarkService.startAccessing(url) ? url : nil
            return ShelfPreviewItem(url: url, title: descriptor.title,
                                    accessedURL: accessedURL, temporaryFileURL: nil)
        case .text(let text):
            guard !text.isEmpty,
                  let url = try? ItemActions.writeTextToTemporaryFile(text, suggestedName: descriptor.title,
                                                                      tempFileService: tempFileService) else {
                return nil
            }
            return ShelfPreviewItem(url: url, title: descriptor.title,
                                    accessedURL: nil, temporaryFileURL: url)
        case .url(let urlString):
            // Nothing is downloaded: preview the URL as text.
            guard !urlString.isEmpty,
                  let url = try? ItemActions.writeTextToTemporaryFile(urlString, suggestedName: descriptor.title,
                                                                      tempFileService: tempFileService) else {
                return nil
            }
            return ShelfPreviewItem(url: url, title: descriptor.title,
                                    accessedURL: nil, temporaryFileURL: url)
        }
    }

    // MARK: - Panel close observation

    private func installCloseObserverIfNeeded(for panel: any QuickLookPanelControlling) {
        guard !didInstallCloseObserver,
              let realPanel = (panel as? SharedQuickLookPanelController)?.panel else { return }
        didInstallCloseObserver = true
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(panelWillClose(_:)),
            name: NSWindow.willCloseNotification,
            object: realPanel
        )
    }

    @objc private func panelWillClose(_ notification: Notification) {
        handlePanelWillClose()
    }
}

// MARK: - QLPreviewPanelDataSource / QLPreviewPanelDelegate

extension QuickLookCoordinator {
    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        session.count
    }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        guard session.indices.contains(index) else { return nil }
        return session[index].previewItem
    }

    func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        guard let event, event.type == .keyDown else { return false }
        return handlePanelKeyDown(event)
    }
}

// MARK: - ShelfPreviewItem

/// A preview item that also carries its session resources (security-scoped
/// access, temporary files), released by the coordinator at session end.
private final class ShelfPreviewItem: NSObject, QLPreviewItem {
    let previewItemURL: URL?
    let previewItemTitle: String?
    /// nil when not needed or when start failed.
    let accessedURL: URL?
    /// A temporary .txt (text and URL previews), deleted at session end.
    let temporaryFileURL: URL?

    init(url: URL, title: String, accessedURL: URL?, temporaryFileURL: URL?) {
        self.previewItemURL = url
        self.previewItemTitle = title
        self.accessedURL = accessedURL
        self.temporaryFileURL = temporaryFileURL
        super.init()
    }
}

// MARK: - SwiftUI environment

struct ShelfFileServices: Sendable {
    let bookmarks: BookmarkService
    let tempFiles: TempFileService
}

extension EnvironmentValues {
    @Entry var quickLookCoordinator: QuickLookCoordinator? = nil
    @Entry var shelfFileServices: ShelfFileServices? = nil
}
