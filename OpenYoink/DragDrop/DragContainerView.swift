import AppKit

enum DragOverrideEvaluation: Equatable {
    case untargeted
    case accepted
    case rejected
}

/// Optional destination override for module-specific drops. When active it
/// owns the complete drop decision, so a rejected file cannot silently fall
/// through into the shared ShelfStore behind another module's UI.
@MainActor
struct DragContainerDropOverride {
    let isActive: @MainActor () -> Bool
    let evaluate: @MainActor (DragContainerDropContext) -> DragOverrideEvaluation
    let perform: @MainActor (DragContainerDropContext) -> Bool
    var reset: @MainActor () -> Void = {}
    /// When true, drops outside the override's hit targets fall through to the
    /// shared Shelf destination (used by the unified Island dashboard).
    var fallsThroughWhenUnhandled: @MainActor () -> Bool = { false }
}

@MainActor
struct DragContainerDropContext {
    let pasteboard: NSPasteboard
    let location: CGPoint
    let isInternal: Bool
    let internalItems: [ShelfItem]?
}

/// Drop hover state, driven by `DragContainerView` and rendered by
/// `ShelfView` (highlight, insertion marker, copy/move hint).
@MainActor
@Observable
final class DropTargetState {
    /// A drag is hovering over the shelf and can be accepted.
    var isTargeted = false
    /// Insert before the card at this index; `items.count` means after the last.
    var insertionIndex: Int?

    var mode: DropInMode = .copy
    /// Internal Shelf-card drags reorder existing items instead of importing.
    var isReordering = false

    func reset() {
        isTargeted = false
        insertionIndex = nil
        mode = .copy
        isReordering = false
    }
}

/// - Internal Shelf-card drags reorder existing items without importing;
///   external drops call `DropImportCoordinator`, synchronously adding items
///   and finishing asynchronous materializations through callbacks.

@MainActor
final class DragContainerView: NSView {
    private static let reorderActivationRatio: CGFloat = 0.10
    private let store: ShelfStore
    private let dropHandler: ShelfDropHandler
    private let dropTargetState: DropTargetState
    private let gridGeometry: ShelfGridGeometry
    private let dropOverride: DragContainerDropOverride?
    private let acceptsShelfDrops: @MainActor () -> Bool
    private let onDestinationEntered: (Int) -> Void
    private let onDestinationEnded: (Int, Bool) -> Void
    private let onInternalFileDragEntered: () -> Void
    private let onExternalDragHoverChanged: (Bool, [NSPasteboard.PasteboardType]) -> Void
    private var isExternalDragHovering = false
    private var lastExternalDragTypes: [NSPasteboard.PasteboardType] = []
    private var currentDestinationSequenceNumber: Int?
    /// Smoothed travel of the dragged card center, used to tell a horizontal
    /// find-the-slot move from a vertical row change.
    private var reorderTravel = CGVector.zero
    private var lastReorderCenter: CGPoint?
    /// `addSubview` retains only the view, so the controller is held here.
    private let contentViewController: NSViewController

    init(store: ShelfStore,
         dropHandler: ShelfDropHandler,
         dropTargetState: DropTargetState,
         gridGeometry: ShelfGridGeometry,
         dropOverride: DragContainerDropOverride? = nil,
         acceptsShelfDrops: @escaping @MainActor () -> Bool = { true },
         onDestinationEntered: @escaping (Int) -> Void = { _ in },
         onDestinationEnded: @escaping (Int, Bool) -> Void = { _, _ in },
         onInternalFileDragEntered: @escaping () -> Void = {},
         onExternalDragHoverChanged: @escaping (Bool, [NSPasteboard.PasteboardType]) -> Void = { _, _ in },
         contentViewController: NSViewController) {
        self.store = store
        self.dropHandler = dropHandler
        self.dropTargetState = dropTargetState
        self.gridGeometry = gridGeometry
        self.dropOverride = dropOverride
        self.acceptsShelfDrops = acceptsShelfDrops
        self.onDestinationEntered = onDestinationEntered
        self.onDestinationEnded = onDestinationEnded
        self.onInternalFileDragEntered = onInternalFileDragEntered
        self.onExternalDragHoverChanged = onExternalDragHoverChanged
        self.contentViewController = contentViewController
        super.init(frame: .zero)

        // The Island paints only its custom silhouette. Keep both AppKit host
        // layers genuinely transparent so the rectangular NSView bounds never
        // become a gray plate behind the screen-attached surface.
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor

        let contentView = contentViewController.view
        contentView.wantsLayer = true
        contentView.layer?.backgroundColor = NSColor.clear.cgColor
        contentView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(contentView)
        NSLayoutConstraint.activate([
            contentView.leadingAnchor.constraint(equalTo: leadingAnchor),
            contentView.trailingAnchor.constraint(equalTo: trailingAnchor),
            contentView.topAnchor.constraint(equalTo: topAnchor),
            contentView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])

        registerForDraggedTypes(PasteboardTypes.dragInTypes)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("DragContainerView is created programmatically")
    }

