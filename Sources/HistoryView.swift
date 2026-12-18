
import SwiftUI
import SwiftData
import AppKit
import PDFKit
import UniformTypeIdentifiers
import CoreGraphics

struct HistoryView: View {
    @ObservedObject private var localizationSettings = AppSettings.shared

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext

    @Query(sort: \TimeEntry.startDate, order: .reverse)
    private var entries: [TimeEntry]

    @Query(sort: \Client.name)
    private var clients: [Client]

    @Query(sort: \WorkTask.name)
    private var tasks: [WorkTask]

    @State private var period: HistoryPeriod = .today
    @State private var customStartDate = Calendar.current.startOfDay(for: Date())
    @State private var customEndDate = Date()
    @State private var selectedClient: Client?
    @State private var selectedTask: WorkTask?
    @State private var paymentFilter: HistoryPaymentFilter = .all
    @State private var showingStartCalendar = false
    @State private var showingEndCalendar = false
    private let openedFromProject: Bool
    @State private var showingNewEntry = false
    @State private var editingEntry: TimeEntry?
    @State private var entryToDelete: TimeEntry?
    @State private var showingDeleteConfirmation = false
    @State private var selectedEntryIDs: Set<PersistentIdentifier> = []
    @State private var showingBulkDeleteConfirmation = false
    @State private var exportError = ""
    @State private var showingExportError = false
    @State private var csvDocument: CSVFileDocument?
    @State private var pdfDocument: PDFFileDocument?
    @State private var showingCSVExporter = false
    @State private var showingPDFExporter = false

    private var russianLocale: Locale { AppLocalization.locale }

    init(
        project: WorkTask? = nil,
        initialEntries: [TimeEntry] = []
    ) {
        openedFromProject = project != nil
        _selectedTask = State(initialValue: project)
        _selectedClient = State(initialValue: project?.client)

        // История проекта открывается за всё время. Клиент и проект уже выбраны
        // выше, поэтому ограничивать даты первой/последней записью не нужно:
        // новые записи с любой датой должны сразу попадать в список.
        _period = State(initialValue: .all)
        _customStartDate = State(initialValue: Calendar.current.startOfDay(for: Date()))
        _customEndDate = State(initialValue: Date())
    }

    private var filteredEntries: [TimeEntry] {
        entries.filter { entry in
            guard entry.startDate >= periodStart,
                  entry.startDate < periodEnd else {
                return false
            }

            if let selectedClient {
                let isCurrentProjectClient = selectedTask?.client?.persistentModelID
                    == selectedClient.persistentModelID
                if !isCurrentProjectClient && entry.clientName != selectedClient.name {
                    return false
                }
            }

            if let selectedTask {
                if let linkedTask = entry.task {
                    guard linkedTask.persistentModelID == selectedTask.persistentModelID else {
                        return false
                    }
                } else {
                    guard entry.taskName == selectedTask.name else {
                        return false
                    }
                }
            }

            let entryIsPaid = isEntryPaid(entry)
            switch paymentFilter {
            case .all:
                break
            case .paid:
                guard entryIsPaid else { return false }
            case .unpaid:
                guard !entryIsPaid else { return false }
            }

            return true
        }
    }

    private func isEntryPaid(_ entry: TimeEntry) -> Bool {
        if let linkedTask = entry.task {
            return linkedTask.isPaid
        }
        return tasks.first(where: {
            $0.name == entry.taskName && ($0.client?.name ?? "") == entry.clientName
        })?.isPaid ?? false
    }

    private var groupedEntries: [(Date, [TimeEntry])] {
        let grouped = Dictionary(grouping: filteredEntries) { entry in
            Calendar.current.startOfDay(for: entry.startDate)
        }

        return grouped.sorted { $0.key > $1.key }
    }

    private var totalDuration: TimeInterval {
        filteredEntries.reduce(0) { $0 + $1.duration }
    }

    private var totalCost: Double {
        filteredEntries.reduce(0) { $0 + $1.cost }
    }

