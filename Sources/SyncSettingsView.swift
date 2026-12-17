import SwiftUI
import AppKit

struct SyncSettingsView: View {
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
                Label("Синхронизация", systemImage: "arrow.triangle.2.circlepath.icloud")
                    .font(.title2.weight(.semibold))
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
                .help("Закрыть")
            }
            .padding(.horizontal, 22)
            .padding(.top, 18)
            .padding(.bottom, 16)

            Form {
                Section("Папка данных") {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: folderManager.folderURL == nil ? "folder" : "folder.fill")
                            .foregroundStyle(folderManager.folderURL == nil ? Color.secondary : Color.green)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(folderManager.folderURL?.lastPathComponent ?? "Папка не выбрана")
                                .font(.body.weight(.medium))
                            Text(folderManager.status)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                    }
                    .padding(.vertical, 3)

                    Button {
                        folderManager.chooseFolder()
                    } label: {
                        Label(folderManager.folderURL == nil ? "Выбрать папку" : "Изменить папку", systemImage: "folder.badge.gearshape")
                    }
                    .buttonStyle(.bordered)
                }

                Section {
                    Button(action: onSynchronize) {
                        HStack {
                            Spacer()
                            if isSyncing {
                                ProgressView().controlSize(.small)
                                Text("Синхронизация…")
                            } else {
                                Label("Синхронизировать сейчас", systemImage: "arrow.triangle.2.circlepath")
                            }
                            Spacer()
                        }
                        .frame(height: 24)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(folderManager.folderURL == nil || isSyncing)

                    Text("Перед каждой синхронизацией приложение сохраняет отдельную копию текущих данных этого Mac. Копии не перезаписываются.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Section {
                    HStack {
                        Text("Резервные копии")
                            .font(.headline)
                        Spacer()
                        Button {
                            refreshBackups()
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .buttonStyle(.borderless)
                        .disabled(folderManager.folderURL == nil || isSyncing)
                        .help("Обновить список")
                    }

                    if let backupLoadError {
                        Text(backupLoadError)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                    if let backupDeleteError {
                        Text(backupDeleteError)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }

                    if backups.isEmpty {
                        Text(folderManager.folderURL == nil
                             ? "Сначала выбери папку синхронизации."
                             : "Резервных копий пока нет. Первая появится после нажатия «Синхронизировать сейчас».")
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
                                                    Text(backup.createdAt.formatted(date: .abbreviated, time: .shortened))
                                                        .font(.body.weight(.medium))
                                                        .foregroundStyle(.primary)
                                                    Text("\(backup.clientsCount) клиентов · \(backup.tasksCount) проектов · \(backup.entriesCount) записей")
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
                                        .help("Удалить эту резервную копию")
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
                            Label("Восстановить выбранную копию", systemImage: "arrow.uturn.backward")
                        }
                        .buttonStyle(.bordered)
                        .disabled(selectedBackup == nil || isSyncing)
                    }

                } header: {
                    Text("Восстановление")
                } footer: {
                    Text("При откате текущие данные также сохраняются отдельной резервной копией. Старые резервные копии не удаляются.")
                        .font(.caption)
                }

                if !syncMessage.isEmpty {
                    Section {
                        Text(syncMessage)
                            .font(.caption)
                            .foregroundStyle(syncMessage.hasPrefix("Ошибка") ? Color.red : Color.secondary)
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
        .confirmationDialog(
            "Восстановить выбранную резервную копию?",
            isPresented: $showingBackupRestoreConfirmation,
            titleVisibility: .visible
        ) {
            Button("Восстановить и заменить текущие данные", role: .destructive) {
                if let selectedBackupID { onRestoreBackup(selectedBackupID) }
            }
            Button("Отмена", role: .cancel) { }
        } message: {
            if let selectedBackup {
                Text("Будет восстановлена копия от \(selectedBackup.createdAt.formatted(date: .long, time: .shortened)). Текущая база предварительно сохранится в новую резервную копию.")
            } else {
                Text("Текущая база предварительно сохранится в новую резервную копию.")
            }
        }
        .confirmationDialog(
            "Удалить резервную копию?",
            isPresented: Binding(
                get: { backupToDelete != nil },
                set: { if !$0 { backupToDelete = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Удалить копию", role: .destructive) {
                guard let backup = backupToDelete, let folderURL = folderManager.folderURL else { return }
                do {
                    try SyncService().deleteBackup(backup.id, folderURL: folderURL)
                    if selectedBackupID == backup.id { selectedBackupID = nil }
                    backupDeleteError = nil
                    refreshBackups()
                } catch {
                    backupDeleteError = "Не удалось удалить копию: \(error.localizedDescription)"
                }
                backupToDelete = nil
            }
            Button("Отмена", role: .cancel) { backupToDelete = nil }
        } message: {
            if let backupToDelete {
                Text("Резервная копия от \(backupToDelete.createdAt.formatted(date: .long, time: .shortened)) будет удалена без возможности восстановления.")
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
            backupLoadError = "Не удалось загрузить список копий: \(error.localizedDescription)"
        }
    }
}
