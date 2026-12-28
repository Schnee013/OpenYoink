import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct FavoriteFoldersModuleView: View {
    static func columnCount(usesWideGrid: Bool) -> Int {
        usesWideGrid ? 3 : 2
    }

    var isCompact = false
    var usesWideGrid = false
    var onInteract: (() -> Void)?

    @Environment(FavoriteFoldersStore.self) private var store
    @Environment(FavoriteFolderDropCoordinator.self) private var copyCoordinator
    @Environment(DropTargetState.self) private var dropTargetState
    @Environment(SettingsStore.self) private var settings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var addPanel: NSOpenPanel?
    @State private var isAddButtonHovering = false
    @State private var renameTargetID: UUID?
    @State private var renameText = ""

    private var columns: [GridItem] {
        let minimum: CGFloat = isCompact ? 0 : 120
        let spacing = IslandGeometryResolver.foldersGridSpacing
        return Array(
            repeating: GridItem(.flexible(minimum: minimum), spacing: spacing),
            count: Self.columnCount(usesWideGrid: usesWideGrid)
        )
    }

    var body: some View {
        VStack(spacing: isCompact ? IslandGeometryResolver.workspaceCardSpacing : 10) {
            if isCompact {
                compactHeader
            } else {
                fullHeader
            }

            if let noticeMessage = store.noticeMessage {
                notice(message: noticeMessage, isError: store.noticeIsError)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }

            if copyCoordinator.isCopying {
                HStack(spacing: 6) {
                    ProgressView(value: Double(copyCoordinator.completed), total: Double(max(1, copyCoordinator.total)))
                    Text("\(copyCoordinator.completed)/\(copyCoordinator.total)")
                        .font(.system(size: 10).monospacedDigit())
                    Button("Cancel") { copyCoordinator.cancelCopy() }
                        .buttonStyle(.plain)
                        .font(.system(size: 10, weight: .semibold))
                }
                .frame(height: isCompact ? IslandGeometryResolver.foldersCopyStatusHeight : nil)
            } else if let message = copyCoordinator.message {
                Text(message)
                    .font(isCompact ? .system(size: 9.5) : .caption)
                    .foregroundStyle(IslandVisualStyle.secondaryText)
                    .lineLimit(isCompact ? 1 : 2)
                    .frame(height: isCompact ? IslandGeometryResolver.foldersCopyStatusHeight : nil)
            }

            if store.items.isEmpty {
                if isCompact {
                    let isAdaptive = settings.islandAdaptiveWorkspaceHeightEnabled
                    IslandWorkspacePrompt(
                        title: "No favorites",
                        message: "Add files or folders you open often.",
                        systemImage: "folder.badge.plus",
                        iconColor: .white.opacity(isAdaptive ? 0.36 : 0.30),
                        style: isAdaptive ? .compactHorizontal : .classicVertical,
                        classicTitleOpacity: 0.76
                    )
                } else {
                    IslandEmptyState(
                        title: "No favorites",
                        message: "Add files or folders you open often.",
                        systemImage: "folder.badge.plus"
                    )
                }
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: IslandGeometryResolver.foldersGridSpacing) {
                        ForEach(store.items) { item in
                            FavoriteFolderTile(
                                item: item,
                                isSelected: store.selectedID == item.id,
                                isUnavailable: store.isUnavailable(item.id),
                                isCompact: isCompact,
                                onInteract: onInteract,
                                onRename: {
                                    renameText = item.displayName
                                    renameTargetID = item.id
                                }
                            )
                            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
                                copyCoordinator.tileFrames[item.id] = $0
                            }
                            .onDisappear { copyCoordinator.tileFrames.removeValue(forKey: item.id) }
                        }
                    }
                    .padding(.vertical, IslandGeometryResolver.foldersGridVerticalInset)
                }
                .scrollIndicators(.automatic)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { copyCoordinator.viewport = $0 }
                .onDisappear { copyCoordinator.viewport = .zero }
            }
        }
        .padding(isCompact ? IslandGeometryResolver.workspaceCardPadding : 2)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background {
            if isCompact {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(
                        copyCoordinator.target == .addFavorite
                            ? Color.accentColor.opacity(0.11)
                            : Color.white.opacity(0.042)
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(
                                copyCoordinator.target == .addFavorite
                                    ? Color.accentColor.opacity(0.85)
                                    : copyCoordinator.target != nil
                                        ? Color.accentColor.opacity(0.40)
                                        : IslandVisualStyle.hairline,
                                lineWidth: copyCoordinator.target == .addFavorite
                                    ? 1.75
                                    : (copyCoordinator.target != nil ? 1 : 0.75)
                            )
                    }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: isCompact ? 12 : 8, style: .continuous))
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { copyCoordinator.addFrame = $0 }
        .onDisappear {
            copyCoordinator.tileFrames.removeAll()
            copyCoordinator.viewport = .zero
            copyCoordinator.addFrame = .zero
            copyCoordinator.resetTarget()
        }
        .overlay {
            if !isCompact && (copyCoordinator.target == .addFavorite || dropTargetState.isTargeted) {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.accentColor, lineWidth: 2)
                    .background {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.accentColor.opacity(0.08))
                    }
                    .allowsHitTesting(false)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16),
                   value: store.noticeMessage)
        .alert("Rename Favorite", isPresented: renameAlertPresented) {
            TextField("Name", text: $renameText)
            Button("Cancel", role: .cancel) {
                renameTargetID = nil
            }
            Button("Save") {
                if let renameTargetID {
                    store.rename(renameTargetID, to: renameText)
                }
                renameTargetID = nil
            }
        }
    }

    private var compactHeader: some View {
        HStack(spacing: 6) {
            Image(systemName: "folder.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color.accentColor)
            Text("Quick Access")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white.opacity(0.92))
            if !store.items.isEmpty {
                Text("\(store.items.count)")
                    .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(0.48))
            }
            Spacer(minLength: 4)
            Button(action: chooseFolders) {
                Image(systemName: "plus")
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundStyle(Color.white)
                    .frame(width: 24, height: 24)
                    .background {
                        Circle()
                            .fill(Color.accentColor.opacity(isAddButtonHovering ? 1 : 0.88))
                    }
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .onHover { isAddButtonHovering = $0 }
            .accessibilityLabel(Text("Add files or folders"))
            .help(Text("Add files or folders"))
        }
        .frame(height: IslandGeometryResolver.workspaceHeaderHeight)
    }

    private var fullHeader: some View {
        IslandModuleHeader(
            title: "Quick Access",
            subtitle: headerSubtitle,
            systemImage: "folder"
        )
        .overlay(alignment: .trailing) {
            Button(action: chooseFolders) {
                Image(systemName: "plus")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(Color.white)
                    .frame(width: 30, height: 30)
                    .background {
                        Circle()
                            .fill(Color.accentColor.opacity(isAddButtonHovering ? 1 : 0.9))
                            .overlay {
                                Circle()
                                    .strokeBorder(Color.white.opacity(0.3), lineWidth: 1)
                            }
                            .shadow(
                                color: Color.accentColor.opacity(isAddButtonHovering ? 0.45 : 0.3),
                                radius: isAddButtonHovering ? 6 : 4,
                                y: 2
                            )
                    }
                    .contentShape(Circle())
                    .scaleEffect(isAddButtonHovering ? 1.06 : 1)
            }
            .buttonStyle(.plain)
            .onHover { hovering in
                isAddButtonHovering = hovering
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14),
                       value: isAddButtonHovering)
            .accessibilityLabel(Text("Add files or folders"))
            .help(Text("Add files or folders"))
        }
    }

    private var headerSubtitle: String {
        if store.items.isEmpty { return String(localized: "Files & folders") }
        return String(localized: "Files & folders") + " · \(store.items.count)"
    }

    private var renameAlertPresented: Binding<Bool> {
        Binding(
            get: { renameTargetID != nil },
            set: { presented in
                if !presented { renameTargetID = nil }
            }
        )
    }

    private func notice(message: String, isError: Bool) -> some View {
        HStack(spacing: 7) {
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(isError ? Color.orange : Color.green)
            Text(message)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(IslandVisualStyle.secondaryText)
                .lineLimit(2)
            Spacer(minLength: 4)
            Button {
                store.dismissNotice()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .frame(width: 20, height: 20)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Dismiss"))
        }
        .padding(.horizontal, 9)
        .padding(.vertical, isCompact ? 0 : 6)
        .frame(height: isCompact ? IslandGeometryResolver.foldersNoticeHeight : nil)
        .background {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color.white.opacity(0.055))
        }
    }

    private func chooseFolders() {
        guard addPanel == nil else { return }
        let panel = NSOpenPanel()
        panel.title = String(localized: "Add to Quick Access")
        panel.prompt = String(localized: "Add")
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.canCreateDirectories = false
        panel.allowsMultipleSelection = true
        panel.treatsFilePackagesAsDirectories = false
        addPanel = panel

        NSApp.activate(ignoringOtherApps: true)
        panel.begin { response in
            Task { @MainActor in
                addPanel = nil
                guard response == .OK else { return }
                _ = store.addFolders(panel.urls)
            }
        }
    }
}

