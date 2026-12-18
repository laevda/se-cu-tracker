import SwiftUI
import AppKit

struct SyncSettingsView: View {
    @ObservedObject private var localizationSettings = AppSettings.shared

    @Environment(\.dismiss) private var dismiss

    @ObservedObject var folderManager: SyncFolderManager
    let isSyncing: Bool
    let syncMessage: String
    let onSynchronize: () -> Void
    let onRestoreBackup: (String) -> Void

    @State private var backups: [SyncBackupInfo] = []
    @State private var selectedBackupID: String?
    @State private var showingBackupRestoreConfirmation = false
    @State private var backupToDelete: SyncBackupInfo?
    @State private var backupDeleteError: String?
    @State private var backupLoadError: String?

    private var selectedBackup: SyncBackupInfo? {
        backups.first { $0.id == selectedBackupID }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label(AppLocalization.string("Синхронизация"), systemImage: "arrow.triangle.2.circlepath.icloud")
                    .font(.title2.weight(.semibold))
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
                .help(AppLocalization.string("Закрыть"))
            }
            .padding(.horizontal, 22)
            .padding(.top, 18)
            .padding(.bottom, 16)

            Form {
                Section(AppLocalization.string("Папка данных")) {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: folderManager.folderURL == nil ? "folder" : "folder.fill")
                            .foregroundStyle(folderManager.folderURL == nil ? Color.secondary : Color.green)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(folderManager.folderURL?.lastPathComponent ?? AppLocalization.string("Папка не выбрана"))
                                .font(.body.weight(.medium))
                            Text(AppLocalization.string(folderManager.status))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                    }
                    .padding(.vertical, 3)

