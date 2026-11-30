import Foundation

enum L10n {
    static let preferenceKey = "interface.language"

    enum Choice: String, CaseIterable {
        case system, en, ru

        var label: String {
            switch self {
            case .system: L10n.text("System", "Как в системе")
            case .en: "English"
            case .ru: "Русский"
            }
        }
    }

    static func resolve(_ choice: String?, preferredLanguages: [String]) -> Choice {
        if let choice, let explicit = Choice(rawValue: choice), explicit != .system { return explicit }
        let first = preferredLanguages.first?.replacingOccurrences(of: "_", with: "-")
            .split(separator: "-").first?.lowercased()
        return first == "ru" ? .ru : .en
    }

    static func text(_ english: String, _ russian: String) -> String {
        resolve(UserDefaults.standard.string(forKey: preferenceKey),
                preferredLanguages: Locale.preferredLanguages) == .ru ? russian : english
    }
}
