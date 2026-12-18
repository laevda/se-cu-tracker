
import SwiftUI
import SwiftData
import AppKit

struct ClientsView: View {
    @ObservedObject private var localizationSettings = AppSettings.shared


    @Environment(\.dismiss)
    private var dismiss

    @Environment(\.modelContext)
    private var modelContext

    @Query(sort: \Client.name)
    private var clients: [Client]

    @State private var showingNewClient = false
    @State private var editingClient: Client?
    @State private var clientToDelete: Client?
    @State private var showingDeleteConfirmation = false

    var body: some View {

        VStack(spacing: 0) {

            header

            Divider()

            if clients.isEmpty {
                emptyState
            } else {
                clientList
            }
        }
        .frame(
            minWidth: 650,
            minHeight: 500
        )
                .sheet(isPresented: $showingNewClient) {

            ClientEditorView(
                title: AppLocalization.string("Новый клиент")
            )
        }
        .sheet(item: $editingClient) { client in

            ClientEditorView(
                title: AppLocalization.string("Редактировать клиента"),
                client: client
            )
        }
        .confirmationDialog(
            AppLocalization.string("Удалить клиента?"),
            isPresented: $showingDeleteConfirmation,
            titleVisibility: .visible
        ) {

            Button(
                AppLocalization.string("Удалить"),
                role: .destructive
            ) {

                if let client = clientToDelete {
                    deleteClient(client)
                }
            }

            Button(AppLocalization.string("Отмена"), role: .cancel) {}

        } message: {

            if let client = clientToDelete {

                Text(
                    AppLocalization.format("Клиент «%@» и его задачи будут удалены.", client.name)
                )

            } else {

                Text(
                    AppLocalization.string("Клиент и связанные задачи будут удалены.")
                )
            }
        }
    }

    // MARK: - Header

