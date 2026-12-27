import AppKit
import SwiftUI

/// A compact, native action bar that appears only for an explicit selection.
/// Full labels are preferred; narrow shelves fall back to shorter visible
/// labels while preserving full VoiceOver labels, hints and tooltips.
struct ShelfQuickActionBar: View {
    @Environment(\.shelfActionRunner) private var runner
    @Environment(\.shelfPresentationStyle) private var presentationStyle
    let items: [ShelfItem]

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: ActionBarMetrics.radius, style: .continuous)
        actionRows
            .padding(ActionBarMetrics.inset)
            .background {
                if presentationStyle == .island {
                    shape.fill(Color.white.opacity(0.065))
                } else {
                    shape.fill(.regularMaterial)
                }
            }
            .overlay { shape.strokeBorder(Color.white.opacity(0.10), lineWidth: 1) }
            .frame(maxWidth: .infinity)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("shelf.quickActions")
    }

    private var actionRows: some View {
        ViewThatFits(in: .horizontal) {
            labeledRow(compact: false)
                .fixedSize(horizontal: true, vertical: false)
            labeledRow(compact: true)
                .fixedSize(horizontal: true, vertical: false)
            compactActionRow
                .fixedSize(horizontal: true, vertical: false)
        }
    }

    private func labeledRow(compact: Bool) -> some View {
        HStack(spacing: 4) {
            ForEach(ShelfAction.allCases) { action in
                actionButton(action, title: compact ? action.compactTitle : action.title)
            }
        }
    }

    /// At the 240pt minimum shelf width, three labeled native buttons cannot
    /// fit inside an expanded stack. Keep Share visible and move the two
    /// synchronous file actions into one keyboard-accessible overflow menu.
    private var compactActionRow: some View {
        HStack(spacing: 4) {
            actionButton(.share, title: ShelfAction.share.compactTitle)
            Menu {
                menuButton(.copyPath)
                menuButton(.revealInFinder)
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "ellipsis.circle")
                    Text("More")
                }
                .font(.system(size: NSFont.smallSystemFontSize, weight: .medium))
                .padding(.horizontal, ActionBarMetrics.labelPadding)
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .buttonStyle(OverflowButtonStyle())
            .help("More")
            .accessibilityLabel("More")
            .disabled(
                runner == nil
                    || (!ShelfActionCatalog.canPerform(.copyPath, on: items)
                        && !ShelfActionCatalog.canPerform(.revealInFinder, on: items))
            )
            .accessibilityIdentifier("shelf.quickActions.more")
        }
    }

    private func actionButton(_ action: ShelfAction, title: String) -> some View {
        let enabled = runner != nil && ShelfActionCatalog.canPerform(action, on: items)
        return ShelfActionButton(
            title: title,
            accessibilityLabel: action.title,
            accessibilityHint: action.accessibilityHint,
            systemImage: action.systemImage,
            identifier: action.accessibilityIdentifier,
            firesOnMouseDown: action == .share
        ) { anchorView in
            runner?.perform(action, on: items, relativeTo: anchorView)
        }
        .modifier(ActionButtonSurface())
        .disabled(!enabled)
    }

    @ViewBuilder
    private func menuButton(_ action: ShelfAction) -> some View {
        Button {
            runner?.perform(action, on: items)
        } label: {
            Label(action.title, systemImage: action.systemImage)
        }
        .disabled(runner == nil || !ShelfActionCatalog.canPerform(action, on: items))
        .accessibilityHint(Text(action.accessibilityHint))
        .accessibilityIdentifier(action.accessibilityIdentifier)
    }
}

private enum ActionBarMetrics {
    static let radius: CGFloat = 12
    static let inset: CGFloat = 5
    static let labelPadding: CGFloat = 9
    static let buttonShape = RoundedRectangle(cornerRadius: radius - inset, style: .continuous)
}

private struct OverflowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.modifier(ActionButtonSurface(isPressed: configuration.isPressed))
    }
}

/// The menu and borderless AppKit buttons share one visible bezel.
private struct ActionButtonSurface: ViewModifier {
    @Environment(\.shelfPresentationStyle) private var style
    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovering = false
    var isPressed = false

