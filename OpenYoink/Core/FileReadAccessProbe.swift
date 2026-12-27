import Darwin
import Foundation

/// Checks the access the kernel actually grants, including TCC and sandbox policy.
enum FileReadAccessProbe {
    enum Result: Equatable {
        case readable
        case accessDenied
        case missingOrUnsupported
    }

    static func isReadable(atPath path: String) -> Bool {
        isReadable(at: URL(fileURLWithPath: path))
    }

    static func isReadable(at url: URL) -> Bool {
        check(url) == .readable
    }

    static func check(_ url: URL, isReadable: ((URL) -> Bool)? = nil) -> Result {
        guard url.isFileURL, (url.host ?? "").isEmpty || url.host?.lowercased() == "localhost" else {
            return .missingOrUnsupported
        }
        return url.withUnsafeFileSystemRepresentation { path in
            guard let path else { return .missingOrUnsupported }
            var info = stat()
            guard fstatat(AT_FDCWD, path, &info, 0) == 0 else {
                return openFailure
            }

            let type = info.st_mode & S_IFMT
            guard type == S_IFDIR || type == S_IFREG else { return .missingOrUnsupported }
            if let isReadable {
                return isReadable(url) ? .readable : .accessDenied
            }

            if type == S_IFDIR {
                guard let directory = opendir(path) else { return openFailure }
                closedir(directory)
            } else {
                // O_NONBLOCK also prevents a hang if the path is replaced with a FIFO
                // between stat and open.
                let fd = Darwin.open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
                guard fd >= 0 else { return openFailure }
                Darwin.close(fd)
            }
            return .readable
        }
    }

    private static var openFailure: Result {
        errno == EACCES || errno == EPERM ? .accessDenied : .missingOrUnsupported
    }
}
