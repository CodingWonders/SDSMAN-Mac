// SPDX-License-Identifier: GPL-3.0-or-later
// Checks of what the user types, before the server sees it.
import Foundation

public enum Input {
    /// A name that can be a file or folder on the server.
    public static func isFileName(_ text: String) -> Bool {
        !text.contains { "\\/:*?\"<>|".contains($0) } && text != "." && text != ".."
    }

    public static func wholeNumber(_ text: String) -> Int64? {
        Int32(text.trimmingCharacters(in: .whitespaces)).map(Int64.init)
    }

    private static func hexDigits(_ text: String, besides others: String) -> String? {
        let digits = text.filter { !others.contains($0) }
        return digits.allSatisfy { $0.isASCII && $0.isHexDigit } ? digits.uppercased() : nil
    }

    /// AA-BB-CC-DD-EE-FF, or nil when the text is no MAC address.
    public static func mac(_ text: String) -> String? {
        guard let digits = hexDigits(text, besides: "-:. "), digits.count == 12 else { return nil }
        let all = Array(digits)
        return stride(from: 0, to: 12, by: 2).map { String(all[$0..<$0 + 2]) }.joined(separator: "-")
    }

    /// With hyphens and without braces, or nil when the text is no GUID.
    public static func guid(_ text: String) -> String? {
        guard let digits = hexDigits(text, besides: "-{} "), digits.count == 32 else { return nil }
        var rest = Substring(digits), parts: [Substring] = []
        for length in [8, 4, 4, 4, 12] {
            parts.append(rest.prefix(length))
            rest = rest.dropFirst(length)
        }
        return parts.joined(separator: "-")
    }

    /// Why a computer cannot have this name, or nil.
    public static func problem(withComputerName name: String) -> String? {
        if name.isEmpty { return tr("ComputerAddWizard", "EnterComputerName.Message") }
        let isAllowed = name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
        return name.count > 15 || !isAllowed || name.allSatisfy(\.isNumber) ? tr("ComputerAddWizard", "ComputerNameCanHaveUp.Message") : nil
    }

    /// Reads an unattend file and checks that it is XML.
    public static func unattend(at file: URL) throws -> String {
        let data = try Data(contentsOf: file)
        let parser = XMLParser(data: data)
        guard parser.parse() else {
            throw SDSError(tr("SettingsPage", "NotValidXMLFile.Message", file.lastPathComponent, parser.parserError?.localizedDescription ?? ""))
        }
        // Windows tools like to save UTF-16.
        var used = String.Encoding.utf8
        guard let text = String(data: data, encoding: .utf8) ?? (try? String(contentsOf: file, usedEncoding: &used)) else {
            throw SDSError(tr("SettingsPage", "NotValidXMLFile.Message", file.lastPathComponent, ""))
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FEFF}")))
    }
}

/// "Image deleted." or "3 images deleted."
public func countText(_ count: Int, _ what: String, _ detail: String = "") -> String {
    tr("Items", what + (count == 1 ? ".One" : ".Many"), count.formatted(), detail)
}

/// A question about items, with their names.
public func askAbout(_ question: String, _ names: [String], note: String = "") -> (title: String, text: String) {
    if names.count == 1 { return (tr("Items", question + ".One", names[0]), note) }
    var lines = Array(names.prefix(names.count > 11 ? 10 : 11))
    if lines.count < names.count { lines.append(tr("Items", "More", (names.count - lines.count).formatted())) }
    return (tr("Items", question + ".Many", names.count.formatted()), lines.joined(separator: "\n") + (note.isEmpty ? "" : "\n\n" + note))
}

/// What came of doing something with each item.
public struct Outcome<T: Sendable>: Sendable {
    public var left: [T] = []
    public var problem: String?
    /// Throws when some items are left, because they failed or because the user cancelled.
    public func check() throws {
        if let problem { throw SDSError(problem) }
        if !left.isEmpty { throw CancellationError() }
    }
}

/// Does something with each item. One that fails does not stop the others.
public func forEach<T: Sendable>(_ items: [T], name: (T) -> String, isolation: isolated (any Actor)? = #isolation,
                                  _ work: (T) async throws -> Void) async -> Outcome<T> {
    var left: [T] = [], problems: [String] = []
    for (index, item) in items.enumerated() {
        if Task.isCancelled {
            left += items[index...]
            break
        }
        do {
            try await work(item)
        } catch is CancellationError {
            left.append(item)
        } catch {
            left.append(item)
            problems.append((items.count == 1 ? "" : name(item) + ": ") + error.localizedDescription)
        }
    }
    return Outcome(left: left, problem: problems.isEmpty ? nil : problems.joined(separator: "\n"))
}
