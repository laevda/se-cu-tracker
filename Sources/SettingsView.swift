import SwiftUI
import AppKit

struct SettingsView: View {
    @ObservedObject private var localizationSettings = AppSettings.shared


@Environment(\.dismiss) private var dismiss

@ObservedObject
private var settings = AppSettings.shared

var body: some View {

    VStack(spacing: 0) {
        HStack {
            Text(AppLocalization.string("Настройки"))
                .font(.title2.weight(.semibold))
            Spacer()
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.plain)
            .help(AppLocalization.string("Закрыть"))
        }
        .padding(.horizontal, 20)
        .padding(.top, 16)

        Form {

        Section(AppLocalization.string("Общие")) {

            Picker(AppLocalization.string("Язык"), selection: $settings.language) {
                ForEach(AppLanguage.allCases) { language in
                    Text(language.title).tag(language)
                }
            }

            Picker(selection: $settings.theme) {
                ForEach(AppTheme.allCases) { theme in
                    Text(theme.title).tag(theme)
                }
            } label: {
                Text(AppLocalization.string("Тема оформления"))
            }

            Toggle(
                AppLocalization.string("Показывать таймер в меню"),
                isOn: $settings.showMenuBarTimer
            )

            Toggle(
                AppLocalization.string("Запускать приложение при входе в систему"),
                isOn: $settings.launchAtLogin
            )
        }


        Section(AppLocalization.string("Горячая клавиша")) {

            HStack {

                Text(AppLocalization.string("Старт / пауза"))

                Spacer()

                Text("Space")
                    .font(
                        .system(
                            size: 13,
                            weight: .medium,
                            design: .monospaced
                        )
                    )
                    .foregroundStyle(.secondary)
            }

        }

        Section(AppLocalization.string("О приложении")) {

            VStack(
                alignment: .leading,
                spacing: 8
            ) {

                Text("se:cu tracker")
                    .font(.headline)

                Text(
                    AppLocalization.string("Локальный трекер рабочего времени без сервера и подписок.")
                )
                .font(.caption)
                .foregroundStyle(.secondary)

                Button {
                    openBoosty()
                } label: {
                    Label(
                        AppLocalization.string("Поддержать автора"),
                        systemImage: "heart"
                    )
                }
                .buttonStyle(.bordered)
            }
        }
    }
        .formStyle(.grouped)
        .padding()
    }
    .frame(
        minWidth: 500,
        minHeight: 460
    )
    }

private func openBoosty() {

    guard
        let url = URL(
            string: "https://boosty.to/laevda"
        )
    else {
        return
    }

    NSWorkspace.shared.open(url)
}

}
