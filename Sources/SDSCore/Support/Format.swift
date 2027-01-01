// SPDX-License-Identifier: GPL-3.0-or-later
// Values as texts for the user.
import Foundation

/// The name of a value from a fixed list, such as the status of a job; the value itself when it has none.
public func valueText(_ kind: String, _ value: String?) -> String {
    guard let value, !value.isEmpty else { return "" }
    let key = kind + "." + value
    guard let texts = Localizer.current, texts.contains("Values", key) else { return value }
    return texts.text("Values", key)
}

public enum Format {
    public static func bytes(_ bytes: Int64?) -> String {
        guard let bytes else { return "" }
        let units = ["B", "KB", "MB", "GB", "TB"]
        var value = Double(bytes), unit = 0
        while value >= 1024, unit < units.count - 1 {
            value /= 1024
            unit += 1
        }
        return value.formatted(.number.precision(.fractionLength(unit == 0 ? 0 : 1))) + " " + valueText("Unit", units[unit])
    }

    public static func date(_ date: Date?) -> String {
        date?.formatted(date: .numeric, time: .shortened) ?? ""
    }

    /// A day such as "2025-06-01", which has no time zone.
    public static func day(_ text: String?) -> String {
        guard let text, let day = try? Date(String(text.prefix(10)), strategy: .iso8601.year().month().day()) else { return text ?? "" }
        var style = Date.FormatStyle(date: .numeric, time: .omitted)
        style.timeZone = .gmt
        return day.formatted(style)
    }

    public static func number(_ value: (some BinaryInteger)?) -> String {
        value.map { Int64($0).formatted() } ?? ""
    }

    public static func list(_ values: [String]?) -> String {
        (values ?? []).filter { !$0.isEmpty }.joined(separator: ", ")
    }

    public static func filters(_ filters: [Filter]?) -> String {
        guard let filters, !filters.isEmpty else { return tr("DriverGroupsPage", "None.Label") }
        return filters.map { "\(valueText("FilterType", $0.type)) \(valueText("FilterPolicy", $0.policy)): \(list($0.values))" }.joined(separator: "; ")
    }

    /// \\server\share as smb://server/share.
    public static func shareURL(_ path: String?) -> URL? {
        let parts = (path ?? "").split(whereSeparator: { $0 == "\\" || $0 == "/" }).map { RestClient.segment(String($0)) }
        return parts.count < 2 ? nil : URL(string: "smb://" + parts.joined(separator: "/"))
    }
}

extension Job {
    public var isFinished: Bool { status == "Succeeded" || status == "Failed" }
    /// With what went wrong.
    public var summary: String { [description, error].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " - ") }
    public var progressText: String {
        status == "Queued" ? tr("JobProgress", "Waiting.Label") : "\(Int(progress ?? 0))%"
    }
}