                    Button {
                        folderManager.chooseFolder()
                    } label: {
                        Label(AppLocalization.string(folderManager.folderURL == nil ? AppLocalization.string("Выбрать папку") : AppLocalization.string("Изменить папку")), systemImage: "folder.badge.gearshape")
                    }
                    .buttonStyle(.bordered)
                }

                Section {
                    Button(action: onSynchronize) {
                        HStack {
                            Spacer()
                            if isSyncing {
                                ProgressView().controlSize(.small)
                                Text(AppLocalization.string("Синхронизация…"))
                            } else {
                                Label(AppLocalization.string("Синхронизировать сейчас"), systemImage: "arrow.triangle.2.circlepath")
                            }
                            Spacer()
                        }
                        .frame(height: 24)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(folderManager.folderURL == nil || isSyncing)

                    Text(AppLocalization.string("Перед каждой синхронизацией приложение сохраняет отдельную копию текущих данных этого Mac. Копии не перезаписываются."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Section {
                    HStack {
                        Text(AppLocalization.string("Резервные копии"))
                            .font(.headline)
                        Spacer()
                        Button {
                            refreshBackups()
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .buttonStyle(.borderless)
                        .disabled(folderManager.folderURL == nil || isSyncing)
                        .help(AppLocalization.string("Обновить список"))
                    }

                    if let backupLoadError {
                        Text(AppLocalization.string(backupLoadError))
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                    if let backupDeleteError {
                        Text(AppLocalization.string(backupDeleteError))
                            .font(.caption)
                            .foregroundStyle(.red)
                    }

                    if backups.isEmpty {
                        Text(AppLocalization.string(folderManager.folderURL == nil
                             ? AppLocalization.string("Сначала выбери папку синхронизации.")
                             : AppLocalization.string("Резервных копий пока нет. Первая появится после нажатия «Синхронизировать сейчас».")))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 8)
                    } else {
                        ScrollView {
                            LazyVStack(spacing: 0) {
                                ForEach(backups) { backup in
                                    HStack(spacing: 8) {
                                        Button {
                                            selectedBackupID = backup.id
                                        } label: {
                                            HStack(spacing: 10) {
                                                Image(systemName: selectedBackupID == backup.id ? "largecircle.fill.circle" : "circle")
                                                    .foregroundStyle(selectedBackupID == backup.id ? Color.accentColor : Color.secondary)
                                                    .font(.system(size: 16))
                                                VStack(alignment: .leading, spacing: 3) {
                                                    Text(AppLocalization.dateTime(backup.createdAt))
                                                        .font(.body.weight(.medium))
                                                        .foregroundStyle(.primary)
                                                    Text(AppLocalization.format("%d клиентов · %d проектов · %d записей", backup.clientsCount, backup.tasksCount, backup.entriesCount))
                                                        .font(.caption)
                                                        .foregroundStyle(.secondary)
                                                }
                                                Spacer(minLength: 0)
                                            }
                                            .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)

                                        Button(role: .destructive) {
                                            backupToDelete = backup
                                        } label: {
                                            Image(systemName: "trash")
                                                .font(.system(size: 13, weight: .medium))
                                                .foregroundStyle(.red)
                                                .frame(width: 30, height: 30)
                                                .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.borderless)
                                        .help(AppLocalization.string("Удалить эту резервную копию"))
                                        .disabled(isSyncing)
                                    }
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 8)
                                    .background {
                                        RoundedRectangle(cornerRadius: 7)
                                            .fill(selectedBackupID == backup.id ? Color.accentColor.opacity(0.10) : Color.clear)
                                    }

                                    if backup.id != backups.last?.id {
                                        Divider().padding(.leading, 34)
                                    }
                                }
                            }
                        }
                        .frame(minHeight: 110, maxHeight: 190)

                        Button(role: .destructive) {
                            showingBackupRestoreConfirmation = true
                        } label: {
                            Label(AppLocalization.string("Восстановить выбранную копию"), systemImage: "arrow.uturn.backward")
                        }
                        .buttonStyle(.bordered)
                        .disabled(selectedBackup == nil || isSyncing)
                    }

                } header: {
                    Text(AppLocalization.string("Восстановление"))
                } footer: {
                    Text(AppLocalization.string("При откате текущие данные также сохраняются отдельной резервной копией. Старые резервные копии не удаляются."))
                        .font(.caption)
                }

                if !syncMessage.isEmpty {
                    Section {
                        Text(AppLocalization.string(syncMessage))
                            .font(.caption)
                            .foregroundStyle(syncMessage.localizedCaseInsensitiveContains(AppLocalization.string("Ошибка")) ? Color.red : Color.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .formStyle(.grouped)
            .padding(.horizontal, 12)
            .padding(.bottom, 10)
        }
        .frame(minWidth: 520, minHeight: 620)
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear { refreshBackups() }
        .onChange(of: folderManager.folderURL) { _, _ in refreshBackups() }
        .onChange(of: syncMessage) { _, _ in refreshBackups() }
        .onChange(of: localizationSettings.language) { _, _ in
            backupLoadError = nil
            backupDeleteError = nil
        }
        .confirmationDialog(
            AppLocalization.string("Восстановить выбранную резервную копию?"),
            isPresented: $showingBackupRestoreConfirmation,
            titleVisibility: .visible
        ) {
            Button(AppLocalization.string("Восстановить и заменить текущие данные"), role: .destructive) {
                if let selectedBackupID { onRestoreBackup(selectedBackupID) }
            }
            Button(AppLocalization.string("Отмена"), role: .cancel) { }
        } message: {
            if let selectedBackup {
                Text(AppLocalization.format("Будет восстановлена копия от %@. Текущая база предварительно сохранится в новую резервную копию.", AppLocalization.dateTime(selectedBackup.createdAt)))
            } else {
                Text(AppLocalization.string("Текущая база предварительно сохранится в новую резервную копию."))
            }
        }
        .confirmationDialog(
            AppLocalization.string("Удалить резервную копию?"),
            isPresented: Binding(
                get: { backupToDelete != nil },
                set: { if !$0 { backupToDelete = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button(AppLocalization.string("Удалить копию"), role: .destructive) {
                guard let backup = backupToDelete, let folderURL = folderManager.folderURL else { return }
                do {
                    try SyncService().deleteBackup(backup.id, folderURL: folderURL)
                    if selectedBackupID == backup.id { selectedBackupID = nil }
                    backupDeleteError = nil
                    refreshBackups()
                } catch {
                    backupDeleteError = AppLocalization.format("Не удалось удалить копию: %@", error.localizedDescription)
                }
                backupToDelete = nil
            }
            Button(AppLocalization.string("Отмена"), role: .cancel) { backupToDelete = nil }
        } message: {
            if let backupToDelete {
                Text(AppLocalization.format("Резервная копия от %@ будет удалена без возможности восстановления.", AppLocalization.dateTime(backupToDelete.createdAt)))
            }
        }
    }

    private func refreshBackups() {
        guard let folderURL = folderManager.folderURL else {
            backups = []
            selectedBackupID = nil
            backupLoadError = nil
            return
        }
        do {
            backups = try SyncService().listBackups(folderURL: folderURL)
            if let selectedBackupID, !backups.contains(where: { $0.id == selectedBackupID }) {
                self.selectedBackupID = nil
            }
            backupLoadError = nil
        } catch {
            backupLoadError = AppLocalization.format("Не удалось загрузить список копий: %@", error.localizedDescription)
        }
    }
}
