
import SwiftUI
import SwiftData
import AppKit
import PDFKit
import UniformTypeIdentifiers
import CoreText

private struct HistoryPresentation: Identifiable {
    let id = UUID()
    let project: WorkTask?
}

private struct SidebarClientGroup: Identifiable {
    let id: String
    let title: String
    let tasks: [WorkTask]
}

struct ContentView: View {
    @ObservedObject private var localizationSettings = AppSettings.shared


    @Environment(\.modelContext) private var modelContext

    @Query(sort: \WorkTask.name)
    private var tasks: [WorkTask]

    @Query(sort: \TimeEntry.startDate, order: .reverse)
    private var entries: [TimeEntry]

    @Query(sort: \Client.name)
    private var clients: [Client]

    @ObservedObject var timerService: TimerService

    @StateObject private var syncFolderManager = SyncFolderManager()

    @State private var isSyncing = false
    @State private var syncMessage = ""

    @State private var selectedTaskID: PersistentIdentifier?
    @State private var showingNewTask = false
    @State private var editingTask: WorkTask?
    @State private var showingClients = false
    @State private var showingSettings = false
    @State private var taskToDelete: WorkTask?
    @State private var taskToPay: WorkTask?
    @State private var taskToRestore: WorkTask?
    @State private var showingDeleteConfirmation = false
    @State private var showingPayConfirmation = false
    @State private var showingCancelConfirmation = false
    @State private var showingActiveSessionWarning = false
    @State private var reportDocument = DashboardReportFileDocument(data: Data())
    @State private var showingReportExporter = false
    @State private var reportFilenameOverride: String?

    @State private var isSelectingTasks = false
    @State private var selectedTaskIDs: Set<PersistentIdentifier> = []
    @State private var selectionAnchorTaskID: PersistentIdentifier?
    @State private var showingBulkDeleteConfirmation = false
    @State private var bulkActionWarning = "На этом проекте ещё идёт рабочая сессия или стоит пауза. Сначала заверши её, чтобы сохранить время."

    @State private var isActiveTasksExpanded = true
    @State private var isArchivedTasksExpanded = false
    @State private var historyRequest: HistoryPresentation?
    @State private var showingSync = false
    @State private var editingDashboardEntry: TimeEntry?

    private var selectedTasks: [WorkTask] {
        tasks.filter { selectedTaskIDs.contains($0.persistentModelID) }
    }

    private var activeTasks: [WorkTask] {
        tasks.filter { !$0.isPaid }
    }

    private var archivedTasks: [WorkTask] {
        tasks.filter { $0.isPaid }
    }

    private func clientGroups(for source: [WorkTask]) -> [SidebarClientGroup] {
        let grouped = Dictionary(grouping: source) { task in
            task.client.map { String(describing: $0.persistentModelID) } ?? "__no_client__"
        }
        return grouped.map { key, groupedTasks in
            let clientName = groupedTasks.first?.client?.name ?? AppLocalization.string("Без клиента")
            return SidebarClientGroup(
                id: key,
                title: clientName,
                tasks: groupedTasks.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            )
        }
        .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    var body: some View {

        NavigationSplitView {

            sidebar
                .navigationSplitViewColumnWidth(min: 230, ideal: sidebarIdealWidth, max: 430)

        } detail: {

            dashboard

        }
        .background(WindowTitleHider())
        .navigationTitle("")

        .sheet(isPresented: $showingNewTask) {

            NewTaskView()

        }

        .sheet(item: $editingTask) { task in

            EditTaskView(task: task)

        }

        .sheet(item: $historyRequest) { request in
            HistoryView(project: request.project, initialEntries: entries)
                .id(request.id)
        }

        .sheet(isPresented: $showingSync) {
            SyncSettingsView(
                folderManager: syncFolderManager,
                isSyncing: isSyncing,
                syncMessage: syncMessage,
                onSynchronize: synchronizeData,
                onRestoreBackup: restoreSyncBackup
            )
        }

        .sheet(item: $editingDashboardEntry) { entry in
            EditTimeEntryView(
                entry: entry,
                clients: clients,
                tasks: tasks
            )
        }

        .sheet(isPresented: $showingClients) {

            ClientsView()

        }

        .sheet(isPresented: $showingSettings) {

            SettingsView()

        }

        .fileExporter(
            isPresented: $showingReportExporter,
            document: reportDocument,
            contentType: .pdf,
            defaultFilename: reportFilename
        ) { _ in }

        .confirmationDialog(
            AppLocalization.string("Удалить задачу?"),
            isPresented: $showingDeleteConfirmation,
            presenting: taskToDelete
        ) { task in

            Button(AppLocalization.string("Удалить"), role: .destructive) {

                deleteTask(task)

            }

            Button(AppLocalization.string("Отмена"), role: .cancel) {}

        } message: { task in

            Text(
                AppLocalization.format("Задача «%@» и связанные записи будут удалены.", task.name)
            )

        }

        .confirmationDialog(
            AppLocalization.string("Отметить проект оплаченным?"),
            isPresented: $showingPayConfirmation,
            presenting: taskToPay
        ) { task in

            Button(AppLocalization.string("Отметить оплаченным")) {

                markTaskAsPaid(task)

            }

            Button(AppLocalization.string("Отмена"), role: .cancel) {}

        } message: { task in

            Text(
                AppLocalization.format("Проект «%@» переместится в архив. Все рабочие записи сохранятся.", task.name)
            )

        }

        .confirmationDialog(
            AppLocalization.string("Отменить текущую сессию?"),
            isPresented: $showingCancelConfirmation
        ) {

            Button(AppLocalization.string("Отменить сессию"), role: .destructive) {

                timerService.cancelSession()

            }

            Button(AppLocalization.string("Продолжить"), role: .cancel) {}

        }

        .alert(
            AppLocalization.string("Действие недоступно"),
            isPresented: $showingActiveSessionWarning
        ) {

            Button(AppLocalization.string("Понятно"), role: .cancel) {}

        } message: {
            Text(AppLocalization.string(bulkActionWarning))
        }

        .confirmationDialog(
            AppLocalization.string("Удалить выбранные проекты?"),
            isPresented: $showingBulkDeleteConfirmation,
            titleVisibility: .visible
        ) {
            Button(role: .destructive) {
                deleteSelectedTasks()
            } label: {
                Text(AppLocalization.format("Удалить проекты (%d)", selectedTasks.count))
            }
            Button(AppLocalization.string("Отмена"), role: .cancel) {}
        } message: {
            Text(AppLocalization.string("Будут удалены выбранные проекты и связанные с ними записи. Это действие нельзя отменить."))
        }

        .onAppear {
            restoreSelectedTask()
        }
        .onChange(of: localizationSettings.language) { _, _ in
            syncMessage = ""
            bulkActionWarning = "На этом проекте ещё идёт рабочая сессия или стоит пауза. Сначала заверши её, чтобы сохранить время."
        }

        .onChange(of: selectedTaskID) {

            saveSelectedTask()

        }
    }

    // MARK: - Sidebar

    private var sidebar: some View {

        VStack(spacing: 0) {

            ZStack {
                if selectedTaskIDs.isEmpty {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 0) {
                                Text("se")
                                Text(":").foregroundColor(.red)
                                Text("cu tracker")
                            }
                            .font(.system(size: 20, weight: .semibold))
                        }

                        Spacer()

                        Button {
                            selectedTaskID = nil
                            finishTaskSelection()
                        } label: {
                            Image(systemName: "house")
                        }
                        .buttonStyle(.borderless)
                        .help(AppLocalization.string("На главный экран"))

                        Button {
                            showingNewTask = true
                        } label: {
                            Image(systemName: "plus")
                        }
                        .buttonStyle(.borderless)
                        .help(AppLocalization.string("Новый проект"))
                    }
                    .transition(.asymmetric(
                        insertion: .move(edge: .leading).combined(with: .opacity),
                        removal: .move(edge: .leading).combined(with: .opacity)
                    ))
                } else {
                    taskSelectionControls
                        .transition(.asymmetric(
                            insertion: .move(edge: .leading).combined(with: .opacity),
                            removal: .move(edge: .leading).combined(with: .opacity)
                        ))
                }
            }
            .padding(.horizontal, 16)
            .frame(height: 62)
            .clipped()
            .animation(.snappy(duration: 0.24), value: selectedTaskIDs.isEmpty)

            Divider()

            List {
                DisclosureGroup(isExpanded: $isActiveTasksExpanded) {
                    if activeTasks.isEmpty {
                        Text(AppLocalization.string("Нет активных задач"))
                            .font(.caption)
                            .foregroundStyle(Color.secondary)
                            .listRowBackground(Color.clear)
                    } else {
                        clientGroupRows(activeTasks, isArchived: false)
                    }
                } label: {
                    Text(AppLocalization.string("Задачи"))
                        .font(.headline)
                }

                DisclosureGroup(isExpanded: $isArchivedTasksExpanded) {
                    if archivedTasks.isEmpty {
                        Text(AppLocalization.string("Архив пуст"))
                            .font(.caption)
                            .foregroundStyle(Color.secondary)
                            .listRowBackground(Color.clear)
                    } else {
                        clientGroupRows(archivedTasks, isArchived: true)
                    }
                } label: {
                    Text(AppLocalization.string("Архив"))
                        .font(.headline)
                }
            }
            .listStyle(.sidebar)
            .onExitCommand {
                finishTaskSelection()
            }

            Divider()

