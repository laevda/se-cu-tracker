
import Foundation
import SwiftData

struct SyncBackupInfo: Identifiable {
    let id: String
    let createdAt: Date
    let clientsCount: Int
    let tasksCount: Int
    let entriesCount: Int
}

struct SyncResult {
    let clientsCount: Int
    let tasksCount: Int
    let entriesCount: Int
    let fileURL: URL
}

@MainActor
final class SyncService {

    private let fileName = "sync-data.json"
    private let deviceIDKey = "SecuTracker.SyncDeviceID"
    private let deviceSnapshotPrefix = "sync-data-device-"
    private let deviceSnapshotSuffix = ".json"
    private let deviceSnapshotsFolderName = "secu-tracker-devices"

    private var deviceID: String {
        if let existing = UserDefaults.standard.string(forKey: deviceIDKey),
           !existing.isEmpty {
            return existing
        }
        let created = UUID().uuidString.lowercased()
        UserDefaults.standard.set(created, forKey: deviceIDKey)
        return created
    }

    private var deviceSnapshotName: String {
        "\(deviceSnapshotPrefix)\(deviceID)\(deviceSnapshotSuffix)"
    }

    // MARK: - Удалённые клиенты

    private static let pendingClientDeletionsKey =
        "SecuTracker.PendingClientDeletions"

    static func recordClientDeletion(
        _ id: UUID,
        taskIDs: [UUID] = [],
        entryIDs: [UUID] = []
    ) {
        var clientIDs = pendingClientDeletionIDs()
        clientIDs.insert(id)
        UserDefaults.standard.set(clientIDs.map(\.uuidString), forKey: pendingClientDeletionsKey)

        for taskID in taskIDs {
            recordTaskDeletion(taskID)
        }
        for entryID in entryIDs {
            recordEntryDeletion(entryID)
        }
    }

    private static func pendingClientDeletionIDs() -> Set<UUID> {
        let stored = UserDefaults.standard.stringArray(forKey: pendingClientDeletionsKey) ?? []
        return Set(stored.compactMap(UUID.init(uuidString:)))
    }

    private static func clearPendingClientDeletions(_ ids: Set<UUID>) {
        var pending = pendingClientDeletionIDs()
        pending.subtract(ids)
        UserDefaults.standard.set(pending.map(\.uuidString), forKey: pendingClientDeletionsKey)
    }

    // MARK: - Удалённые проекты

    private static let pendingTaskDeletionsKey =
        "SecuTracker.PendingTaskDeletions"

    static func recordTaskDeletion(_ id: UUID) {
        var ids = pendingTaskDeletionIDs()
        ids.insert(id)

        UserDefaults.standard.set(
            ids.map { $0.uuidString },
            forKey: pendingTaskDeletionsKey
        )
    }

    private static func pendingTaskDeletionIDs() -> Set<UUID> {
        let stored = UserDefaults.standard.stringArray(
            forKey: pendingTaskDeletionsKey
        ) ?? []

        return Set(stored.compactMap { UUID(uuidString: $0) })
    }

    private static func clearPendingTaskDeletions(
        _ ids: Set<UUID>
    ) {
        var pending = pendingTaskDeletionIDs()
        pending.subtract(ids)

        UserDefaults.standard.set(
            pending.map { $0.uuidString },
            forKey: pendingTaskDeletionsKey
        )
    }

    // MARK: - Удалённые записи времени

    private static let pendingEntryDeletionsKey =
        "SecuTracker.PendingEntryDeletions"

    static func recordEntryDeletion(_ id: UUID) {
        var ids = pendingEntryDeletionIDs()
        ids.insert(id)

        UserDefaults.standard.set(
            ids.map { $0.uuidString },
            forKey: pendingEntryDeletionsKey
        )
    }

    private static func pendingEntryDeletionIDs() -> Set<UUID> {
        let stored = UserDefaults.standard.stringArray(
            forKey: pendingEntryDeletionsKey
        ) ?? []

        return Set(stored.compactMap { UUID(uuidString: $0) })
    }

    private static func clearPendingEntryDeletions(
        _ ids: Set<UUID>
    ) {
        var pending = pendingEntryDeletionIDs()
        pending.subtract(ids)

        UserDefaults.standard.set(
            pending.map { $0.uuidString },
            forKey: pendingEntryDeletionsKey
        )
    }