    private var fillOpacity: Double {
        if !isEnabled { return 0.045 }
        if isPressed { return 0.22 }
        return isHovering ? 0.15 : 0.09
    }

    func body(content: Content) -> some View {
        let height = style == .island ? IslandGeometryResolver.shelfQuickActionsHeight : 36
        let tint = style == .island ? Color.white : Color.primary
        content
            .frame(height: height - 2 * ActionBarMetrics.inset)
            .foregroundStyle(tint.opacity(isEnabled ? 0.92 : 0.42))
            .background {
                ActionBarMetrics.buttonShape.fill(tint.opacity(fillOpacity))
            }
            .contentShape(ActionBarMetrics.buttonShape)
            .onHover { isHovering = $0 }
    }
}

/// AppKit bridge used for every quick action so the controls keep native focus
/// rings and VoiceOver behavior. Share alone sends on leftMouseDown because
/// NSSharingServicePicker explicitly requires that timing.
private struct ShelfActionButton: NSViewRepresentable {
    let title: String
    let accessibilityLabel: String
    let accessibilityHint: String
    let systemImage: String
    let identifier: String
    let firesOnMouseDown: Bool
    let perform: @MainActor (NSView) -> Void

    @MainActor
    final class Coordinator: NSObject {
        var perform: @MainActor (NSView) -> Void

        init(perform: @escaping @MainActor (NSView) -> Void) {
            self.perform = perform
        }

        @objc func invoke(_ sender: NSButton) {
            perform(sender)
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(perform: perform)
    }

    final class Button: NSButton {
        // Borderless NSButton alignment insets depend on the symbol's baseline.
        override var alignmentRectInsets: NSEdgeInsets { .init() }

        override var intrinsicContentSize: NSSize {
            var size = super.intrinsicContentSize
            size.width = ceil(size.width) + 2 * ActionBarMetrics.labelPadding
            return size
        }

        private var buttonPath: NSBezierPath {
            NSBezierPath(cgPath: ActionBarMetrics.buttonShape.path(in: bounds).cgPath)
        }

        override func drawFocusRingMask() {
            buttonPath.fill()
        }

        override func draw(_ dirtyRect: NSRect) {
            if isHighlighted && isEnabled {
                NSColor.labelColor.withAlphaComponent(0.12).setFill()
                buttonPath.fill()
            }
            super.draw(dirtyRect)
        }
    }

    func makeNSView(context: Context) -> Button {
        let button = Button(frame: .zero)
        button.target = context.coordinator
        button.action = #selector(Coordinator.invoke(_:))
        button.isBordered = false
        button.controlSize = .small
        button.imagePosition = .imageLeading
        button.imageHugsTitle = true
        button.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium)
        if firesOnMouseDown {
            button.sendAction(on: .leftMouseDown)
        }
        return button
    }

    func updateNSView(_ button: Button, context: Context) {
        context.coordinator.perform = perform
        button.title = title
        button.image = NSImage(systemSymbolName: systemImage, accessibilityDescription: nil)
        button.toolTip = accessibilityHint
        button.setAccessibilityLabel(accessibilityLabel)
        button.setAccessibilityHelp(accessibilityHint)
        button.setAccessibilityIdentifier(identifier)
        // VoiceOver reaches the cell on macOS, where the symbol can supply its own label.
        button.cell?.setAccessibilityLabel(accessibilityLabel)
        button.cell?.setAccessibilityIdentifier(identifier)
        button.isEnabled = context.environment.isEnabled
        let island = context.environment.shelfPresentationStyle == .island
        button.appearance = island ? NSAppearance(named: .darkAqua) : nil
        button.contentTintColor = island ? .white.withAlphaComponent(0.92) : nil
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Button, context: Context) -> CGSize? {
        let size = nsView.intrinsicContentSize
        return CGSize(width: size.width, height: proposal.height ?? size.height)
    }
}

#Preview("Quick actions") {
    ShelfQuickActionBar(items: [
        ShelfItem(kind: .file, path: "/tmp/example.txt", displayName: "example.txt")
    ])
    .frame(width: 300)
    .padding()
}
