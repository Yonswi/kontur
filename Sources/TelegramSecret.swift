import Darwin
import Foundation
import Security

enum TelegramSecret {
    private static let name = "telegram.key"

    static func existing() throws -> String? {
        try existing(in: supportDirectory())
    }

    static func loadOrCreate() throws -> (value: String, created: Bool) {
        try loadOrCreate(in: supportDirectory(create: true))
    }

    static func resetAndRecreate() throws -> String {
        try resetAndRecreate(in: supportDirectory(create: true))
    }

    static func resetAndRecreate(in directory: URL) throws -> String {
        guard let fd = try openDirectory(directory, create: true) else {
            throw CocoaError(.fileNoSuchFile)
        }
        defer { close(fd) }
        if unlinkat(fd, name, 0) != 0 && errno != ENOENT {
            throw posixError()
        }
        return try loadOrCreate(in: directory).value
    }

    static func existing(in directory: URL) throws -> String? {
        let fd = try openDirectory(directory, create: false)
        guard let fd else { return nil }
        defer { close(fd) }
        return try readKey(in: fd)
    }

    static func loadOrCreate(in directory: URL) throws -> (value: String, created: Bool) {
        guard let fd = try openDirectory(directory, create: true) else {
            throw CocoaError(.fileNoSuchFile)
        }
        defer { close(fd) }
        if let value = try readKey(in: fd) { return (value, false) }

        var entropy = [UInt8](repeating: 0, count: 16)
        let status = entropy.withUnsafeMutableBytes {
            SecRandomCopyBytes(kSecRandomDefault, $0.count, $0.baseAddress!)
        }
        guard status == errSecSuccess else { throw CocoaError(.fileWriteUnknown) }
        let digits = Array("0123456789abcdef".utf8)
        let hex = entropy.flatMap { [digits[Int($0 >> 4)], digits[Int($0 & 0x0F)]] }

        let temporary = ".telegram-key-" + UUID().uuidString
        let file = openat(fd, temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard file >= 0 else { throw posixError() }
        defer {
            close(file)
            unlinkat(fd, temporary, 0)
        }
        try writeFully(hex, to: file)
        guard fchmod(file, 0o600) == 0, fsync(file) == 0 else { throw posixError() }

        if renameatx_np(fd, temporary, fd, name, UInt32(RENAME_EXCL)) != 0 {
            guard errno == EEXIST, let existing = try readKey(in: fd) else {
                throw posixError()
            }
            return (existing, false)
        }
        return (String(decoding: hex, as: UTF8.self), true)
    }

    private static func supportDirectory(create: Bool = false) throws -> URL {
        try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                    appropriateFor: nil, create: create)
            .appendingPathComponent("Kontur", isDirectory: true)
    }

    private static func openDirectory(_ directory: URL, create: Bool) throws -> Int32? {
        if create, mkdir(directory.path, 0o700) != 0, errno != EEXIST {
            throw posixError()
        }
        let fd = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        if fd < 0 {
            if !create, errno == ENOENT { return nil }
            throw posixError()
        }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == geteuid() else {
            close(fd)
            throw CocoaError(.fileReadNoPermission)
        }
        if info.st_mode & 0o777 != 0o700, fchmod(fd, 0o700) != 0 {
            let error = posixError()
            close(fd)
            throw error
        }
        return fd
    }

    private static func readKey(in directory: Int32) throws -> String? {
        let file = openat(directory, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        if file < 0 {
            if errno == ENOENT { return nil }
            throw posixError()
        }
        defer { close(file) }
        var info = stat()
        guard fstat(file, &info) == 0 else { throw posixError() }
        guard info.st_uid == geteuid(), info.st_nlink == 1,
              info.st_mode & S_IFMT == S_IFREG, info.st_size == 32 else {
            throw CocoaError(.fileReadCorruptFile)
        }
        var bytes = [UInt8](repeating: 0, count: 33)
        let count = try bytes.withUnsafeMutableBytes { buffer in
            var total = 0
            while total < buffer.count {
                let count = Darwin.read(file, buffer.baseAddress!.advanced(by: total), buffer.count - total)
                if count < 0, errno == EINTR { continue }
                guard count >= 0 else { throw posixError() }
                if count == 0 { break }
                total += count
            }
            return total
        }
        let hex = bytes.prefix(count)
        guard count == 32, hex.allSatisfy({ (48...57).contains($0) ||
              (65...70).contains($0) || (97...102).contains($0) }) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        if info.st_mode & 0o777 != 0o600, fchmod(file, 0o600) != 0 { throw posixError() }
        return String(decoding: hex, as: UTF8.self).lowercased()
    }

    private static func writeFully(_ bytes: [UInt8], to file: Int32) throws {
        try bytes.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let count = Darwin.write(file, buffer.baseAddress!.advanced(by: offset), buffer.count - offset)
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { throw count == 0 ? POSIXError(.EIO) : posixError() }
                offset += count
            }
        }
    }

    private static func posixError() -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
}