    // MARK: - NSDraggingDestination

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        currentDestinationSequenceNumber = sender.draggingSequenceNumber
        onDestinationEntered(sender.draggingSequenceNumber)
        if sender.draggingSource == nil {
            setExternalDragHovering(true, pasteboardTypes: sender.draggingPasteboard.types ?? [])
        } else if let source = sender.draggingSource as? DragSessionController, source.carriesShareableFiles {
            onInternalFileDragEntered()
        }
        return evaluateDragHover(
            context: dropContext(sender),
            isInitialEntry: true,
            reorderSource: shelfReorderSource(from: sender),
            sender: sender
        )
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        // The global monitor delivers drag-start on the main actor. Repeating
        // this idempotent registration also covers entering before that delivery.
        onDestinationEntered(sender.draggingSequenceNumber)
        if sender.draggingSource == nil {
            setExternalDragHovering(true, pasteboardTypes: sender.draggingPasteboard.types ?? [])
        }
        return evaluateDragHover(
            context: dropContext(sender),
            isInitialEntry: false,
            reorderSource: shelfReorderSource(from: sender),
            sender: sender
        )
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        setExternalDragHovering(false)
        resetReorderTravel()
        dropTargetState.reset()
        dropOverride?.reset()
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        true
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        var accepted = false
        defer {
            setExternalDragHovering(false)
            dropTargetState.reset()
            dropOverride?.reset()
            onDestinationEnded(sender.draggingSequenceNumber, accepted)
        }
        let outcome = executeDrop(
            context: dropContext(sender),
            reorderSource: shelfReorderSource(from: sender),
            sender: sender
        )
        accepted = outcome.accepted
        if outcome.accepted && outcome.handledByOverride {
            (sender.draggingSource as? DragSessionController)?.acceptedByIslandOverride = true
        }
        return accepted
    }

    /// Evaluates hover acceptance across an optional module override and the
    /// shared Shelf destination (gated by `acceptsShelfDrops`).
    func evaluateDropOperation(
        context: DragContainerDropContext,
        isInitialEntry: Bool = true
    ) -> NSDragOperation {
        evaluateDragHover(
            context: context,
            isInitialEntry: isInitialEntry,
            reorderSource: nil,
            sender: nil
        )
    }

    /// Executes a drop against an active module override or the shared Shelf
    /// destination (gated by `acceptsShelfDrops`).
    func performDropOperation(context: DragContainerDropContext) -> Bool {
        executeDrop(context: context, reorderSource: nil, sender: nil).accepted
    }

    private func overrideEvaluation(for context: DragContainerDropContext) -> DragOverrideEvaluation {
        guard let dropOverride, dropOverride.isActive() else { return .untargeted }
        let evaluation = dropOverride.evaluate(context)
        guard evaluation == .untargeted else { return evaluation }
        dropOverride.reset()
        return dropOverride.fallsThroughWhenUnhandled() ? .untargeted : .rejected
    }

    private func evaluateDragHover(
        context: DragContainerDropContext,
        isInitialEntry: Bool,
        reorderSource: DragSessionController?,
        sender: NSDraggingInfo?
    ) -> NSDragOperation {
        switch overrideEvaluation(for: context) {
        case .accepted:
            dropTargetState.reset()
            return .copy
        case .rejected:
            dropTargetState.reset()
            return []
        case .untargeted:
            break
        }
        guard acceptsShelfDrops() else {
            dropTargetState.reset()
            return []
        }
        if let source = reorderSource, let sender {
            if isInitialEntry {
                resetReorderTravel()
                dropTargetState.mode = .copy
            }
            dropTargetState.isTargeted = true
            dropTargetState.isReordering = true
            updateReorderInsertionIndex(sender, source: source)
            return .copy
        }
        // Ordinary internal drags are not imported back into the shelf. A
        // Shelf reorder is handled above; tutorial drags retain their import
        // path so onboarding can finish normally.
        guard dropHandler.accepts(context.pasteboard, isInternal: context.isInternal) else {
            dropTargetState.reset()
            return []
        }
        dropTargetState.isTargeted = true
        dropTargetState.isReordering = false
        dropTargetState.mode = dropHandler.mode(for: context.pasteboard)
        dropTargetState.insertionIndex = insertionIndex(for: context.location)
        return .copy
    }

    private func executeDrop(
        context: DragContainerDropContext,
        reorderSource: DragSessionController?,
        sender: NSDraggingInfo?
    ) -> (accepted: Bool, handledByOverride: Bool) {
        switch overrideEvaluation(for: context) {
        case .accepted:
            dropTargetState.reset()
            return (dropOverride?.perform(context) == true, true)
        case .rejected:
            dropTargetState.reset()
            return (false, false)
        case .untargeted:
            break
        }
        guard acceptsShelfDrops() else {
            dropTargetState.reset()
            return (false, false)
        }
        if let source = reorderSource, let sender {
            updateReorderInsertionIndex(sender, source: source)
            let destination = dropTargetState.insertionIndex ?? store.items.count
            let moved = store.move(ids: source.topLevelItemIDs, toOffset: destination)
            if moved { source.acceptShelfReorder() }
            return (moved, false)
        }
        let imported = dropHandler.performDrop(
            from: context.pasteboard,
            isInternal: context.isInternal,
            at: dropTargetState.insertionIndex
        )
        return (imported, false)
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        // Cancellation, rejection, or a drop elsewhere has no perform callback.
        // After perform this is an idempotent no-op in the session state machine.
        setExternalDragHovering(false)
        onDestinationEnded(sender.draggingSequenceNumber, false)
        guard currentDestinationSequenceNumber == sender.draggingSequenceNumber else { return }
        currentDestinationSequenceNumber = nil
        resetReorderTravel()
        dropTargetState.reset()
        dropOverride?.reset()
    }

    override func concludeDragOperation(_ sender: NSDraggingInfo?) {
        setExternalDragHovering(false)
        resetReorderTravel()
        dropTargetState.reset()
        dropOverride?.reset()
    }

    // MARK: - Helpers

    private func setExternalDragHovering(
        _ active: Bool,
        pasteboardTypes: [NSPasteboard.PasteboardType] = []
    ) {
        let normalizedTypes = active ? pasteboardTypes : []
        guard isExternalDragHovering != active || (active && lastExternalDragTypes != normalizedTypes) else {
            return
        }
        isExternalDragHovering = active
        lastExternalDragTypes = normalizedTypes
        onExternalDragHoverChanged(active, normalizedTypes)
    }

    private func dropContext(_ sender: NSDraggingInfo) -> DragContainerDropContext {
        // AppKit supplies window coordinates from the bottom left. SwiftUI
        // reports .global target frames from the hosting root's top left.
        .init(pasteboard: sender.draggingPasteboard,
              location: CGPoint(x: sender.draggingLocation.x, y: bounds.height - sender.draggingLocation.y),
              isInternal: sender.draggingSource != nil,
              internalItems: (sender.draggingSource as? DragSessionController)?.itemsForIslandDrop)
    }

    /// Internal reorder follows the dragged card center rather than the mouse
    /// pointer, so grabbing any edge of a wide card behaves symmetrically.
    private func updateReorderInsertionIndex(_ sender: NSDraggingInfo,
                                             source: DragSessionController) {
        let rawLocation = sender.draggingLocation
        let offset = source.dragAnchorOffset
        let centerLocation = CGPoint(x: rawLocation.x + offset.width,
                                     y: rawLocation.y + offset.height)
        let point = CGPoint(x: centerLocation.x,
                            y: bounds.height - centerLocation.y)
        let activation = reorderActivation(following: point)
        let insertionIndex = insertionIndex(
            for: point,
            activation: activation,
            activationRatio: Self.reorderActivationRatio
        )
        dropTargetState.insertionIndex = insertionIndex
    }

    /// Horizontal drags keep the entry-edge thresholds so both directions feel
    /// equally eager. Rows entered from above or below have no horizontal entry
    /// edge: using one leaves the slot about one card off in the travel
    /// direction and forces an extra sideways push, so vertical-dominant drags
    /// fall back to the card's horizontal center.
    private func reorderActivation(following point: CGPoint)
        -> DropInsertionLocator.Activation {
        if let last = lastReorderCenter {
            let dx = point.x - last.x
            let dy = point.y - last.y
            reorderTravel = CGVector(dx: reorderTravel.dx * 0.65 + dx * 0.35,
                                     dy: reorderTravel.dy * 0.65 + dy * 0.35)
        }
        lastReorderCenter = point
        guard abs(reorderTravel.dx) >= abs(reorderTravel.dy),
              reorderTravel.dx != 0 else {
            return .center
        }
        return reorderTravel.dx > 0 ? .leading : .trailing
    }

    private func insertionIndex(for point: CGPoint,
                                activation: DropInsertionLocator.Activation = .center,
                                activationRatio: CGFloat = 0.10) -> Int {
        let frames: [(index: Int, frame: CGRect)] = store.items.enumerated().compactMap { index, item in
            gridGeometry.cardFrames[item.id].map { (index, $0) }
        }
        return DropInsertionLocator.insertionIndex(
            for: point,
            frames: frames,
            itemCount: store.items.count,
            activation: activation,
            activationRatio: activationRatio
        )
    }

    private func shelfReorderSource(from sender: NSDraggingInfo) -> DragSessionController? {
        guard let source = sender.draggingSource as? DragSessionController,
              source.canReorderOnShelf,
              store.visibleItems.count == store.items.count,
              source.topLevelItemIDs.isSubset(of: Set(store.items.map(\.id))),
              !dropHandler.isTutorialDrag(sender.draggingPasteboard) else {
            return nil
        }
        return source
    }

    /// A new drag must not inherit the direction of the previous one.
    private func resetReorderTravel() {
        reorderTravel = .zero
        lastReorderCenter = nil
    }
}