    // MARK: - Основная синхронизация

    func synchronize(
        context: ModelContext,
        folderURL: URL
    ) throws -> SyncResult {

        try context.save()

        // Фиксируем состояние этого Mac до любого merge с удалёнными данными.
        // Даже неудачная синхронизация оставит точку восстановления.
        try createBackup(context: context, folderURL: folderURL)

        let fileURL = folderURL.appendingPathComponent(fileName)
        let snapshotsFolderURL = folderURL.appendingPathComponent(
            deviceSnapshotsFolderName,
            isDirectory: true
        )
        try FileManager.default.createDirectory(
            at: snapshotsFolderURL,
            withIntermediateDirectories: true
        )
        let snapshotURL = snapshotsFolderURL.appendingPathComponent(deviceSnapshotName)

        try ensureUbiquitousItemIsDownloaded(at: fileURL)

        var remoteDocuments: [SyncDocument] = []
        if FileManager.default.fileExists(atPath: fileURL.path) {
            remoteDocuments.append(try readDocument(at: fileURL))
        }

        let snapshotURLs = try FileManager.default.contentsOfDirectory(
            at: snapshotsFolderURL,
            includingPropertiesForKeys: [.isRegularFileKey, .isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey],
            options: []
        ).filter {
            $0.lastPathComponent.hasPrefix(deviceSnapshotPrefix)
                && $0.lastPathComponent.hasSuffix(deviceSnapshotSuffix)
        }

        for url in snapshotURLs {
            try ensureUbiquitousItemIsDownloaded(at: url)
            if FileManager.default.fileExists(atPath: url.path) {
                remoteDocuments.append(try readDocument(at: url))
            }
        }

        let pendingClientDeletions = Self.pendingClientDeletionIDs()
        let pendingTaskDeletions = Self.pendingTaskDeletionIDs()
        let pendingEntryDeletions = Self.pendingEntryDeletionIDs()

        let mergedRemote = Self.combine(remoteDocuments)
        let deletedClientIDs = Set(mergedRemote.deletedClientIDs).union(pendingClientDeletions)
        let deletedTaskIDs = Set(mergedRemote.deletedTaskIDs).union(pendingTaskDeletions)
        let deletedEntryIDs = Set(mergedRemote.deletedEntryIDs).union(pendingEntryDeletions)

        try merge(
            mergedRemote,
            deletedClientIDs: deletedClientIDs,
            deletedTaskIDs: deletedTaskIDs,
            deletedEntryIDs: deletedEntryIDs,
            into: context
        )

        try context.save()

        let allPendingClientDeletions = Self.pendingClientDeletionIDs()
        let allPendingTaskDeletions = Self.pendingTaskDeletionIDs()
        let allPendingEntryDeletions = Self.pendingEntryDeletionIDs()

        let finalDeletedClientIDs = deletedClientIDs.union(allPendingClientDeletions)
        let finalDeletedTaskIDs = deletedTaskIDs.union(allPendingTaskDeletions)
        let finalDeletedEntryIDs = deletedEntryIDs.union(allPendingEntryDeletions)

        let mergedDocument = try makeDocument(
            from: context,
            deletedClientIDs: finalDeletedClientIDs,
            deletedTaskIDs: finalDeletedTaskIDs,
            deletedEntryIDs: finalDeletedEntryIDs
        )

        let data = try makeEncoder().encode(mergedDocument)

        // Сначала сохраняем независимый снимок этого Mac. Даже если общий JSON
        // окажется устаревшим из-за задержки iCloud, данные устройства останутся.
        try coordinatedWrite(data, to: snapshotURL)
        try coordinatedWrite(data, to: fileURL)

        Self.clearPendingClientDeletions(allPendingClientDeletions)
        Self.clearPendingTaskDeletions(allPendingTaskDeletions)
        Self.clearPendingEntryDeletions(allPendingEntryDeletions)

        return SyncResult(
            clientsCount: mergedDocument.clients.count,
            tasksCount: mergedDocument.tasks.count,
            entriesCount: mergedDocument.entries.count,
            fileURL: fileURL
        )
    }

    // MARK: - Резервные копии

    private let backupsFolderName = "secu-tracker-backups"
    private let backupFilePrefix = "backup-"

