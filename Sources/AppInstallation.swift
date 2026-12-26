import Darwin
import Foundation
import Security

enum AppInstallation {
    private static let bundleID = "local.kontur.menubar"

    struct Plan: Equatable, Sendable {
        enum Action: Sendable { case install, openInstalled, replace }

        let action: Action
        fileprivate let source: BundleIdentity
        fileprivate let destination: BundleIdentity?

        var sourceCDHashHex: String {
            source.hash.map { String(format: "%02x", $0) }.joined()
        }
    }

    fileprivate struct BundleIdentity: Equatable, Sendable {
        let hash: Data
        let team: String?
        let updatePublicKey: String?
        let build: Int
        let device: dev_t
        let inode: ino_t
    }

    static func plan(source: URL, destination: URL) throws -> Plan {
        guard let incoming = try identity(at: source) else {
            throw Failure(L10n.text("Could not read the details of this build.", "Не удалось прочитать сведения о текущей сборке."))
        }
        guard let installed = try identity(at: destination) else {
            return Plan(action: .install, source: incoming, destination: nil)
        }
        if installed.hash == incoming.hash {
            return Plan(action: .openInstalled, source: incoming, destination: installed)
        }
        let matchingAuthority = installed.team == incoming.team
            && (installed.team != nil || installed.updatePublicKey == incoming.updatePublicKey)
        guard installed.build < incoming.build, matchingAuthority else {
            throw Failure(L10n.text("Applications contains a different build of Kontur. Open it from Finder or move it out of Applications first.", "В «Программах» другая сборка Kontur. Открой её из Finder или сначала убери её из «Программ»."))
        }
        return Plan(action: .replace, source: incoming, destination: installed)
    }

    @discardableResult
    static func install(source: URL, destination: URL, plan expected: Plan,
                        keepBackup: Bool = false) throws -> URL? {
        guard try plan(source: source, destination: destination) == expected else {
            throw Failure(L10n.text("The copy in Applications changed. Open Zapret setup again.", "Копия в «Программах» изменилась. Открой настройку Zapret ещё раз."))
        }
        guard expected.action != .openInstalled else { return nil }
        let files = FileManager.default
        let staging = destination.deletingLastPathComponent().appendingPathComponent(".kontur-" + UUID().uuidString)
        try files.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        var cleanStaging = true
        defer { if cleanStaging { try? files.removeItem(at: staging) } }

        let copy = staging.appendingPathComponent("Kontur.app")
        try files.copyItem(at: source, to: copy)
        guard let staged = try identity(at: copy), staged.hash == expected.source.hash else {
            throw Failure(L10n.text("The copied app does not match the selected build.", "Скопированное приложение отличается от выбранной сборки."))
        }
        clearQuarantine(at: copy)
        guard try plan(source: source, destination: destination) == expected else {
            throw Failure(L10n.text("The copy in Applications changed during installation.", "Копия в «Программах» изменилась во время установки."))
        }

        let flags = expected.action == .replace ? UInt32(RENAME_SWAP) : UInt32(RENAME_EXCL)
        guard renameatx_np(AT_FDCWD, copy.path, AT_FDCWD, destination.path, flags) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        if expected.action == .replace {
            // The swap can race with another installer. Only trash the copy
            // the user approved replacing.
            guard let displaced = try? identity(at: copy), displaced == expected.destination else {
                cleanStaging = false
                if (try? identity(at: destination)) == staged,
                   renameatx_np(AT_FDCWD, copy.path, AT_FDCWD, destination.path, UInt32(RENAME_SWAP)) == 0 {
                    cleanStaging = true
                }
                let message = cleanStaging
                    ? L10n.text("The installed copy changed during the update.", "Установленная копия изменилась во время обновления.")
                    : L10n.text("The installed copy changed during the update. The displaced item was kept at ", "Установленная копия изменилась во время обновления. Перемещённый объект сохранён по адресу ") + copy.path
                throw Failure(message)
            }
            if keepBackup {
                cleanStaging = false
                return copy
            }
            do { try files.trashItem(at: copy, resultingItemURL: nil) }
            catch { cleanStaging = false }
        }
        return nil
    }

    static func rollBack(destination: URL, backup: URL, plan expected: Plan) throws {
        guard let installed = try identity(at: destination), installed.hash == expected.source.hash,
              try identity(at: backup) == expected.destination else {
            throw Failure(L10n.text("The app changed during rollback.", "Приложение изменилось во время отката."))
        }
        guard renameatx_np(AT_FDCWD, backup.path, AT_FDCWD, destination.path, UInt32(RENAME_SWAP)) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    static func clearQuarantine(at url: URL) {
        let attr = "com.apple.quarantine"
        _ = removexattr(url.path, attr, XATTR_NOFOLLOW)
        guard let enumerator = FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: nil,
            options: []
        ) else { return }
        for case let item as URL in enumerator {
            _ = removexattr(item.path, attr, XATTR_NOFOLLOW)
        }
    }

    private static func identity(at url: URL) throws -> BundleIdentity? {
        var entry = stat()
        if lstat(url.path, &entry) != 0 {
            if errno == ENOENT { return nil }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        guard entry.st_mode & S_IFMT == S_IFDIR else {
            throw Failure(L10n.text("Another item named Kontur.app already exists in Applications.", "В «Программах» уже есть другой файл с именем Kontur.app."))
        }
        var code: SecStaticCode?
        var information: CFDictionary?
        let validation = SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckNestedCode)
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
              SecStaticCodeCheckValidity(code, validation, nil) == errSecSuccess,
              SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &information) == errSecSuccess,
              let signed = information as? [String: Any],
              signed[kSecCodeInfoIdentifier as String] as? String == bundleID,
              let info = signed[kSecCodeInfoPList as String] as? [String: Any],
              info["CFBundleIdentifier"] as? String == bundleID,
              let version = info["CFBundleVersion"] as? String, let build = Int(version),
              let hash = signed[kSecCodeInfoUnique as String] as? Data else {
            throw Failure(L10n.text("The app signature could not be verified. Extract a fresh copy of Kontur.", "Подпись приложения не прошла проверку. Распакуй свежий архив Kontur."))
        }
        var current = stat()
        guard lstat(url.path, &current) == 0,
              current.st_dev == entry.st_dev, current.st_ino == entry.st_ino else {
            throw Failure(L10n.text("The app changed during verification.", "Приложение изменилось во время проверки."))
        }
        return BundleIdentity(hash: hash, team: signed[kSecCodeInfoTeamIdentifier as String] as? String,
                              updatePublicKey: info["KonturUpdatePublicKey"] as? String,
                              build: build, device: entry.st_dev, inode: entry.st_ino)
    }

    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }
}