            VStack(spacing: 2) {

                sidebarButton(
                    title: AppLocalization.string("История"),
                    icon: "clock.arrow.circlepath"
                ) {
                    historyRequest = HistoryPresentation(project: nil)
                }

                sidebarButton(
                    title: AppLocalization.string("Синхронизация"),
                    icon: "arrow.triangle.2.circlepath.icloud"
                ) {
                    showingSync = true
                }

                sidebarButton(
                    title: AppLocalization.string("Клиенты"),
                    icon: "person.2"
                ) {

                    showingClients = true

                }

                sidebarButton(
                    title: AppLocalization.string("Настройки"),
                    icon: "gearshape"
                ) {

                    showingSettings = true

                }
            }
            .padding(8)
        }
        .frame(minWidth: 230)
    }

    private var sidebarIdealWidth: CGFloat {
        let font = NSFont.systemFont(ofSize: 13)
        let widestTask = tasks.map { task in
            let taskWidth = (task.name as NSString).size(withAttributes: [.font: font]).width
            let clientWidth = ((task.client?.name ?? "") as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 10)]).width
            let paidWidth: CGFloat = task.isPaid ? 58 : 0
            return taskWidth + min(clientWidth, 150) + paidWidth + 92
        }.max() ?? 230
        return min(430, max(230, widestTask))
    }

    // MARK: - Multi-project Selection

    private var taskSelectionControls: some View {
        let allPaid = !selectedTasks.isEmpty && selectedTasks.allSatisfy(\.isPaid)
        let allUnpaid = !selectedTasks.isEmpty && selectedTasks.allSatisfy { !$0.isPaid }
        let allSelected = selectedTaskIDs.count == tasks.count && !tasks.isEmpty

        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 7) {
                Text(AppLocalization.format("Выбрано: %d", selectedTaskIDs.count))
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                Spacer(minLength: 2)
                Button {
                    if allSelected {
                        finishTaskSelection()
                    } else {
                        selectedTaskIDs = Set(tasks.map(\.persistentModelID))
                        isSelectingTasks = true
                    }
                } label: {
                    Label(AppLocalization.string(allSelected ? AppLocalization.string("Снять всё") : AppLocalization.string("Выбрать всё")), systemImage: allSelected ? "checkmark.circle.fill" : "checkmark.circle")
                        .labelStyle(.titleAndIcon)
                        .font(.caption)
                }
                .buttonStyle(.plain)
                .help(AppLocalization.string(allSelected ? AppLocalization.string("Снять всё выделение") : AppLocalization.string("Выбрать все проекты")))
            }

            HStack(spacing: 10) {
                Button {
                    showingBulkDeleteConfirmation = true
                } label: {
                    Image(systemName: "trash")
                        .frame(width: 26, height: 22)
                }
                .tint(.red)
                .help(AppLocalization.string("Удалить выбранные проекты"))

                if allUnpaid {
                    Button { setSelectedTasksPaid(true) } label: {
                        Image(systemName: "checkmark.seal")
                            .frame(width: 26, height: 22)
                    }
                    .help(AppLocalization.string("Переместить в оплаченные"))
                } else if allPaid {
                    Button { setSelectedTasksPaid(false) } label: {
                        Image(systemName: "arrow.uturn.backward")
                            .frame(width: 26, height: 22)
                    }
                    .help(AppLocalization.string("Вернуть в неоплаченные"))
                }

                Spacer(minLength: 0)

                if allPaid || allUnpaid {
                    Menu {
                        Button(AppLocalization.string("Отдельные PDF в папку…"), systemImage: "doc.on.doc") {
                            exportSelectedTasksSeparately()
                        }
                        Button(AppLocalization.string("Один общий PDF…"), systemImage: "doc.richtext") {
                            exportCombinedSelectedTasks()
                        }
                    } label: {
                        Label(AppLocalization.string("Экспорт"), systemImage: "arrow.down.doc")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.accentColor)
                    .help(AppLocalization.string("Экспорт отчётов"))
                }
            }
            .buttonStyle(.bordered)
        }
        .padding(.horizontal, 0)
        .padding(.vertical, 2)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func handleTaskRowTap(_ task: WorkTask) {
        let id = task.persistentModelID
        let modifiers = NSEvent.modifierFlags
        let shiftPressed = modifiers.contains(.shift)
        let togglePressed = modifiers.contains(.command) || modifiers.contains(.control)

        guard isSelectingTasks || shiftPressed || togglePressed else {
            selectedTaskID = id
            return
        }

        if !isSelectingTasks {
            isSelectingTasks = true
            selectedTaskIDs.removeAll()
            if let selectedTaskID,
               tasks.contains(where: { $0.persistentModelID == selectedTaskID }) {
                selectedTaskIDs.insert(selectedTaskID)
                selectionAnchorTaskID = selectedTaskID
            }
        }

        let orderedTasks = orderedSidebarTasks

        if shiftPressed, let anchorID = selectionAnchorTaskID,
           let anchorIndex = orderedTasks.firstIndex(where: { $0.persistentModelID == anchorID }),
           let targetIndex = orderedTasks.firstIndex(where: { $0.persistentModelID == id }) {
            let lower = min(anchorIndex, targetIndex)
            let upper = max(anchorIndex, targetIndex)
            for item in orderedTasks[lower...upper] {
                selectedTaskIDs.insert(item.persistentModelID)
            }
        } else if togglePressed || isSelectingTasks {
            toggleTaskSelection(task)
        } else {
            selectedTaskIDs.insert(id)
        }

        if shiftPressed {
            if selectionAnchorTaskID == nil, !selectedTaskIDs.isEmpty {
                selectionAnchorTaskID = id
            }
        } else {
            selectionAnchorTaskID = selectedTaskIDs.isEmpty ? nil : id
        }
    }

    private var orderedSidebarTasks: [WorkTask] {
        let active = clientGroups(for: activeTasks).flatMap(\.tasks)
        let archived = clientGroups(for: archivedTasks).flatMap(\.tasks)
        return active + archived
    }

    private func handleControlClickSelection(_ task: WorkTask) {
        if !isSelectingTasks {
            isSelectingTasks = true
            selectedTaskIDs.removeAll()
            if let selectedTaskID,
               tasks.contains(where: { $0.persistentModelID == selectedTaskID }) {
                selectedTaskIDs.insert(selectedTaskID)
                selectionAnchorTaskID = selectedTaskID
            }
        }
        toggleTaskSelection(task)
        selectionAnchorTaskID = selectedTaskIDs.isEmpty ? nil : task.persistentModelID
    }

    private func toggleTaskSelection(_ task: WorkTask) {
        let id = task.persistentModelID
        if selectedTaskIDs.contains(id) {
            selectedTaskIDs.remove(id)
            if selectedTaskIDs.isEmpty {
                isSelectingTasks = false
                selectionAnchorTaskID = nil
            }
        } else {
            selectedTaskIDs.insert(id)
        }
    }

    private func setSelectedTasksPaid(_ isPaid: Bool) {
        guard !selectedTasks.isEmpty else { return }

        if isPaid && selectedTasks.contains(where: { isTaskRunning($0) }) {
            bulkActionWarning = "Нельзя архивировать выбранные проекты, пока на одном из них идёт рабочая сессия или стоит пауза. Сначала заверши её."
            showingActiveSessionWarning = true
            return
        }

        for task in selectedTasks {
            task.isPaid = isPaid
            task.paidAt = isPaid ? Date() : nil
            task.updatedAt = Date()
        }

        try? modelContext.save()
        finishTaskSelection()
    }

    private func deleteSelectedTasks() {
        guard !selectedTasks.isEmpty else { return }

        if selectedTasks.contains(where: { isTaskRunning($0) }) {
            bulkActionWarning = "Среди выбранных проектов есть проект с активной или приостановленной сессией. Удали или сохрани эту сессию отдельно, прежде чем удалять проект."
            showingActiveSessionWarning = true
            return
        }

        let tasksToDelete = selectedTasks
        for task in tasksToDelete {
            deleteTask(task)
        }
        finishTaskSelection()
    }

    private func isTaskRunning(_ task: WorkTask) -> Bool {
        timerService.activeTaskID == String(describing: task.persistentModelID)
    }

    private func finishTaskSelection() {
        selectedTaskIDs.removeAll()
        selectionAnchorTaskID = nil
        isSelectingTasks = false
    }

    private func safeReportName(for task: WorkTask) -> String {
        let rawName = [task.client?.name, task.name]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: " - ")
        let cleaned = rawName
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "project" : cleaned
    }

    private func exportSelectedTasksSeparately() {
        guard !selectedTasks.isEmpty else { return }

        let panel = NSOpenPanel()
        panel.title = AppLocalization.string("Выберите папку для отчётов")
        panel.prompt = AppLocalization.string("Сохранить отчёты")
        panel.message = AppLocalization.string("Для каждого выбранного проекта будет создан отдельный PDF-файл.")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false

        guard panel.runModal() == .OK, let folderURL = panel.url else { return }
        let hasAccess = folderURL.startAccessingSecurityScopedResource()
        defer {
            if hasAccess { folderURL.stopAccessingSecurityScopedResource() }
        }

        do {
            var usedFileNames = Set<String>()

            for task in selectedTasks {
                let taskEntries = entriesForTask(task)
                let data = DashboardReportRenderer.makeUnifiedReportPDF(
                    reports: [(task: task, entries: taskEntries)],
                    clients: clients,
                    periodTitle: DashboardReportRenderer.workPeriodTextForExport(taskEntries),
                    clientTitle: task.client?.name ?? AppLocalization.string("Без клиента"),
                    paymentTitle: AppLocalization.string("Все записи")
                )
                guard !data.isEmpty else {
                    throw NSError(
                        domain: "SecuTrackerExport",
                        code: 1,
                        userInfo: [
                            NSLocalizedDescriptionKey:
                                AppLocalization.format("Не удалось создать отчёт для проекта «%@».", task.name)
                        ]
                    )
                }

                let baseName = "\(safeReportName(for: task))-report"
                var fileName = "\(baseName).pdf"
                var suffix = 2

                while usedFileNames.contains(fileName.lowercased())
                    || FileManager.default.fileExists(
                        atPath: folderURL.appendingPathComponent(fileName).path
                    ) {
                    fileName = "\(baseName)-\(suffix).pdf"
                    suffix += 1
                }

                usedFileNames.insert(fileName.lowercased())
                try data.write(
                    to: folderURL.appendingPathComponent(fileName),
                    options: .atomic
                )
            }

            syncMessage = AppLocalization.format("Создано отдельных отчётов: %d.", selectedTasks.count)
        } catch {
            bulkActionWarning = AppLocalization.format("Не удалось сохранить отчёты: %@", error.localizedDescription)
            showingActiveSessionWarning = true
        }
    }

    private func exportCombinedSelectedTasks() {
        guard !selectedTasks.isEmpty else { return }

        let projectReports: [(task: WorkTask, entries: [TimeEntry])] = selectedTasks.map { task in
            (task: task, entries: entriesForTask(task))
        }
        let allEntries = projectReports.flatMap(\.entries)
        let data = DashboardReportRenderer.makeUnifiedReportPDF(
            reports: projectReports,
            clients: clients,
            periodTitle: DashboardReportRenderer.workPeriodTextForExport(allEntries),
            clientTitle: AppLocalization.string("Все клиенты"),
            paymentTitle: AppLocalization.string("Все записи")
        )

        guard !data.isEmpty,
              let pdf = PDFDocument(data: data),
              pdf.pageCount > 0 else {
            bulkActionWarning = AppLocalization.string("Не удалось сформировать общий PDF-отчёт.")
            showingActiveSessionWarning = true
            return
        }

        reportDocument = DashboardReportFileDocument(data: data)
        reportFilenameOverride = "secu-tracker-selected-projects-report.pdf"
        showingReportExporter = true
    }

    @ViewBuilder
    private func clientGroupRows(_ source: [WorkTask], isArchived: Bool) -> some View {
        let groups = clientGroups(for: source)
        ForEach(Array(groups.enumerated()), id: \.element.id) { index, group in
            VStack(alignment: .leading, spacing: 0) {
                if index > 0 {
                    Rectangle()
                        .fill(Color.secondary.opacity(0.17))
                        .frame(height: 1)
                        .padding(.leading, 28)
                        .padding(.vertical, 9)
                }
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(group.tasks) { task in
                        sidebarTaskRow(task, isArchived: isArchived)
                    }
                }
                .padding(.vertical, 4)
            }
        }
    }

    // MARK: - Sidebar Task Row

    private func sidebarTaskRow(
        _ task: WorkTask,
        isArchived: Bool
    ) -> some View {
        Button {
            handleTaskRowTap(task)
        } label: {
            taskRow(task)
                // DisclosureGroup indents its contents; compensate so the project
                // marker starts on the same visual line as the disclosure chevron.
                .padding(.leading, -14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .background {
                    RoundedRectangle(cornerRadius: 6)
                        .fill(
                            !isSelectingTasks && selectedTaskID == task.persistentModelID
                            ? Color.accentColor.opacity(0.16)
                            : Color.clear
                        )
                        .padding(.leading, -8)
                }
                .overlay {
                    ControlClickSelectionMonitor {
                        handleControlClickSelection(task)
                    }
                    .allowsHitTesting(false)
                }
        }
        .buttonStyle(.plain)
        .contentShape(Rectangle())
        .overlay(alignment: .trailing) {
            if isSelectingTasks {
                Button {
                    toggleTaskSelection(task)
                    selectionAnchorTaskID = task.persistentModelID
                } label: {
                    Image(systemName: selectedTaskIDs.contains(task.persistentModelID)
                          ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 14, weight: .regular))
                        .foregroundStyle(selectedTaskIDs.contains(task.persistentModelID)
                                         ? Color.accentColor : Color.secondary)
                        .frame(width: 22, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(AppLocalization.string(selectedTaskIDs.contains(task.persistentModelID) ? AppLocalization.string("Снять выделение") : AppLocalization.string("Выбрать проект")))
                .padding(.trailing, 7)
                .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .simultaneousGesture(
            TapGesture(count: 2)
                .onEnded {
                    guard !isSelectingTasks,
                          !NSEvent.modifierFlags.contains(.shift),
                          !NSEvent.modifierFlags.contains(.command),
                          !NSEvent.modifierFlags.contains(.control) else { return }
                    selectedTaskID = task.persistentModelID
                    editingTask = task
                }
        )
        .contextMenu {
            Button {
                selectedTaskID = task.persistentModelID
                editingTask = task
            } label: {
                Label(AppLocalization.string("Изменить"), systemImage: "pencil")
            }
            Button {
                historyRequest = HistoryPresentation(project: task)
            } label: {
                Label(AppLocalization.string("История проекта"), systemImage: "clock.arrow.circlepath")
            }
            if isArchived {
                Button {
                    restoreTask(task)
                } label: {
                    Label(AppLocalization.string("Вернуть из архива"), systemImage: "arrow.uturn.backward")
                }
            } else {
                Button {
                    requestPayment(task)
                } label: {
                    Label(AppLocalization.string("Отметить оплаченным"), systemImage: "checkmark.circle")
                }
            }
            Button(role: .destructive) {
                taskToDelete = task
                showingDeleteConfirmation = true
            } label: {
                Label(AppLocalization.string("Удалить"), systemImage: "trash")
            }
        }
        .animation(.snappy(duration: 0.22), value: isSelectingTasks)
    }

    // MARK: - Synchronization

    private func synchronizeData() {

        guard
            let folderURL = syncFolderManager.folderURL,
            !isSyncing
        else {
            return
        }

        isSyncing = true
        syncMessage = AppLocalization.string("Выполняется синхронизация…")

        do {

            let result = try SyncService().synchronize(
                context: modelContext,
                folderURL: folderURL
            )

            syncMessage = AppLocalization.format(
                "Готово: %d клиентов, %d проектов, %d записей",
                result.clientsCount,
                result.tasksCount,
                result.entriesCount
            )

        } catch {

            syncMessage = AppLocalization.format("Ошибка синхронизации: %@", error.localizedDescription)
        }

        isSyncing = false
    }

    private func restoreSyncBackup(_ backupID: String) {
        guard let folderURL = syncFolderManager.folderURL, !isSyncing else { return }
        isSyncing = true
        syncMessage = AppLocalization.string("Восстанавливаем выбранную резервную копию…")
        do {
            let result = try SyncService().restoreFromBackup(
                backupID,
                context: modelContext,
                folderURL: folderURL
            )
            syncMessage = AppLocalization.format(
                "Восстановлено: %d клиентов, %d проектов, %d записей. Текущее состояние сохранено отдельной копией.",
                result.clientsCount,
                result.tasksCount,
                result.entriesCount
            )
        } catch {
            syncMessage = AppLocalization.format("Ошибка восстановления: %@", error.localizedDescription)
        }
        isSyncing = false
    }


    private func taskRow(
        _ task: WorkTask
    ) -> some View {

        HStack(spacing: 8) {

            Capsule()
                .fill(
                    task.client.map {
                        ClientColorStore.shared.color(for: $0)
                    }
                    ?? Color.secondary.opacity(0.35)
                )
                .frame(width: 3, height: 30)

            Image(
                systemName:
                    timerService.activeTaskID
                    == String(describing: task.persistentModelID)
                    ? "timer"
                    : task.isPaid
                    ? "checkmark.seal.fill"
                    : "checkmark.circle"
            )
            .foregroundStyle(
                task.isPaid
                ? Color.green
                : timerService.activeTaskID
                == String(describing: task.persistentModelID)
                ? Color.accentColor
                : Color.secondary
            )

            VStack(
                alignment: .leading,
                spacing: 2
            ) {

                Text(task.name)
                    .lineLimit(1)
                    .foregroundStyle(
                        task.isPaid
                        ? Color.secondary
                        : Color.primary
                    )

                if let client = task.client {

                    Text(client.name)
                        .font(.caption2)
                        .foregroundStyle(Color.secondary)

                }
            }

            Spacer()

            if task.isPaid {

                Text(AppLocalization.string("Оплачено"))
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(Color.green)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(
                        Color.green.opacity(0.10),
                        in: Capsule()
                    )
            }
        }
        .padding(.trailing, isSelectingTasks ? 42 : 8)
        .padding(.vertical, 2)
    }

    private func sidebarButton(
        title: String,
        icon: String,
        action: @escaping () -> Void
    ) -> some View {

        Button(action: action) {

            Label(
                title,
                systemImage: icon
            )
            .frame(
                maxWidth: .infinity,
                alignment: .leading
            )
        }
        .buttonStyle(.plain)
        .padding(6)
    }

    // MARK: - Payment and Archive

    private func requestPayment(_ task: WorkTask) {

        let taskID = String(
            describing: task.persistentModelID
        )

        if timerService.startDate != nil &&
            timerService.activeTaskID == taskID {

            bulkActionWarning = "На этом проекте ещё идёт рабочая сессия или стоит пауза. Сначала заверши её, чтобы сохранить время."
            showingActiveSessionWarning = true
            return
        }

        taskToPay = task
        showingPayConfirmation = true
    }

    private func markTaskAsPaid(_ task: WorkTask) {

        let taskID = String(
            describing: task.persistentModelID
        )

        if timerService.startDate != nil &&
            timerService.activeTaskID == taskID {

            bulkActionWarning = "На этом проекте ещё идёт рабочая сессия или стоит пауза. Сначала заверши её, чтобы сохранить время."
            showingActiveSessionWarning = true
            return
        }

        task.isPaid = true
        task.paidAt = Date()
        task.updatedAt = Date()

        try? modelContext.save()
    }

    private func restoreTask(_ task: WorkTask) {

        task.isPaid = false
        task.paidAt = nil
        task.updatedAt = Date()

        try? modelContext.save()

        selectedTaskID = task.persistentModelID
    }

    // MARK: - Dashboard

    private var dashboard: some View {

        ScrollView {

            VStack(
                alignment: .leading,
                spacing: 20
            ) {

                if selectedTask != nil || activeTask != nil {

                    activeTimerCard

                }

                selectedProjectCard
                    .id(selectedTaskID)
                    .transition(.asymmetric(
                        insertion: .move(edge: .trailing).combined(with: .opacity),
                        removal: .move(edge: .leading).combined(with: .opacity)
                    ))
                todaySummary
                recentEntries
            }
            .padding(28)
            .animation(.snappy(duration: 0.28), value: selectedTaskID)
            .frame(maxWidth: 900)
            .frame(maxWidth: .infinity)
        }
        .background(
            Color(nsColor: .windowBackgroundColor)
        )
    }

    // MARK: - Active Timer

    private var activeTimerCard: some View {

        let displayedTask = activeTask ?? selectedTask

        return HStack(
            alignment: .top,
            spacing: 18
        ) {

            RoundedRectangle(cornerRadius: 4)
                .fill(
                    displayedTask?.client.map {
                        ClientColorStore.shared.color(for: $0)
                    }
                    ?? Color.secondary.opacity(0.3)
                )
                .frame(width: 5)
                .frame(minHeight: 150)

            VStack(
                alignment: .leading,
                spacing: 20
            ) {

                HStack(
                    alignment: .top
                ) {

                    VStack(
                        alignment: .leading,
                        spacing: 4
                    ) {

                        Text(AppLocalization.string(
                            timerService.startDate != nil
                            ? AppLocalization.string("Таймер запущен на проекте:")
                            : AppLocalization.string("Готов к работе")
                        ))
                        .font(.headline)

                        Text(
                            displayedTask?.name
                            ?? AppLocalization.string("Задача не выбрана")
                        )
                        .font(.title3)
                        .lineLimit(2)
                    }

                    Spacer()

                    statusBadge
                }

                VStack(
                    alignment: .leading,
                    spacing: 8
                ) {

                    Text(
                        formattedDuration(
                            timerService.elapsedTime
                        )
                    )
                    .font(
                        .system(
                            size: 58,
                            weight: .medium,
                            design: .monospaced
                        )
                    )
                    .minimumScaleFactor(0.6)

                    Text(
                        displayedTask?.client?.name
                        ?? AppLocalization.string("Без клиента")
                    )
                    .font(.caption)
                    .foregroundStyle(
                        Color.secondary
                    )

                    if let task = displayedTask {

                        Text(
                            MoneyFormatting.format(currentCost(for: task), suffix: task.client?.currencySuffix ?? "₽")
                        )
                        .font(.subheadline)
                        .foregroundStyle(
                            Color.secondary
                        )
                    }
                }

                controls
            }
        }
        .padding(28)
        .background(
            Color.secondary.opacity(0.08),
            in: RoundedRectangle(
                cornerRadius: 18
            )
        )
    }

    private var statusBadge: some View {

        HStack(spacing: 6) {

            Circle()
                .fill(
                    timerService.isRunning
                    ? Color.green
                    : timerService.startDate != nil
                    ? Color.orange
                    : Color.secondary
                )
                .frame(
                    width: 8,
                    height: 8
                )

            Text(AppLocalization.string(
                timerService.isRunning
                ? AppLocalization.string("Работает")
                : timerService.startDate != nil
                ? AppLocalization.string("Пауза")
                : AppLocalization.string("Остановлен")
            ))
            .font(
                .caption.weight(.medium)
            )
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            Color.secondary.opacity(0.1),
            in: Capsule()
        )
    }

    private var controls: some View {

        HStack(spacing: 10) {

            Button {

                toggleTimer()

            } label: {

                Label(
                    AppLocalization.string(
                        timerService.isRunning
                        ? AppLocalization.string("Пауза")
                        : timerService.startDate != nil
                        ? AppLocalization.string("Продолжить")
                        : AppLocalization.string("Старт")
                    ),
                    systemImage:
                        timerService.isRunning
                        ? "pause.fill"
                        : "play.fill"
                )
                .frame(minWidth: 130)
            }
            .buttonStyle(.borderedProminent)
            .disabled(
                timerService.startDate == nil
                && (selectedTask == nil || selectedTask?.isPaid == true)
            )

            if timerService.startDate != nil {

                Button {

                    stopAndSave()

                } label: {

                    Label(
                        AppLocalization.string("Стоп"),
                        systemImage: "stop.fill"
                    )
                }
                .buttonStyle(.bordered)

                Button {

                    showingCancelConfirmation = true

                } label: {

                    Image(systemName: "xmark")

                }
                .buttonStyle(.bordered)
                .help(AppLocalization.string("Отменить текущую сессию"))
            }
        }
    }

  
    // MARK: - Selected Project

    private var selectedProjectCard: some View {

        VStack(
            alignment: .leading,
            spacing: 16
        ) {

            HStack(
                alignment: .center,
                spacing: 14
            ) {

                RoundedRectangle(cornerRadius: 3)
                    .fill(
                        selectedTask?.client.map {
                            ClientColorStore.shared.color(for: $0)
                        }
                        ?? Color.secondary.opacity(0.25)
                    )
                    .frame(width: 5)
                    .frame(maxHeight: .infinity)

                VStack(
                    alignment: .leading,
                    spacing: 7
                ) {

                    Text(
                        selectedTask?.name
                        ?? AppLocalization.string("Привет!")
                    )
                    .font(
                        .title2.weight(.semibold)
                    )

                    if let task = selectedTask {

                        HStack(spacing: 7) {

                            if let client = task.client {

                                Text(client.name)

                                Text("•")
                                    .foregroundStyle(Color.secondary)
                            }

                            Text(
                                AppLocalization.format("%@/ч", MoneyFormatting.format(task.hourlyRate, suffix: task.client?.currencySuffix ?? "₽"))
                            )
                        }
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(Color.secondary)

                    } else {

                        Text(
                            AppLocalization.string("Выбери или добавь задачу в списке слева")
                        )
                        .font(.subheadline)
                        .foregroundStyle(Color.secondary)
                    }
                }
                .frame(
                    maxHeight: .infinity,
                    alignment: .center
                )

                Spacer(minLength: 12)

                if let task = selectedTask {

                    VStack(
                        alignment: .trailing,
                        spacing: 8
                    ) {

                        if task.isPaid {

                            Label(
                                AppLocalization.string("Оплачено"),
                                systemImage: "checkmark.seal.fill"
                            )
                            .font(.caption.weight(.medium))
                            .foregroundStyle(Color.green)

                            Button {

                                restoreTask(task)

                            } label: {

                                Label(
                                    AppLocalization.string("Вернуть в задачи"),
                                    systemImage: "arrow.uturn.backward"
                                )
                            }
                            .buttonStyle(.bordered)

                        } else {

                            Button {

                                requestPayment(task)

                            } label: {

                                Label(
                                    AppLocalization.string("Отметить оплаченным"),
                                    systemImage: "checkmark.circle"
                                )
                            }
                            .buttonStyle(.bordered)
                        }

                        Button {
                            exportSelectedTaskReport()
                        } label: {
                            Label(AppLocalization.string("Экспорт отчёта"), systemImage: "arrow.down.doc")
                        }
                        .buttonStyle(.bordered)
                        .help(AppLocalization.string("Экспортировать PDF-отчёт по выбранной задаче"))
                    }
                }
            }
        }
        .padding(22)
        .background(
            Color.secondary.opacity(0.05),
            in: RoundedRectangle(
                cornerRadius: 16
            )
        )
    }


    // MARK: - Summary

    private var todaySummary: some View {

        VStack(
            alignment: .leading,
            spacing: 12
        ) {

            HStack {

                VStack(
                    alignment: .leading,
                    spacing: 3
                ) {

                    Text(AppLocalization.string(selectedTask == nil ? AppLocalization.string("Общая сводка") : AppLocalization.string("За всё время")))
                    .font(
                        .title3.weight(.semibold)
                    )

                    Text(AppLocalization.string(
                        selectedTask == nil
                        ? AppLocalization.string("Все проекты")
                        : AppLocalization.string("Итоги по выбранному проекту")
                    ))
                    .font(.caption)
                    .foregroundStyle(Color.secondary)
                }

                Spacer()
            }

            HStack(spacing: 12) {

                DashboardStat(
                    title: AppLocalization.string("Время"),
                    value: totalDurationFormatted,
                    icon: "clock"
                )

                DashboardStat(
                    title: AppLocalization.string("Заработано"),
                    value: selectedTask == nil ? MoneyFormatting.groupedTotal(entries: dashboardEntries, clients: clients) : MoneyFormatting.format(totalCost, suffix: selectedTask?.client?.currencySuffix ?? "₽"),
                    icon: "banknote"
                )

                DashboardStat(
                    title: AppLocalization.string("Записей"),
                    value: "\(dashboardEntries.count)",
                    icon: "list.bullet"
                )
            }
        }
    }

    private var recentEntries: some View {

        VStack(
            alignment: .leading,
            spacing: 12
        ) {

            HStack {

                VStack(
                    alignment: .leading,
                    spacing: 3
                ) {

                    Text(AppLocalization.string(selectedTask == nil ? AppLocalization.string("Последние записи") : AppLocalization.string("Последние записи проекта")))
                        .font(.title3.weight(.semibold))
                }

                Spacer()

                if let task = selectedTask {
                    Button {
                        historyRequest = HistoryPresentation(project: task)
                    } label: {
                        Label(AppLocalization.string("Показать всю историю проекта"), systemImage: "clock.arrow.circlepath")
                    }
                    .buttonStyle(.bordered)
                }
            }

            if recentEntriesList.isEmpty {

                Text(
                    selectedTask == nil
                    ? AppLocalization.string("Здесь появятся сохранённые рабочие сессии.")
                    : AppLocalization.string("У выбранной задачи пока нет сохранённых сессий.")
                )
                .font(.subheadline)
                .foregroundStyle(
                    Color.secondary
                )
                .padding(.vertical, 12)

            } else {

                VStack(spacing: 0) {

                    ForEach(recentEntriesList) { entry in

                        recentEntryRow(entry)
                            .contentShape(Rectangle())
                            .onTapGesture(count: 2) {
                                editingDashboardEntry = entry
                            }

                        if entry.id != recentEntriesList.last?.id {

                            Divider()

                        }
                    }
                }
                .padding(14)
                .background(
                    Color.secondary.opacity(0.06),
                    in: RoundedRectangle(
                        cornerRadius: 14
                    )
                )
            }
        }
    }

    private func recentEntryRow(
        _ entry: TimeEntry
    ) -> some View {

        HStack(spacing: 12) {

            VStack(
                alignment: .leading,
                spacing: 3
            ) {

                HStack(spacing: 6) {

                    Text(entry.taskName)
                        .font(
                            .body.weight(.medium)
                        )

                    if entry.task?.isPaid == true {

                        Text(AppLocalization.string("Оплачено"))
                            .font(.system(size: 9, weight: .medium))
                            .foregroundStyle(Color.green)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(
                                Color.green.opacity(0.10),
                                in: Capsule()
                            )
                    }
                }

                Text(
                    entry.clientName.isEmpty
                    ? formattedDateTime(entry.startDate)
                    : "\(entry.clientName) • \(formattedDateTime(entry.startDate))"
                )
                .font(.caption)
                .foregroundStyle(
                    Color.secondary
                )
            }

            Spacer()

            VStack(
                alignment: .trailing,
                spacing: 3
            ) {

                Text(entry.formattedDuration)
                    .font(
                        .system(
                            .body,
                            design: .monospaced
                        )
                    )

                Text(MoneyFormatting.format(entry.cost, suffix: entry.task?.client?.currencySuffix ?? clients.first(where: { $0.name == entry.clientName })?.currencySuffix ?? "₽"))
                    .font(.caption)
                    .foregroundStyle(
                        Color.secondary
                    )
            }
        }
        .padding(.vertical, 8)
    }

    // MARK: - Selection

    private var selectedTask: WorkTask? {

        guard let selectedTaskID else {

            return nil

        }

        return tasks.first {

            $0.persistentModelID == selectedTaskID

        }
    }

    private var activeTask: WorkTask? {

        guard !timerService.activeTaskID.isEmpty else {

            return nil

        }

        return tasks.first {

            String(
                describing: $0.persistentModelID
            ) == timerService.activeTaskID

        }
    }

    private func entriesForTask(
        _ task: WorkTask
    ) -> [TimeEntry] {

        entries.filter { entry in

            if let linkedTask = entry.task {

                return (
                    linkedTask.persistentModelID
                    == task.persistentModelID
                )

            }

            let clientMatches =
                entry.clientName
                == (task.client?.name ?? "")

            let taskMatches =
                entry.taskName
                == task.name

            return taskMatches && clientMatches
        }
    }

    private var dashboardEntries: [TimeEntry] {

        guard let task = selectedTask else {

            return entries

        }

        return entriesForTask(task)
    }

    private var todayEntries: [TimeEntry] {

        dashboardEntries.filter {

            Calendar.current.isDateInToday(
                $0.startDate
            )

        }
    }

    private var recentEntriesList: [TimeEntry] {

        Array(dashboardEntries.prefix(selectedTask == nil ? 5 : 3))
    }

    private var totalDuration: TimeInterval {

        dashboardEntries.reduce(0) {

            $0 + $1.duration

        }
    }

    private var totalCost: Double {

        dashboardEntries.reduce(0) {

            $0 + $1.cost

        }
    }

    private var totalDurationFormatted: String {

        let seconds = Int(totalDuration)

        let hours = seconds / 3600
        let minutes = (seconds % 3600) / 60

        return AppLocalization.format("%d ч %d мин", hours, minutes)
    }

    private var todayDuration: TimeInterval {

        todayEntries.reduce(0) {

            $0 + $1.duration

        }
    }

    private var todayCost: Double {

        todayEntries.reduce(0) {

            $0 + $1.cost

        }
    }

    private var todayDurationFormatted: String {

        let seconds = Int(todayDuration)

        let hours =
            seconds / 3600

        let minutes =
            (seconds % 3600) / 60

        return AppLocalization.format("%d ч %d мин", hours, minutes)
    }

    // MARK: - Timer

    private func toggleTimer() {

        if timerService.isRunning {

            timerService.pause()

            return
        }

        if timerService.startDate != nil {

            guard !timerService.activeTaskID.isEmpty else {

                return

            }

            timerService.start(
                taskID: timerService.activeTaskID
            )

            return
        }

        guard let selectedTask else {

            NSSound.beep()

            return
        }

        guard !selectedTask.isPaid else {

            NSSound.beep()

            return
        }

        timerService.start(
            taskID:
                String(
                    describing:
                        selectedTask.persistentModelID
                )
        )
    }

    private func stopAndSave() {

        guard
            let result = timerService.stop()
        else {

            return

        }

        guard
            let task = tasks.first(
                where: {

                    String(
                        describing:
                            $0.persistentModelID
                    ) == result.taskID

                }
            )
        else {

            return

        }

        let entry = TimeEntry(
            startDate: result.startDate,
            endDate: result.endDate,
            taskName: task.name,
            clientName: task.client?.name ?? "",
            hourlyRate: task.hourlyRate
        )

        entry.task = task

        modelContext.insert(entry)

        try? modelContext.save()

        selectedTaskID =
            task.persistentModelID
    }

    // MARK: - Selection Persistence

    private func restoreSelectedTask() {

        guard selectedTaskID == nil else {

            return

        }

        let stored =
            UserDefaults.standard.string(
                forKey: "selectedTaskID"
            )

        guard let stored else {

            return

        }

        guard
            let task = tasks.first(
                where: {

                    String(
                        describing:
                            $0.persistentModelID
                    ) == stored

                }
            )
        else {

            UserDefaults.standard.removeObject(
                forKey: "selectedTaskID"
            )

            return
        }

        selectedTaskID =
            task.persistentModelID
    }

    private func saveSelectedTask() {

        guard let selectedTaskID else {

            UserDefaults.standard.removeObject(
                forKey: "selectedTaskID"
            )

            return
        }

        guard
            tasks.contains(
                where: {

                    $0.persistentModelID
                    == selectedTaskID

                }
            )
        else {

            UserDefaults.standard.removeObject(
                forKey: "selectedTaskID"
            )

            return
        }

        UserDefaults.standard.set(
            String(
                describing:
                    selectedTaskID
            ),
            forKey: "selectedTaskID"
        )
    }

    private func deleteTask(
        _ task: WorkTask
    ) {

        let taskID =
            String(
                describing:
                    task.persistentModelID
            )

        // Гарантируем постоянный UUID проекта до удаления.
        if task.id == nil {
            task.id = UUID()
        }

        // Запоминаем удаление, чтобы синхронизация
        // не восстановила проект из старого JSON.
        if let id = task.id {
            SyncService.recordTaskDeletion(id)
        }
        for entry in task.entries {
            if entry.id == nil { entry.id = UUID() }
            if let entryID = entry.id {
                SyncService.recordEntryDeletion(entryID)
            }
        }

        if timerService.activeTaskID == taskID {

            timerService.cancelSession()

        }

        if selectedTaskID ==
            task.persistentModelID {

            selectedTaskID = nil
        }

        modelContext.delete(task)

        try? modelContext.save()

        if selectedTaskID == nil {

            UserDefaults.standard.removeObject(
                forKey: "selectedTaskID"
            )
        }
    }

    // MARK: - Report

    private var reportFilename: String {

        if let reportFilenameOverride {
            return reportFilenameOverride
        }

        guard let task = selectedTask else {

            return "Time-Tracker-Report.pdf"

        }

        let safeName =
            task.name
                .replacingOccurrences(
                    of: "/",
                    with: "-"
                )
                .replacingOccurrences(
                    of: ":",
                    with: "-"
                )

        return "\(safeName)-report.pdf"
    }

    private func exportSelectedTaskReport() {

        guard let task = selectedTask else {

            return

        }

        let taskEntries =
            entriesForTask(task)

        let data = DashboardReportRenderer.makeUnifiedReportPDF(
            reports: [(task: task, entries: taskEntries)],
            clients: clients,
            periodTitle: DashboardReportRenderer.workPeriodTextForExport(taskEntries),
            clientTitle: task.client?.name ?? AppLocalization.string("Без клиента"),
            paymentTitle: AppLocalization.string("Все записи")
        )

        reportDocument =
            DashboardReportFileDocument(
                data: data
            )
        reportFilenameOverride = "\(safeReportName(for: task))-report.pdf"

        showingReportExporter = true
    }

    private func currentCost(
        for task: WorkTask
    ) -> Double {

        timerService.elapsedTime
        / 3600
        * task.hourlyRate
    }

    // MARK: - Formatting

    private func formattedDuration(
        _ duration: TimeInterval
    ) -> String {

        let seconds = Int(duration)

        let hours =
            seconds / 3600

        let minutes =
            (seconds % 3600) / 60

        let remainingSeconds =
            seconds % 60

        return String(
            format:
                "%02d:%02d:%02d",
            hours,
            minutes,
            remainingSeconds
        )
    }

    private func formattedDateTime(
        _ date: Date
    ) -> String {

        date.formatted(
            .dateTime
                .locale(AppLocalization.locale)
                .day()
                .month()
                .hour()
                .minute()
        )
    }
}

// MARK: - Dashboard Stat

struct DashboardStat: View {
    @ObservedObject private var localizationSettings = AppSettings.shared


    let title: String
    let value: String
    let icon: String

    var body: some View {

        VStack(
            alignment: .leading,
            spacing: 7
        ) {

            Image(systemName: icon)
                .foregroundStyle(
                    Color.secondary
                )

            Text(AppLocalization.string(title))
                .font(.caption)
                .foregroundStyle(
                    Color.secondary
                )

            Text(value)
                .font(
                    .title3.weight(.medium)
                )
        }
        .frame(
            maxWidth: .infinity,
            alignment: .leading
        )
        .padding(16)
        .background(
            Color.secondary.opacity(0.07),
            in: RoundedRectangle(
                cornerRadius: 14
            )
        )
    }
}

// MARK: - New Task

struct NewTaskView: View {
    @ObservedObject private var localizationSettings = AppSettings.shared


    @Environment(\.dismiss)
    private var dismiss

    @Environment(\.modelContext)
    private var modelContext

    @Query(sort: \Client.name)
    private var clients: [Client]

    @State private var name = ""
    @State private var selectedClient: Client?
    @State private var rateText = ""
    @State private var showingNewClient = false

    var body: some View {

        VStack(
            alignment: .leading,
            spacing: 0
        ) {

            editorHeader(
                title: AppLocalization.string("Новая задача"),
                subtitle:
                    AppLocalization.string("Создайте рабочую задачу и укажите её ставку."),
                onClose: { dismiss() }
            )

            Divider()

            VStack(
                alignment: .leading,
                spacing: 18
            ) {

                editorField(
                    title: AppLocalization.string("Название"),
                    icon: "textformat"
                ) {

                    TextField(
                        AppLocalization.string("Например, презентация для клиента"),
                        text: $name
                    )
                    .textFieldStyle(.roundedBorder)
                }

                editorField(
                    title: AppLocalization.string("Клиент"),
                    icon: "person"
                ) {

                    HStack(
                        alignment: .center,
                        spacing: 7
                    ) {

                        Menu {

                            Button(AppLocalization.string("Без клиента")) {

                                selectedClient = nil

                            }

                            if !clients.isEmpty {

                                Divider()

                                ForEach(clients) { client in

                                    Button {

                                        selectedClient = client

                                    } label: {

                                        HStack {

                                            Text(client.name)

                                            if selectedClient?
                                                .persistentModelID
                                                == client.persistentModelID {

                                                Spacer()

                                                Image(
                                                    systemName:
                                                        "checkmark"
                                                )
                                            }
                                        }
                                    }
                                }
                            }

                        } label: {

                            HStack(spacing: 8) {

                                Text(
                                    selectedClient?.name
                                    ?? AppLocalization.string("Без клиента")
                                )
                                .lineLimit(1)
                                .truncationMode(.tail)

                                Spacer(minLength: 4)

                                Image(
                                    systemName:
                                        "chevron.up.chevron.down"
                                )
                                .font(
                                    .system(
                                        size: 10,
                                        weight: .medium
                                    )
                                )
                                .foregroundStyle(
                                    Color.secondary
                                )
                            }
                            .padding(.horizontal, 9)
                            .frame(
                                width: 300,
                                height: 28
                            )
                            .contentShape(Rectangle())
                        }
                        .menuStyle(
                            .borderlessButton
                        )
                        .fixedSize(
                            horizontal: false,
                            vertical: true
                        )
                        .frame(
                            width: 300,
                            height: 28
                        )
                        .background(
                            RoundedRectangle(
                                cornerRadius: 7
                            )
                            .fill(
                                Color.secondary
                                    .opacity(0.06)
                            )
                        )
                        .overlay(
                            RoundedRectangle(
                                cornerRadius: 7
                            )
                            .stroke(
                                Color.secondary.opacity(0.22),
                                lineWidth: 1
                            )
                        )

                        Button {

                            showingNewClient = true

                        } label: {

                            Image(systemName: "plus")
                                .font(
                                    .system(
                                        size: 11,
                                        weight: .semibold
                                    )
                                )
                                .frame(
                                    width: 28,
                                    height: 28
                                )
                        }
                        .buttonStyle(.plain)
                        .background(
                            RoundedRectangle(
                                cornerRadius: 7
                            )
                            .fill(
                                Color.secondary
                                    .opacity(0.06)
                            )
                        )
                        .overlay(
                            RoundedRectangle(
                                cornerRadius: 7
                            )
                            .stroke(
                                Color.secondary.opacity(0.22),
                                lineWidth: 1
                            )
                        )
                        .frame(
                            width: 28,
                            height: 28
                        )
                        .contentShape(Rectangle())
                        .help(AppLocalization.string("Добавить нового клиента"))
                    }
                    .frame(
                        width: 335,
                        height: 28,
                        alignment: .leading
                    )
                }

                editorField(
                    title: AppLocalization.string("Ставка"),
                    icon: "banknote"
                ) {

                    HStack {

                        TextField(
                            "0",
                            text: $rateText
                        )
                        .textFieldStyle(.roundedBorder)

                        Text(AppLocalization.format("%@ / час", selectedClient?.currencySuffix ?? "₽"))
                            .foregroundStyle(
                                Color.secondary
                            )
                    }
                }

                Spacer()
            }
            .padding(22)

            Divider()

            editorButtons(
                cancelTitle: AppLocalization.string("Отмена"),
                confirmTitle: AppLocalization.string("Создать"),
                confirmDisabled:
                    name
                        .trimmingCharacters(
                            in:
                                .whitespacesAndNewlines
                        )
                        .isEmpty
            ) {

                dismiss()

            } confirmAction: {

                createTask()

            }
        }
        .frame(
            width: 520,
            height: 390
        )
                .onAppear {

            if rateText.isEmpty {
                rateText = String(format: "%.2f", selectedClient?.hourlyRate ?? 0)
            }
        }
        .onChange(
            of: selectedClient?.persistentModelID
        ) {

            updateRateFromSelectedClient()

        }
        .sheet(
            isPresented: $showingNewClient
        ) {

            ClientEditorView(
                title: AppLocalization.string("Новый клиент")
            ) { client in

                selectedClient = client

            }
        }
    }

    private func updateRateFromSelectedClient() {

        if let client = selectedClient {

            rateText =
                String(
                    format: "%.2f",
                    client.hourlyRate
                )

        } else {
            rateText = "0"
        }
    }

    private func createTask() {

        let normalized =
            normalizeRateText(rateText)

        let rate = Double(normalized) ?? selectedClient?.hourlyRate ?? 0

        let task = WorkTask(
            name:
                name.trimmingCharacters(
                    in:
                        .whitespacesAndNewlines
                ),
            client: selectedClient,
            hourlyRate: max(0, rate)
        )

        task.isRateOverridden = selectedClient.map { abs(rate - $0.hourlyRate) > 0.0001 } ?? true
        modelContext.insert(task)

        try? modelContext.save()

        dismiss()
    }

    private func normalizeRateText(
        _ value: String
    ) -> String {

        value
            .replacingOccurrences(
                of: "\u{00A0}",
                with: ""
            )
            .replacingOccurrences(
                of: "\u{202F}",
                with: ""
            )
            .replacingOccurrences(
                of: " ",
                with: ""
            )
            .replacingOccurrences(
                of: ",",
                with: "."
            )
            .trimmingCharacters(
                in:
                    .whitespacesAndNewlines
            )
    }
}

// MARK: - Edit Task

struct EditTaskView: View {
    @ObservedObject private var localizationSettings = AppSettings.shared


    @Environment(\.dismiss)
    private var dismiss

    @Environment(\.modelContext)
    private var modelContext

    @Query(sort: \TimeEntry.startDate)
    private var allEntries: [TimeEntry]

    @Query(sort: \Client.name)
    private var clients: [Client]

    let task: WorkTask

    @State private var name: String
    @State private var selectedClient: Client?
    @State private var rateText: String
    @State private var showingNewClient = false

    init(task: WorkTask) {

        self.task = task

        _name = State(
            initialValue: task.name
        )

        _selectedClient = State(
            initialValue: task.client
        )

        _rateText = State(
            initialValue:
                String(
                    format: "%.2f",
                    task.hourlyRate
                )
        )
    }

    var body: some View {

        VStack(
            alignment: .leading,
            spacing: 0
        ) {

            editorHeader(
                title: AppLocalization.string("Изменить задачу"),
                subtitle:
                    AppLocalization.string("Измените название, клиента или ставку."),
                onClose: { dismiss() }
            )

            Divider()

            VStack(
                alignment: .leading,
                spacing: 18
            ) {

                editorField(
                    title: AppLocalization.string("Название"),
                    icon: "textformat"
                ) {

                    TextField(
                        AppLocalization.string("Название задачи"),
                        text: $name
                    )
                    .textFieldStyle(.roundedBorder)
                }

                editorField(
                    title: AppLocalization.string("Клиент"),
                    icon: "person"
                ) {

                    HStack(spacing: 8) {
                        Menu {
                            Button(AppLocalization.string("Без клиента")) { selectedClient = nil }
                            if !clients.isEmpty { Divider() }
                            ForEach(clients) { client in
                                Button {
                                    selectedClient = client
                                } label: {
                                    if selectedClient?.persistentModelID == client.persistentModelID {
                                        Label(client.name, systemImage: "checkmark")
                                    } else {
                                        Text(client.name)
                                    }
                                }
                            }
                        } label: {
                            HStack {
                                Text(selectedClient?.name ?? AppLocalization.string("Без клиента"))
                                    .lineLimit(1)
                                Spacer()
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 9)
                            .frame(height: 28)
                            .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 7))
                            .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color.secondary.opacity(0.22), lineWidth: 1))
                        }
                        .menuStyle(.borderlessButton)
                        .frame(maxWidth: .infinity)

                        Button {
                            showingNewClient = true
                        } label: {
                            Image(systemName: "plus")
                                .font(.system(size: 11, weight: .semibold))
                                .frame(width: 28, height: 28)
                                .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 7))
                                .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color.secondary.opacity(0.22), lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                        .help(AppLocalization.string("Добавить нового клиента"))
                    }
                }

                editorField(
                    title: AppLocalization.string("Ставка"),
                    icon: "banknote"
                ) {

                    HStack {

                        TextField(
                            "0",
                            text: $rateText
                        )
                        .textFieldStyle(.roundedBorder)

                        Text(AppLocalization.format("%@ / час", selectedClient?.currencySuffix ?? "₽"))
                            .foregroundStyle(
                                Color.secondary
                            )
                    }
                }

                Spacer()
            }
            .padding(22)

            Divider()

            editorButtons(
                cancelTitle: AppLocalization.string("Отмена"),
                confirmTitle: AppLocalization.string("Сохранить"),
                confirmDisabled:
                    name
                        .trimmingCharacters(
                            in:
                                .whitespacesAndNewlines
                        )
                        .isEmpty
            ) {

                dismiss()

            } confirmAction: {

                save()

            }
        }
        .frame(
            width: 520,
            height: 390
        )
                .sheet(isPresented: $showingNewClient) {
            ClientEditorView(title: AppLocalization.string("Новый клиент")) { client in
                selectedClient = client
            }
        }
        .onChange(
            of: selectedClient?.persistentModelID
        ) {

            updateRateFromSelectedClient()

        }
    }

    private func updateRateFromSelectedClient() {

        if let client = selectedClient {

            rateText =
                String(
                    format: "%.2f",
                    client.hourlyRate
                )

        } else {
            rateText = "0"
        }
    }

    private func save() {

        let normalized =
            normalizeRateText(rateText)

        let previousRate = task.hourlyRate
        let previousTaskName = task.name
        let previousClientName = task.client?.name ?? ""
        let newRate = max(0, Double(normalized) ?? 0)
        let rateChanged = abs(previousRate - newRate) > 0.0001

        task.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        task.client = selectedClient
        task.hourlyRate = newRate
        task.isRateOverridden = selectedClient.map { abs(newRate - $0.hourlyRate) > 0.0001 } ?? true
        task.updatedAt = Date()

        let now = Date()
        for entry in allEntries {
            let belongsToTask = entry.task?.persistentModelID == task.persistentModelID
                || (entry.task == nil && entry.taskName == previousTaskName && entry.clientName == previousClientName)
            guard belongsToTask else { continue }

            entry.task = task
            entry.taskName = task.name
            entry.clientName = selectedClient?.name ?? ""
            if rateChanged && !entry.isRateOverridden {
                entry.hourlyRate = newRate
            }
            entry.updatedAt = now
        }

        try? modelContext.save()

        dismiss()
    }

    private func normalizeRateText(
        _ value: String
    ) -> String {

        value
            .replacingOccurrences(
                of: "\u{00A0}",
                with: ""
            )
            .replacingOccurrences(
                of: "\u{202F}",
                with: ""
            )
            .replacingOccurrences(
                of: " ",
                with: ""
            )
            .replacingOccurrences(
                of: ",",
                with: "."
            )
            .trimmingCharacters(
                in:
                    .whitespacesAndNewlines
            )
    }
}

