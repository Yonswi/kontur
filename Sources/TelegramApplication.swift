import AppKit
import Security

enum TelegramApplication {
    private static let bundleID = "ru.keepcoder.Telegram"
    private static let teamID = "6N38VWS5BX"

    @MainActor
    static func open(_ link: URL) async -> Bool {
        // An arbitrary app can register the tg: scheme. Open the link directly
        // in the verified Telegram bundle because it carries the local key.
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID),
              await Task.detached(priority: .utility, operation: { isTrusted(app) }).value,
              !Task.isCancelled else { return false }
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
        let rule = "anchor apple generic and identifier \"\(bundleID)\" and " +
            "(certificate leaf[field.1.2.840.113635.100.6.1.9] exists or " +
            "(certificate 1[field.1.2.840.113635.100.6.2.6] exists and " +
            "certificate leaf[field.1.2.840.113635.100.6.1.13] exists))"
        var requirement: SecRequirement?
        var code: SecStaticCode?
        var information: CFDictionary?
        guard SecRequirementCreateWithString(rule as CFString, [], &requirement) == errSecSuccess,
              let requirement,
              SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess,
              let code,
              SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSStrictValidate),
                                         requirement) == errSecSuccess,
              SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation),
                                            &information) == errSecSuccess,
              let signing = information as? [CFString: Any] else { return false }
        return signing[kSecCodeInfoTeamIdentifier] as? String == teamID
    }
}