    @discardableResult
    private func createBackup(context: ModelContext, folderURL: URL) throws -> URL {
        let backupsFolder = folderURL.appendingPathComponent(backupsFolderName, isDirectory: true)
        try FileManager.default.createDirectory(
            at: backupsFolder,
            withIntermediateDirectories: true
        )

        let document = try makeDocument(
            from: context,
            deletedClientIDs: Self.pendingClientDeletionIDs(),
            deletedTaskIDs: Self.pendingTaskDeletionIDs(),
            deletedEntryIDs: Self.pendingEntryDeletionIDs()
        )
        let data = try makeEncoder().encode(document)
        let timestamp = Self.backupTimestampFormatter.string(from: Date())
        let fileName = "\(backupFilePrefix)\(timestamp)-\(deviceID)-\(UUID().uuidString.lowercased()).json"
        let backupURL = backupsFolder.appendingPathComponent(fileName)
        try coordinatedWrite(data, to: backupURL)
        return backupURL
    }

    func listBackups(folderURL: URL) throws -> [SyncBackupInfo] {
        let backupsFolder = folderURL.appendingPathComponent(backupsFolderName, isDirectory: true)
        guard FileManager.default.fileExists(atPath: backupsFolder.path) else { return [] }

        let urls = try FileManager.default.contentsOfDirectory(
            at: backupsFolder,
            includingPropertiesForKeys: [.creationDateKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ).filter {
            $0.lastPathComponent.hasPrefix(backupFilePrefix) && $0.pathExtension.lowercased() == "json"
        }

        var result: [SyncBackupInfo] = []
        for url in urls {
            do {
                try ensureUbiquitousItemIsDownloaded(at: url)
                let document = try readDocument(at: url)
                let values = try url.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
                let date = Self.backupDate(from: url.lastPathComponent)
                    ?? values.creationDate
                    ?? values.contentModificationDate
                    ?? .distantPast
                result.append(SyncBackupInfo(
                    id: url.lastPathComponent,
                    createdAt: date,
                    clientsCount: document.clients.count,
                    tasksCount: document.tasks.count,
                    entriesCount: document.entries.count
                ))
            } catch SyncServiceError.iCloudNotReady(_) {
                // Не показываем ещё не загруженную копию как доступную для восстановления.
                continue
            }
        }
        return result.sorted { $0.createdAt > $1.createdAt }
    }

    func deleteBackup(_ backupID: String, folderURL: URL) throws {
        // Разрешаем удалять только файлы резервных копий внутри выделенного каталога.
        guard backupID == URL(fileURLWithPath: backupID).lastPathComponent,
              backupID.hasPrefix(backupFilePrefix),
              backupID.lowercased().hasSuffix(".json") else {
            throw SyncServiceError.invalidSyncFile
        }

        let backupsFolder = folderURL.appendingPathComponent(backupsFolderName, isDirectory: true)
        let backupURL = backupsFolder.appendingPathComponent(backupID)
        guard FileManager.default.fileExists(atPath: backupURL.path) else {
            throw SyncServiceError.invalidSyncFile
        }

        let coordinator = NSFileCoordinator(filePresenter: nil)
        var coordinationError: NSError?
        var deletionError: Error?
        coordinator.coordinate(writingItemAt: backupURL, options: .forDeleting, error: &coordinationError) { coordinatedURL in
            do {
                try FileManager.default.removeItem(at: coordinatedURL)
            } catch {
                deletionError = error
            }
        }
        if let coordinationError {
            throw SyncServiceError.coordination(coordinationError.localizedDescription)
        }
        if let deletionError { throw deletionError }
    }

    func restoreFromBackup(
        _ backupID: String,
        context: ModelContext,
        folderURL: URL
    ) throws -> SyncResult {
        // Защита от подстановки произвольного пути вместо имени файла.
        guard backupID == URL(fileURLWithPath: backupID).lastPathComponent,
              backupID.hasPrefix(backupFilePrefix),
              backupID.lowercased().hasSuffix(".json") else {
            throw SyncServiceError.invalidSyncFile
        }

        let backupsFolder = folderURL.appendingPathComponent(backupsFolderName, isDirectory: true)
        let backupURL = backupsFolder.appendingPathComponent(backupID)
        try ensureUbiquitousItemIsDownloaded(at: backupURL)
        let restored = try readDocument(at: backupURL)

        // Сохраняем текущее состояние перед откатом, чтобы действие было обратимым.
        try context.save()
        try createBackup(context: context, folderURL: folderURL)

        let currentEntries = try context.fetch(FetchDescriptor<TimeEntry>())
        let currentTasks = try context.fetch(FetchDescriptor<WorkTask>())
        let currentClients = try context.fetch(FetchDescriptor<Client>())
        for entry in currentEntries { context.delete(entry) }
        for task in currentTasks { context.delete(task) }
        for client in currentClients { context.delete(client) }
        try context.save()

        try merge(
            restored,
            deletedClientIDs: Set(restored.deletedClientIDs),
            deletedTaskIDs: Set(restored.deletedTaskIDs),
            deletedEntryIDs: Set(restored.deletedEntryIDs),
            into: context
        )
        try context.save()

        // Убираем только device snapshots синхронизации, не каталог резервных копий.
        let snapshotsFolder = folderURL.appendingPathComponent(deviceSnapshotsFolderName, isDirectory: true)
        if FileManager.default.fileExists(atPath: snapshotsFolder.path) {
            let oldSnapshots = try FileManager.default.contentsOfDirectory(
                at: snapshotsFolder,
                includingPropertiesForKeys: nil
            )
            for url in oldSnapshots where url.lastPathComponent.hasPrefix(deviceSnapshotPrefix)
                && url.pathExtension.lowercased() == "json" {
                try FileManager.default.removeItem(at: url)
            }
        } else {
            try FileManager.default.createDirectory(at: snapshotsFolder, withIntermediateDirectories: true)
        }

        let restoredDocument = try makeDocument(
            from: context,
            deletedClientIDs: Set(restored.deletedClientIDs),
            deletedTaskIDs: Set(restored.deletedTaskIDs),
            deletedEntryIDs: Set(restored.deletedEntryIDs)
        )
        let restoredData = try makeEncoder().encode(restoredDocument)
        try coordinatedWrite(restoredData, to: snapshotsFolder.appendingPathComponent(deviceSnapshotName))
        try coordinatedWrite(restoredData, to: folderURL.appendingPathComponent(fileName))

        Self.clearPendingClientDeletions(Self.pendingClientDeletionIDs())
        Self.clearPendingTaskDeletions(Self.pendingTaskDeletionIDs())
        Self.clearPendingEntryDeletions(Self.pendingEntryDeletionIDs())

        return SyncResult(
            clientsCount: restoredDocument.clients.count,
            tasksCount: restoredDocument.tasks.count,
            entriesCount: restoredDocument.entries.count,
            fileURL: folderURL.appendingPathComponent(fileName)
        )
    }

    private static let backupTimestampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd-HHmmss-SSS"
        return formatter
    }()

