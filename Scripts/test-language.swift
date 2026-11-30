import Foundation

@main struct LanguageTests {
    static func main() {
        precondition(L10n.resolve(nil, preferredLanguages: ["ru-RU", "en-US"]) == .ru)
        precondition(L10n.resolve("system", preferredLanguages: ["ru_KZ"]) == .ru)
        precondition(L10n.resolve("system", preferredLanguages: ["en-US", "ru"]) == .en)
        precondition(L10n.resolve(nil, preferredLanguages: ["de-DE", "ru"]) == .en)
        precondition(L10n.resolve(nil, preferredLanguages: []) == .en)
        precondition(L10n.resolve("en", preferredLanguages: ["ru-RU"]) == .en)
        precondition(L10n.resolve("ru", preferredLanguages: ["en-US"]) == .ru)
        precondition(L10n.resolve("unknown", preferredLanguages: ["ru"]) == .ru)
        // This standalone test process uses its own defaults domain.
        let original = UserDefaults.standard.object(forKey: L10n.preferenceKey)
        defer {
            if let original { UserDefaults.standard.set(original, forKey: L10n.preferenceKey) }
            else { UserDefaults.standard.removeObject(forKey: L10n.preferenceKey) }
        }
        UserDefaults.standard.set("en", forKey: L10n.preferenceKey)
        precondition(L10n.text("Settings", "Настройки") == "Settings")
        UserDefaults.standard.set("ru", forKey: L10n.preferenceKey)
        precondition(L10n.text("Settings", "Настройки") == "Настройки")
        print("Language: system, fallback and manual overrides verified")
    }
}