    private var selectedEntries: [TimeEntry] {
        entries.filter {
            selectedEntryIDs.contains($0.persistentModelID)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            filters
            Divider()
            summary
            Divider()
            content
        }
        .frame(minWidth: 850, minHeight: 600)
                .environment(\.locale, russianLocale)
        .sheet(isPresented: $showingNewEntry) {
            EditTimeEntryView(
                entry: nil,
                clients: clients,
                tasks: tasks,
                initialTask: openedFromProject ? selectedTask : nil
            )
        }
        .sheet(item: $editingEntry) { entry in
            EditTimeEntryView(
                entry: entry,
                clients: clients,
                tasks: tasks
            )
        }
        .confirmationDialog(
            AppLocalization.string("Удалить запись?"),
            isPresented: $showingDeleteConfirmation,
            presenting: entryToDelete
        ) { entry in
            Button(AppLocalization.string("Удалить"), role: .destructive) {
                deleteEntry(entry)
            }

            Button(AppLocalization.string("Отмена"), role: .cancel) {}
        } message: { entry in
            Text(AppLocalization.format("Запись «%@» будет удалена.", entry.taskName))
        }
        .confirmationDialog(
            AppLocalization.string("Удалить выбранные записи?"),
            isPresented: $showingBulkDeleteConfirmation
        ) {
            Button(
                AppLocalization.format("Удалить %d записей", selectedEntryIDs.count),
                role: .destructive
            ) {
                deleteSelectedEntries()
            }

            Button(AppLocalization.string("Отмена"), role: .cancel) {}
        } message: {
            Text(AppLocalization.format("Будет удалено записей: %d.", selectedEntryIDs.count))
        }
        .alert(AppLocalization.string("Ошибка экспорта"), isPresented: $showingExportError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(AppLocalization.string(exportError))
        }
        .onChange(of: localizationSettings.language) { _, _ in
            exportError = ""
            showingExportError = false
        }
        .fileExporter(
            isPresented: $showingCSVExporter,
            document: csvDocument,
            contentType: .commaSeparatedText,
            defaultFilename: "time-tracker.csv"
        ) { result in
            switch result {
            case .success:
                break
            case .failure(let error):
                showExportError(error)
            }
        }
        .fileExporter(
            isPresented: $showingPDFExporter,
            document: pdfDocument,
            contentType: .pdf,
            defaultFilename: "time-tracker.pdf"
        ) { result in
            switch result {
            case .success:
                break
            case .failure(let error):
                showExportError(error)
            }
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text(AppLocalization.string(openedFromProject ? AppLocalization.string("История проекта") : AppLocalization.string("История")))
                    .font(.title2.weight(.semibold))

                Text(selectedTask?.name ?? AppLocalization.string("Учёт рабочего времени"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if !selectedEntryIDs.isEmpty {
                Button {
                    showingBulkDeleteConfirmation = true
                } label: {
                    Label(
                        AppLocalization.format("Удалить (%d)", selectedEntryIDs.count),
                        systemImage: "trash"
                    )
                }
                .buttonStyle(.bordered)
                .tint(.red)
            }

            Menu {
                Button {
                    exportCSV()
                } label: {
                    Label(AppLocalization.string("Экспорт CSV"), systemImage: "tablecells")
                }

                Button {
                    exportPDF()
                } label: {
                    Label(AppLocalization.string("Экспорт PDF"), systemImage: "arrow.down.doc")
                }
            } label: {
                Label(AppLocalization.string("Экспорт"), systemImage: "arrow.down.doc")
            }
            .buttonStyle(.borderedProminent)
            .tint(.accentColor)

            Button {
                showingNewEntry = true
            } label: {
                Label(AppLocalization.string("Добавить запись"), systemImage: "plus")
            }
            .buttonStyle(.bordered)

            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(.borderless)
        }
        .padding(16)
    }

    // MARK: - Filters

    private var filters: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 16) {
                Picker(AppLocalization.string("Клиент"), selection: $selectedClient) {
                    Text(AppLocalization.string("Все клиенты")).tag(nil as Client?)
                    ForEach(clients) { client in
                        Text(client.name).tag(Optional(client))
                    }
                }
                .frame(width: 190)

                Picker(AppLocalization.string("Проект"), selection: $selectedTask) {
                    Text(AppLocalization.string("Все проекты")).tag(nil as WorkTask?)
                    ForEach(tasks) { task in
                        Text(task.name).tag(Optional(task))
                    }
                }
                .frame(width: 220)

                Picker(AppLocalization.string("Оплата"), selection: $paymentFilter) {
                    ForEach(HistoryPaymentFilter.allCases) { filter in
                        Text(filter.title).tag(filter)
                    }
                }
                .frame(width: 145)
                Spacer(minLength: 0)
            }

            HStack(spacing: 14) {
                HStack(spacing: 20) {
                    ForEach(HistoryPeriod.allCases) { item in
                        Button {
                            period = item
                        } label: {
                            HStack(spacing: 7) {
                                Image(systemName: period == item ? "largecircle.fill.circle" : "circle")
                                    .font(.system(size: 13, weight: .regular))
                                Text(item.title)
                                    .font(.system(size: 12))
                            }
                            .foregroundStyle(period == item ? Color.accentColor : Color.primary)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .fixedSize(horizontal: true, vertical: false)

                dateInput(title: AppLocalization.string("С"), date: $customStartDate)
                    .disabled(period != .custom)
                    .popover(isPresented: $showingStartCalendar, arrowEdge: .bottom) {
                    HistoryCalendarPopover(
                        title: AppLocalization.string("Начало периода"),
                        date: $customStartDate,
                        onToday: { customStartDate = Calendar.current.startOfDay(for: Date()) },
                        onDone: { showingStartCalendar = false }
                    )
                }

                dateInput(title: AppLocalization.string("По"), date: $customEndDate)
                    .disabled(period != .custom)
                    .popover(isPresented: $showingEndCalendar, arrowEdge: .bottom) {
                    HistoryCalendarPopover(
                        title: AppLocalization.string("Окончание периода"),
                        date: $customEndDate,
                        onToday: { customEndDate = Calendar.current.startOfDay(for: Date()) },
                        onDone: { showingEndCalendar = false }
                    )
                }
            }
        }
        .controlSize(.regular)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private func dateInput(title: String, date: Binding<Date>) -> some View {
        HStack(spacing: 5) {
            Text(AppLocalization.string(title))
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
            DateTextField(date: date) {
                if title == AppLocalization.string("С") {
                    showingStartCalendar = true
                    showingEndCalendar = false
                } else {
                    showingEndCalendar = true
                    showingStartCalendar = false
                }
            }
            .frame(width: 82, height: 22)
        }
        .padding(.horizontal, 7)
        .frame(height: 26)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.22), lineWidth: 1))
    }

    // MARK: - Summary

    private var summary: some View {
        HStack(spacing: 12) {
            SummaryCard(
                title: AppLocalization.string("Записей"),
                value: "\(filteredEntries.count)",
                icon: "list.bullet"
            )

            SummaryCard(
                title: AppLocalization.string("Время"),
                value: formattedDuration(totalDuration),
                icon: "clock"
            )

            SummaryCard(
                title: AppLocalization.string("Стоимость"),
                value: MoneyFormatting.groupedTotal(entries: filteredEntries, clients: clients),
                icon: "banknote"
            )

            Spacer()
        }
        .padding(16)
    }

    // MARK: - Content