    private static func backupDate(from fileName: String) -> Date? {
        let prefix = "backup-"
        guard fileName.hasPrefix(prefix) else { return nil }
        let remainder = String(fileName.dropFirst(prefix.count))
        let timestamp = String(remainder.prefix(19))
        return backupTimestampFormatter.date(from: timestamp)
    }

    private func ensureUbiquitousItemIsDownloaded(at url: URL) throws {
        let values = try? url.resourceValues(forKeys: [
            .isUbiquitousItemKey,
            .ubiquitousItemDownloadingStatusKey
        ])

        guard values?.isUbiquitousItem == true,
              values?.ubiquitousItemDownloadingStatus != .current else {
            return
        }

        do {
            try FileManager.default.startDownloadingUbiquitousItem(at: url)
        } catch {
            throw SyncServiceError.iCloudDownload(error.localizedDescription)
        }

        throw SyncServiceError.iCloudNotReady(url.lastPathComponent)
    }

    private func readDocument(at url: URL) throws -> SyncDocument {
        let coordinator = NSFileCoordinator(filePresenter: nil)
        var coordinationError: NSError?
        var readError: Error?
        var document: SyncDocument?

        coordinator.coordinate(readingItemAt: url, options: [], error: &coordinationError) { coordinatedURL in
            do {
                let data = try Data(contentsOf: coordinatedURL)
                guard !data.isEmpty else {
                    throw SyncServiceError.invalidSyncFile
                }
                document = try makeDecoder().decode(SyncDocument.self, from: data)
            } catch {
                readError = error
            }
        }

        if let coordinationError {
            throw SyncServiceError.coordination(coordinationError.localizedDescription)
        }
        if let readError { throw readError }
        guard let document else { throw SyncServiceError.invalidSyncFile }
        return document
    }

