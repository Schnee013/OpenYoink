import Darwin
import Foundation
import OSLog

/// Manages the directory where dragged-in file promises and raw data are
/// materialized (`Application Support/OpenYoink/Materialized` in the sandbox
/// container).
///
/// Everything inside the directory is owned by the app: safe to create, move
/// and delete. The service never touches user files outside this directory —
/// deletion APIs refuse URLs outside it.
final class TempFileService: Sendable {
    enum TempFileServiceError: Error, Equatable {
        /// Refused to delete a file outside the managed directory.
        case outsideManagedDirectory(URL)
    }

    struct CleanupResult: Equatable, Sendable {
        var removedItemCount = 0
        var reclaimedBytes: Int64 = 0
    }

    /// The managed materialization directory; inject a custom one in tests.
    let directoryURL: URL

    private static let promiseStagingPrefix = "PromiseStaging-"

    private let logger = Log.make(category: "TempFileService")

    init(directoryURL: URL? = nil) {
        self.directoryURL = directoryURL ?? AppPaths.materialized()
    }

    /// Returns a unique, non-existent file URL inside the managed directory.
    /// The suggested name's extension is preserved (drag targets rely on it for
    /// UTI detection). Creates the directory if needed, but not the file itself.
    func uniqueFileURL(suggestedName: String) throws -> URL {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        let sanitized = URL(fileURLWithPath: suggestedName).lastPathComponent
        let name = sanitized.isEmpty ? "file" : sanitized
        var candidate = directoryURL.appendingPathComponent("\(UUID().uuidString)-\(name)")
        while fileManager.fileExists(atPath: candidate.path) {
            candidate = directoryURL.appendingPathComponent("\(UUID().uuidString)-\(name)")
        }
        return candidate
    }

    /// Returns a unique file URL inside a fresh per-item subdirectory so the
    /// file keeps its exact original filename (no UUID prefix) when exported to
    /// apps like chat clients.
    func uniquePreservingFilenameURL(suggestedName: String) throws -> URL {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        let sanitized = URL(fileURLWithPath: suggestedName).lastPathComponent
        let name = sanitized.isEmpty ? "file" : sanitized
        let itemDirectory = directoryURL.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fileManager.createDirectory(at: itemDirectory, withIntermediateDirectories: false)
        return itemDirectory.appendingPathComponent(name)
    }

    /// Copies a transient file while its caller still holds the drag or panel
    /// authorization. Copies raw file data only (`COPYFILE_DATA`) via open file
    /// descriptors so container MACL/xattrs are neither required nor propagated.
    func materializeTransientSource(
        _ url: URL, hasBookmark: Bool, maximumBytes: Int = .max
    ) throws -> URL? {
        let resolved = url.resolvingSymlinksInPath()
        guard !url.isContained(in: directoryURL, resolvingSymlinks: false),
              !resolved.isContained(in: directoryURL),
              !hasBookmark || EphemeralSourceClassifier.requiresDurableCopy(url, resolvedURL: resolved) else {
            return nil
        }

        guard let source = Self.openRegularFile(url, maximumBytes: maximumBytes) else { return nil }
        return try copyData(from: source, named: url.lastPathComponent)
    }

