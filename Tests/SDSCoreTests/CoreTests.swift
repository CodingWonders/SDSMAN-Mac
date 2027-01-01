// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import SDSCore

@Suite struct EndpointTests {
    init() { _ = english }

    @Test(arguments: [
        ("server", true, "https://server:8352/"), ("server", false, "http://server:8350/"), (" server:99 ", true, "https://server:99/"),
        ("https://sds.example.com/admin?x=1", true, "https://sds.example.com:8352/"), ("http://server:81/", true, "https://server:81/"),
        ("10.0.0.5", true, "https://10.0.0.5:8352/"), ("fe80::1", true, "https://[fe80::1]:8352/"), ("[fe80::1]:99", false, "http://[fe80::1]:99/"),
        ("http://[fe80::1]:99/", false, "http://[fe80::1]:99/"), ("bücher.example", true, "https://xn--bcher-kva.example:8352/"),
    ]) func reads(typed: String, https: Bool, base: String) throws {
        #expect(try Endpoint(typed, https: https).base == base)
    }

    @Test(arguments: ["", "  ", "two words", "user@server", "user:secret@server", "server:0", "server:70000", "server:x", "https://", "a%20b"])
    func refuses(typed: String) {
        #expect(throws: SDSError.self) { try Endpoint(typed, https: true) }
    }
}

@Suite struct LocalizerTests {
    @Test func formats() {
        #expect(Localizer.format("{0} {1:N0} {2} {x", ["a{1}", "5"]) == "a{1} 5 {2} {x")
    }

    @Test func labels() {
        #expect(Localizer.label("&MAC address:") == "MAC address")
        #expect(Localizer.label("Se&lect File...") == "Select File...")
        #expect(Localizer.label("A && B") == "A & B")
        #expect(Localizer.label("文件(&F)：") == "文件")
    }

    @Test func picks() {
        #expect(Localizer.pick(for: ["de"]) == "de-DE")
        #expect(Localizer.pick(for: ["ja", "zh-Hans-CN"]) == "zh-CN")
        #expect(Localizer.pick(for: ["pt-BR"]) == "pt-PT")
        #expect(Localizer.pick(for: ["ja"]) == "en-US")
    }