// MARK: - Editor Components

private func editorHeader(
    title: String,
    subtitle: String,
    onClose: @escaping () -> Void
) -> some View {

    HStack(spacing: 12) {

        ZStack {

            RoundedRectangle(
                cornerRadius: 10
            )
            .fill(
                Color.accentColor.opacity(0.12)
            )

            Image(
                systemName: "checklist"
            )
            .foregroundStyle(
                Color.accentColor
            )
        }
        .frame(
            width: 38,
            height: 38
        )

        VStack(
            alignment: .leading,
            spacing: 3
        ) {

            Text(AppLocalization.string(title))
                .font(
                    .title3.weight(.semibold)
                )

            Text(AppLocalization.string(subtitle))
                .font(.caption)
                .foregroundStyle(
                    Color.secondary
                )
        }

        Spacer()

        Button(action: onClose) {
            Image(systemName: "xmark")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(AppLocalization.string("Закрыть"))
    }
    .padding(20)
}

@ViewBuilder
private func editorField<Content: View>(
    title: String,
    icon: String,
    @ViewBuilder content: () -> Content
) -> some View {

    VStack(
        alignment: .leading,
        spacing: 8
    ) {

        Label(
            title,
            systemImage: icon
        )
        .font(
            .caption.weight(.medium)
        )
        .foregroundStyle(
            Color.secondary
        )

        content()
    }
}

private func editorButtons(
    cancelTitle: String,
    confirmTitle: String,
    confirmDisabled: Bool,
    cancelAction: @escaping () -> Void,
    confirmAction: @escaping () -> Void
) -> some View {

    HStack {

        Button(cancelTitle) {

            cancelAction()

        }
        .keyboardShortcut(.cancelAction)

        Spacer()

        Button(confirmTitle) {

            confirmAction()

        }
        .buttonStyle(.borderedProminent)
        .disabled(confirmDisabled)
        .keyboardShortcut(.defaultAction)
    }
    .padding(16)
}

// MARK: - PDF

struct DashboardReportFileDocument: FileDocument {

    static var readableContentTypes: [UTType] {

        [.pdf]

    }

    var data: Data

    init(data: Data) {

        self.data = data

    }

    init(
        configuration: ReadConfiguration
    ) throws {

        self.data =
            configuration.file.regularFileContents
            ?? Data()
    }

    func fileWrapper(
        configuration: WriteConfiguration
    ) throws -> FileWrapper {

        FileWrapper(
            regularFileWithContents: data
        )
    }
}

enum DashboardReportRenderer {

    private static let pageWidth: CGFloat = 595
    private static let pageHeight: CGFloat = 842
    private static let margin: CGFloat = 40
    private static let bottomMargin: CGFloat = 55

    private static var locale: Locale { AppLocalization.locale }

    // MARK: - Text

    private static func drawText(
        _ text: String,
        at point: CGPoint,
        attributes: [NSAttributedString.Key: Any],
        in context: CGContext
    ) {

        let attributedString = NSAttributedString(
            string: text,
            attributes: attributes
        )

        let line = CTLineCreateWithAttributedString(
            attributedString
        )

        context.saveGState()

        context.textMatrix = .identity
        context.textPosition = point

        CTLineDraw(line, context)

        context.restoreGState()
    }

    // MARK: - Graphics

    private static func drawRoundedRect(
        _ rect: CGRect,
        radius: CGFloat,
        color: NSColor,
        in context: CGContext
    ) {

        let path = CGPath(
            roundedRect: rect,
            cornerWidth: radius,
            cornerHeight: radius,
            transform: nil
        )

        context.addPath(path)
        context.setFillColor(color.cgColor)
        context.fillPath()
    }

    private static func drawLine(
        from start: CGPoint,
        to end: CGPoint,
        color: NSColor,
        width: CGFloat = 1,
        in context: CGContext
    ) {

        context.setStrokeColor(color.cgColor)
        context.setLineWidth(width)

        context.move(to: start)
        context.addLine(to: end)

        context.strokePath()
    }

    // Draws a marker around the visual center of its row, not around an arbitrary text baseline.
    private static func drawCenteredVerticalMarker(
        color: NSColor,
        x: CGFloat,
        centerY: CGFloat,
        width: CGFloat = 3,
        height: CGFloat,
        in context: CGContext
    ) {
        let rect = CGRect(
            x: x,
            y: centerY - height / 2,
            width: width,
            height: height
        )
        context.setFillColor(color.cgColor)
        context.fill(rect)
    }

    // Core Text coordinates are baselines. This helper centers the actual glyph line box
    // inside the supplied row center, keeping numbers visually aligned with tall markers.
    private static func drawVerticallyCenteredText(
        _ text: String,
        x: CGFloat,
        centerY: CGFloat,
        attributes: [NSAttributedString.Key: Any],
        in context: CGContext
    ) {
        let attributed = NSAttributedString(string: text, attributes: attributes)
        let line = CTLineCreateWithAttributedString(attributed)
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        CTLineGetTypographicBounds(line, &ascent, &descent, nil)
        let baseline = centerY - (ascent - descent) / 2
        drawText(text, at: CGPoint(x: x, y: baseline), attributes: attributes, in: context)
    }

    private static func drawRightAlignedText(
        _ text: String,
        rightEdge: CGFloat,
        y: CGFloat,
        attributes: [NSAttributedString.Key: Any],
        in context: CGContext
    ) {
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
        let width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        drawText(text, at: CGPoint(x: rightEdge - width, y: y), attributes: attributes, in: context)
    }

    // MARK: - Formatting

    private static func currency(
        _ value: Double,
        suffix: String = "₽"
    ) -> String {
        MoneyFormatting.format(value, suffix: suffix)
    }

    private static func makeDateFormatter() -> DateFormatter {

        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = .current
        formatter.dateFormat = AppLocalization.languageCode == "en" ? "dd/MM/yyyy" : "dd.MM.yyyy"

        return formatter
    }

    static func workPeriodTextForExport(_ entries: [TimeEntry]) -> String {
        workPeriodText(for: entries)
    }

    private static func workPeriodText(for entries: [TimeEntry], fallback: String? = nil) -> String {
        guard let first = entries.map(\.startDate).min(),
              let last = entries.map(\.startDate).max() else {
            return fallback ?? AppLocalization.string("Нет записей")
        }
        let formatter = makeDateFormatter()
        let start = formatter.string(from: first)
        let end = formatter.string(from: last)
        return start == end ? start : "\(start) — \(end)"
    }

    private static func makeTimeFormatter() -> DateFormatter {

        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = .current
        formatter.dateFormat = "HH:mm:ss"

        return formatter
    }

    // MARK: - Entry Layout

    private struct EntryLayout {
        let entry: TimeEntry
        let index: Int
        let commentLines: [CTLine]
        let height: CGFloat
    }


    private enum HistoryReportBlock {
        case clientGap
        case client(name: String, color: NSColor)
        case project(name: String, rate: String)
        case entry(EntryLayout, color: NSColor)
        case clientTotal(name: String, duration: String, amount: String)

        var height: CGFloat {
            switch self {
            case .clientGap: return 15
            // The renderer consumes 5 pt before the label and 19 pt after it.
            // Keep pagination height identical to the actual drawing pass.
            case .client: return 24
            case .project: return 27
            case .entry(let layout, _): return layout.height
            case .clientTotal: return 36
            }
        }
    }

    private static func makeCommentLines(
        _ comment: String
    ) -> [CTLine] {

        let trimmedComment = comment.trimmingCharacters(
            in: .whitespacesAndNewlines
        )

        guard !trimmedComment.isEmpty else {
            return []
        }

        let font = NSFont.systemFont(ofSize: 8)

        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor(
                calibratedWhite: 0.43,
                alpha: 1
            )
        ]

        let attributedString = NSAttributedString(
            string: trimmedComment,
            attributes: attributes
        )

        let typesetter = CTTypesetterCreateWithAttributedString(
            attributedString
        )

        var lines: [CTLine] = []
        var position = 0

        while position < attributedString.length {

            let suggestedLength = CTTypesetterSuggestLineBreak(
                typesetter,
                position,
                495
            )

            let lineLength = max(1, suggestedLength)

            let line = CTTypesetterCreateLine(
                typesetter,
                CFRange(
                    location: position,
                    length: lineLength
                )
            )

            lines.append(line)
            position += lineLength
        }

        return lines
    }

    private static func makeEntryLayout(
        entry: TimeEntry,
        index: Int
    ) -> EntryLayout {

        let commentLines = makeCommentLines(entry.note)

        let commentHeight: CGFloat = commentLines.isEmpty
            ? 0
            : 6 + CGFloat(commentLines.count) * 11 + 3

        return EntryLayout(
            entry: entry,
            index: index,
            commentLines: commentLines,
            height: 24 + commentHeight
        )
    }

    // MARK: - Attributes

    private static var subtitleAttributes: [NSAttributedString.Key: Any] {

        [
            .font: NSFont.systemFont(
                ofSize: 10,
                weight: .medium
            ),
            .foregroundColor: NSColor(
                calibratedWhite: 0.82,
                alpha: 1
            )
        ]
    }

    private static var sectionAttributes: [NSAttributedString.Key: Any] {

        [
            .font: NSFont.systemFont(
                ofSize: 9,
                weight: .semibold
            ),
            .foregroundColor: NSColor(
                calibratedWhite: 0.42,
                alpha: 1
            )
        ]
    }

    private static var bodyAttributes: [NSAttributedString.Key: Any] {

        [
            .font: NSFont.systemFont(
                ofSize: 9,
                weight: .regular
            ),
            .foregroundColor: NSColor(
                calibratedWhite: 0.16,
                alpha: 1
            )
        ]
    }

    private static var footerAttributes: [NSAttributedString.Key: Any] {

        [
            .font: NSFont.systemFont(
                ofSize: 8
            ),
            .foregroundColor: NSColor(
                calibratedWhite: 0.55,
                alpha: 1
            )
        ]
    }

    // MARK: - Client Color

    private static func clientColor(
        for task: WorkTask
    ) -> NSColor {

        guard let client = task.client else {
            return NSColor.systemGray
        }

        let color = NSColor(
            ClientColorStore.shared.color(for: client)
        )

        return color.usingColorSpace(.deviceRGB)
            ?? NSColor.systemBlue
    }

    // MARK: - Combined Projects Summary

    static func makeCombinedSummaryPDF(
        reports: [(task: WorkTask, entries: [TimeEntry])]
    ) -> Data {
        let data = NSMutableData()
        guard
            let consumer = CGDataConsumer(data: data),
            let context = CGContext(consumer: consumer, mediaBox: nil, nil)
        else { return Data() }

        struct SummaryRow {
            let clientName: String
            let projectName: String
            let duration: Double
            let amount: Double
            let currency: String
            let color: NSColor
        }

        let rows: [SummaryRow] = reports.map { report in
            let duration = report.entries.reduce(0.0) { $0 + $1.duration }
            let amount = report.entries.reduce(0.0) { $0 + $1.cost }
            return SummaryRow(
                clientName: report.task.client?.name ?? AppLocalization.string("Без клиента"),
                projectName: report.task.name,
                duration: duration,
                amount: amount,
                currency: report.task.client?.currencySuffix ?? "₽",
                color: clientColor(for: report.task)
            )
        }.sorted {
            let clientOrder = $0.clientName.localizedCaseInsensitiveCompare($1.clientName)
            if clientOrder != .orderedSame { return clientOrder == .orderedAscending }
            return $0.projectName.localizedCaseInsensitiveCompare($1.projectName) == .orderedAscending
        }

        let totalDuration = rows.reduce(0.0) { $0 + $1.duration }
        let allEntries = reports.flatMap(\.entries)
        let periodText = workPeriodText(for: allEntries)
        let totalEntries = allEntries.count
        var totalsByCurrency: [String: Double] = [:]
        for row in rows { totalsByCurrency[row.currency, default: 0] += row.amount }

        func durationString(_ seconds: Double) -> String {
            let totalMinutes = Int(seconds) / 60
            let hours = totalMinutes / 60
            let minutes = totalMinutes % 60
            return AppLocalization.format("%d ч %d мин", hours, minutes)
        }

        // Paginate using the capacity that also leaves room for the final
        // total block. This avoids the old one-row-first-page split.
        let totalsHeight = CGFloat(75 + max(0, totalsByCurrency.count - 1) * 27)
        let firstRowsStart = pageHeight - 235 - 34
        let continuationRowsStart = pageHeight - 105 - 34
        let firstCapacity = max(1, Int((firstRowsStart - 78 - totalsHeight) / 31))
        let continuationCapacity = max(1, Int((continuationRowsStart - 78 - totalsHeight) / 31))

        var pageRows: [[SummaryRow]] = []
        var remaining = rows
        var pageIndex = 0
        while !remaining.isEmpty {
            let capacity = pageIndex == 0 ? firstCapacity : continuationCapacity
            let count = min(remaining.count, capacity)
            pageRows.append(Array(remaining.prefix(count)))
            remaining = Array(remaining.dropFirst(count))
            pageIndex += 1
        }

        if pageRows.isEmpty { pageRows = [[]] }
        let pageCount = pageRows.count
        var mediaBox = CGRect(x: 0, y: 0, width: pageWidth, height: pageHeight)

        for pageIndex in 0..<pageCount {
            context.beginPage(mediaBox: &mediaBox)
            context.setFillColor(NSColor.white.cgColor)
            context.fill(CGRect(x: 0, y: 0, width: pageWidth, height: pageHeight))

            let isFirst = pageIndex == 0
            let topBandHeight: CGFloat = isFirst ? 125 : 78
            context.setFillColor(NSColor(calibratedRed: 0.105, green: 0.12, blue: 0.15, alpha: 1).cgColor)
            context.fill(CGRect(x: 0, y: pageHeight - topBandHeight, width: pageWidth, height: topBandHeight))
            context.setFillColor(NSColor.systemRed.cgColor)
            context.fill(CGRect(x: 0, y: pageHeight - topBandHeight, width: 6, height: topBandHeight))

            if isFirst {
                drawBrandWordmark(at: CGPoint(x: margin, y: pageHeight - 54), in: context)
                drawText(AppLocalization.string("Общая сводка по проектам"), at: CGPoint(x: margin, y: pageHeight - 78), attributes: subtitleAttributes, in: context)
                drawText(AppLocalization.format("Период работ: %@", periodText), at: CGPoint(x: margin, y: pageHeight - 101), attributes: [
                    .font: NSFont.systemFont(ofSize: 8),
                    .foregroundColor: NSColor(calibratedWhite: 0.65, alpha: 1)
                ], in: context)

                let cardY = pageHeight - 200
                let cardHeight: CGFloat = 58
                let cardGap: CGFloat = 12
                let cardWidth = (pageWidth - margin * 2 - cardGap * 2) / 3
                drawSummaryCard(title: AppLocalization.string("ОБЩЕЕ ВРЕМЯ"), value: durationString(totalDuration), x: margin, y: cardY, width: cardWidth, height: cardHeight, accentColor: .systemRed, in: context)
                drawSummaryCard(title: AppLocalization.string("ПРОЕКТОВ"), value: "\(reports.count)", x: margin + cardWidth + cardGap, y: cardY, width: cardWidth, height: cardHeight, accentColor: .systemRed, in: context)
                drawSummaryCard(title: AppLocalization.string("ЗАПИСЕЙ"), value: "\(totalEntries)", x: margin + (cardWidth + cardGap) * 2, y: cardY, width: cardWidth, height: cardHeight, accentColor: .systemRed, in: context)
            } else {
                drawText(AppLocalization.string("ОБЩАЯ СВОДКА ПО ПРОЕКТАМ"), at: CGPoint(x: margin, y: pageHeight - 48), attributes: [
                    .font: NSFont.systemFont(ofSize: 10, weight: .bold),
                    .foregroundColor: NSColor.white
                ], in: context)
                drawText(AppLocalization.string("Продолжение"), at: CGPoint(x: margin, y: pageHeight - 64), attributes: subtitleAttributes, in: context)
            }

            var y: CGFloat = isFirst ? pageHeight - 235 : pageHeight - 105
            drawText(AppLocalization.string("КЛИЕНТ / ПРОЕКТ"), at: CGPoint(x: margin, y: y), attributes: sectionAttributes, in: context)
            drawText(AppLocalization.string("ВРЕМЯ"), at: CGPoint(x: 390, y: y), attributes: sectionAttributes, in: context)
            drawText(AppLocalization.string("СТОИМОСТЬ"), at: CGPoint(x: 465, y: y), attributes: sectionAttributes, in: context)
            y -= 13
            drawLine(from: CGPoint(x: margin, y: y), to: CGPoint(x: pageWidth - margin, y: y), color: NSColor(calibratedWhite: 0.82, alpha: 1), width: 0.8, in: context)
            y -= 21

            for row in pageRows[pageIndex] {
                // Эталонная геометрия: маркер занимает всю высоту двухстрочной строки.
                let rowCenterY = y - 0.5
                drawCenteredVerticalMarker(
                    color: row.color,
                    x: margin,
                    centerY: rowCenterY,
                    width: 3,
                    height: 23,
                    in: context
                )
                drawText(String(row.clientName.prefix(35)), at: CGPoint(x: margin + 13, y: y), attributes: [
                    .font: NSFont.systemFont(ofSize: 8, weight: .medium),
                    .foregroundColor: NSColor(calibratedWhite: 0.42, alpha: 1)
                ], in: context)
                drawText(String(row.projectName.prefix(48)), at: CGPoint(x: margin + 13, y: y - 11), attributes: bodyAttributes, in: context)
                drawVerticallyCenteredText(
                    durationString(row.duration),
                    x: 390,
                    centerY: rowCenterY,
                    attributes: bodyAttributes,
                    in: context
                )
                drawVerticallyCenteredText(
                    currency(row.amount, suffix: row.currency),
                    x: 465,
                    centerY: rowCenterY,
                    attributes: bodyAttributes,
                    in: context
                )
                y -= 31
            }

            if pageIndex == pageCount - 1 {
                y -= 3
                drawLine(from: CGPoint(x: margin, y: y), to: CGPoint(x: pageWidth - margin, y: y), color: NSColor.systemRed.withAlphaComponent(0.65), width: 1.2, in: context)
                y -= 22

                let totalLabelAttributes: [NSAttributedString.Key: Any] = [
                    .font: NSFont.systemFont(ofSize: 7, weight: .medium),
                    .foregroundColor: NSColor(calibratedWhite: 0.48, alpha: 1)
                ]
                let tableRightEdge = pageWidth - margin
                drawRightAlignedText(AppLocalization.string("ОБЩАЯ СТОИМОСТЬ"), rightEdge: tableRightEdge, y: y, attributes: totalLabelAttributes, in: context)
                let valueY = y - 29
                let sortedCurrencies = totalsByCurrency.keys.sorted()
                for (index, suffix) in sortedCurrencies.enumerated() {
                    let amountY = valueY - CGFloat(index) * 27
                    let amountAttributes: [NSAttributedString.Key: Any] = [
                        .font: NSFont.systemFont(ofSize: sortedCurrencies.count > 1 ? 17 : 21, weight: .regular),
                        .foregroundColor: NSColor(calibratedWhite: 0.12, alpha: 1)
                    ]
                    drawRightAlignedText(currency(totalsByCurrency[suffix] ?? 0, suffix: suffix), rightEdge: tableRightEdge, y: amountY, attributes: amountAttributes, in: context)
                }
            }

            drawFooter(page: pageIndex + 1, totalPages: pageCount, in: context)
            context.endPage()
        }

        context.closePDF()
        return data as Data
    }

    // MARK: - Unified Multi-Project Export

    static func makeUnifiedReportPDF(
        reports: [(task: WorkTask, entries: [TimeEntry])],
        clients: [Client],
        periodTitle: String,
        clientTitle: String,
        paymentTitle: String
    ) -> Data {
        let normalizedReports = reports.filter { !$0.entries.isEmpty }
        guard !normalizedReports.isEmpty else { return Data() }

        let allEntries = normalizedReports.flatMap(\.entries)
        let projectKeys = Set(normalizedReports.map { report in
            report.task.id?.uuidString ?? "\(report.task.client?.name ?? "Без клиента")|\(report.task.name)"
        })
        let clientKeys = Set(allEntries.map { entry -> String in
            if let id = entry.task?.client?.id { return id.uuidString }
            if let client = clients.first(where: { $0.name == entry.clientName }), let id = client.id {
                return id.uuidString
            }
            return entry.clientName
        })
        let needsSummary = projectKeys.count > 1 || clientKeys.count > 1

        let detailData = makeHistoryPDF(
            entries: allEntries,
            clients: clients,
            tasks: normalizedReports.map(\.task),
            task: nil,
            periodTitle: periodTitle,
            clientTitle: clientTitle,
            paymentTitle: paymentTitle
        )
        guard let detailPDF = PDFDocument(data: detailData) else { return Data() }
        guard needsSummary else { return detailPDF.dataRepresentation() ?? Data() }

        let summaryData = makeCombinedSummaryPDF(reports: normalizedReports)
        guard let summaryPDF = PDFDocument(data: summaryData) else { return Data() }

        let combined = PDFDocument()
        for source in [summaryPDF, detailPDF] {
            for index in 0..<source.pageCount {
                guard let page = source.page(at: index),
                      let copiedPage = page.copy() as? PDFPage else { continue }
                combined.insert(copiedPage, at: combined.pageCount)
            }
        }
        return combined.dataRepresentation() ?? Data()
    }

    // MARK: - Filtered History PDF

    static func makeHistoryPDF(
        entries: [TimeEntry],
        clients: [Client],
        tasks: [WorkTask] = [],
        task: WorkTask?,
        periodTitle: String,
        clientTitle: String,
        paymentTitle: String
    ) -> Data {
        let sortedEntries = entries.sorted { $0.startDate > $1.startDate }
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data) else { return Data() }
        var mediaBox = CGRect(x: 0, y: 0, width: pageWidth, height: pageHeight)
        guard let context = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else { return Data() }

        func clientForEntry(_ entry: TimeEntry) -> Client? {
            if let linked = entry.task?.client { return linked }
            return clients.first { $0.name == entry.clientName }
        }
        func suffixForEntry(_ entry: TimeEntry) -> String {
            clientForEntry(entry)?.currencySuffix ?? "₽"
        }

        var totalsByCurrency: [String: Double] = [:]
        for entry in sortedEntries {
            let suffix = suffixForEntry(entry)
            totalsByCurrency[suffix, default: 0] += entry.cost
        }
        let totalText = totalsByCurrency.keys.sorted().map { suffix in
            currency(totalsByCurrency[suffix] ?? 0, suffix: suffix)
        }.joined(separator: "  ·  ")

        let totalDuration = sortedEntries.reduce(0.0) { $0 + $1.duration }
        let hours = Int(totalDuration) / 3600
        let minutes = (Int(totalDuration) % 3600) / 60
        let durationText = AppLocalization.format("%d ч %d мин", hours, minutes)

        // The filtered-history report uses the application's brand red,
        // independent of individual client colors.
        let accentColor = NSColor.systemRed

        // Build a hierarchical report: client → project → time entries.
        // Group order follows the newest activity, while entries remain newest first.
        struct ClientGroup {
            let key: String
            let name: String
            let client: Client?
            var entriesByProject: [String: [TimeEntry]]
            var latestDate: Date
        }

        func projectKey(for entry: TimeEntry) -> String {
            if let task = entry.task {
                return "task:\(task.persistentModelID)"
            }
            return "legacy:\(entry.taskName)"
        }

        var groupsByKey: [String: ClientGroup] = [:]
        for entry in sortedEntries {
            let client = clientForEntry(entry)
            let key = client?.id?.uuidString ?? "name:\(entry.clientName)"
            let clientName = client?.name ?? entry.clientName
            let projectKey = projectKey(for: entry)
            if var group = groupsByKey[key] {
                group.entriesByProject[projectKey, default: []].append(entry)
                group.latestDate = max(group.latestDate, entry.startDate)
                groupsByKey[key] = group
            } else {
                groupsByKey[key] = ClientGroup(
                    key: key,
                    name: clientName,
                    client: client,
                    entriesByProject: [projectKey: [entry]],
                    latestDate: entry.startDate
                )
            }
        }

        let orderedGroups = groupsByKey.values.sorted { $0.latestDate > $1.latestDate }
        var blocks: [HistoryReportBlock] = []
        var rowIndex = 0

        for group in orderedGroups {
            let clientColor: NSColor
            if let client = group.client {
                clientColor = NSColor(ClientColorStore.shared.color(for: client))
                    .usingColorSpace(.deviceRGB) ?? NSColor.systemGray
            } else {
                clientColor = NSColor.systemGray
            }

            blocks.append(.clientGap)
            blocks.append(.client(name: group.name, color: clientColor))
            let orderedProjects = group.entriesByProject.keys.sorted { first, second in
                let firstDate = group.entriesByProject[first]?.map(\.startDate).max() ?? .distantPast
                let secondDate = group.entriesByProject[second]?.map(\.startDate).max() ?? .distantPast
                return firstDate > secondDate
            }

            var clientDuration: TimeInterval = 0
            var clientTotals: [String: Double] = [:]
            for projectKey in orderedProjects {
                let projectEntries = (group.entriesByProject[projectKey] ?? []).sorted { $0.startDate > $1.startDate }
                let representativeEntry = projectEntries.first
                let projectName = representativeEntry?.task?.name ?? representativeEntry?.taskName ?? projectKey
                let matchingTask = representativeEntry?.task ?? tasks.first(where: {
                    $0.name == projectName && ($0.client?.name ?? AppLocalization.string("Без клиента")) == group.name
                })
                let projectRate = matchingTask?.hourlyRate ?? 0
                let projectCurrency = matchingTask?.client?.currencySuffix ?? group.client?.currencySuffix ?? "₽"
                let rateText = AppLocalization.format("%@/ч", currency(projectRate, suffix: projectCurrency))
                blocks.append(.project(name: projectName, rate: rateText))
                for entry in projectEntries {
                    let layout = makeEntryLayout(entry: entry, index: rowIndex)
                    blocks.append(.entry(layout, color: clientColor))
                    rowIndex += 1
                    clientDuration += entry.duration
                    let suffix = suffixForEntry(entry)
                    clientTotals[suffix, default: 0] += entry.cost
                }
            }

            let totalHours = Int(clientDuration) / 3600
            let totalMinutes = (Int(clientDuration) % 3600) / 60
            let clientAmount = clientTotals.keys.sorted().map { suffix in
                currency(clientTotals[suffix] ?? 0, suffix: suffix)
            }.joined(separator: "  ·  ")
            blocks.append(.clientTotal(
                name: group.name,
                duration: AppLocalization.format("%d ч %d мин", totalHours, totalMinutes),
                amount: clientAmount.isEmpty ? "—" : clientAmount
            ))
        }

        let firstRowsY = pageHeight - 285
        let nextRowsY = pageHeight - 130
        let firstPageCapacity = firstRowsY - bottomMargin
        let nextPageCapacity = nextRowsY - bottomMargin

        var pages: [[HistoryReportBlock]] = []
        var currentPage: [HistoryReportBlock] = []
        var availableHeight = firstPageCapacity
        var activeClient: (name: String, color: NSColor)?
        var activeProject: (name: String, rate: String)?

        func startNextPage(repeatingClient: Bool, repeatingProject: Bool) {
            if !currentPage.isEmpty {
                pages.append(currentPage)
            }
            currentPage = []
            availableHeight = nextPageCapacity

            // Keep the hierarchy visible when a long client/project continues
            // on another page. These repeated headings consume the same height
            // that the renderer uses below.
            if repeatingClient, let client = activeClient {
                currentPage.append(.client(name: client.name, color: client.color))
                availableHeight -= HistoryReportBlock.client(name: client.name, color: client.color).height
            }
            if repeatingProject, let project = activeProject {
                currentPage.append(.project(name: project.name, rate: project.rate))
                availableHeight -= HistoryReportBlock.project(name: project.name, rate: project.rate).height
            }
        }

        for block in blocks {
            // Heights here must match the renderer's actual cursor movement.
            // In particular, a client heading consumes 24 pt, not the former
            // 29 pt estimate. Reserve enough room for the first child row so
            // headings are not stranded at the bottom of a page.
            let requiredHeight: CGFloat
            switch block {
            case .client:
                requiredHeight = HistoryReportBlock.client(name: "", color: .clear).height
                    + HistoryReportBlock.project(name: "", rate: "").height + 24
            case .project:
                requiredHeight = HistoryReportBlock.project(name: "", rate: "").height + 24
            default:
                requiredHeight = block.height
            }

            if requiredHeight > availableHeight, !currentPage.isEmpty {
                switch block {
                case .client:
                    startNextPage(repeatingClient: false, repeatingProject: false)
                case .project:
                    startNextPage(repeatingClient: true, repeatingProject: false)
                case .entry:
                    startNextPage(repeatingClient: true, repeatingProject: true)
                case .clientTotal:
                    startNextPage(repeatingClient: true, repeatingProject: false)
                case .clientGap:
                    startNextPage(repeatingClient: false, repeatingProject: false)
                }
            }

            // A pathological long comment can make a single row taller than
            // the remaining page. Move it intact to a fresh page rather than
            // letting it push the following rows into a misleading overflow.
            if block.height > availableHeight, !currentPage.isEmpty {
                startNextPage(repeatingClient: true, repeatingProject: true)
            }

            currentPage.append(block)
            availableHeight -= block.height

            switch block {
            case .clientGap:
                break
            case .client(let name, let color):
                activeClient = (name, color)
                activeProject = nil
            case .project(let name, let rate):
                activeProject = (name, rate)
            case .entry, .clientTotal:
                break
            }
        }

        if !currentPage.isEmpty { pages.append(currentPage) }
        if pages.isEmpty { pages.append([]) }

        for pageIndex in pages.indices {
            context.beginPage(mediaBox: &mediaBox)
            context.setFillColor(NSColor.white.cgColor)
            context.fill(CGRect(x: 0, y: 0, width: pageWidth, height: pageHeight))

            if pageIndex == 0 {
                drawHistoryHeader(
                    title: task?.name ?? AppLocalization.string("История рабочего времени"),
                    periodTitle: workPeriodText(for: sortedEntries, fallback: periodTitle),
                    clientTitle: clientTitle,
                    paymentTitle: paymentTitle,
                    durationText: durationText,
                    entryCount: sortedEntries.count,
                    totalText: totalText.isEmpty ? "—" : totalText,
                    accentColor: accentColor,
                    in: context
                )
            }

            let headerY = pageIndex == 0 ? pageHeight - 260 : pageHeight - 95
            drawTableHeader(at: headerY, in: context)
            var currentY = pageIndex == 0 ? firstRowsY : nextRowsY

            if pages[pageIndex].isEmpty {
                drawText(AppLocalization.string("Записей за выбранный период нет"), at: CGPoint(x: margin, y: currentY - 4), attributes: bodyAttributes, in: context)
            } else {
                for block in pages[pageIndex] {
                    switch block {
                    case .clientGap:
                        currentY -= HistoryReportBlock.clientGap.height

                    case .client(let name, let color):
                        currentY -= 5
                        // Small client marker shares the same left axis as the table rows.
                        drawCenteredVerticalMarker(
                            color: color,
                            x: 36,
                            centerY: currentY,
                            width: 3,
                            height: 18,
                            in: context
                        )
                        drawVerticallyCenteredText(name, x: 50, centerY: currentY, attributes: [
                            .font: NSFont.systemFont(ofSize: 10, weight: .bold),
                            .foregroundColor: NSColor(calibratedWhite: 0.12, alpha: 1)
                        ], in: context)
                        currentY -= 19

                    case .project(let name, let rate):
                        // Project name and hourly rate share one heading row.
                        let projectAttributes: [NSAttributedString.Key: Any] = [
                            .font: NSFont.systemFont(ofSize: 8.5, weight: .semibold),
                            .foregroundColor: NSColor(calibratedWhite: 0.38, alpha: 1)
                        ]
                        drawText("\(name.prefix(42))  •  \(rate)", at: CGPoint(x: 50, y: currentY - 2), attributes: projectAttributes, in: context)
                        currentY -= 27

                    case .entry(let layout, let clientColor):
                        drawEntryRow(
                            layout.entry,
                            index: layout.index,
                            y: currentY,
                            accentColor: clientColor,
                            commentLines: layout.commentLines,
                            blockHeight: layout.height,
                            currencySuffix: suffixForEntry(layout.entry),
                            in: context
                        )
                        currentY -= layout.height

                    case .clientTotal(let name, let duration, let amount):
                        currentY -= 5
                        drawLine(
                            from: CGPoint(x: 50, y: currentY),
                            to: CGPoint(x: pageWidth - margin, y: currentY),
                            color: NSColor(calibratedWhite: 0.84, alpha: 1),
                            width: 0.7,
                            in: context
                        )
                        // Naming the client in the subtotal makes it unambiguous even across a page break.
                        let subtotalCenterY = currentY - 12
                        drawVerticallyCenteredText(AppLocalization.format("ИТОГО · %@", name), x: 50, centerY: subtotalCenterY, attributes: [
                            .font: NSFont.systemFont(ofSize: 8, weight: .bold),
                            .foregroundColor: NSColor(calibratedWhite: 0.28, alpha: 1)
                        ], in: context)
                        drawVerticallyCenteredText(duration, x: 370, centerY: subtotalCenterY, attributes: [
                            .font: NSFont.systemFont(ofSize: 8, weight: .bold),
                            .foregroundColor: NSColor(calibratedWhite: 0.18, alpha: 1)
                        ], in: context)
                        drawVerticallyCenteredText(amount, x: 460, centerY: subtotalCenterY, attributes: [
                            .font: NSFont.systemFont(ofSize: 8, weight: .bold),
                            .foregroundColor: NSColor(calibratedWhite: 0.18, alpha: 1)
                        ], in: context)
                        currentY -= 31
                    }
                }
            }
            drawFooter(page: pageIndex + 1, totalPages: pages.count, in: context)
            context.endPage()
        }
        context.closePDF()
        return data as Data
    }

    private static func drawBrandWordmark(at point: CGPoint, in context: CGContext) {
        let font = NSFont.systemFont(ofSize: 25, weight: .semibold)
        let whiteAttributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor.white
        ]
        let redAttributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor.systemRed
        ]

        func width(of text: String, attributes: [NSAttributedString.Key: Any]) -> CGFloat {
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
            return CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        }

        drawText("se", at: point, attributes: whiteAttributes, in: context)
        let colonX = point.x + width(of: "se", attributes: whiteAttributes)
        drawText(":", at: CGPoint(x: colonX, y: point.y), attributes: redAttributes, in: context)
        let suffixX = colonX + width(of: ":", attributes: redAttributes)
        drawText("cu tracker", at: CGPoint(x: suffixX, y: point.y), attributes: whiteAttributes, in: context)
    }

    private static func drawHistoryHeader(
        title: String,
        periodTitle: String,
        clientTitle: String,
        paymentTitle: String,
        durationText: String,
        entryCount: Int,
        totalText: String,
        accentColor: NSColor,
        in context: CGContext
    ) {
        context.setFillColor(NSColor(calibratedRed: 0.105, green: 0.12, blue: 0.15, alpha: 1).cgColor)
        context.fill(CGRect(x: 0, y: pageHeight - 125, width: pageWidth, height: 125))
        context.setFillColor(accentColor.cgColor)
        context.fill(CGRect(x: 0, y: pageHeight - 125, width: 6, height: 125))

        drawBrandWordmark(at: CGPoint(x: margin, y: pageHeight - 56), in: context)
        drawText(AppLocalization.string("Подробная детализация выполненных работ"), at: CGPoint(x: margin, y: pageHeight - 79), attributes: subtitleAttributes, in: context)
        drawText(AppLocalization.format("Период работ: %@", periodTitle), at: CGPoint(x: margin, y: pageHeight - 102), attributes: [
            .font: NSFont.systemFont(ofSize: 8),
            .foregroundColor: NSColor(calibratedWhite: 0.62, alpha: 1)
        ], in: context)

        let cardY = pageHeight - 200
        let cardHeight: CGFloat = 64
        let cardGap: CGFloat = 12
        let cardWidth = (pageWidth - margin * 2 - cardGap * 2) / 3
        drawSummaryCard(title: AppLocalization.string("ОБЩЕЕ ВРЕМЯ"), value: durationText, x: margin, y: cardY, width: cardWidth, height: cardHeight, accentColor: accentColor, in: context)
        drawSummaryCard(title: AppLocalization.string("ЗАПИСЕЙ"), value: "\(entryCount)", x: margin + cardWidth + cardGap, y: cardY, width: cardWidth, height: cardHeight, accentColor: accentColor, in: context)
        drawSummaryCard(title: AppLocalization.string("ИТОГО"), value: totalText, x: margin + (cardWidth + cardGap) * 2, y: cardY, width: cardWidth, height: cardHeight, accentColor: accentColor, in: context)
    }

    // MARK: - Summary Card

    private static func drawSummaryCard(
        title: String,
        value: String,
        x: CGFloat,
        y: CGFloat,
        width: CGFloat,
        height: CGFloat,
        accentColor: NSColor,
        in context: CGContext
    ) {

        drawRoundedRect(
            CGRect(
                x: x,
                y: y,
                width: width,
                height: height
            ),
            radius: 9,
            color: NSColor(
                calibratedWhite: 0.955,
                alpha: 1
            ),
            in: context
        )

        context.setFillColor(
            accentColor.cgColor
        )

        context.fill(
            CGRect(
                x: x,
                y: y,
                width: 3,
                height: height
            )
        )

        drawText(
            title,
            at: CGPoint(
                x: x + 13,
                y: y + height - 19
            ),
            attributes: sectionAttributes,
            in: context
        )

        drawText(
            value,
            at: CGPoint(
                x: x + 13,
                y: y + 18
            ),
            attributes: [
                .font: NSFont.systemFont(
                    ofSize: 15,
                    weight: .semibold
                ),
                .foregroundColor: NSColor(
                    calibratedWhite: 0.12,
                    alpha: 1
                )
            ],
            in: context
        )
    }

    // MARK: - Table Header

    private static func drawTableHeader(
        at y: CGFloat,
        in context: CGContext
    ) {

        drawText(
            AppLocalization.string("ДАТА"),
            at: CGPoint(
                x: 50,
                y: y
            ),
            attributes: sectionAttributes,
            in: context
        )

        drawText(
            AppLocalization.string("НАЧАЛО"),
            at: CGPoint(
                x: 190,
                y: y
            ),
            attributes: sectionAttributes,
            in: context
        )

        drawText(
            AppLocalization.string("КОНЕЦ"),
            at: CGPoint(
                x: 280,
                y: y
            ),
            attributes: sectionAttributes,
            in: context
        )

        drawText(
            AppLocalization.string("ВРЕМЯ"),
            at: CGPoint(
                x: 370,
                y: y
            ),
            attributes: sectionAttributes,
            in: context
        )

        drawText(
            AppLocalization.string("СУММА"),
            at: CGPoint(
                x: 460,
                y: y
            ),
            attributes: sectionAttributes,
            in: context
        )

        drawLine(
            from: CGPoint(
                x: margin,
                y: y - 12
            ),
            to: CGPoint(
                x: pageWidth - margin,
                y: y - 12
            ),
            color: NSColor(
                calibratedWhite: 0.82,
                alpha: 1
            ),
            width: 0.8,
            in: context
        )
    }

    // MARK: - Entry Row

    private static func drawEntryRow(
        _ entry: TimeEntry,
        index: Int,
        y: CGFloat,
        accentColor: NSColor,
        commentLines: [CTLine],
        blockHeight: CGFloat,
        currencySuffix: String? = nil,
        in context: CGContext
    ) {

        let rowRect = CGRect(
            x: 32,
            y: y + 14 - blockHeight,
            width: pageWidth - 64,
            height: blockHeight - 2
        )

        // The alternating grey row fill made the report feel striped and
        // visually disconnected from the clean summary page. Keep rows white.
        // The marker follows the complete row block, including wrapped comments.
        // Center the complete content group (main values + wrapped comment)
        // inside the row. The main values sit above the comment block; their
        // shared center is offset by half the comment height. The marker stays
        // centered on the full container and spans its complete content height.
        let commentBlockHeight = commentLines.isEmpty
            ? CGFloat(0)
            : 6 + CGFloat(commentLines.count) * 11 + 3
        let contentCenterY = rowRect.midY + commentBlockHeight / 2
        let markerHeight = max(CGFloat(18), rowRect.height - 4)
        drawCenteredVerticalMarker(
            color: accentColor,
            x: 36,
            centerY: rowRect.midY,
            width: 3,
            height: markerHeight,
            in: context
        )

        let dateFormatter = makeDateFormatter()
        let timeFormatter = makeTimeFormatter()

        // Date

        drawVerticallyCenteredText(
            dateFormatter.string(from: entry.startDate),
            x: 50,
            centerY: contentCenterY,
            attributes: bodyAttributes,
            in: context
        )

        // Start time

        drawVerticallyCenteredText(
            timeFormatter.string(from: entry.startDate),
            x: 190,
            centerY: contentCenterY,
            attributes: bodyAttributes,
            in: context
        )

        // End time

        drawVerticallyCenteredText(
            timeFormatter.string(from: entry.endDate),
            x: 280,
            centerY: contentCenterY,
            attributes: bodyAttributes,
            in: context
        )

        // Duration

        drawVerticallyCenteredText(
            entry.formattedDuration,
            x: 370,
            centerY: contentCenterY,
            attributes: bodyAttributes,
            in: context
        )

        // Cost

        drawVerticallyCenteredText(
            currency(entry.cost, suffix: currencySuffix ?? entry.task?.client?.currencySuffix ?? "₽"),
            x: 460,
            centerY: contentCenterY,
            attributes: bodyAttributes,
            in: context
        )

        // Comment

        for (lineIndex, line) in commentLines.enumerated() {

            context.saveGState()

            context.textMatrix = .identity

            context.textPosition = CGPoint(
                x: 50,
                y: contentCenterY - 18 - CGFloat(lineIndex) * 11
            )

            CTLineDraw(line, context)

            context.restoreGState()
        }
    }

    // MARK: - Footer

    private static func drawFooter(
        page: Int,
        totalPages: Int,
        in context: CGContext
    ) {

        drawLine(
            from: CGPoint(
                x: margin,
                y: 43
            ),
            to: CGPoint(
                x: pageWidth - margin,
                y: 43
            ),
            color: NSColor(
                calibratedWhite: 0.87,
                alpha: 1
            ),
            width: 0.7,
            in: context
        )

        drawText(
            AppLocalization.string("se:cu tracker • Отчёт о рабочем времени"),
            at: CGPoint(
                x: margin,
                y: 27
            ),
            attributes: footerAttributes,
            in: context
        )

        drawText(
            "\(page) / \(totalPages)",
            at: CGPoint(
                x: pageWidth - margin - 30,
                y: 27
            ),
            attributes: footerAttributes,
            in: context
        )
    }
}