    private func coordinatedWrite(_ data: Data, to url: URL) throws {
        let coordinator = NSFileCoordinator(filePresenter: nil)
        var coordinationError: NSError?
        var writeError: Error?

        coordinator.coordinate(writingItemAt: url, options: .forReplacing, error: &coordinationError) { coordinatedURL in
            do {
                try data.write(to: coordinatedURL, options: .atomic)
            } catch {
                writeError = error
            }
        }

        if let coordinationError {
            throw SyncServiceError.coordination(coordinationError.localizedDescription)
        }
        if let writeError { throw writeError }
    }

    private static func combine(_ documents: [SyncDocument]) -> SyncDocument {
        var clients: [UUID: SyncClient] = [:]
        var tasks: [UUID: SyncTask] = [:]
        var entries: [UUID: SyncEntry] = [:]
        var deletedClients = Set<UUID>()
        var deletedTasks = Set<UUID>()
        var deletedEntries = Set<UUID>()

        for document in documents {
            deletedClients.formUnion(document.deletedClientIDs)
            deletedTasks.formUnion(document.deletedTaskIDs)
            deletedEntries.formUnion(document.deletedEntryIDs)

            for client in document.clients {
                if let existing = clients[client.id] {
                    var selected = existing.updatedAt >= client.updatedAt ? existing : client
                    let existingColorDate = existing.colorUpdatedAt ?? .distantPast
                    let candidateColorDate = client.colorUpdatedAt ?? .distantPast
                    let colorSource = candidateColorDate > existingColorDate ? client : existing
                    selected.colorHex = colorSource.colorHex
                    selected.colorUpdatedAt = colorSource.colorUpdatedAt
                    clients[client.id] = selected
                } else {
                    clients[client.id] = client
                }
            }
            for task in document.tasks {
                if let existing = tasks[task.id], existing.updatedAt >= task.updatedAt { continue }
                tasks[task.id] = task
            }
            for entry in document.entries {
                if let existing = entries[entry.id], existing.updatedAt >= entry.updatedAt { continue }
                entries[entry.id] = entry
            }
        }

        // Удаление клиента распространяется на его проекты и записи,
        // даже если один из старых снимков ещё не содержит дочерние tombstones.
        for task in tasks.values {
            if let clientID = task.clientID, deletedClients.contains(clientID) {
                deletedTasks.insert(task.id)
            }
        }
        for entry in entries.values {
            if let taskID = entry.taskID, deletedTasks.contains(taskID) {
                deletedEntries.insert(entry.id)
            }
        }

        for id in deletedClients { clients.removeValue(forKey: id) }
        for id in deletedTasks { tasks.removeValue(forKey: id) }
        for id in deletedEntries { entries.removeValue(forKey: id) }

        return SyncDocument(
            clients: Array(clients.values),
            tasks: Array(tasks.values),
            entries: Array(entries.values),
            deletedClientIDs: Array(deletedClients),
            deletedTaskIDs: Array(deletedTasks),
            deletedEntryIDs: Array(deletedEntries)
        )
    }

    // MARK: - Объединение данных