    /// Pin the inode before a drag owner can unlink its staging file. Never
    /// block on a FIFO or read the contents on the drag callback thread.
    static func openRegularFile(_ url: URL, maximumBytes: Int = .max) -> FileHandle? {
        let fd = url.withUnsafeFileSystemRepresentation { path in
            guard let path else { return Int32(-1) }
            return Darwin.open(path, O_RDONLY | O_CLOEXEC | O_NONBLOCK)
        }
        guard fd >= 0 else { return nil }
        var info = stat()
        guard Darwin.fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
              info.st_size >= 0, info.st_size <= Int64(clamping: maximumBytes) else {
            Darwin.close(fd)
            return nil
        }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    func copyData(from source: FileHandle, named name: String) throws -> URL {
        let destination = try uniquePreservingFilenameURL(suggestedName: name)
        let dstFD = destination.withUnsafeFileSystemRepresentation { cPath -> Int32 in
            guard let cPath else { return -1 }
            return Darwin.open(cPath, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0o644)
        }
        guard dstFD >= 0 else {
            let code = errno
            try? removeMaterializedFile(at: destination)
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
        let copyRC = withExtendedLifetime(source) {
            Darwin.fcopyfile(source.fileDescriptor, dstFD, nil, copyfile_flags_t(COPYFILE_DATA))
        }
        let copyErrno = errno
        Darwin.close(dstFD)
        guard copyRC == 0 else {
            try? removeMaterializedFile(at: destination)
            throw POSIXError(POSIXErrorCode(rawValue: copyErrno) ?? .EIO)
        }
        return destination
    }

    /// Migrates already-staged readable external file references that live inside
    /// cross-app containers or ephemeral temp directories into managed storage so
    /// external targets (`AirDrop.appex`, sandboxed receivers) can read them.
    func migrateReadableEphemeralItems(
        in item: ShelfItem,
        bookmarkService: BookmarkService,
        maximumBytes: Int = 512 * 1024 * 1024
    ) -> (item: ShelfItem, didMaterialize: Bool) {
        if var children = item.children {
            var anyMaterialized = false
            for idx in children.indices {
                let sub = migrateReadableEphemeralItems(
                    in: children[idx],
                    bookmarkService: bookmarkService,
                    maximumBytes: maximumBytes
                )
                if sub.didMaterialize {
                    children[idx] = sub.item
                    anyMaterialized = true
                }
            }
            guard anyMaterialized else { return (item, false) }
            var updated = item
            updated.children = children
            updated.availability = ItemAvailabilityResolver.aggregateAvailability(of: children)
            return (updated, true)
        }

        guard !item.isCut,
              item.availability == .available,
              (item.kind == .file || item.kind == .image),
              let url = item.fileURL else {
            return (item, false)
        }
        let started = bookmarkService.startAccessing(url)
        defer {
            if started { bookmarkService.stopAccessing(url) }
        }
        guard let materialized = try? materializeTransientSource(
            url, hasBookmark: true, maximumBytes: maximumBytes
        ) else {
            return (item, false)
        }
        var updated = item
        updated.path = materialized.path
        if let bookmark = try? bookmarkService.createBookmark(for: materialized) {
            updated.bookmark = bookmark
        }
        updated.availability = .available
        return (updated, true)
    }

    /// The staging directory shared by one batch of receivers. Its name matches
    /// the launch-time age rule; it is never removed during promise callbacks.
    func createPromiseStagingDirectory() throws -> URL {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        let url = directoryURL.appendingPathComponent(
            Self.promiseStagingPrefix + UUID().uuidString,
            isDirectory: true
        )
        try fileManager.createDirectory(at: url, withIntermediateDirectories: false)
        return url
    }

    /// Deletes a materialized file (e.g. when its shelf item is removed).
    /// Throws `outsideManagedDirectory` for any URL outside the managed
    /// directory, so a caller bug can never delete a user's original file.
    func removeMaterializedFile(at url: URL) throws {
        guard url.isContained(in: directoryURL) else {
            throw TempFileServiceError.outsideManagedDirectory(url)
        }
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
        let parent = url.deletingLastPathComponent()
        if parent.standardizedFileURL.path != directoryURL.standardizedFileURL.path,
           parent.isContained(in: directoryURL),
           let remaining = try? FileManager.default.contentsOfDirectory(atPath: parent.path),
           remaining.isEmpty {
            try? FileManager.default.removeItem(at: parent)
        }
    }

    /// Deletes everything in the managed directory except `keepingPaths` — the
    /// paths referenced by persisted shelf items. Call once at launch after
    /// loading the store; leftovers from a previous session (interrupted
    /// materializations) are orphans and get removed. Best-effort: individual
    /// failures are logged, not thrown.
    @discardableResult
    func cleanupOrphans(keepingPaths: Set<String> = []) -> CleanupResult {
        let fileManager = FileManager.default
        guard let names = try? fileManager.contentsOfDirectory(atPath: directoryURL.path) else {
            return CleanupResult() // directory does not exist yet — nothing to clean
        }
        var result = CleanupResult()
        let keep = Set(keepingPaths.map { URL(fileURLWithPath: $0).standardizedFileURL.path })
        for name in names {
            let url = directoryURL.appendingPathComponent(name)
            let standardized = url.standardizedFileURL.path
            guard !keep.contains(standardized),
                  !keep.contains(where: { $0.hasPrefix(standardized + "/") }) else { continue }
            // A promise writer may still be writing into staging. The age rule below
            // reclaims it; orphan cleanup must never delete it unconditionally at launch.
            guard !name.hasPrefix(Self.promiseStagingPrefix) else { continue }
            do {
                let bytes = allocatedSize(of: url)
                try fileManager.removeItem(at: url)
                result.removedItemCount += 1
                result.reclaimedBytes += bytes
            } catch {
                logger.error("Failed to remove orphaned file \(url.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }
        return result
    }

    /// Current size of managed storage. A file that can't be read counts as 0,
    /// so a concurrent promise write can't break the settings page.
    func storageUsage() -> Int64 {
        allocatedSize(of: directoryURL)
    }

    private func allocatedSize(of url: URL) -> Int64 {
        let keys: Set<URLResourceKey> = [
            .isRegularFileKey,
            .fileAllocatedSizeKey,
            .totalFileAllocatedSizeKey,
            .fileSizeKey,
            .totalFileSizeKey,
        ]
        let rootValues = try? url.resourceValues(forKeys: keys)
        if rootValues?.isRegularFile == true {
            return byteSize(from: rootValues)
        }
        guard let enumerator = FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: Array(keys),
            options: [.skipsHiddenFiles]
        ) else {
            return byteSize(from: rootValues)
        }
        var total: Int64 = 0
        for case let childURL as URL in enumerator {
            let values = try? childURL.resourceValues(forKeys: keys)
            guard values?.isRegularFile == true else { continue }
            total += byteSize(from: values)
        }
        return total
    }

    private func byteSize(from values: URLResourceValues?) -> Int64 {
        let candidates = [
            values?.totalFileAllocatedSize,
            values?.fileAllocatedSize,
            values?.totalFileSize,
            values?.fileSize,
        ].compactMap { $0 }
        return Int64(candidates.first(where: { $0 > 0 }) ?? 0)
    }

    /// Removes shared promise staging directories (`PromiseStaging-*`) older
    /// than `maxAge` seconds (a recent drop may still have files in flight).
    /// Independent of shelf content, safe at launch; callbacks never clean up
    /// staging, this does (default one hour).
    func cleanupStaleStagingDirectories(maxAge: TimeInterval = 3600,
                                        keepingPaths: Set<String> = []) {
        let fileManager = FileManager.default
        guard let names = try? fileManager.contentsOfDirectory(atPath: directoryURL.path) else { return }
        let cutoff = Date().addingTimeInterval(-maxAge)
        let protected = keepingPaths.map { URL(fileURLWithPath: $0) }
        for name in names where name.hasPrefix(Self.promiseStagingPrefix) {
            let url = directoryURL.appendingPathComponent(name)
            guard !protected.contains(where: { $0.isContained(in: url, resolvingSymlinks: false) }) else { continue }
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .contentModificationDateKey])
            guard values?.isDirectory == true else { continue }
            let modified = values?.contentModificationDate ?? .distantPast
            guard modified < cutoff else { continue }
            do {
                try fileManager.removeItem(at: url)
            } catch {
                logger.error("Failed to remove stale staging dir \(url.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }
    }
}
