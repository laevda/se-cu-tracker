import Foundation
import Combine
import ServiceManagement
import SwiftUI

enum AppLanguage: String, CaseIterable, Identifiable {
    case russian = "ru"
    case english = "en"

    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .russian: return "Русский"
        case .english: return "English"
        }
    }
}

enum AppTheme: String, CaseIterable, Identifiable {
    case system
    case light
    case dark

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: return AppLocalization.string("Системная")
        case .light: return AppLocalization.string("Светлая")
        case .dark: return AppLocalization.string("Тёмная")
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

@MainActor
final class AppSettings: ObservableObject {

static let shared = AppSettings()

@Published var launchAtLogin: Bool {
    didSet {
        UserDefaults.standard.set(
            launchAtLogin,
            forKey: "launchAtLogin"
        )
        updateLaunchAtLogin()
    }
}

@Published var theme: AppTheme {
    didSet {
        UserDefaults.standard.set(theme.rawValue, forKey: "appTheme")
    }
}

@Published var language: AppLanguage {
    didSet {
        UserDefaults.standard.set(language.rawValue, forKey: "appLanguage")
    }
}

@Published var showMenuBarTimer: Bool {
    didSet {
        UserDefaults.standard.set(
            showMenuBarTimer,
            forKey: "showMenuBarTimer"
        )
    }
}

private init() {

    let defaults = UserDefaults.standard

    launchAtLogin =
        defaults.bool(
            forKey: "launchAtLogin"
        )

    showMenuBarTimer =
        defaults.object(
            forKey: "showMenuBarTimer"
        ) as? Bool ?? true

    theme = AppTheme(
        rawValue: defaults.string(forKey: "appTheme") ?? "system"
    ) ?? .system

    language = AppLanguage(
        rawValue: defaults.string(forKey: "appLanguage") ?? "ru"
    ) ?? .russian

}

private func updateLaunchAtLogin() {

    let service = SMAppService.mainApp

    do {

        if launchAtLogin {
            try service.register()
        } else {
            try service.unregister()
        }

    } catch {

        print(
            "Ошибка настройки запуска при входе: \(error)"
        )
    }
}

}
