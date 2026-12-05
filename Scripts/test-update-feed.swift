import CryptoKit
import Foundation

@main
struct UpdateFeedTest {
    static func main() async throws {
        let files = FileManager.default
        let staging = files.temporaryDirectory.appendingPathComponent("kontur-update-" + UUID().uuidString)
        try files.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: staging) }
        precondition(UpdateProcess.isStagingDirectory(staging))
        precondition(!UpdateProcess.isStagingDirectory(files.temporaryDirectory))
        let alias = files.temporaryDirectory.appendingPathComponent("kontur-update-" + UUID().uuidString)
        try files.createSymbolicLink(at: alias, withDestinationURL: staging)
        defer { try? files.removeItem(at: alias) }
        precondition(!UpdateProcess.isStagingDirectory(alias))

        let signer = P256.Signing.PrivateKey()
        let notes = "## Что нового\nОбновлены оба прокси.\n"
        let archive = Data("test archive".utf8)
        let manifest = UpdateManifest(
            version: "0.6.6", build: 37,
            archiveSHA256: UpdateManifest.hex(SHA256.hash(data: archive)),
            notesSHA256: UpdateManifest.hex(SHA256.hash(data: Data(notes.utf8))))
        let data = try JSONEncoder().encode(manifest)
        let signature = try signer.signature(for: data).derRepresentation
        let key = signer.publicKey.x963Representation
        let authenticated = try UpdateManifest.verify(data, signature: signature, publicKey: key, tag: "v0.6.6", notes: notes)
        precondition(authenticated == manifest)
        precondition((try? UpdateManifest.verify(data, signature: signature, publicKey: key, tag: "v0.6.7", notes: notes)) == nil)
        precondition((try? UpdateManifest.verify(data, signature: signature, publicKey: key, tag: "v0.6.6", notes: notes + "!")) == nil)
        precondition((try? UpdateManifest.verify(data + Data([32]), signature: signature, publicKey: key, tag: "v0.6.6", notes: notes)) == nil)

        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try archive.write(to: url)
        try manifest.verifyArchive(url)
        try (archive + Data([0])).write(to: url)
        let modified: Void? = try? manifest.verifyArchive(url)
        precondition(modified == nil)
        let bounded = staging.appendingPathComponent("bounded.zip")
        try Data().write(to: bounded)
        let output = try FileHandle(forWritingTo: bounded)
        defer { try? output.close() }
        try await UpdateProcess.writeArchive(stream([1, 2, 3]), to: output, limit: 3)
        let contents = try Data(contentsOf: bounded)
        precondition(contents == Data([1, 2, 3]))
        do {
            try await UpdateProcess.writeArchive(stream([1, 2, 3, 4]), to: output, limit: 3)
            preconditionFailure("Accepted an oversized stream")
        } catch UpdateError.invalidRelease {}
        print("Update feed: signature, tag, release notes and archive tampering checks passed")
    }

    static func stream(_ bytes: [UInt8]) -> AsyncStream<UInt8> {
        AsyncStream { continuation in
            for byte in bytes { continuation.yield(byte) }
            continuation.finish()
        }
    }
}
