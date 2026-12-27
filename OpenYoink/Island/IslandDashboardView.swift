import SwiftUI

/// Unified single-screen Island dashboard: optional System Status bar on top,
/// side-by-side Quick Access (left) and always-visible Shelf (right) workspace
/// in the middle, and an independent full-width horizontal Focus strip at the bottom.
struct IslandDashboardView: View {
    @Environment(IslandActivityCoordinator.self) private var coordinator
    @Environment(IslandModuleRegistry.self) private var registry
    @Environment(SettingsStore.self) private var settings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var hasSystem: Bool { registry.isEnabled(.system) }
    private var hasFolders: Bool { registry.isEnabled(.folders) }
    private var hasShelf: Bool { registry.isEnabled(.shelf) }
    private var hasTimer: Bool { registry.isEnabled(.timer) }
    private var workspaceHeight: CGFloat { coordinator.currentLayout?.workspaceHeight ?? 0 }
    private var showsAirDropBar: Bool { coordinator.currentLayout?.showsAirDropBar == true }
    private var timerHeight: CGFloat {
        IslandGeometryResolver.timerZoneHeight(hasTimer: hasTimer, isCompact: settings.islandCompactTimerEnabled)
    }

    private var systemDetailsBinding: Binding<Bool> {
        Binding(
            get: { coordinator.isSystemDetailsExpanded },
            set: { coordinator.isSystemDetailsExpanded = $0 }
        )
    }

    var body: some View {
        VStack(spacing: IslandGeometryResolver.dashboardSectionSpacing) {
            if hasSystem {
                IslandCompactSystemBar(
                    isExpanded: systemDetailsBinding,
                    detailsHeight: coordinator.currentLayout?.systemDetailsHeight ?? 0
                )
            }

            if workspaceHeight > 0 {
                workspaceZone
                    .frame(height: workspaceHeight, alignment: .top)
                    .clipped()
            }

            if showsAirDropBar {
                IslandAirDropBar()
            }

            if hasTimer {
                IslandCompactTimerCard(isCompact: settings.islandCompactTimerEnabled)
                    .frame(height: timerHeight, alignment: .top)
                    .clipped()
                    .transition(reduceMotion
                                ? .opacity
                                : .opacity.combined(with: .move(edge: .bottom)))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(reduceMotion ? nil : .smooth(duration: 0.24), value: coordinator.isSystemDetailsExpanded)
        .animation(reduceMotion ? nil : .smooth(duration: 0.24), value: hasFolders)
        .animation(reduceMotion ? nil : .smooth(duration: 0.24), value: hasShelf)
        .animation(reduceMotion ? nil : .smooth(duration: 0.24), value: hasTimer)
    }

    @ViewBuilder
    private var workspaceZone: some View {
        if hasFolders && hasShelf {
            GeometryReader { proxy in
                let spacing = IslandGeometryResolver.dashboardSectionSpacing
                let available = max(0, proxy.size.width - spacing)
                let leftWidth = (available * 0.5).rounded(.down)
                let rightWidth = max(0, available - leftWidth)
                HStack(alignment: .top, spacing: spacing) {
                    FavoriteFoldersModuleView(
                        isCompact: true,
                        usesWideGrid: IslandGeometryResolver.foldersUseWideGrid(hasShelf: true),
                        onInteract: { coordinator.focusedZone = .folders }
                    )
                    .frame(width: leftWidth, height: proxy.size.height, alignment: .top)
                    .clipped()

                    shelfCard
                        .frame(width: rightWidth, height: proxy.size.height, alignment: .top)
                        .clipped()
                }
            }
        } else if hasFolders {
            FavoriteFoldersModuleView(
                isCompact: true,
                usesWideGrid: IslandGeometryResolver.foldersUseWideGrid(hasShelf: false),
                onInteract: { coordinator.focusedZone = .folders }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .clipped()
        } else if hasShelf {
            shelfCard
        }
    }

    private var shelfCard: some View {
        ShelfView(
            presentationStyle: .island,
            onInteract: { coordinator.focusedZone = .shelf }
        )
        .frame(maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .top)
        .background {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.white.opacity(0.042))
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(IslandVisualStyle.hairline, lineWidth: 0.75)
                }
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

struct IslandWorkspacePrompt: View {
    enum Style {
        case compactHorizontal
        case classicVertical
    }

    let title: LocalizedStringKey
    var message: LocalizedStringKey?
    let systemImage: String
    var iconColor: Color = .white.opacity(0.36)
    var style: Style = .compactHorizontal
    var classicTitleOpacity: Double = 0.80

    private var isClassic: Bool { style == .classicVertical }

    var body: some View {
        Group {
            if isClassic {
                VStack(spacing: 6) {
                    icon
                    labels
                }
            } else {
                HStack(spacing: 8) {
                    icon
                    VStack(alignment: .leading, spacing: 2) {
                        labels
                    }
                }
            }
        }
        .multilineTextAlignment(isClassic ? .center : .leading)
        .padding(.horizontal, isClassic ? 14 : 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var icon: some View {
        Image(systemName: systemImage)
            .font(.system(size: 20))
            .foregroundStyle(iconColor)
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private var labels: some View {
        Text(title)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.white.opacity(isClassic ? classicTitleOpacity : 0.80))
            .lineLimit(isClassic ? nil : 1)
        if let message {
            Text(message)
                .font(.system(size: 10.5))
                .foregroundStyle(.white.opacity(0.42))
                .lineLimit(2)
        }
    }
}