    private var content: some View {
        Group {
            if filteredEntries.isEmpty {
                VStack(spacing: 12) {
                    Spacer()

                    Image(systemName: "clock.badge.questionmark")
                        .font(.system(size: 36))
                        .foregroundStyle(.secondary)

                    Text(AppLocalization.string("Записей нет"))
                        .font(.headline)

                    Text(AppLocalization.string("За выбранный период ничего не найдено."))
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Button(AppLocalization.string("Добавить время")) {
                        showingNewEntry = true
                    }

                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else {
                List(selection: $selectedEntryIDs) {
                    ForEach(groupedEntries, id: \.0) { day, dayEntries in
                        Section {
                            ForEach(dayEntries) { entry in
                                TimeEntryRow(
                                    entry: entry,
                                    client: client(for: entry),
                                    onEdit: {
                                        editingEntry = entry
                                    },
                                    onDelete: {
                                        entryToDelete = entry
                                        showingDeleteConfirmation = true
                                    }
                                )
                                .tag(entry.persistentModelID)
                                .contentShape(Rectangle())
                                .onTapGesture(count: 2) {
                                    editingEntry = entry
                                }
                            }
                        } header: {
                            HStack {
                                Text(formattedDay(day))

                                Spacer()

                                Text(
                                    formattedDuration(
                                        dayEntries.reduce(0) {
                                            $0 + $1.duration
                                        }
                                    )
                                )
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .listStyle(.inset)
            }
        }
    }

    // MARK: - Client

    private func client(for entry: TimeEntry) -> Client? {
        if let client = entry.task?.client {
            return client
        }

        guard !entry.clientName.isEmpty else {
            return nil
        }

        return clients.first {
            $0.name == entry.clientName
        }
    }

    // MARK: - Delete

    private func deleteEntry(_ entry: TimeEntry) {
        let persistentID = entry.persistentModelID

        let entryID = entry.id ?? UUID()
        entry.id = entryID

        modelContext.delete(entry)

        do {
            try modelContext.save()

            // Регистрируем удаление только после успешного
            // сохранения локальной базы.

            SyncService.recordEntryDeletion(entryID)

        } catch {
            print("Ошибка удаления записи: \(error)")
        }

        selectedEntryIDs.remove(persistentID)
    }

    private func deleteSelectedEntries() {
        let entriesToDelete = selectedEntries

        // Сохраняем UUID до удаления объектов из контекста.

        let deletedIDs: [UUID] = entriesToDelete.map { entry in
            let id = entry.id ?? UUID()
            entry.id = id
            return id
        }

        for entry in entriesToDelete {
            modelContext.delete(entry)
        }

        do {
            try modelContext.save()

            // Добавляем все UUID в очередь только после
            // успешного сохранения массового удаления.

            for id in deletedIDs {
                SyncService.recordEntryDeletion(id)
            }

        } catch {
            print("Ошибка удаления выбранных записей: \(error)")
        }

        selectedEntryIDs.removeAll()
    }

    // MARK: - Period

    private var periodStart: Date {
        let calendar = Calendar.current

        switch period {
        case .all:
            return Date.distantPast

        case .today:
            return calendar.startOfDay(for: Date())

        case .week:
            return calendar.date(
                byAdding: .day,
                value: -6,
                to: calendar.startOfDay(for: Date())
            ) ?? Date.distantPast

        case .month:
            return calendar.date(
                from: calendar.dateComponents([.year, .month], from: Date())
            ) ?? Date.distantPast

        case .custom:
            return calendar.startOfDay(for: customStartDate)
        }
    }

    private var periodEnd: Date {
        let calendar = Calendar.current

        switch period {
        case .all:
            return Date.distantFuture

        case .today:
            return calendar.date(
                byAdding: .day,
                value: 1,
                to: calendar.startOfDay(for: Date())
            ) ?? Date.distantFuture

        case .week:
            return calendar.date(
                byAdding: .day,
                value: 1,
                to: Date()
            ) ?? Date.distantFuture

        case .month:
            let startOfMonth = calendar.date(
                from: calendar.dateComponents([.year, .month], from: Date())
            ) ?? Date()

            return calendar.date(
                byAdding: .month,
                value: 1,
                to: startOfMonth
            ) ?? Date.distantFuture

        case .custom:
            return calendar.date(
                byAdding: .day,
                value: 1,
                to: calendar.startOfDay(for: customEndDate)
            ) ?? Date.distantFuture
        }
    }

    // MARK: - CSV Export

    private func exportCSV() {
        let header = AppLocalization.string("Дата;Начало;Конец;Задача;Клиент;Ставка;Длительность;Стоимость;Комментарий\n")

        let rows = filteredEntries.map { entry in
            let date = csvDate(entry.startDate)
            let start = csvTime(entry.startDate)
            let end = csvTime(entry.endDate)
            let task = csvEscape(entry.taskName)
            let client = csvEscape(entry.clientName)
            let rate = String(format: "%.2f", entry.hourlyRate)
            let duration = entry.formattedDuration
            let cost = String(format: "%.2f", entry.cost)
            let note = csvEscape(entry.note)

            return "\(date);\(start);\(end);\(task);\(client);\(rate);\(duration);\(cost);\(note)"
        }
        .joined(separator: "\n")

        let csv = header + rows

        guard let data = csv.data(using: .utf8) else {
            showExportError(
                NSError(
                    domain: "TimeTracker",
                    code: 1,
                    userInfo: [
                        NSLocalizedDescriptionKey:
                            AppLocalization.string("Не удалось подготовить CSV-файл.")
                    ]
                )
            )
            return
        }

        csvDocument = CSVFileDocument(data: data)
        showingCSVExporter = true
    }

    // MARK: - PDF Export

    private func exportPDF() {
        let representedTasks = tasks.filter { task in
            filteredEntries.contains { entry in
                if let linked = entry.task {
                    return linked.persistentModelID == task.persistentModelID
                }
                return entry.taskName == task.name
                    && entry.clientName == (task.client?.name ?? AppLocalization.string("Без клиента"))
            }
        }
        let reports = representedTasks.map { task in
            (task: task, entries: filteredEntries.filter { entry in
                if let linked = entry.task {
                    return linked.persistentModelID == task.persistentModelID
                }
                return entry.taskName == task.name
                    && entry.clientName == (task.client?.name ?? AppLocalization.string("Без клиента"))
            })
        }.filter { !$0.entries.isEmpty }

        let data: Data
        if reports.isEmpty {
            // Preserve a useful empty-history export for filters with no matches.
            data = DashboardReportRenderer.makeHistoryPDF(
                entries: filteredEntries,
                clients: clients,
                task: selectedTask,
                periodTitle: periodTitleForPDF(),
                clientTitle: selectedClient?.name ?? AppLocalization.string("Все клиенты"),
                paymentTitle: paymentFilter.title
            )
        } else {
            data = DashboardReportRenderer.makeUnifiedReportPDF(
                reports: reports,
                clients: clients,
                periodTitle: periodTitleForPDF(),
                clientTitle: selectedClient?.name ?? AppLocalization.string("Все клиенты"),
                paymentTitle: paymentFilter.title
            )
        }

        guard !data.isEmpty,
              let pdf = PDFDocument(data: data),
              pdf.pageCount > 0 else {
            showExportError(
                NSError(
                    domain: "TimeTracker",
                    code: 4,
                    userInfo: [
                        NSLocalizedDescriptionKey: AppLocalization.string("Не удалось сформировать PDF-отчёт по истории.")
                    ]
                )
            )
            return
        }

        pdfDocument = PDFFileDocument(data: data)
        showingPDFExporter = true
    }

    // MARK: - PDF Helpers

    private func periodTitleForPDF() -> String {
        switch period {
        case .all:
            return AppLocalization.string("Всё время")
        case .today:
            return AppLocalization.string("Сегодня")
        case .week:
            return AppLocalization.string("Последние 7 дней")
        case .month:
            return AppLocalization.string("Текущий месяц")
        case .custom:
            return "\(AppLocalization.formatDate(customStartDate)) – \(AppLocalization.formatDate(customEndDate))"
        }
    }

    private func formattedDay(_ date: Date) -> String {
        date.formatted(
            .dateTime
                .locale(russianLocale)
                .weekday(.wide)
                .day()
                .month(.wide)
                .year()
        )
    }

    private func formattedDate(_ date: Date) -> String {
        date.formatted(
            .dateTime
                .locale(russianLocale)
                .day()
                .month()
                .year()
        )
    }

    private func formattedTime(_ date: Date) -> String {
        date.formatted(
            .dateTime
                .locale(russianLocale)
                .hour()
                .minute()
                .second()
        )
    }

    private func formattedDuration(_ duration: TimeInterval) -> String {
        let totalSeconds = Int(duration.rounded())
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let seconds = totalSeconds % 60

        return String(
            format: "%02d:%02d:%02d",
            hours,
            minutes,
            seconds
        )
    }

    private func csvDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = russianLocale
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = .current
        formatter.dateFormat = AppLocalization.languageCode == "en" ? "dd/MM/yyyy" : "dd.MM.yyyy"

        return formatter.string(from: date)
    }

    private func csvTime(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = russianLocale
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = .current
        formatter.dateFormat = "HH:mm:ss"

        return formatter.string(from: date)
    }

    private func csvEscape(_ value: String) -> String {
        let escaped = value.replacingOccurrences(
            of: "\"",
            with: "\"\""
        )

        return "\"\(escaped)\""
    }

    private func showExportError(_ error: Error) {
        exportError = AppLocalization.string(error.localizedDescription)
        showingExportError = true
    }
}

private struct DateTextField: View {
    @ObservedObject private var localizationSettings = AppSettings.shared

    @Binding var date: Date
    let openCalendar: () -> Void
    @State private var text = ""

    private static var formatter: DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = AppLocalization.locale
        formatter.dateFormat = AppLocalization.languageCode == "en" ? "dd/MM/yyyy" : "dd.MM.yyyy"
        return formatter
    }

    var body: some View {
        HStack(spacing: 3) {
            TextField(AppLocalization.string("дд.мм.гггг"), text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 11, weight: .medium, design: .rounded))
                .monospacedDigit()
                .onSubmit(commit)
                .onChange(of: date) { text = Self.formatter.string(from: date) }
                .onChange(of: localizationSettings.language) { _, _ in
                    text = Self.formatter.string(from: date)
                }
                .onAppear { text = Self.formatter.string(from: date) }
            Button(action: openCalendar) {
                Image(systemName: "calendar")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
    }

    private func commit() {
        if let parsed = Self.formatter.date(from: text) {
            date = Calendar.current.startOfDay(for: parsed)
        } else {
            text = Self.formatter.string(from: date)
        }
    }
}

private struct HistoryCalendarPopover: View {
    @ObservedObject private var localizationSettings = AppSettings.shared

    let title: String
    @Binding var date: Date
    let onToday: () -> Void
    let onDone: () -> Void

    var body: some View {
        VStack(alignment: .center, spacing: 6.5) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(AppLocalization.string(title))
                        .font(.headline)
                    Text(date.formatted(.dateTime.locale(AppLocalization.locale).day().month(.wide).year()))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button(action: onDone) {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                        .background(Color.secondary.opacity(0.10), in: Circle())
                }
                .buttonStyle(.plain)
            }

            DatePicker("", selection: $date, displayedComponents: .date)
                .labelsHidden()
                .datePickerStyle(.graphical)
                .environment(\.locale, AppLocalization.locale)
                .frame(width: 286, alignment: .center)
                .padding(.horizontal, 3)

            Divider()

            HStack {
                Button(AppLocalization.string("Сегодня")) {
                    onToday()
                }
                .buttonStyle(.borderless)
                Spacer()
                Button(AppLocalization.string("Готово"), action: onDone)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
            }
        }
        // Единый внешний воздух вокруг заголовка, даты и нижних кнопок.
        // Календарная сетка сохраняет собственные размеры и интервалы.
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .frame(width: 326)
        .background(.regularMaterial)
    }

}

// MARK: - History Period

enum HistoryPeriod: String, CaseIterable, Identifiable {
    case all
    case today
    case week
    case month
    case custom

    var id: String {
        rawValue
    }

    var title: String {
        switch self {
        case .all: return AppLocalization.string("Всё время")
        case .today: return AppLocalization.string("Сегодня")
        case .week: return AppLocalization.string("Неделя")
        case .month: return AppLocalization.string("Месяц")
        case .custom: return AppLocalization.string("Свой период")
        }
    }
}

enum HistoryPaymentFilter: String, CaseIterable, Identifiable {
    case all
    case paid
    case unpaid

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return AppLocalization.string("Все")
        case .paid: return AppLocalization.string("Оплачено")
        case .unpaid: return AppLocalization.string("Не оплачено")
        }
    }
}

// MARK: - Summary Card

struct SummaryCard: View {
    @ObservedObject private var localizationSettings = AppSettings.shared