    private var header: some View {

        HStack {

            VStack(alignment: .leading, spacing: 4) {

                Text(AppLocalization.string("Клиенты"))
                    .font(.title2)
                    .bold()

                Text(AppLocalization.format("%d клиентов", clients.count))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button {
                showingNewClient = true
            } label: {

                Label(
                    AppLocalization.string("Новый клиент"),
                    systemImage: "plus"
                )
            }
            .buttonStyle(.borderedProminent)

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
        .padding(20)
    }

    // MARK: - List

    private var clientList: some View {

        ScrollView {

            LazyVStack(spacing: 10) {

                ForEach(clients) { client in
                    clientRow(client)
                }
            }
            .padding(20)
        }
    }

    // MARK: - Client Row

    private func clientRow(
        _ client: Client
    ) -> some View {

        let clientColor = ClientColorStore.shared.color(
            for: client
        )

        return HStack(spacing: 16) {

            ZStack {

                RoundedRectangle(cornerRadius: 10)
                    .fill(clientColor.opacity(0.14))
                    .frame(
                        width: 46,
                        height: 46
                    )

                Image(systemName: "person")
                    .foregroundStyle(clientColor)
            }

            VStack(alignment: .leading, spacing: 5) {

                HStack(spacing: 8) {

                    Circle()
                        .fill(clientColor)
                        .frame(
                            width: 8,
                            height: 8
                        )

                    Text(client.name)
                        .font(.headline)
                        .lineLimit(1)
                }

                HStack(spacing: 8) {

                    Text(AppLocalization.format("%d задач", client.tasks.count))

                    Text("•")

                    Text(AppLocalization.format("%@ / час", MoneyFormatting.format(client.hourlyRate, suffix: client.currencySuffix)))
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            Spacer()

            VStack(alignment: .trailing, spacing: 4) {

                Text(AppLocalization.string("СТАВКА"))
                    .font(.caption2)
                    .fontWeight(.semibold)
                    .foregroundStyle(.secondary)

                Text(
                    MoneyFormatting.format(client.hourlyRate, suffix: client.currencySuffix)
                )
                .font(.headline)
            }

            Menu {

                Button {
                    editingClient = client
                } label: {

                    Label(
                        AppLocalization.string("Редактировать"),
                        systemImage: "pencil"
                    )
                }

                Divider()

                Button(role: .destructive) {

                    clientToDelete = client
                    showingDeleteConfirmation = true

                } label: {

                    Label(
                        AppLocalization.string("Удалить"),
                        systemImage: "trash"
                    )
                }

            } label: {

                Image(systemName: "ellipsis")
                    .frame(
                        width: 30,
                        height: 30
                    )
                    .foregroundStyle(.secondary)
            }
            .menuStyle(.borderlessButton)
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(
                    Color.secondary.opacity(0.06)
                )
        )
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            editingClient = client
        }
    }

    // MARK: - Empty

    private var emptyState: some View {

        VStack(spacing: 14) {

            Image(systemName: "person.2")
                .font(.system(size: 46))
                .foregroundStyle(.secondary)

            Text(AppLocalization.string("Клиентов пока нет"))
                .font(.title3)
                .bold()

            Text(
                AppLocalization.string("Добавьте клиента, чтобы привязать к нему задачи и ставку.")
            )
            .foregroundStyle(.secondary)

            Button {
                showingNewClient = true
            } label: {

                Label(
                    AppLocalization.string("Добавить клиента"),
                    systemImage: "plus"
                )
            }
            .buttonStyle(.borderedProminent)
        }
        .frame(
            maxWidth: .infinity,
            maxHeight: .infinity
        )
    }

    // MARK: - Delete

    private func deleteClient(
        _ client: Client
    ) {

        if client.id == nil { client.id = UUID() }
        var taskIDs: [UUID] = []
        var entryIDs: [UUID] = []

        for task in client.tasks {
            if task.id == nil { task.id = UUID() }
            if let id = task.id { taskIDs.append(id) }

            for entry in task.entries {
                if entry.id == nil { entry.id = UUID() }
                if let id = entry.id { entryIDs.append(id) }
            }
        }

        if let clientID = client.id {
            SyncService.recordClientDeletion(
                clientID,
                taskIDs: taskIDs,
                entryIDs: entryIDs
            )
        }

        modelContext.delete(client)

        try? modelContext.save()

        clientToDelete = nil
    }
}

// MARK: - Client Color Store

final class ClientColorStore {

    static let shared = ClientColorStore()

    private init() {}

    func color(for client: Client) -> Color {

        guard
            let hex = client.colorHex,
            let color = Color(hex: hex)
        else {
            return .blue
        }

        return color
    }

    func save(
        _ color: Color,
        for client: Client
    ) {

        guard let hex = color.toHex() else {
            return
        }

        client.colorHex = hex
        client.colorUpdatedAt = Date()
    }

    func remove(for client: Client) {

        client.colorHex = nil
        client.colorUpdatedAt = Date()
    }
}

// MARK: - Client Editor

struct ClientEditorView: View {
    @ObservedObject private var localizationSettings = AppSettings.shared


    @Environment(\.dismiss)
    private var dismiss

    @Environment(\.modelContext)
    private var modelContext

    @Query(sort: \TimeEntry.startDate)
    private var allEntries: [TimeEntry]

    let title: String
    let client: Client?

    let onCreated: ((Client) -> Void)?

    @State private var name: String
    @State private var rate: String
    @State private var currencyChoice: String
    @State private var customCurrencySuffix: String
    @State private var clientColor: Color
    @State private var showingColorPalette = false

    init(
        title: String,
        client: Client? = nil,
        onCreated: ((Client) -> Void)? = nil
    ) {

        self.title = title
        self.client = client
        self.onCreated = onCreated

        let initialName = client?.name ?? ""

        let initialRate: String

        if let client, client.hourlyRate != 0 {

            initialRate = String(
                format: "%.2f",
                client.hourlyRate
            )

        } else {

            initialRate = ""
        }

        let initialColor = client.map {
            ClientColorStore.shared.color(for: $0)
        } ?? Color.blue

        let existingSuffix = client?.currencySuffix ?? "₽"
        let customCurrencyOption = "__custom_currency__"
        let presets = ["₽", "$", "€", "£", "¥", "₸", "₴", "₺", customCurrencyOption]
        let isPreset = presets.dropLast().contains(existingSuffix)
        _name = State(initialValue: initialName)
        _rate = State(initialValue: initialRate)
        _currencyChoice = State(initialValue: isPreset ? existingSuffix : customCurrencyOption)
        _customCurrencySuffix = State(initialValue: isPreset ? "" : existingSuffix)
        _clientColor = State(initialValue: initialColor)
    }

    var body: some View {

        VStack(
            alignment: .leading,
            spacing: 0
        ) {

            HStack {
                Text(AppLocalization.string(title))
                    .font(.title2)
                    .bold()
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
            .padding(.bottom, 24)

            // MARK: Name

            VStack(
                alignment: .leading,
                spacing: 7
            ) {

                Text(AppLocalization.string("Название"))
                    .font(.caption)
                    .foregroundStyle(.secondary)

                TextField(
                    AppLocalization.string("Название клиента"),
                    text: $name
                )
                .textFieldStyle(.roundedBorder)
            }
            .padding(.bottom, 18)

            // MARK: Rate

            VStack(
                alignment: .leading,
                spacing: 7
            ) {

                Text(AppLocalization.string("Ставка по умолчанию"))
                    .font(.caption)
                    .foregroundStyle(.secondary)

                HStack {

                    TextField(
                        "0",
                        text: $rate
                    )
                    .textFieldStyle(.roundedBorder)

                    Text(AppLocalization.format("%@ / час", resolvedCurrencySuffix))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.bottom, 14)

            VStack(alignment: .leading, spacing: 7) {
                Text(AppLocalization.string("Валюта клиента"))
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Picker(AppLocalization.string("Валюта"), selection: $currencyChoice) {
                    ForEach(["₽", "$", "€", "£", "¥", "₸", "₴", "₺", "__custom_currency__"], id: \.self) { item in
                        Text(item == "__custom_currency__" ? AppLocalization.string("Другая…") : item).tag(item)
                    }
                }
                .pickerStyle(.menu)
                .frame(maxWidth: .infinity, alignment: .leading)

                if currencyChoice == "__custom_currency__" {
                    TextField(AppLocalization.string("Своя приписка, например USD или баллов"), text: $customCurrencySuffix)
                        .textFieldStyle(.roundedBorder)
                }
            }
            .padding(.bottom, 18)

            // MARK: Color

            VStack(
                alignment: .leading,
                spacing: 8
            ) {

                Text(AppLocalization.string("Цвет клиента"))
                    .font(.caption)
                    .foregroundStyle(.secondary)

                HStack(spacing: 10) {

                    Button {

                        showingColorPalette.toggle()

                    } label: {

                        RoundedRectangle(cornerRadius: 9)
                            .fill(clientColor)
                            .frame(
                                width: 42,
                                height: 32
                            )
                            .overlay {

                                RoundedRectangle(cornerRadius: 9)
                                    .stroke(
                                        Color.primary.opacity(0.12),
                                        lineWidth: 1
                                    )
                            }
                    }
                    .buttonStyle(.plain)
                    .popover(
                        isPresented: $showingColorPalette,
                        arrowEdge: .bottom
                    ) {

                        ClientColorPalette(
                            selectedColor: $clientColor
                        )
                    }

                    Text(AppLocalization.string("Нажмите, чтобы выбрать цвет"))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)

                    Spacer()
                }
            }

            // MARK: Tasks

            if let client {

                VStack(
                    alignment: .leading,
                    spacing: 5
                ) {

                    Text(AppLocalization.string("Задачи"))
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Text("\(client.tasks.count)")
                        .font(.headline)
                }
                .padding(.top, 18)
            }

            Spacer()

            Divider()
                .padding(.bottom, 14)

            // MARK: Buttons

            HStack {

                Button(AppLocalization.string("Отмена")) {
                    dismiss()
                }

                Spacer()

                Button(
                    AppLocalization.string(client == nil ? AppLocalization.string("Создать") : AppLocalization.string("Сохранить"))
                ) {
                    save()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.return)
                .disabled(
                    name.trimmingCharacters(
                        in: .whitespacesAndNewlines
                    ).isEmpty
                )
            }
        }
        .padding(24)
        .frame(
            width: 460,
            height: editorHeight
        )
            }

    private var editorHeight: CGFloat {
        let hasTasks = !(client?.tasks.isEmpty ?? true)
        let baseHeight: CGFloat = hasTasks ? 470 : 430
        return baseHeight + (currencyChoice == "__custom_currency__" ? 48 : 0)
    }

    private var resolvedCurrencySuffix: String {
        currencyChoice == "__custom_currency__"
            ? customCurrencySuffix.trimmingCharacters(in: .whitespacesAndNewlines)
            : currencyChoice
    }

    // MARK: - Save

    private func save() {

        let cleanName = name.trimmingCharacters(
            in: .whitespacesAndNewlines
        )

        guard !cleanName.isEmpty else {
            return
        }

        let parsedRate = Double(
            rate
                .replacingOccurrences(
                    of: ",",
                    with: "."
                )
                .trimmingCharacters(
                    in: .whitespacesAndNewlines
                )
        ) ?? 0

        let finalRate = max(0, parsedRate)

        if let client {

            let previousClientName = client.name
            let rateChanged = abs(client.hourlyRate - finalRate) > 0.0001
            client.name = cleanName
            client.hourlyRate = finalRate
            client.currencySuffix = resolvedCurrencySuffix.isEmpty ? "₽" : resolvedCurrencySuffix

            if rateChanged {
                let now = Date()
                for task in client.tasks where !task.isRateOverridden {
                    task.hourlyRate = finalRate
                    task.updatedAt = now
                    for entry in allEntries where !entry.isRateOverridden {
                        let belongsToTask = entry.task?.persistentModelID == task.persistentModelID
                            || (entry.taskName == task.name && (entry.clientName == previousClientName || entry.clientName == client.name))
                        if belongsToTask {
                            entry.hourlyRate = finalRate
                            entry.updatedAt = now
                        }
                    }
                }
            }

            ClientColorStore.shared.save(
                clientColor,
                for: client
            )

            client.updatedAt = Date()

        } else {

            let newClient = Client(
                name: cleanName,
                hourlyRate: finalRate
            )
            newClient.currencySuffix = resolvedCurrencySuffix.isEmpty ? "₽" : resolvedCurrencySuffix

            modelContext.insert(newClient)

            ClientColorStore.shared.save(
                clientColor,
                for: newClient
            )

            onCreated?(newClient)
        }

        do {
            try modelContext.save()
            dismiss()
        } catch {
            print("Ошибка сохранения клиента: \(error)")
        }
    }
}

// MARK: - Client Color Palette

struct ClientColorPalette: View {
    @ObservedObject private var localizationSettings = AppSettings.shared


    @Binding var selectedColor: Color

    @Environment(\.dismiss)
    private var dismiss

    @State private var hue: Double
    @State private var saturation: Double
    @State private var brightness: Double

    private var customColor: Color {
        Color(hue: hue, saturation: saturation, brightness: brightness)
    }

    private let colors: [Color] = [
        Color(red: 0.95, green: 0.25, blue: 0.25),
        Color(red: 0.95, green: 0.48, blue: 0.20),
        Color(red: 0.95, green: 0.70, blue: 0.15),
        Color(red: 0.45, green: 0.75, blue: 0.25),
        Color(red: 0.20, green: 0.72, blue: 0.42),
        Color(red: 0.15, green: 0.70, blue: 0.72),
        Color(red: 0.20, green: 0.55, blue: 0.95),
        Color(red: 0.35, green: 0.38, blue: 0.95),
        Color(red: 0.62, green: 0.35, blue: 0.92),
        Color(red: 0.82, green: 0.30, blue: 0.70),
        Color(red: 0.95, green: 0.35, blue: 0.55),
        Color(red: 0.45, green: 0.48, blue: 0.52),
        Color(red: 0.15, green: 0.18, blue: 0.22),
        Color(red: 0.95, green: 0.95, blue: 0.95)
    ]

    private let hueColors: [Color] = [
        .red, .orange, .yellow, .green, .mint, .cyan,
        .blue, .indigo, .purple, .pink, .red
    ]

    init(selectedColor: Binding<Color>) {
        self._selectedColor = selectedColor

        let sourceColor = NSColor(selectedColor.wrappedValue)
            .usingColorSpace(.deviceRGB) ?? .systemBlue
        var hueValue: CGFloat = 0
        var saturationValue: CGFloat = 0
        var brightnessValue: CGFloat = 0
        var alphaValue: CGFloat = 0
        sourceColor.getHue(
            &hueValue,
            saturation: &saturationValue,
            brightness: &brightnessValue,
            alpha: &alphaValue
        )

        _hue = State(initialValue: Double(hueValue))
        _saturation = State(initialValue: Double(saturationValue))
        _brightness = State(initialValue: Double(brightnessValue))
    }

    private func updateComponents(from color: Color) {
        let source = NSColor(color).usingColorSpace(.deviceRGB) ?? .systemBlue
        var h: CGFloat = 0
        var s: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 0
        source.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        hue = Double(h)
        saturation = Double(s)
        brightness = Double(b)
    }

    private func updateCustomColor() {
        selectedColor = customColor
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(AppLocalization.string("Цвет"))
                .font(.headline)

            LazyVGrid(
                columns: Array(repeating: GridItem(.fixed(30), spacing: 10), count: 7),
                spacing: 10
            ) {
                ForEach(Array(colors.enumerated()), id: \.offset) { _, color in
                    Button {
                        selectedColor = color
                        updateComponents(from: color)
                        dismiss()
                    } label: {
                        Circle()
                            .fill(color)
                            .frame(width: 30, height: 30)
                            .overlay {
                                Circle().stroke(
                                    selectedColor.toHex() == color.toHex() ? Color.primary : Color.clear,
                                    lineWidth: 2
                                )
                            }
                            .overlay {
                                Circle().stroke(Color.primary.opacity(0.12), lineWidth: 1)
                            }
                    }
                    .buttonStyle(.plain)
                }
            }

            Divider().padding(.vertical, 1)

            HStack(spacing: 8) {
                Text(AppLocalization.string("Палитра оттенков"))
                    .font(.subheadline.weight(.medium))
                Spacer()
                RoundedRectangle(cornerRadius: 5)
                    .fill(customColor)
                    .frame(width: 34, height: 22)
                    .overlay {
                        RoundedRectangle(cornerRadius: 5)
                            .stroke(Color.primary.opacity(0.14), lineWidth: 1)
                    }
            }

            // Two-dimensional color field: horizontal axis controls saturation,
            // vertical axis controls brightness. No sliders or separate panels.
            GeometryReader { geometry in
                let size = geometry.size
                ZStack {
                    RoundedRectangle(cornerRadius: 8)
                        .fill(Color(hue: hue, saturation: 1, brightness: 1))
                    RoundedRectangle(cornerRadius: 8)
                        .fill(LinearGradient(
                            colors: [.white, .clear],
                            startPoint: .leading,
                            endPoint: .trailing
                        ))
                    RoundedRectangle(cornerRadius: 8)
                        .fill(LinearGradient(
                            colors: [.clear, .black],
                            startPoint: .top,
                            endPoint: .bottom
                        ))
                    Circle()
                        .fill(Color.clear)
                        .frame(width: 18, height: 18)
                        .overlay(Circle().stroke(.white, lineWidth: 2))
                        .overlay(Circle().stroke(.black.opacity(0.65), lineWidth: 1))
                        .position(
                            x: max(9, min(size.width - 9, CGFloat(saturation) * size.width)),
                            y: max(9, min(size.height - 9, CGFloat(1 - brightness) * size.height))
                        )
                        .allowsHitTesting(false)
                }
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            saturation = min(1, max(0, value.location.x / max(1, size.width)))
                            brightness = 1 - min(1, max(0, value.location.y / max(1, size.height)))
                            updateCustomColor()
                        }
                )
            }
            .frame(height: 142)

            // Compact hue spectrum used to change the base color of the field.
            GeometryReader { geometry in
                let width = geometry.size.width
                ZStack(alignment: .leading) {
                    Capsule().fill(LinearGradient(
                        colors: hueColors,
                        startPoint: .leading,
                        endPoint: .trailing
                    ))
                    Capsule()
                        .stroke(Color.primary.opacity(0.16), lineWidth: 1)
                    Circle()
                        .fill(Color.clear)
                        .frame(width: 17, height: 17)
                        .overlay(Circle().stroke(.white, lineWidth: 2))
                        .overlay(Circle().stroke(.black.opacity(0.65), lineWidth: 1))
                        .position(x: max(9, min(width - 9, CGFloat(hue) * width)), y: 9)
                        .allowsHitTesting(false)
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            hue = min(1, max(0, value.location.x / max(1, width)))
                            updateCustomColor()
                        }
                )
            }
            .frame(height: 18)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 18)
        .frame(width: 304)
        .background(.regularMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

// MARK: - Color Hex Helpers

extension Color {

    init?(hex: String) {

        var hexString = hex.trimmingCharacters(
            in: .whitespacesAndNewlines
        )

        hexString = hexString.replacingOccurrences(
            of: "#",
            with: ""
        )

        guard
            hexString.count == 6,
            let value = UInt64(hexString, radix: 16)
        else {
            return nil
        }

        let red = Double((value >> 16) & 0xFF) / 255.0
        let green = Double((value >> 8) & 0xFF) / 255.0
        let blue = Double(value & 0xFF) / 255.0

        self.init(
            red: red,
            green: green,
            blue: blue
        )
    }

    func toHex() -> String? {

        let nsColor = NSColor(self)

        guard let converted = nsColor.usingColorSpace(.deviceRGB) else {
            return nil
        }

        let red = Int(round(converted.redComponent * 255))
        let green = Int(round(converted.greenComponent * 255))
        let blue = Int(round(converted.blueComponent * 255))

        return String(
            format: "#%02X%02X%02X",
            red,
            green,
            blue
        )
    }
}
