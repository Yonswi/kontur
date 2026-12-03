import Darwin
import Foundation

enum UpdateProcess {
    static func isStagingDirectory(_ directory: URL) -> Bool {
        let prefix = "kontur-update-"
        let name = directory.lastPathComponent
        guard name.hasPrefix(prefix), UUID(uuidString: String(name.dropFirst(prefix.count))) != nil,
              directory.deletingLastPathComponent().resolvingSymlinksInPath().path ==
                FileManager.default.temporaryDirectory.resolvingSymlinksInPath().path else { return false }
        var entry = stat()
        return lstat(directory.path, &entry) == 0 && entry.st_mode & S_IFMT == S_IFDIR &&
            entry.st_uid == geteuid() && entry.st_mode & 0o777 == 0o700
    }

    static func run(_ executable: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw UpdateError.installationFailed }
    }
}