    let title: String
    let value: String
    let icon: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: icon)
                .foregroundStyle(.secondary)

            Text(AppLocalization.string(title))
                .font(.caption)
                .foregroundStyle(.secondary)

            Text(value)
                .font(.headline)
        }
        .frame(minWidth: 150, alignment: .leading)
        .padding(12)
        .background(
            Color.secondary.opacity(0.07),
            in: RoundedRectangle(cornerRadius: 12)
        )
    }
}

// MARK: - Time Entry Row

struct TimeEntryRow: View {
    @ObservedObject private var localizationSettings = AppSettings.shared

    let entry: TimeEntry
    let client: Client?
    let onEdit: () -> Void
    let onDelete: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    if let client {
                        Circle()
                            .fill(
                                ClientColorStore.shared.color(for: client)
                            )
                            .frame(width: 8, height: 8)
                    }

                    Text(entry.taskName)
                        .font(.body.weight(.medium))
                }

                HStack(spacing: 6) {
                    if !entry.clientName.isEmpty {
                        Text(entry.clientName)
                        Text("•")
                    }

                    Text(
                        "\(formattedTime(entry.startDate)) – \(formattedTime(entry.endDate))"
                    )
                }
                .font(.caption)
                .foregroundStyle(.secondary)

                if !entry.note.isEmpty {
                    Text(entry.note)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }

            Spacer()

            VStack(alignment: .trailing, spacing: 4) {
                Text(entry.formattedDuration)
                    .font(.system(.body, design: .monospaced))

                Text(MoneyFormatting.format(entry.cost, suffix: client?.currencySuffix ?? entry.task?.client?.currencySuffix ?? "₽"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Menu {
                Button {
                    onEdit()
                } label: {
                    Label(AppLocalization.string("Изменить"), systemImage: "pencil")
                }

                Button(role: .destructive) {
                    onDelete()
                } label: {
                    Label(AppLocalization.string("Удалить"), systemImage: "trash")
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
        }
        .padding(.vertical, 5)
    }

    private func formattedTime(_ date: Date) -> String {
        date.formatted(
            .dateTime
                .locale(AppLocalization.locale)
                .hour()
                .minute()
                .second()
        )
    }
}

// MARK: - Edit Time Entry

struct EditTimeEntryView: View {
    @ObservedObject private var localizationSettings = AppSettings.shared

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext

    let entry: TimeEntry?
    let clients: [Client]
    let tasks: [WorkTask]

    @State private var selectedTask: WorkTask?
    @State private var startDate: Date
    @State private var endDate: Date
    @State private var startHour: String
    @State private var startMinute: String
    @State private var startSecond: String
    @State private var endHour: String
    @State private var endMinute: String
    @State private var endSecond: String
    @State private var rateText: String
    @State private var note: String

    @FocusState private var focusedField: TimeField?

    enum TimeField: Hashable {
        case startHour
        case startMinute
        case startSecond
        case endHour
        case endMinute
        case endSecond
        case rate
    }

    init(
        entry: TimeEntry?,
        clients: [Client],
        tasks: [WorkTask],
        initialTask: WorkTask? = nil
    ) {
        self.entry = entry
        self.clients = clients
        self.tasks = tasks

        if let entry {
            _startDate = State(initialValue: entry.startDate)
            _endDate = State(initialValue: entry.endDate)

            _startHour = State(
                initialValue: Self.timePart(
                    entry.startDate,
                    component: .hour
                )
            )

            _startMinute = State(
                initialValue: Self.timePart(
                    entry.startDate,
                    component: .minute
                )
            )

            _startSecond = State(
                initialValue: Self.timePart(
                    entry.startDate,
                    component: .second
                )
            )

            _endHour = State(
                initialValue: Self.timePart(
                    entry.endDate,
                    component: .hour
                )
            )

            _endMinute = State(
                initialValue: Self.timePart(
                    entry.endDate,
                    component: .minute
                )
            )

            _endSecond = State(
                initialValue: Self.timePart(
                    entry.endDate,
                    component: .second
                )
            )

            _rateText = State(
                initialValue: String(
                    format: "%.2f",
                    entry.hourlyRate
                )
            )

            _note = State(initialValue: entry.note)
            _selectedTask = State(initialValue: entry.task)
        } else {
            let now = Date()
            let start = now.addingTimeInterval(-3600)

            _startDate = State(initialValue: start)
            _endDate = State(initialValue: now)

            _startHour = State(
                initialValue: Self.timePart(
                    start,
                    component: .hour
                )
            )

            _startMinute = State(
                initialValue: Self.timePart(
                    start,
                    component: .minute
                )
            )

            _startSecond = State(
                initialValue: Self.timePart(
                    start,
                    component: .second
                )
            )

            _endHour = State(
                initialValue: Self.timePart(
                    now,
                    component: .hour
                )
            )

            _endMinute = State(
                initialValue: Self.timePart(
                    now,
                    component: .minute
                )
            )

            _endSecond = State(
                initialValue: Self.timePart(
                    now,
                    component: .second
                )
            )

            let defaultTask = initialTask ?? tasks.first

            _rateText = State(
                initialValue: String(
                    format: "%.2f",
                    defaultTask?.hourlyRate ?? 0
                )
            )

            _note = State(initialValue: "")
            _selectedTask = State(initialValue: defaultTask)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            editorHeader
            Divider()

            ScrollView {
                editorContent
                    .frame(width: 656, alignment: .leading)
                    .frame(maxWidth: .infinity)
            }

            Divider()
            editorFooter
        }
        .frame(width: 760, height: 800)
        .background(Color(nsColor: .windowBackgroundColor))
                .environment(\.locale, AppLocalization.locale)
        .onChange(of: selectedTask?.persistentModelID) {
            guard let selectedTask else {
                return
            }

            if entry == nil {
                rateText = String(
                    format: "%.2f",
                    selectedTask.hourlyRate
                )
            }
        }
    }

    // MARK: - Header

    private var editorHeader: some View {
        HStack {
            VStack(alignment: .leading, spacing: 5) {
                Text(AppLocalization.string(entry == nil ? AppLocalization.string("Добавить время") : AppLocalization.string("Изменить запись")))
                    .font(.title2.weight(.semibold))

                Text(
                    entry == nil
                    ? AppLocalization.string("Добавьте рабочее время вручную")
                    : AppLocalization.string("Измените дату, время или ставку записи")
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            Spacer()

            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(AppLocalization.string("Закрыть"))
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 18)
    }

    // MARK: - Content

    private var editorContent: some View {
        VStack(alignment: .leading, spacing: 18) {
            taskCard
            timeCard
            rateCard
            noteCard
        }
        .padding(24)
    }

    // MARK: - Task

    private var taskCard: some View {
        editorCard {
            VStack(alignment: .leading, spacing: 10) {
                editorSectionTitle(AppLocalization.string("Задача"), icon: "checklist")

                Picker("", selection: $selectedTask) {
                    Text(AppLocalization.string("Без задачи")).tag(nil as WorkTask?)

                    ForEach(tasks) { task in
                        Text(task.name).tag(Optional(task))
                    }
                }
                .labelsHidden()
                .controlSize(.large)
                .frame(maxWidth: .infinity)

                if let client = selectedTask?.client {
                    HStack(spacing: 8) {
                        Circle()
                            .fill(
                                ClientColorStore.shared.color(for: client)
                            )
                            .frame(width: 10, height: 10)

                        Text(client.name)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)

                        Spacer()
                    }
                    .padding(.top, 2)
                } else if let entry,
                          !entry.clientName.isEmpty,
                          let client = clients.first(where: {
                              $0.name == entry.clientName
                          }) {
                    HStack(spacing: 8) {
                        Circle()
                            .fill(
                                ClientColorStore.shared.color(for: client)
                            )
                            .frame(width: 10, height: 10)

                        Text(client.name)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)

                        Spacer()
                    }
                    .padding(.top, 2)
                }
            }
        }
    }

    // MARK: - Time

    private var timeCard: some View {
        editorCard {
            VStack(alignment: .leading, spacing: 16) {
                editorSectionTitle(AppLocalization.string("Рабочее время"), icon: "clock")

                HStack(alignment: .top, spacing: 16) {
                    timeBlock(
                        title: AppLocalization.string("Начало"),
                        date: $startDate,
                        hour: $startHour,
                        minute: $startMinute,
                        second: $startSecond,
                        hourField: .startHour,
                        minuteField: .startMinute,
                        secondField: .startSecond
                    )

                    timeBlock(
                        title: AppLocalization.string("Окончание"),
                        date: $endDate,
                        hour: $endHour,
                        minute: $endMinute,
                        second: $endSecond,
                        hourField: .endHour,
                        minuteField: .endMinute,
                        secondField: .endSecond
                    )
                }
                .frame(maxWidth: .infinity, alignment: .center)

                if endDate <= startDate {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")

                        Text(AppLocalization.string("Время окончания должно быть позже начала."))
                    }
                    .font(.caption)
                    .foregroundStyle(.red)
                }
            }
        }
    }

    private func timeBlock(
        title: String,
        date: Binding<Date>,
        hour: Binding<String>,
        minute: Binding<String>,
        second: Binding<String>,
        hourField: TimeField,
        minuteField: TimeField,
        secondField: TimeField
    ) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(AppLocalization.string(title))
                .font(.headline)

            DatePicker(
                "",
                selection: date,
                displayedComponents: .date
            )
            .labelsHidden()
            .datePickerStyle(.compact)
            .controlSize(.large)
            .frame(width: 280, alignment: .leading)

            HStack(spacing: 6) {
                timeInputColumn(
                    value: hour,
                    label: AppLocalization.string("часы"),
                    placeholder: "HH",
                    field: hourField
                )

                timeSeparator()

                timeInputColumn(
                    value: minute,
                    label: AppLocalization.string("мин"),
                    placeholder: "MM",
                    field: minuteField
                )

                timeSeparator()

                timeInputColumn(
                    value: second,
                    label: AppLocalization.string("сек"),
                    placeholder: "SS",
                    field: secondField
                )
            }
            .frame(width: 260, alignment: .leading)
        }
        .padding(16)
        .frame(width: 280, alignment: .leading)
        .background(
            Color.secondary.opacity(0.06),
            in: RoundedRectangle(cornerRadius: 12)
        )
    }

    private func timeInputColumn(
        value: Binding<String>,
        label: String,
        placeholder: String,
        field: TimeField
    ) -> some View {
        VStack(spacing: 6) {
            largeTimeField(
                value,
                placeholder: placeholder,
                field: field
            )

            Text(AppLocalization.string(label))
                .font(.caption2)
                .foregroundStyle(.secondary)
                .frame(width: 64)
        }
        .frame(width: 64)
    }

    private func timeSeparator() -> some View {
        Text(":")
            .font(.system(size: 22, weight: .medium, design: .monospaced))
            .foregroundStyle(.secondary)
            .frame(width: 8, height: 48)
            .padding(.bottom, 22)
    }

    private func largeTimeField(
        _ value: Binding<String>,
        placeholder: String,
        field: TimeField
    ) -> some View {
        CenteredTimeTextField(
            text: value,
            isFocused: focusedField == field,
            onFocusChange: { isFocused in
                focusedField = isFocused ? field : nil
            }
        )
        .frame(width: 64, height: 48)
        .background(
            Color(nsColor: .textBackgroundColor),
            in: RoundedRectangle(cornerRadius: 8)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(
                    focusedField == field
                    ? Color.accentColor
                    : Color.secondary.opacity(0.20),
                    lineWidth: focusedField == field ? 2 : 1
                )
        )
        .onChange(of: value.wrappedValue) {
            let normalized = normalizeTimeInput(value.wrappedValue)

            if normalized != value.wrappedValue {
                value.wrappedValue = normalized
            }

            synchronizeDates()
        }
    }

    // MARK: - Rate

    private var rateCard: some View {
        editorCard {
            VStack(alignment: .leading, spacing: 10) {
                editorSectionTitle(AppLocalization.string("Ставка"), icon: "banknote")

                HStack(spacing: 8) {
                    CenteredRateTextField(
                        text: $rateText,
                        isFocused: focusedField == .rate,
                        onFocusChange: { isFocused in
                            focusedField = isFocused ? .rate : nil
                        }
                    )
                    .frame(width: 142, height: 46)
                    .padding(.horizontal, 10)
                    .background(
                        Color(nsColor: .textBackgroundColor),
                        in: RoundedRectangle(cornerRadius: 8)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(
                                focusedField == .rate
                                ? Color.accentColor
                                : Color.secondary.opacity(0.20),
                                lineWidth: focusedField == .rate ? 2 : 1
                            )
                    )
                    .onChange(of: rateText) {
                        let normalized = normalizeRateText(rateText)
                        if normalized != rateText {
                            rateText = normalized
                        }
                    }

                    Text(AppLocalization.format("%@ / час", selectedTask?.client?.currencySuffix ?? clients.first(where: { $0.name == (entry?.clientName ?? "") })?.currencySuffix ?? "₽"))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: true, vertical: false)
                        .layoutPriority(1)

                    Spacer(minLength: 10)

                    HStack(spacing: 24) {
                        VStack(alignment: .center, spacing: 3) {
                            Text(AppLocalization.string("Длительность"))
                                .font(.caption)
                                .foregroundStyle(.secondary)

                            Text(formattedDuration(currentDuration))
                                .font(.system(.headline, design: .monospaced).weight(.bold))
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        .frame(width: 112, alignment: .center)

                        VStack(alignment: .trailing, spacing: 3) {
                            Text(AppLocalization.string("Стоимость"))
                                .font(.caption)
                                .foregroundStyle(.secondary)

                            Text(
                                MoneyFormatting.format(calculatedCost, suffix: selectedTask?.client?.currencySuffix ?? clients.first(where: { $0.name == (entry?.clientName ?? "") })?.currencySuffix ?? "₽")
                            )
                            .font(.headline)
                            .fixedSize(horizontal: true, vertical: false)
                        }
                        .frame(width: 130, alignment: .trailing)
                    }
                    .fixedSize(horizontal: true, vertical: false)
                }
            }
        }
    }

    // MARK: - Note

    private var noteCard: some View {
        editorCard {
            VStack(alignment: .leading, spacing: 10) {
                editorSectionTitle(AppLocalization.string("Комментарий"), icon: "text.alignleft")

                TextField(
                    AppLocalization.string("Комментарий к записи"),
                    text: $note,
                    axis: .vertical
                )
                .textFieldStyle(.plain)
                .font(.body)
                .lineLimit(3...5)
                .padding(12)
                .frame(minHeight: 80, alignment: .topLeading)
                .background(
                    Color(nsColor: .textBackgroundColor),
                    in: RoundedRectangle(cornerRadius: 10)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .stroke(
                            Color.secondary.opacity(0.18),
                            lineWidth: 1
                        )
                )
            }
        }
    }

    // MARK: - Card Helpers

    private func editorCard<Content: View>(
        @ViewBuilder content: () -> Content
    ) -> some View {
        content()
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                Color.secondary.opacity(0.045),
                in: RoundedRectangle(cornerRadius: 14)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14)
                    .stroke(
                        Color.secondary.opacity(0.10),
                        lineWidth: 1
                    )
            )
    }

    private func editorSectionTitle(
        _ title: String,
        icon: String
    ) -> some View {
        Label(title, systemImage: icon)
            .font(.headline)
    }

    // MARK: - Footer

    private var editorFooter: some View {
        HStack {
            Button(AppLocalization.string("Отмена")) {
                dismiss()
            }
            .keyboardShortcut(.escape, modifiers: [])

            Spacer()

            Button(AppLocalization.string("Сохранить")) {
                save()
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.return, modifiers: [.command])
            .disabled(selectedTask == nil || endDate <= startDate)
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 16)
    }

    // MARK: - Calculations

    private var currentDuration: TimeInterval {
        max(0, endDate.timeIntervalSince(startDate))
    }

    private var calculatedCost: Double {
        let rate = Double(normalizeRateText(rateText)) ?? 0
        return currentDuration / 3600 * rate
    }

    // MARK: - Rate Normalization

    private func normalizeRateText(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\u{00A0}", with: "")
            .replacingOccurrences(of: "\u{202F}", with: "")
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: ",", with: ".")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Date / Time

    private func synchronizeDates() {
        if let newStart = dateByReplacingTime(
            startDate,
            hour: startHour,
            minute: startMinute,
            second: startSecond
        ) {
            startDate = newStart
        }

        if let newEnd = dateByReplacingTime(
            endDate,
            hour: endHour,
            minute: endMinute,
            second: endSecond
        ) {
            endDate = newEnd
        }
    }

    private func dateByReplacingTime(
        _ date: Date,
        hour: String,
        minute: String,
        second: String
    ) -> Date? {
        let h = Int(hour.filter { $0.isNumber })
        let m = Int(minute.filter { $0.isNumber })
        let s = Int(second.filter { $0.isNumber })

        guard let h, let m, let s else {
            return nil
        }

        guard (0...23).contains(h),
              (0...59).contains(m),
              (0...59).contains(s) else {
            return nil
        }

        let calendar = Calendar.current

        var components = calendar.dateComponents(
            [.year, .month, .day],
            from: date
        )

        components.hour = h
        components.minute = m
        components.second = s

        return calendar.date(from: components)
    }

    private func normalizeTimeInput(_ value: String) -> String {
        let digits = value.filter { $0.isNumber }

        if digits.count <= 2 {
            return digits
        }

        return String(digits.prefix(2))
    }

    private static func timePart(
        _ date: Date,
        component: Calendar.Component
    ) -> String {
        let value = Calendar.current.component(component, from: date)
        return String(format: "%02d", value)
    }

    // MARK: - Save

    private func save() {
        guard let selectedTask else {
            return
        }

        synchronizeDates()

        guard endDate > startDate else {
            return
        }

        let normalized = normalizeRateText(rateText)

        let rate = max(
            0,
            Double(normalized) ?? selectedTask.hourlyRate
        )

        let clientName = selectedTask.client?.name ?? ""

        if let entry {
            entry.id = entry.id ?? UUID()
            entry.startDate = startDate
            entry.endDate = endDate
            entry.taskName = selectedTask.name
            entry.clientName = clientName
            if abs(rate - entry.hourlyRate) > 0.0001 {
                entry.isRateOverridden = abs(rate - selectedTask.hourlyRate) > 0.0001
            }
            entry.hourlyRate = rate
            entry.note = note
            entry.task = selectedTask

            // Важно для сравнения локальной и облачной версий.
            entry.updatedAt = Date()

        } else {
            let newEntry = TimeEntry(
                startDate: startDate,
                endDate: endDate,
                taskName: selectedTask.name,
                clientName: clientName,
                hourlyRate: rate,
                note: note
            )

            newEntry.id = UUID()
            newEntry.updatedAt = Date()
            newEntry.task = selectedTask
            newEntry.isRateOverridden = abs(rate - selectedTask.hourlyRate) > 0.0001

            modelContext.insert(newEntry)
        }

        do {
            try modelContext.save()
            dismiss()
        } catch {
            print("Ошибка сохранения записи: \(error)")
        }
    }

    private func formattedDuration(_ duration: TimeInterval) -> String {
        let seconds = Int(duration.rounded())
        let hours = seconds / 3600
        let minutes = (seconds % 3600) / 60
        let remainingSeconds = seconds % 60

        return String(
            format: "%02d:%02d:%02d",
            hours,
            minutes,
            remainingSeconds
        )
    }
}

