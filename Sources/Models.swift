import Foundation
import SwiftData

typealias Client = SchemaV5.Client
typealias WorkTask = SchemaV5.WorkTask
typealias TimeEntry = SchemaV5.TimeEntry

enum MoneyFormatting {
    static func format(_ value: Double, suffix: String = "₽") -> String {
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "ru_RU")
        formatter.numberStyle = .decimal
        formatter.minimumFractionDigits = 2
        formatter.maximumFractionDigits = 2
        let number = formatter.string(from: NSNumber(value: value)) ?? String(format: "%.2f", value)
        let cleanSuffix = suffix.trimmingCharacters(in: .whitespacesAndNewlines)
        return cleanSuffix.isEmpty ? number : "\(number) \(cleanSuffix)"
    }

    static func groupedTotal(entries: [TimeEntry], clients: [Client]) -> String {
        var totals: [String: Double] = [:]
        for entry in entries {
            let suffix = entry.task?.client?.currencySuffix
                ?? clients.first(where: { $0.name == entry.clientName })?.currencySuffix
                ?? "₽"
            totals[suffix, default: 0] += entry.cost
        }
        guard !totals.isEmpty else { return format(0) }
        return totals.keys.sorted().map { suffix in
            format(totals[suffix] ?? 0, suffix: suffix)
        }.joined(separator: " · ")
    }
}
