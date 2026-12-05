import CryptoKit
import Foundation

struct UpdateManifest: Codable, Equatable, Sendable {
    let version: String
    let build: Int
    let archiveSHA256: String
    let notesSHA256: String

    static func verify(_ data: Data, signature: Data, publicKey: Data, tag: String, notes: String) throws -> Self {
        let key = try P256.Signing.PublicKey(x963Representation: publicKey)
        let signature = try P256.Signing.ECDSASignature(derRepresentation: signature)
        guard key.isValidSignature(signature, for: data) else { throw UpdateError.invalidRelease }
        let manifest = try decode(data)
        guard tag == "v" + manifest.version,
              manifest.notesSHA256 == hex(SHA256.hash(data: Data(notes.utf8))) else {
            throw UpdateError.invalidRelease
        }
        return manifest
    }

    static func decode(_ data: Data) throws -> Self {
        let manifest = try JSONDecoder().decode(Self.self, from: data)
        guard manifest.build > 0,
              manifest.version.range(of: #"^[0-9]+\.[0-9]+\.[0-9]+$"#, options: .regularExpression) != nil,
              manifest.archiveSHA256.range(of: #"^[a-f0-9]{64}$"#, options: .regularExpression) != nil else {
            throw UpdateError.invalidRelease
        }
        return manifest
    }

    static func hex(_ digest: SHA256Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }

    func verifyArchive(_ url: URL) throws {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var hash = SHA256()
        while let chunk = try file.read(upToCount: 1_048_576), !chunk.isEmpty { hash.update(data: chunk) }
        guard Self.hex(hash.finalize()) == archiveSHA256 else { throw UpdateError.invalidRelease }
    }
}

enum UpdateError: LocalizedError {
    case unavailable, invalidRelease, installationRequired, installationFailed

    var errorDescription: String? {
        switch self {
        case .unavailable: L10n.text("This build has no release verification key.", "В этой сборке нет ключа проверки релизов.")
        case .invalidRelease: L10n.text("The release could not be verified.", "Релиз не прошёл проверку.")
        case .installationRequired: L10n.text("Open Kontur from Applications to update.", "Открой Kontur из «Программ», чтобы обновиться.")
        case .installationFailed: L10n.text("The update could not be installed.", "Не удалось установить обновление.")
        }
    }
}

struct UpdateRelease: Sendable {
    let manifest: UpdateManifest
    let notes: String
    private static let repository = "https://github.com/Yonswi/kontur/releases/download/"
    private static let latestManifest = URL(string: "https://github.com/Yonswi/kontur/releases/latest/download/Kontur-update.json")!

    var archive: URL { Self.asset(tag: "v" + manifest.version, name: "Kontur-update.zip") }

    static func latest(after build: Int, installedVersion: String, publicKey: Data) async throws -> Self? {
        let payload = try await data(latestManifest, limit: 4096)
        let candidate = try UpdateManifest.decode(payload)
        let tag = "v" + candidate.version
        async let notesData = data(asset(tag: tag, name: "Kontur-update-notes.md"), limit: 256_000)
        async let signature = data(asset(tag: tag, name: "Kontur-update.sig"), limit: 256)
        guard let notes = String(data: try await notesData, encoding: .utf8) else { throw UpdateError.invalidRelease }
        let verified = try await UpdateManifest.verify(payload, signature: signature,
                                                      publicKey: publicKey, tag: tag, notes: notes)
        guard verified.build > build,
              verified.version.compare(installedVersion, options: .numeric) == .orderedDescending else { return nil }
        return Self(manifest: verified, notes: notes)
    }

    private static func asset(tag: String, name: String) -> URL {
        URL(string: repository + tag + "/" + name)!
    }

    private static func data(_ url: URL, limit: Int) async throws -> Data {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 30
        let session = URLSession(configuration: configuration, delegate: HTTPSOnlyRedirectDelegate(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(from: url)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              http.url?.scheme?.lowercased() == "https" else { throw UpdateError.invalidRelease }
        var result = Data()
        for try await byte in bytes {
            guard result.count < limit else { throw UpdateError.invalidRelease }
            result.append(byte)
        }
        return result
    }
}