    @Test(arguments: Localizer.codes) func reads(code: String) {
        let texts = Localizer(directory: languages, code: code)
        #expect(texts.code == code)
        #expect(texts.contains("LanguageFileInformation", "LanguageName"))
        #expect(texts.text("MainForm", "PasswordCouldNotSavedWindows.Message", ["!"]).contains("\n\n!"))
        for key in ["HttpWarning.Message", "LocalNetwork.Message", "CertificateNotTrusted.Message"] {
            let text = texts.text("Mac", key, ["HOST"])
            #expect(!text.contains("{0}"))
            if code != "en-US" { #expect(text != Localizer(directory: languages, code: "en-US").text("Mac", key, ["HOST"])) }
        }
    }

    /// Every text that the sources ask for has to be there.
    @Test func hasAllTexts() throws {
        let texts = Localizer(directory: languages, code: "en-US")
        let files = try #require(FileManager.default.enumerator(at: project.appending(path: "Sources"), includingPropertiesForKeys: nil))
        var count = 0
        func check(_ section: String, _ key: String, _ file: URL) {
            #expect(texts.contains(section, key), "[\(section)] \(key) in \(file.lastPathComponent)")
            count += 1
        }
        for case let file as URL in files where file.pathExtension == "swift" {
            let source = try String(contentsOf: file, encoding: .utf8)
            // The key may depend on something: tr("Section", isNew ? "One.Label" : "Other.Label", ...).
            for match in source.matches(of: /\btr(?:Label)?\("(\w+)", ([^,\n]*)/) {
                for key in match.2.prefix(while: { $0 != ")" }).matches(of: /"(\w+\.[\w.]+)"/) { check(String(match.1), String(key.1), file) }
            }
            for match in source.matches(of: /\b(?:countText|askAbout)\([^\n]*?"([A-Z]\w+\.\w+)"(?: : "([A-Z]\w+\.\w+)")?/) {
                for key in [match.1, match.2 ?? match.1] {
                    check("Items", key + ".One", file)
                    check("Items", key + ".Many", file)
                }
            }
            // Short names for a section hold until the next one with the same letter.
            let helpers = source.matches(of: /(?:func ([A-Z])\(_ key: String\) -> String|let ([A-Z]) =) \{ trLabel\("(\w+)"/).map { (letter: String($0.1 ?? $0.2 ?? ""), section: String($0.3), start: $0.range.upperBound) }
            for (index, helper) in helpers.enumerated() {
                let end = helpers[(index + 1)...].first { $0.letter == helper.letter }?.start ?? source.endIndex
                for use in source[helper.start..<end].matches(of: try Regex<(Substring, Substring)>("\\b\(helper.letter)\\(\"([\\w.]+)\"\\)")) { check(helper.section, String(use.1), file) }
            }
        }
        #expect(count > 500)
    }
}

@Suite struct ModelTests {
    @Test func times() throws {
        let second = try #require(Date(server: "2026-01-02T03:04:05Z"))
        #expect(abs(try #require(Date(server: "2026-01-02T03:04:05.1234567Z")).timeIntervalSince(second) - 0.1234567) < 0.0001)
        #expect(Date(server: "2026-01-02T05:04:05+02:00") == second)
        #expect(Date(server: "2026-01-02T03:04:05") == second)
        #expect(Date(server: "yesterday") == nil)
    }

    @Test func identifiersKeepTheirKind() throws {
        let ids = try JSONDecoder().decode([ItemID].self, from: Data(#"[7,"7"]"#.utf8))
        #expect(ids.map(\.description) == ["7", "7"])
        #expect(String(decoding: try JSONEncoder().encode(ids), as: UTF8.self) == #"[7,"7"]"#)
    }

    @Test func refusals() {
        _ = english
        let fields = RestClient.refusal(400, Data(#"{"title":"Bad","detail":"Not valid.","errors":{"name":["Too long."]}}"#.utf8))
        #expect(fields.message == "Not valid.\nname: Too long." && fields.isExplained)
        let plain = RestClient.refusal(403, Data("<html>".utf8))
        #expect(plain.message == "Your account is not allowed to do this." && !plain.isExplained)
    }

    @Test func segments() {
        #expect(RestClient.segment("Ä/b c&?") == "%C3%84%2Fb%20c%26%3F")
    }
}

@Suite struct FormatTests {
    init() { _ = english }

    @Test func formats() throws {
        #expect(Format.bytes(512) == "512 B")
        #expect(Format.bytes(16_123_456_789).hasSuffix(" GB"))
        #expect(Format.shareURL(#"\\sds.example.com\my images"#)?.absoluteString == "smb://sds.example.com/my%20images")
        #expect(Format.shareURL("") == nil)
        #expect(Format.day("2025-06-01").contains("2025") && Format.day("?") == "?")
        #expect(valueText("JobStatus", "Failed") == "Failed" && valueText("JobStatus", "Brand new") == "Brand new")
        #expect(Format.filters([Filter(type: "Model", policy: "Include", values: ["A", "B"])]) == "Model Include: A, B")
    }
}

@Suite struct PreferencesTests {
    @Test func remembers() throws {
        let name = "sdsman-test-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let preferences = Preferences(defaults)
        #expect(preferences.useHttps && preferences.serverAddress.isEmpty && preferences.colorMode == .system)
        preferences.useHttps = false
        preferences.serverAddress = "server:1"
        preferences.colorMode = .dark
        let again = Preferences(defaults)
        #expect(!again.useHttps && again.serverAddress == "server:1" && again.colorMode == .dark)
    }
}
