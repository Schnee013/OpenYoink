import Darwin
import Foundation

/// Drag staging files can disappear, and a bookmark into another app's data
/// directory may resolve after the temporary read authorization has expired.
enum EphemeralSourceClassifier {
    private static let appDataSubpaths = [
        "Containers", "Group Containers", "Daemon Containers",
        "Application Scripts", "Mail", "Messages"
    ]

    private static func normalizedVariants(of urls: [URL]) -> Set<String> {
        Set(urls.flatMap {
            [$0.path, $0.standardizedFileURL.path, $0.resolvingSymlinksInPath().path]
        })
    }

    private static func realUserHomeDirectory() -> URL? {
        guard let pw = getpwuid(getuid()), let dir = pw.pointee.pw_dir else { return nil }
        return URL(fileURLWithPath: String(cString: dir), isDirectory: true)
    }

    private static let roots: Set<String> = {
        var homes = [FileManager.default.homeDirectoryForCurrentUser]
        if let realHome = realUserHomeDirectory(), realHome.path != homes[0].path {
            homes.append(realHome)
        }
        let appData = homes.flatMap { home -> [URL] in
            let library = home.appendingPathComponent("Library", isDirectory: true)
            return appDataSubpaths.map { library.appendingPathComponent($0, isDirectory: true) }
        }
        let staging = ["/var/folders", "/private/var/folders", "/tmp", "/private/tmp"].map {
            URL(fileURLWithPath: $0, isDirectory: true)
        } + [FileManager.default.temporaryDirectory]
        // Foundation may strip the /private prefix for an existing root but
        // keep it on a child the process can no longer access.
        return normalizedVariants(of: appData + staging)
    }()

    private static let ownSandboxContainerHomes: Set<String> = {
        guard ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil else {
            return []
        }
        return normalizedVariants(of: [FileManager.default.homeDirectoryForCurrentUser])
    }()

    private static let ownSandboxEphemeralRoots: Set<String> = {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let library = home.appendingPathComponent("Library", isDirectory: true)
        let inner = appDataSubpaths.map {
            library.appendingPathComponent($0, isDirectory: true)
        } + [FileManager.default.temporaryDirectory]
        return normalizedVariants(of: inner)
    }()

    static func requiresDurableCopy(_ url: URL, resolvedURL: URL) -> Bool {
        let paths = [url.standardizedFileURL.path, resolvedURL.path]
        return paths.contains { path in
            if ownSandboxContainerHomes.contains(where: { path.hasPrefix($0 + "/") }) {
                return ownSandboxEphemeralRoots.contains { path.hasPrefix($0 + "/") }
            }
            return roots.contains { path.hasPrefix($0 + "/") }
        }
    }
}
