import AppKit
import Security

enum TelegramApplication {
    private static let bundleIDs = ["ru.keepcoder.Telegram", "org.telegram.desktop"]
    private static let teamID = "6N38VWS5BX"

    @MainActor
    static func open(_ link: URL) async -> Bool {
        // An arbitrary app can register the tg: scheme. Open the link directly
        // in the verified Telegram bundle because it carries the local key.
        var candidates: [URL] = []
        for bundleID in bundleIDs {
            let found = NSWorkspace.shared.urlsForApplications(withBundleIdentifier: bundleID)
            for url in found where !candidates.contains(url) {
                candidates.append(url)
            }
        }
        candidates.sort { lhs, rhs in
            let lApp = lhs.path.hasPrefix("/Applications/")
            let rApp = rhs.path.hasPrefix("/Applications/")
            return lApp && !rApp
        }
        guard !candidates.isEmpty else { return false }
        let trustedApp: URL? = await Task.detached(priority: .utility) {
            candidates.first(where: isTrusted)
        }.value
        guard let app = trustedApp, !Task.isCancelled else { return false }
        do {
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.addsToRecentItems = false
            _ = try await NSWorkspace.shared.open([link], withApplicationAt: app, configuration: configuration)
            return true
        } catch {
            return false
        }
    }

    static func isTrusted(_ app: URL) -> Bool {
        var code: SecStaticCode?
        var information: CFDictionary?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess,
              let code else { return false }
        let validation = SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckNestedCode)
        for bundleID in bundleIDs {
            let rule = "anchor apple generic and identifier \"\(bundleID)\" and " +
                "(certificate leaf[field.1.2.840.113635.100.6.1.9] exists or " +
                "(certificate 1[field.1.2.840.113635.100.6.2.6] exists and " +
                "certificate leaf[field.1.2.840.113635.100.6.1.13] exists))"
            var requirement: SecRequirement?
            guard SecRequirementCreateWithString(rule as CFString, [], &requirement) == errSecSuccess,
                  let requirement,
                  SecStaticCodeCheckValidity(code, validation, requirement) == errSecSuccess,
                  SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation),
                                                &information) == errSecSuccess,
                  let signing = information as? [CFString: Any] else { continue }
            if signing[kSecCodeInfoTeamIdentifier] as? String == teamID {
                return true
            }
        }
        return false
    }
}
