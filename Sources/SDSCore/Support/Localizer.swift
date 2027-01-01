// SPDX-License-Identifier: GPL-3.0-or-later
// The texts of the program, from the language files of the original SDS Manager.
//
// language/<code>.ini are the files of SDS Manager for Windows, unchanged. language/extra/ has those
// of the Qt client for what is different outside of Windows, and language/mac/ those of this client.
// The later ones win. A text that a language does not have is shown in English.
import Foundation
import Synchronization

public struct Localizer: Sendable {
    public static let codes = ["en-US", "de-DE", "es-ES", "fr-FR", "hu-HU", "it-IT", "pt-PT", "tr-TR", "zh-CN"]

    public let code: String
    private let texts: [String: String]
    private let fallback: [String: String]

    public init(directory: URL, code: String) {
        self.code = Self.codes.contains(code) ? code : Self.codes[0]
        fallback = Self.load(directory, Self.codes[0])
        texts = self.code == Self.codes[0] ? fallback : Self.load(directory, self.code)
    }

    /// The language file for the first of the wanted languages that there is one for.
    public static func pick(for wanted: [String]) -> String {
        for language in wanted {
            if let exact = codes.first(where: { $0.caseInsensitiveCompare(language) == .orderedSame }) { return exact }
            let prefix = language.prefix { $0 != "-" && $0 != "_" }.lowercased() + "-"
            if let close = codes.first(where: { $0.lowercased().hasPrefix(prefix) }) { return close }
        }
        return codes[0]
    }

    public func contains(_ section: String, _ key: String) -> Bool {
        find(section, key) != nil
    }

    public func text(_ section: String, _ key: String, _ arguments: [String] = []) -> String {
        guard var value = find(section, key) else {
            assertionFailure("Missing text: [\(section)] \(key)")
            return key
        }
        if !arguments.isEmpty { value = Self.format(value, arguments) }
        return value.replacing("{lbrace;}", with: "{").replacing("{rbrace;}", with: "}")
    }

    /// Puts the arguments in place of {0}, {1:N0} and so on. They come formatted, so the part after the colon is not used.
    public static func format(_ pattern: String, _ arguments: [String]) -> String {
        var result = ""
        var rest = pattern[...]
        while let open = rest.firstIndex(of: "{") {
            result += rest[..<open]
            rest = rest[open...]
            guard let close = rest.firstIndex(of: "}"),
                  let index = Int(rest[rest.index(after: open)..<close].prefix { $0 != ":" }), arguments.indices.contains(index) else {
                result += "{"
                rest = rest.dropFirst()
                continue
            }
            result += arguments[index]
            rest = rest[rest.index(after: close)...]
        }
        return result + rest
    }

    /// The text for a label or a button of the Mac: without the "&" of Windows, and without a colon at the end.
    public static func label(_ text: String) -> String {
        var result = text.replacing(/\(&\w\)/, with: "").replacing(/&(.)/) { $0.output.1 }
        while let last = result.last, last == ":" || last == "：" || last.isWhitespace { result.removeLast() }
        return result
    }

    private func find(_ section: String, _ key: String) -> String? {
        let name = section + "/" + key
        return texts[name] ?? fallback[name]
    }

    private static func load(_ directory: URL, _ code: String) -> [String: String] {
        var texts: [String: String] = [:]
        for folder in ["", "extra/", "mac/"] {
            let file = directory.appending(path: folder + code + ".ini")
            guard let data = try? Data(contentsOf: file) else {
                assertionFailure("The language file \(file.path) cannot be read")
                continue
            }
            read(String(decoding: data, as: UTF8.self), into: &texts)
        }
        return texts
    }

    static func read(_ content: String, into texts: inout [String: String]) {
        var section = ""
        // By scalars: "\r\n" is a single Character.
        for scalars in content.unicodeScalars.split(whereSeparator: { $0 == "\n" || $0 == "\r" }) {
            var line = Substring(scalars)
            if line.unicodeScalars.first == "\u{FEFF}" { line = Substring(line.unicodeScalars.dropFirst()) }
            if line.hasPrefix(";") { continue }
            if line.hasPrefix("["), line.hasSuffix("]") {
                section = line.dropFirst().dropLast() + "/"
            } else if let equals = line.firstIndex(of: "="), equals > line.startIndex {
                texts[section + line[..<equals]] = String(line[line.index(after: equals)...])
                    .replacing("{quot;}", with: "\"").replacing("{crlf;}", with: "\n")
                    .replacing("{space;}", with: " ").replacing("{tab;}", with: "\t")
            }
        }
    }

    // MARK: The language of the program

    private static let shared = Mutex<Localizer?>(nil)

    /// Has to be set before the first text is shown. macOS starts a program again when its language is changed.
    public static func use(_ localizer: Localizer) {
        shared.withLock { $0 = localizer }
    }

    public static var current: Localizer? { shared.withLock { $0 } }
}

/// A text in the language of the program.
public func tr(_ section: String, _ key: String, _ arguments: String...) -> String {
    Localizer.current?.text(section, key, arguments) ?? key
}

/// The same for a label or a button.
public func trLabel(_ section: String, _ key: String) -> String {
    Localizer.label(tr(section, key))
}