// MARK: - Centered Rate Input

/// Использует ту же вертикальную геометрию NSTextFieldCell, что и поля времени,
/// чтобы значение ставки не меняло положение после потери фокуса.
private struct CenteredRateTextField: NSViewRepresentable {
    @Binding var text: String
    let isFocused: Bool
    let onFocusChange: (Bool) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField(frame: .zero)
        field.cell = VerticallyCenteredTimeTextFieldCell(textCell: text)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.alignment = .right
        field.font = .monospacedSystemFont(ofSize: 18, weight: .medium)
        field.textColor = .labelColor
        field.lineBreakMode = .byClipping
        field.maximumNumberOfLines = 1
        field.isEditable = true
        field.isSelectable = true
        field.isEnabled = true
        field.cell?.isEditable = true
        field.cell?.isSelectable = true
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.delegate = context.coordinator
        field.setContentHuggingPriority(.required, for: .vertical)
        field.setContentCompressionResistancePriority(.required, for: .vertical)
        context.coordinator.parent = self
        return field
    }

    func updateNSView(_ nsView: NSTextField, context: Context) {
        context.coordinator.parent = self
        nsView.font = .monospacedSystemFont(ofSize: 18, weight: .medium)
        nsView.isEditable = true
        nsView.isSelectable = true
        nsView.isEnabled = true
        nsView.cell?.isEditable = true
        nsView.cell?.isSelectable = true

        if nsView.currentEditor() == nil, nsView.stringValue != text {
            nsView.stringValue = text
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: CenteredRateTextField

        init(_ parent: CenteredRateTextField) {
            self.parent = parent
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            if parent.text != field.stringValue {
                parent.text = field.stringValue
            }
        }

        func controlTextDidBeginEditing(_ notification: Notification) {
            parent.onFocusChange(true)
        }

        func controlTextDidEndEditing(_ notification: Notification) {
            if let field = notification.object as? NSTextField,
               parent.text != field.stringValue {
                parent.text = field.stringValue
            }
            parent.onFocusChange(false)
        }
    }
}

