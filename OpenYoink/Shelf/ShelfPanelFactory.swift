import AppKit
import SwiftUI

extension ShelfWindowController {
    func makePanel(
        presentationStyle: ShelfPresentationStyle,
        dropTargetState: DropTargetState,
        gridGeometry: ShelfGridGeometry,
        dragOutController: DragOutController
    ) -> ShelfPanel {
        let panel = ShelfPanel(
            contentRect: NSRect(origin: .zero,
                                size: NSSize(width: settings.shelfWidth, height: 600)),
            styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        // SwiftUI presentation preferences alone don't set AppKit controls'
        // appearance inside this custom, non-activating Island panel.
        let airDrop = islandModules.airDropCoordinator
        if presentationStyle == .island {
            panel.appearance = NSAppearance(named: .darkAqua)
            airDrop.willScheduleShare = { [weak self] in self?.beginIslandAirDropCollapseHandoff() }
            airDrop.prepareToShare = { [weak self] in self?.prepareIslandForAirDrop() }
            airDrop.onReadAccessDenied = { [weak self] in self?.itemRecoveryController.refreshAll() }
            airDrop.onPartialShare = { [weak self] message in self?.notices.show(message) }
        }
        let focusPanel: @MainActor () -> Void = { [weak self, weak panel] in
            guard let panel else { return }
            if presentationStyle == .island,
               self?.islandActivityCoordinator.surfaceState.isExpanded != true {
                return
            }
            panel.makeKey()
            if let editor = panel.firstResponder as? NSTextView, editor.isFieldEditor {
                _ = panel.makeFirstResponder(nil)
            }
        }
        let hostingController = NSHostingController(
            rootView: ShelfPresentationRootView(
                presentationStyle: presentationStyle,
                onPerformRecovery: { [weak self] action in
                    self?.itemRecoveryController.perform(action)
                },
                onOpenSettings: { [weak self] in
                    self?.onOpenSettings()
                }
            )
                .environment(store)
                .environment(dropTargetState)
                .environment(settings)
                .environment(gridGeometry)
                .environment(interaction)
                .environment(notices)
                .environment(transferStore)
                .environment(islandActivityCoordinator)
                .environment(islandModules.islandModuleRegistry)
                .environment(islandModules.islandModuleContainer)
                .environment(islandModules.islandTimerStore)
                .environment(islandModules.systemStatusModuleStore)
                .environment(islandModules.exitIPLocationService)
                .environment(islandModules.favoriteFoldersStore)
                .environment(favoriteFolderDropCoordinator)
                .environment(airDrop)
                .environment(\.shelfFileServices,
                              ShelfFileServices(bookmarks: bookmarkService, tempFiles: tempFileService))
                .environment(\.dragOutController, dragOutController)
                .environment(\.quickLookCoordinator, quickLookCoordinator)
                .environment(\.itemRecoveryController, itemRecoveryController)
                .environment(\.shelfActionRunner, shelfActionRunner)
                .environment(\.accessibilityAnnouncementCenter,
                              accessibilityAnnouncementCenter)
                .environment(\.shelfRevealState,
                             presentationStyle == .classic ? classicReveal : nil)
                .environment(\.shelfHideAction, { [weak self] in
                    if presentationStyle == .island {
                        self?.collapseIsland(animated: true)
                    } else {
                        self?.hideShelf(animated: true)
                    }
                })
                .environment(\.panelFocusAction, focusPanel)
                .environment(\.shelfFocusAction, { [weak self] in
                    if presentationStyle == .island {
                        self?.islandActivityCoordinator.focusedZone = .shelf
                    }
                    focusPanel()
                })
                .environment(\.shelfUserRemovalAction, { [weak self] action in
                    guard let self else { action(); return }
                    self.withUserRemoval(action)
                })
        )
        let dropOverride: DragContainerDropOverride? = presentationStyle == .island
            ? airDrop.makeDropOverride(
                folders: favoriteFolderDropCoordinator,
                isDashboardActive: { [weak self] in
                    guard let self else { return false }
                    return self.islandActivityCoordinator.surfaceState.isExpanded
                        && !self.islandActivityCoordinator.isShowingModuleLibrary
                },
                showsAirDropBar: { [weak self] in
                    self?.islandActivityCoordinator.currentLayout?.showsAirDropBar == true
                },
                hasFolders: { [weak self] in self?.islandModules.islandModuleRegistry.isEnabled(.folders) == true },
                hasShelf: { [weak self] in self?.islandModules.islandModuleRegistry.isEnabled(.shelf) == true }
            )
            : nil
        panel.contentView = DragContainerView(
            store: store,
            dropHandler: dropHandler,
            dropTargetState: dropTargetState,
            gridGeometry: gridGeometry,
            dropOverride: dropOverride,
            acceptsShelfDrops: { [weak self] in
                if presentationStyle == .classic { return true }
                return self?.islandModules.islandModuleRegistry.isEnabled(.shelf) ?? false
            },
            onDestinationEntered: { [weak self] sequenceNumber in
                guard presentationStyle == .classic else { return }
                self?.onClassicDestinationEntered?(sequenceNumber)
            },
            onDestinationEnded: { [weak self] sequenceNumber, accepted in
                if presentationStyle == .classic {
                    self?.onClassicDestinationEnded?(sequenceNumber, accepted)
                } else {
                    self?.handleIslandPanelDestinationEnded(accepted: accepted)
                }
            },
            onInternalFileDragEntered: { [weak self] in
                if presentationStyle == .island { self?.handleIslandInternalFileDragEntered() }
            },
            onExternalDragHoverChanged: { [weak self] active, pasteboardTypes in
                guard presentationStyle == .island else { return }
                self?.handleIslandPanelExternalDragHoverChanged(active, pasteboardTypes: pasteboardTypes)
            },
            contentViewController: hostingController
        )
        panel.contentView?.wantsLayer = true
        panel.contentView?.layer?.backgroundColor = NSColor.clear.cgColor

        panel.onKeyDown = { [weak self] event in
            guard let self else { return false }
            let targetModule: IslandModuleID
            if presentationStyle == .island {
                let hasShelf = islandModules.islandModuleRegistry.isEnabled(.shelf)
                let hasFolders = islandModules.islandModuleRegistry.isEnabled(.folders)
                targetModule = (hasFolders && (!hasShelf || islandActivityCoordinator.focusedZone == .folders))
                    ? .folders
                    : .shelf
            } else {
                targetModule = islandActivityCoordinator.selectedModule
            }
            return keyboardRouter.handle(event, in: panel, isIsland: presentationStyle == .island,
                                         module: targetModule)
        }
        return panel
    }
}