    private func merge(
        _ document: SyncDocument,
        deletedClientIDs: Set<UUID>,
        deletedTaskIDs: Set<UUID>,
        deletedEntryIDs: Set<UUID>,
        into context: ModelContext
    ) throws {

        let localClients = try context.fetch(
            FetchDescriptor<Client>()
        )

        let localTasks = try context.fetch(
            FetchDescriptor<WorkTask>()
        )

        let localEntries = try context.fetch(
            FetchDescriptor<TimeEntry>()
        )

        var clientsByID: [UUID: Client] = [:]
        var tasksByID: [UUID: WorkTask] = [:]
        var entriesByID: [UUID: TimeEntry] = [:]

        for client in localClients {
            if client.id == nil {
                client.id = UUID()
            }

            if client.updatedAt == nil {
                client.updatedAt = client.createdAt
            }

            if let id = client.id {
                clientsByID[id] = client
            }
        }

        for task in localTasks {
            if task.id == nil {
                task.id = UUID()
            }

            if task.updatedAt == nil {
                task.updatedAt = task.createdAt
            }

            if let id = task.id {
                tasksByID[id] = task
            }
        }

        for entry in localEntries {
            if entry.id == nil {
                entry.id = UUID()
            }

            if entry.updatedAt == nil {
                entry.updatedAt = entry.endDate
            }

            if let id = entry.id {
                entriesByID[id] = entry
            }
        }

        // 1. Удаляем клиентов и связанные с ними данные по tombstone.
        for client in localClients {
            if let id = client.id, deletedClientIDs.contains(id) {
                context.delete(client)
            }
        }

        // 2. Удаляем проекты, отмеченные как удалённые.

        for task in localTasks {
            if let id = task.id,
               deletedTaskIDs.contains(id) {
                context.delete(task)
            }
        }

        // Удаляем связанные с ними записи времени.

        for entry in localEntries {
            if let taskID = entry.task?.id,
               deletedTaskIDs.contains(taskID) {
                context.delete(entry)
            }
        }

        // 2. Удаляем записи времени, отмеченные как удалённые.

        for entry in localEntries {
            if let id = entry.id,
               deletedEntryIDs.contains(id) {
                context.delete(entry)
            }
        }

        // 3. Клиенты.

        for remote in document.clients where !deletedClientIDs.contains(remote.id) {
            if let local = clientsByID[remote.id] {

                let localDate = local.updatedAt ?? local.createdAt

                if remote.updatedAt > localDate {
                    local.name = remote.name
                    local.hourlyRate = remote.hourlyRate
                    local.currencySuffix = remote.currencySuffix ?? "₽"
                    local.createdAt = remote.createdAt
                    local.updatedAt = remote.updatedAt
                }

                let localColorDate = local.colorUpdatedAt ?? .distantPast
                let remoteColorDate = remote.colorUpdatedAt ?? remote.updatedAt

                if remoteColorDate > localColorDate {
                    local.colorHex = remote.colorHex
                    local.colorUpdatedAt = remoteColorDate
                }

            } else {

                let client = Client(
                    name: remote.name,
                    hourlyRate: remote.hourlyRate
                )
                client.currencySuffix = remote.currencySuffix ?? "₽"

                client.id = remote.id
                client.createdAt = remote.createdAt
                client.updatedAt = remote.updatedAt
                client.colorHex = remote.colorHex
                client.colorUpdatedAt = remote.colorUpdatedAt

                context.insert(client)
                clientsByID[remote.id] = client
            }
        }

        // 4. Проекты.

        for remote in document.tasks
        where !deletedTaskIDs.contains(remote.id)
        && (remote.clientID.map { !deletedClientIDs.contains($0) } ?? true) {

            let remoteClient = remote.clientID.flatMap {
                clientsByID[$0]
            }

            if let local = tasksByID[remote.id] {

                let localDate = local.updatedAt ?? local.createdAt

                guard remote.updatedAt > localDate else {
                    continue
                }

                local.client = remoteClient
                local.name = remote.name
                local.hourlyRate = remote.hourlyRate
                local.isRateOverridden = remote.isRateOverridden ?? (abs(remote.hourlyRate - (remoteClient?.hourlyRate ?? remote.hourlyRate)) > 0.0001)
                local.createdAt = remote.createdAt
                local.updatedAt = remote.updatedAt
                local.isPaid = remote.isPaid
                local.paidAt = remote.paidAt

            } else {

                let task = WorkTask(
                    name: remote.name,
                    client: remoteClient,
                    hourlyRate: remote.hourlyRate
                )

                task.id = remote.id
                task.createdAt = remote.createdAt
                task.updatedAt = remote.updatedAt
                task.isRateOverridden = remote.isRateOverridden ?? (abs(remote.hourlyRate - (remoteClient?.hourlyRate ?? remote.hourlyRate)) > 0.0001)
                task.isPaid = remote.isPaid
                task.paidAt = remote.paidAt

                context.insert(task)
                tasksByID[remote.id] = task
            }
        }

        // 5. Записи времени.

        for remote in document.entries
        where !deletedEntryIDs.contains(remote.id)
        && (remote.taskID.map {
            !deletedTaskIDs.contains($0)
        } ?? true) {

            let remoteTask = remote.taskID.flatMap {
                tasksByID[$0]
            }

            if let local = entriesByID[remote.id] {

                let localDate = local.updatedAt ?? local.endDate

                guard remote.updatedAt > localDate else {
                    continue
                }

                local.task = remoteTask
                local.startDate = remote.startDate
                local.endDate = remote.endDate
                local.taskName = remote.taskName
                local.clientName = remote.clientName
                local.hourlyRate = remote.hourlyRate
                local.isRateOverridden = remote.isRateOverridden ?? (abs(remote.hourlyRate - (remoteTask?.hourlyRate ?? remote.hourlyRate)) > 0.0001)
                local.note = remote.note
                local.updatedAt = remote.updatedAt

            } else {

                let entry = TimeEntry(
                    startDate: remote.startDate,
                    endDate: remote.endDate,
                    taskName: remote.taskName,
                    clientName: remote.clientName,
                    hourlyRate: remote.hourlyRate,
                    note: remote.note
                )

                entry.id = remote.id
                entry.updatedAt = remote.updatedAt
                entry.task = remoteTask
                entry.isRateOverridden = remote.isRateOverridden ?? (abs(remote.hourlyRate - (remoteTask?.hourlyRate ?? remote.hourlyRate)) > 0.0001)

                context.insert(entry)
                entriesByID[remote.id] = entry
            }
        }
    }

