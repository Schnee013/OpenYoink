import AppKit

extension NSPasteboard {
    // On macOS 27 the first URL read can consume the drag grant even when
    // the accessory process cannot open the file. Hover must only inspect types.
    @MainActor
    var defersFileReadUntilDrop: Bool {
        if #available(macOS 27, *) {
            return name == .drag
                && ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] == nil
                && NSApp.activationPolicy() == .accessory
        }
        return false
    }

    /// Only call for a committed external file drop. Keep the policy switch
    /// synchronous so the source cannot replace the drag before we read it.
    @MainActor
    func droppedFileURLs(restoringFocus: Bool = true) -> [URL] {
        guard defersFileReadUntilDrop else { return fileURLs() }
        // A direct share needs focus itself. Never bounce back to the source app.
        let previous = restoringFocus ? NSWorkspace.shared.frontmostApplication : nil
        guard NSApp.setActivationPolicy(.regular) else { return fileURLs() }
        defer {
            NSApp.setActivationPolicy(.accessory)
            if let previous, previous != .current, NSRunningApplication.current.isActive {
                previous.activate()
            }
        }
        NSApp.activate(ignoringOtherApps: true)
        return fileURLs()
    }

    /// File URLs on the pasteboard, in pasteboard order.
    func fileURLs() -> [URL] {
        let modern = (readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) ?? [])
            .compactMap { ($0 as? NSURL).map { $0 as URL } }
        if !modern.isEmpty {
            return modern
        }
        let legacy = (propertyList(forType: PasteboardTypes.legacyFilenames) as? [String]) ?? []
        return legacy.filter { !$0.isEmpty }.map { URL(fileURLWithPath: $0) }
    }
}
