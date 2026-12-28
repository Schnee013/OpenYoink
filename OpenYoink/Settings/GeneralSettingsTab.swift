import AppKit
import Combine
import SwiftUI

struct GeneralSettingsTab: View {
    @Environment(SettingsStore.self) private var settings
    @Environment(LaunchAtLoginController.self) private var launchAtLoginController
    @State private var islandScreens: [IslandScreenCatalog.Option] = []

    var body: some View {
        @Bindable var settings = settings
        SettingsForm {
            Section("Startup") {
                Toggle("Launch OpenYoink at login", isOn: Binding(
                    get: { launchAtLoginController.isRequested },
                    set: { launchAtLoginController.setRequested($0) }
                ))
                .disabled(!launchAtLoginController.isAvailable)

                if launchAtLoginController.requiresApproval {
                    HStack {
                        Label("Approval is required in System Settings.",
                              systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                        Spacer()
                        Button("Open Login Items") {
                            launchAtLoginController.openSystemSettings()
                        }
                    }
                } else if let error = launchAtLoginController.errorMessage {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.red)
                } else if !launchAtLoginController.isAvailable {
                    Text("Login item registration is unavailable for this copy of the app.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section("Side Shelf") {
                Toggle("Enable Side Shelf", isOn: $settings.classicShelfEnabled)

                if settings.classicShelfEnabled {
                    Picker("Position", selection: $settings.shelfPosition) {
                        Text("Left").tag(SettingsStore.ShelfPosition.left)
                        Text("Right").tag(SettingsStore.ShelfPosition.right)
                        Text("Custom").tag(SettingsStore.ShelfPosition.custom)
                    }
                    .pickerStyle(.segmented)
                }

                if settings.classicShelfEnabled && settings.shelfPosition == .custom {
                    Text("Drag the shelf by its title bar to place it anywhere. The edge trigger is unavailable in custom mode.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if settings.classicShelfEnabled {
                    LabeledContent("Width") {
                        HStack(spacing: 8) {
                            Slider(value: $settings.shelfWidth, in: 240...480, step: 10)
                            Text("\(Int(settings.shelfWidth)) pt")
                                .monospacedDigit()
                                .frame(width: 52, alignment: .trailing)
                        }
                    }

                    Toggle("Hide after dragging out", isOn: $settings.autoHide)

                    Toggle("Keep expanded after dropping", isOn: $settings.keepShelfOpenAfterDrop)
                    Text("Applies only to the side shelf opened automatically during a drag. Drag-out and empty-shelf settings still apply.")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Toggle("Hide automatically when empty", isOn: $settings.autoHideWhenEmpty)

                    Toggle("Show edge tab while shelf is hidden", isOn: $settings.edgeTabEnabled)
                    Text("Click the tab to show the shelf, drag it along the edge to reposition, or drop files onto it. Not shown in custom position mode.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section("Shelf Behavior") {
                if settings.classicShelfEnabled && settings.islandEnabled {
                    Text("With Side Shelf enabled, the shelf shortcut controls it. Otherwise the shortcut opens Island Shelf.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Picker("After dragging out", selection: $settings.dragOutRemovalPolicy) {
                    Text("Remove").tag(SettingsStore.DragOutRemovalPolicy.remove)
                    Text("Keep on Shelf").tag(SettingsStore.DragOutRemovalPolicy.keep)
                    Text("Ask Every Time").tag(SettingsStore.DragOutRemovalPolicy.ask)
                }
                .accessibilityIdentifier("settings.dragOutRemovalPolicy")

                Text("Dropping files always keeps a reference without moving or deleting originals. Hold ⌘ while dragging out to keep the item on the shelf.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Text("After a successful drop, the receiving shelf stays open so you can drag the item to its destination.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("OpenYoink Island") {
                Toggle("Enable OpenYoink Island", isOn: $settings.islandEnabled)

                if settings.islandEnabled {
                    Picker("Island style", selection: $settings.islandDisplayStyle) {
                        Text("Top-Attached (Auto-Adapt Notch)").tag(IslandDisplayStyle.notch)
                        Text("Floating (Below Menu Bar)").tag(IslandDisplayStyle.floating)
                    }
                    .pickerStyle(.menu)
                    .accessibilityIdentifier("settings.islandDisplayStyle")

                    Text(islandStyleDescription)
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Picker("Without a notch, when idle", selection: $settings.islandFloatingIdleStyle) {
                        Text("Show the pill").tag(IslandFloatingIdleStyle.capsule)
                        Text("Shrink to a dot").tag(IslandFloatingIdleStyle.dot)
                        Text("Hide until the pointer reaches the top edge")
                            .tag(IslandFloatingIdleStyle.hidden)
                    }
                    .pickerStyle(.menu)
                    .accessibilityIdentifier("settings.islandFloatingIdleStyle")

                    Picker("Workspace height", selection: $settings.islandAdaptiveWorkspaceHeightEnabled) {
                        Text("Adaptive to Content").tag(true)
                        Text("Classic Fixed").tag(false)
                    }
                    .pickerStyle(.menu)
                    .accessibilityIdentifier("settings.islandAdaptiveWorkspaceHeight")

                    Picker("Panel width", selection: $settings.islandCompactWidthEnabled) {
                        Text("Compact (Notch-Fitting)").tag(true)
                        Text("Classic Wide").tag(false)
                    }
                    .pickerStyle(.menu)
                    .accessibilityIdentifier("settings.islandCompactWidth")

                    Picker("Display", selection: $settings.islandDisplayTarget) {
                        Text("Main Display")
                            .tag(SettingsStore.IslandDisplayTarget.main)
                        Text("Follow Pointer")
                            .tag(SettingsStore.IslandDisplayTarget.automatic)
                        ForEach(islandScreens) { screen in
                            Text(islandScreenTitle(screen))
                                .tag(SettingsStore.IslandDisplayTarget.display(screen.id))
                        }
                        if case let .display(id) = settings.islandDisplayTarget,
                           !islandScreens.contains(where: { $0.id == id }) {
                            Text("Unavailable Display")
                                .tag(SettingsStore.IslandDisplayTarget.display(id))
                        }
                    }
                    .pickerStyle(.menu)
                    .accessibilityIdentifier("settings.islandDisplay")

                    Text(islandDisplayDescription)
                        .font(.caption)
                        .foregroundStyle(isSelectedIslandDisplayUnavailable
                                         ? Color.orange : Color.secondary)

                    Text("Configure side shelf and Island reveal behavior in Triggers.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }

            if settings.islandEnabled {
                Section("Island Modules") {
                    ForEach(IslandModuleCatalog.descriptors) { descriptor in
                        islandModuleControl(descriptor)
                        switch descriptor.id {
                        case .shelf:
                            Text("The Island Shelf and Side Shelf use the same items. Turning this module off never deletes them.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Toggle("Show AirDrop drop zone and quick share button", isOn: $settings.islandAirDropEnabled)
                                .disabled(!settings.isIslandModuleEnabled(.shelf) && !settings.isIslandModuleEnabled(.folders))
                                .accessibilityIdentifier("settings.islandAirDrop")
                        case .timer:
                            Picker("Focus bar layout", selection: $settings.islandCompactTimerEnabled) {
                                Text("Compact Single-Row").tag(true)
                                Text("Classic Card").tag(false)
                            }
                            .pickerStyle(.menu)
                            .disabled(!settings.isIslandModuleEnabled(.timer))
                            .accessibilityIdentifier("settings.islandCompactTimer")
                        case .system:
                            Toggle("Show exit IP location in System Status",
                                   isOn: $settings.systemExitIPProbeEnabled)
                                .disabled(!settings.isIslandModuleEnabled(.system))
                                .accessibilityIdentifier("settings.systemExitIPProbe")
                            Text("Queries a lightweight GeoIP endpoint only on launch or network/proxy changes (never polled).")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text("System status is read-only and never terminates apps, cleans disks, controls fans, or reads private sensors.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        default:
                            EmptyView()
                        }
                    }

                    Text("Open the Island module library to drag pinned positions into order.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section("Language") {
                Picker("Language", selection: $settings.language) {
                    Text("System").tag(SettingsStore.LanguagePreference.system)
                    Text("English").tag(SettingsStore.LanguagePreference.english)
                    Text("中文").tag(SettingsStore.LanguagePreference.chinese)
                }
                .accessibilityIdentifier("settings.language")
                Text("Takes effect after relaunch.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .onAppear { launchAtLoginController.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            launchAtLoginController.refresh()
        }
        .onAppear {
            refreshIslandScreens()
        }
        .onReceive(NotificationCenter.default.publisher(
            for: NSApplication.didChangeScreenParametersNotification
        )) { _ in
            refreshIslandScreens()
        }
    }

    private func islandModuleControl(
        _ descriptor: IslandModuleDescriptor
    ) -> some View {
        let id = descriptor.id
        let enabled = settings.isIslandModuleEnabled(id)
        let pinned = settings.isIslandModulePinned(id)
        let maxPins = min(IslandModuleConfiguration.maximumPinnedModules,
                          IslandModuleCatalog.descriptors.count)
        let pinnedCount = settings.islandModuleConfiguration.pinnedModuleIDs
            .filter { candidate in IslandModuleCatalog.descriptors.contains { $0.id == candidate } }
            .count
        return HStack {
            Toggle(descriptor.title, isOn: Binding(
                get: { settings.isIslandModuleEnabled(id) },
                set: { settings.setIslandModuleEnabled($0, id: id) }
            ))
            Spacer()
            Button {
                settings.setIslandModulePinned(!pinned, id: id)
            } label: {
                Label(pinned ? "Unpin" : "Pin", systemImage: pinned ? "pin.fill" : "pin")
            }
            .buttonStyle(.borderless)
            .disabled(!enabled || (!pinned && pinnedCount >= maxPins))
        }
    }

    private func refreshIslandScreens() {
        islandScreens = IslandScreenCatalog.options()
    }

    private func islandScreenTitle(_ screen: IslandScreenCatalog.Option) -> String {
        guard screen.isMain else { return screen.name }
        return "\(screen.name) · \(String(localized: "Current Main"))"
    }

    private var isSelectedIslandDisplayUnavailable: Bool {
        guard case let .display(id) = settings.islandDisplayTarget else {
            return false
        }
        return !islandScreens.contains(where: { $0.id == id })
    }

    private var islandStyleDescription: String {
        switch settings.islandDisplayStyle {
        case .automatic, .notch:
            String(localized: "Extends seamlessly from the very top edge of the screen with no gap on both notched and non-notch displays, automatically reserving camera clearance only when a physical notch is present.")
        case .floating:
            String(localized: "Always appears as a floating rounded card below the menu bar, even on displays with a physical notch.")
        }
    }

    private var islandDisplayDescription: String {
        switch settings.islandDisplayTarget {
        case .main:
            String(localized: "Island stays on the display chosen as main in System Settings.")
        case .automatic:
            String(localized: "Island follows the pointer and active drag across displays.")
        case .display where isSelectedIslandDisplayUnavailable:
            String(localized: "This display is unavailable. Island is temporarily using the main display and will return when it reconnects.")
        case .display:
            String(localized: "Island stays on this display until you choose another.")
        }
    }
}
