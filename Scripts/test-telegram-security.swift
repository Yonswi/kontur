import Foundation
import Darwin

@main
struct TelegramSecurityTests {
    @MainActor
    static func main() async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: root) }
        let directory = root.appendingPathComponent("key directory", isDirectory: true)
        let absent = try TelegramSecret.existing(in: directory)
        precondition(absent == nil)

        let outcomes = try await withThrowingTaskGroup(of: (String, Bool).self) { checks in
            for _ in 0..<8 {
                checks.addTask {
                    let key = try TelegramSecret.loadOrCreate(in: directory)
                    return (key.value, key.created)
                }
            }
            var completed: [(String, Bool)] = []
            while let result = try await checks.next() { completed.append(result) }
            return completed
        }
        precondition(Set(outcomes.map(\.0)).count == 1)
        precondition(outcomes.filter(\.1).count == 1)
        let key = outcomes[0].0
        precondition(key.utf8.count == 32)
        let names = try files.contentsOfDirectory(atPath: directory.path)
        precondition(names == ["telegram.key"])

        let file = directory.appendingPathComponent("telegram.key")
        let old = key.uppercased()
        try Data(old.utf8).write(to: file)
        precondition(chmod(file.path, 0o644) == 0)
        let retained = try TelegramSecret.loadOrCreate(in: directory)
        precondition(retained.value == key && !retained.created)
        let unchanged = try String(contentsOf: file, encoding: .utf8)
        precondition(unchanged == old)
        var info = stat()
        precondition(lstat(file.path, &info) == 0 && info.st_mode & 0o777 == 0o600)

        try Data("invalid key".utf8).write(to: file)
        rejects { _ = try TelegramSecret.loadOrCreate(in: directory) }
        try files.removeItem(at: file)
        let target = root.appendingPathComponent("other.key")
        try Data(key.utf8).write(to: target)
        precondition(chmod(target.path, 0o644) == 0)
        try files.createSymbolicLink(at: file, withDestinationURL: target)
        rejects { _ = try TelegramSecret.loadOrCreate(in: directory) }
        precondition(lstat(target.path, &info) == 0 && info.st_mode & 0o777 == 0o644)

        let alias = root.appendingPathComponent("alias")
        try files.createSymbolicLink(at: alias, withDestinationURL: directory)
        rejects { _ = try TelegramSecret.loadOrCreate(in: alias) }
        print("Telegram secret: atomic creation, preserved keys, permissions and rejected links passed")

        let finder = URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app")
        precondition(!TelegramApplication.isTrusted(finder))
        if let path = ProcessInfo.processInfo.environment["KONTUR_TEST_TRUSTED_TELEGRAM"] {
            let telegram = URL(fileURLWithPath: path)
            precondition(TelegramApplication.isTrusted(telegram))
            print("Trusted Telegram: installed client accepted, unrelated app declined")
        } else {
            print("Trusted Telegram: unrelated app declined")
        }
    }

    private static func rejects(_ operation: () throws -> Void) {
        do {
            try operation()
            preconditionFailure("Expected rejection")
        } catch {
            return
        }
    }
}