// MARK: - Centered Time Input

/// NSTextFieldCell может менять вертикальную посадку текста после завершения
/// редактирования. Явно центрируем область отрисовки, чтобы неактивные поля
/// оставались на той же оси, что и поле с фокусом.
private final class VerticallyCenteredTimeTextFieldCell: NSTextFieldCell {
    override func drawingRect(forBounds rect: NSRect) -> NSRect {
        var drawing = super.drawingRect(forBounds: rect)
        let measured = cellSize(forBounds: rect)
        let height = min(measured.height, rect.height)
        drawing.origin.y = rect.midY - height / 2
        drawing.size.height = height
        return drawing
    }
}

private struct CenteredTimeTextField: NSViewRepresentable {
    @Binding var text: String
    let isFocused: Bool
    let onFocusChange: (Bool) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField(frame: .zero)
        field.cell = VerticallyCenteredTimeTextFieldCell(textCell: text)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.alignment = .center
        field.font = .monospacedSystemFont(ofSize: 20, weight: .medium)
        field.textColor = .labelColor
        field.lineBreakMode = .byClipping
        field.maximumNumberOfLines = 1
        // При замене стандартной cell на собственную явно сохраняем
        // интерактивность NSTextField: иначе поле может выглядеть активным,
        // но не переходить в режим редактирования по клику.
        field.isEditable = true
        field.isSelectable = true
        field.isEnabled = true
        field.cell?.isEditable = true
        field.cell?.isSelectable = true
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.delegate = context.coordinator
        field.setContentHuggingPriority(.required, for: .vertical)
        field.setContentCompressionResistancePriority(.required, for: .vertical)
        context.coordinator.parent = self
        return field
    }

    func updateNSView(_ nsView: NSTextField, context: Context) {
        context.coordinator.parent = self
        nsView.font = .monospacedSystemFont(ofSize: 20, weight: .medium)
        nsView.isEditable = true
        nsView.isSelectable = true
        nsView.isEnabled = true
        nsView.cell?.isEditable = true
        nsView.cell?.isSelectable = true

        let isEditing = nsView.currentEditor() != nil
        if !isEditing, nsView.stringValue != text {
            nsView.stringValue = text
        }

    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: CenteredTimeTextField

        init(_ parent: CenteredTimeTextField) {
            self.parent = parent
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            if parent.text != field.stringValue {
                parent.text = field.stringValue
            }
        }

        func controlTextDidBeginEditing(_ notification: Notification) {
            parent.onFocusChange(true)
        }

        func controlTextDidEndEditing(_ notification: Notification) {
            if let field = notification.object as? NSTextField,
               parent.text != field.stringValue {
                parent.text = field.stringValue
            }
            parent.onFocusChange(false)
        }
    }
}

// MARK: - CSV

struct CSVFileDocument: FileDocument {
    static var readableContentTypes: [UTType] {
        [.commaSeparatedText]
    }

    var data: Data

    init(data: Data) {
        self.data = data
    }

    init(configuration: ReadConfiguration) throws {
        self.data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

// MARK: - PDF

struct PDFFileDocument: FileDocument {
    static var readableContentTypes: [UTType] {
        [.pdf]
    }

    var data: Data

    init(data: Data) {
        self.data = data
    }

    init(configuration: ReadConfiguration) throws {
        self.data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