    // MARK: - Формирование документа

    private func makeDocument(
        from context: ModelContext,
        deletedClientIDs: Set<UUID>,
        deletedTaskIDs: Set<UUID>,
        deletedEntryIDs: Set<UUID>
    ) throws -> SyncDocument {

        let clients = try context.fetch(
            FetchDescriptor<Client>()
        )

        let tasks = try context.fetch(
            FetchDescriptor<WorkTask>()
        )

        let entries = try context.fetch(
            FetchDescriptor<TimeEntry>()
        )

        let activeEntries = entries.filter { entry in
            if let id = entry.id, deletedEntryIDs.contains(id) {
                return false
            }
            if let taskID = entry.task?.id, deletedTaskIDs.contains(taskID) {
                return false
            }
            if let clientID = entry.task?.client?.id, deletedClientIDs.contains(clientID) {
                return false
            }
            return true
        }

        let activeClients = clients.filter { client in
            guard let id = client.id else { return true }
            return !deletedClientIDs.contains(id)
        }
        let activeTasks = tasks.filter { task in
            guard let id = task.id else { return true }
            return !deletedTaskIDs.contains(id)
                && (task.client?.id.map { !deletedClientIDs.contains($0) } ?? true)
        }

        return SyncDocument(
            clients: activeClients.map { SyncClient($0) },
            tasks: activeTasks.map { SyncTask($0) },
            entries: activeEntries.map { SyncEntry($0) },
            deletedClientIDs: Array(deletedClientIDs),
            deletedTaskIDs: Array(deletedTaskIDs),
            deletedEntryIDs: Array(deletedEntryIDs)
        )
    }

    // MARK: - Кодирование

    private func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601

        encoder.outputFormatting = [
            .prettyPrinted,
            .sortedKeys
        ]

        return encoder
    }

    private func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        return decoder
    }
}

// MARK: - Формат файла синхронизации

private struct SyncDocument: Codable {

    var clients: [SyncClient]
    var tasks: [SyncTask]
    var entries: [SyncEntry]
    var deletedClientIDs: [UUID]
    var deletedTaskIDs: [UUID]
    var deletedEntryIDs: [UUID]

    init(
        clients: [SyncClient] = [],
        tasks: [SyncTask] = [],
        entries: [SyncEntry] = [],
        deletedClientIDs: [UUID] = [],
        deletedTaskIDs: [UUID] = [],
        deletedEntryIDs: [UUID] = []
    ) {
        self.clients = clients
        self.tasks = tasks
        self.entries = entries
        self.deletedClientIDs = deletedClientIDs
        self.deletedTaskIDs = deletedTaskIDs
        self.deletedEntryIDs = deletedEntryIDs
    }

    private enum CodingKeys: String, CodingKey {
        case clients
        case tasks
        case entries
        case deletedClientIDs
        case deletedTaskIDs
        case deletedEntryIDs
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(
            keyedBy: CodingKeys.self
        )