private struct FavoriteFolderTile: View {
    @Environment(FavoriteFoldersStore.self) private var store
    @Environment(FavoriteFolderDropCoordinator.self) private var copyCoordinator
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.shelfHideAction) private var shelfHideAction
    @Environment(\.panelFocusAction) private var panelFocusAction
    @Environment(\.quickLookCoordinator) private var quickLookCoordinator

    @State private var isHovering = false
    @State private var activePanel: NSOpenPanel?

    let item: FavoriteFolder
    let isSelected: Bool
    let isUnavailable: Bool
    let isCompact: Bool
    let onInteract: (() -> Void)?
    let onRename: () -> Void

    var body: some View {
        HStack(spacing: isCompact ? 5 : 10) {
            Image(systemName: iconSystemName)
                .font(.system(size: isCompact ? 16 : 23, weight: .medium))
                .foregroundStyle(isUnavailable ? Color.orange : Color.accentColor)
                .frame(width: isCompact ? 17 : 30)

            VStack(alignment: .leading, spacing: isCompact ? 2 : 3) {
                Text(item.displayName)
                    .font(.system(size: isCompact ? 11.5 : 11, weight: .semibold))
                    .foregroundStyle(IslandVisualStyle.primaryText)
                    .lineLimit(1)
                    .minimumScaleFactor(isCompact ? 0.85 : 1)
                    .truncationMode(.middle)
                Text(isUnavailable
                     ? String(localized: "Unavailable")
                     : item.parentDisplayName)
                    .font(.system(size: 9, weight: .medium, design: .monospaced))
                    .foregroundStyle(isUnavailable ? Color.orange.opacity(0.88)
                                     : IslandVisualStyle.tertiaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, isCompact ? 6 : 10)
        .frame(maxWidth: .infinity,
               minHeight: isCompact ? IslandGeometryResolver.foldersTileHeight : 56,
               maxHeight: isCompact ? IslandGeometryResolver.foldersTileHeight : 56)
        .background(tileBackground)
        .overlay(tileBorder)
        .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .onHover { hovering in
            if reduceMotion {
                isHovering = hovering
            } else {
                withAnimation(.easeOut(duration: 0.13)) { isHovering = hovering }
            }
        }
        .onTapGesture(count: 2) {
            onInteract?()
            store.select(item.id)
            if store.open(item.id) {
                shelfHideAction?()
            }
        }
        .simultaneousGesture(TapGesture(count: 1).onEnded {
            onInteract?()
            panelFocusAction?()
            store.select(item.id)
        })
        .draggable(item.id.uuidString)
        .dropDestination(for: String.self) { values, _ in
            guard let sourceRawValue = values.first,
                  let sourceID = UUID(uuidString: sourceRawValue) else { return false }
            store.move(sourceID, before: item.id)
            return true
        }
        .contextMenu { contextMenu }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(item.displayName))
        .accessibilityValue(Text(isUnavailable ? "Unavailable" : item.parentDisplayName))
        .accessibilityHint(Text("Double-click to open"))
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
        .help(Text(item.lastKnownPath))
    }

    private var tileBackground: some View {
        RoundedRectangle(cornerRadius: 7, style: .continuous)
            .fill(isSelected || copyCoordinator.target == .folder(item.id)
                  ? IslandVisualStyle.selectedFill
                  : Color.white.opacity(isHovering ? 0.075 : 0.045))
    }

    private var tileBorder: some View {
        RoundedRectangle(cornerRadius: 7, style: .continuous)
            .strokeBorder(
                isUnavailable ? Color.orange.opacity(0.42)
                    : isSelected || copyCoordinator.target == .folder(item.id) ? Color.accentColor.opacity(0.62)
                    : IslandVisualStyle.hairline,
                lineWidth: 1
            )
    }

    @ViewBuilder
    private var contextMenu: some View {
        Button("Quick Look") {
            onInteract?()
            store.select(item.id)
            guard let plan = store.previewPlan(for: item.id) else { return }
            quickLookCoordinator?.toggle(
                descriptors: plan.descriptors,
                initialIndex: plan.initialIndex,
                origin: .island,
                kind: .favoriteFolders,
                behavior: .switchOrToggle
            )
        }
        .disabled(quickLookCoordinator == nil || isUnavailable)

        Button("Open") {
            store.select(item.id)
            if store.open(item.id) {
                shelfHideAction?()
            }
        }

        Button("Reveal in Finder") {
            onInteract?()
            store.select(item.id)
            if store.revealInFinder(item.id) {
                shelfHideAction?()
            }
        }
        .keyboardShortcut("r", modifiers: .command)
        .disabled(isUnavailable)

        Menu("Open With") {
            let applications = store.applicationURLs(for: item.id)
            let defaultApplication = store.defaultApplicationURL(for: item.id)
            ForEach(applications, id: \.self) { applicationURL in
                Button {
                    if store.open(item.id, with: applicationURL) {
                        shelfHideAction?()
                    }
                } label: {
                    Text(applicationName(
                        applicationURL,
                        isDefault: applicationURL == defaultApplication
                    ))
                }
            }
            if applications.isEmpty {
                Text("No compatible applications")
            }
            Divider()
            Button("Choose Application…") { chooseApplication() }
        }

        Divider()
        Button("Rename…", action: onRename)
        Button("Locate Again…") { locateAgain() }
        Divider()
        Button("Remove Favorite", role: .destructive) {
            store.remove(item.id)
        }
    }

    private func applicationName(_ url: URL, isDefault: Bool) -> String {
        let name = Bundle(url: url)?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
            ?? Bundle(url: url)?.object(forInfoDictionaryKey: "CFBundleName") as? String
            ?? url.deletingPathExtension().lastPathComponent
        return isDefault ? name + " " + String(localized: "(Default)") : name
    }

    private func chooseApplication() {
        guard activePanel == nil else { return }
        let panel = NSOpenPanel()
        panel.title = String(localized: "Choose an Application")
        panel.prompt = String(localized: "Open")
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.treatsFilePackagesAsDirectories = false
        activePanel = panel

        NSApp.activate(ignoringOtherApps: true)
        panel.begin { response in
            Task { @MainActor in
                activePanel = nil
                guard response == .OK, let applicationURL = panel.url else { return }
                if store.open(item.id, with: applicationURL) {
                    shelfHideAction?()
                }
            }
        }
    }

    private var iconSystemName: String {
        if isUnavailable {
            return item.isDirectory ? "folder.badge.questionmark" : "questionmark.app.dashed"
        }
        if item.isDirectory { return "folder.fill" }
        return item.lastKnownPath.lowercased().hasSuffix(".app") ? "app.fill" : "doc.fill"
    }

    private func locateAgain() {
        guard activePanel == nil else { return }
        let panel = NSOpenPanel()
        panel.title = String(localized: "Locate Favorite")
        panel.prompt = String(localized: "Reconnect")
        panel.directoryURL = URL(fileURLWithPath: item.lastKnownPath, isDirectory: item.isDirectory)
            .deletingLastPathComponent()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.treatsFilePackagesAsDirectories = false
        activePanel = panel

        NSApp.activate(ignoringOtherApps: true)
        panel.begin { response in
            Task { @MainActor in
                activePanel = nil
                guard response == .OK, let url = panel.url else { return }
                _ = store.relocate(item.id, to: url)
            }
        }
    }
}
