import Darwin
import Foundation

final class HTTPSOnlyRedirectDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        if request.url?.scheme?.lowercased() == "https" {
            completionHandler(request)
        } else {
            completionHandler(nil)
        }
    }
}

enum UpdateProcess {
    private static let maximumArchiveBytes = 128 * 1024 * 1024

    static func downloadArchive(from url: URL, to file: URL) async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 300
        let session = URLSession(configuration: configuration, delegate: HTTPSOnlyRedirectDelegate(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(from: url)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              http.url?.scheme?.lowercased() == "https",
              http.expectedContentLength <= Int64(maximumArchiveBytes) else { throw UpdateError.invalidRelease }
        try Data().write(to: file, options: .withoutOverwriting)
        let output = try FileHandle(forWritingTo: file)
        defer { try? output.close() }
        try await writeArchive(bytes, to: output, limit: maximumArchiveBytes)
    }

    static func writeArchive<Bytes: AsyncSequence>(_ bytes: Bytes, to output: FileHandle, limit: Int) async throws
    where Bytes.Element == UInt8 {
        var buffer = Data()
        buffer.reserveCapacity(64 * 1024)
        var remaining = limit
        for try await byte in bytes {
            guard remaining > 0 else { throw UpdateError.invalidRelease }
            remaining -= 1
            buffer.append(byte)
            if buffer.count == 64 * 1024 {
                try output.write(contentsOf: buffer)
                buffer.removeAll(keepingCapacity: true)
            }
        }
        try output.write(contentsOf: buffer)
    }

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