struct ControlClickSelectionMonitor: NSViewRepresentable {
    let onControlClick: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onControlClick: onControlClick)
    }

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        context.coordinator.hostView = view
        DispatchQueue.main.async { context.coordinator.installIfNeeded() }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.hostView = nsView
        context.coordinator.onControlClick = onControlClick
        DispatchQueue.main.async { context.coordinator.installIfNeeded() }
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.removeMonitor()
    }

    final class Coordinator {
        var onControlClick: () -> Void
        weak var hostView: NSView?
        private weak var monitoredWindow: NSWindow?
        private var monitor: Any?

        init(onControlClick: @escaping () -> Void) {
            self.onControlClick = onControlClick
        }

        func installIfNeeded() {
            guard let view = hostView, let window = view.window else { return }
            guard monitoredWindow !== window || monitor == nil else { return }
            removeMonitor()
            monitoredWindow = window

            monitor = NSEvent.addLocalMonitorForEvents(matching: .rightMouseDown) { [weak self] event in
                guard let self,
                      event.modifierFlags.contains(.control),
                      let view = self.hostView,
                      let viewWindow = view.window,
                      let eventWindow = event.window else {
                    return event
                }

                let screenPoint = eventWindow.convertPoint(toScreen: event.locationInWindow)
                let viewRectInWindow = view.convert(view.bounds, to: nil)
                let viewRectOnScreen = viewWindow.convertToScreen(viewRectInWindow)

                guard viewRectOnScreen.contains(screenPoint) else { return event }

                DispatchQueue.main.async {
                    self.onControlClick()
                }
                return nil
            }
        }

        func removeMonitor() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
            monitoredWindow = nil
        }

        deinit {
            removeMonitor()
        }
    }
}


private struct WindowTitleHider: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = WindowTitleHiderView()
        return view
    }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

private final class WindowTitleHiderView: NSView {
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        DispatchQueue.main.async { [weak self] in
            self?.window?.title = ""
        }
    }
}