        clients = try container.decodeIfPresent(
            [SyncClient].self,
            forKey: .clients
        ) ?? []

        tasks = try container.decodeIfPresent(
            [SyncTask].self,
            forKey: .tasks
        ) ?? []

        entries = try container.decodeIfPresent(
            [SyncEntry].self,
            forKey: .entries
        ) ?? []

        deletedClientIDs = try container.decodeIfPresent(
            [UUID].self,
            forKey: .deletedClientIDs
        ) ?? []

        deletedTaskIDs = try container.decodeIfPresent(
            [UUID].self,
            forKey: .deletedTaskIDs
        ) ?? []

        deletedEntryIDs = try container.decodeIfPresent(
            [UUID].self,
            forKey: .deletedEntryIDs
        ) ?? []
    }
}

// MARK: - Клиенты

private struct SyncClient: Codable {

    let id: UUID
    let name: String
    let hourlyRate: Double
    let currencySuffix: String?
    let createdAt: Date
    let updatedAt: Date
    var colorHex: String?
    var colorUpdatedAt: Date?

    init(_ client: Client) {
        let id = client.id ?? UUID()
        let updatedAt = client.updatedAt ?? client.createdAt

        client.id = id
        client.updatedAt = updatedAt

        self.id = id
        self.name = client.name
        self.hourlyRate = client.hourlyRate
        self.currencySuffix = client.currencySuffix
        self.createdAt = client.createdAt
        self.updatedAt = updatedAt
        self.colorHex = client.colorHex
        self.colorUpdatedAt = client.colorUpdatedAt
    }
}

// MARK: - Проекты

private struct SyncTask: Codable {

    let id: UUID
    let name: String
    let hourlyRate: Double
    let isRateOverridden: Bool?
    let createdAt: Date
    let updatedAt: Date
    let clientID: UUID?
    let isPaid: Bool
    let paidAt: Date?

    init(_ task: WorkTask) {
        let id = task.id ?? UUID()
        let updatedAt = task.updatedAt ?? task.createdAt

        task.id = id
        task.updatedAt = updatedAt

        self.id = id
        self.name = task.name
        self.hourlyRate = task.hourlyRate
        self.isRateOverridden = task.isRateOverridden
        self.createdAt = task.createdAt
        self.updatedAt = updatedAt
        self.clientID = task.client?.id
        self.isPaid = task.isPaid
        self.paidAt = task.paidAt
    }
}

// MARK: - Записи времени

private struct SyncEntry: Codable {

    let id: UUID
    let startDate: Date
    let endDate: Date
    let taskName: String
    let clientName: String
    let hourlyRate: Double
    let isRateOverridden: Bool?
    let note: String
    let updatedAt: Date
    let taskID: UUID?

    init(_ entry: TimeEntry) {
        let id = entry.id ?? UUID()
        let updatedAt = entry.updatedAt ?? entry.endDate

        entry.id = id
        entry.updatedAt = updatedAt

        self.id = id
        self.startDate = entry.startDate
        self.endDate = entry.endDate
        self.taskName = entry.taskName
        self.clientName = entry.clientName
        self.hourlyRate = entry.hourlyRate
        self.isRateOverridden = entry.isRateOverridden
        self.note = entry.note
        self.updatedAt = updatedAt
        self.taskID = entry.task?.id
    }
}

// MARK: - Ошибки

enum SyncServiceError: LocalizedError {

    case coordination(String)
    case iCloudDownload(String)
    case iCloudNotReady(String)
    case invalidSyncFile
    case unknown

    var errorDescription: String? {
        switch self {
        case .coordination(let message):
            return AppLocalization.format("Ошибка доступа к файлу синхронизации: %@", message)

        case .iCloudDownload(let message):
            return AppLocalization.format("Не удалось загрузить файл из iCloud: %@", message)

        case .iCloudNotReady(let fileName):
            return AppLocalization.format("Файл «%@» ещё загружается из iCloud. Подожди завершения загрузки и повтори синхронизацию. Локальные данные не перезаписаны.", fileName)

        case .invalidSyncFile:
            return AppLocalization.string("Файл синхронизации пустой или повреждён. Он не был перезаписан, чтобы не потерять данные.")

        case .unknown:
            return AppLocalization.string("Не удалось завершить синхронизацию.")
        }
    }
}
