import Foundation
import SwiftUI

enum AppLocalization {
    static var languageCode: String {
        UserDefaults.standard.string(forKey: "appLanguage") ?? "ru"
    }

    static var locale: Locale {
        // English UI uses the day-first format throughout the app, not the
        // US month-first defaults associated with the generic "en" locale.
        Locale(identifier: languageCode == "en" ? "en_GB" : "ru_RU")
    }

    private static var localizedBundle: Bundle {
        let language = languageCode
        guard
            let path = Bundle.main.path(forResource: language, ofType: "lproj"),
            let bundle = Bundle(path: path)
        else {
            return .main
        }
        return bundle
    }

    static func string(_ key: String) -> String {
        localizedBundle.localizedString(forKey: key, value: key, table: nil)
    }

    static func format(_ key: String, _ arguments: CVarArg...) -> String {
        String(format: string(key), locale: locale, arguments: arguments)
    }

    static func dateTime(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = .current
        if languageCode == "en" {
            formatter.dateFormat = "dd/MM/yyyy HH:mm"
        } else {
            formatter.dateStyle = .long
            formatter.timeStyle = .short
        }
        return formatter.string(from: date)
    }

    static func formatDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = .current
        formatter.dateFormat = languageCode == "en" ? "dd/MM/yyyy" : "dd.MM.yyyy"
        return formatter.string(from: date)
    }
}
