import Foundation
import Testing
@testable import DonDep

/// Checks Resources/{en,vi}.lproj against each other. `scripts/check-strings.sh` checks them against the code.
@Suite struct LocalizationTests {
    static let resources = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appending(path: "Resources")
    static let languages = ["en", "vi"]

    static func lproj(_ language: String) -> URL { resources.appending(path: "\(language).lproj") }

    static func strings(_ language: String, table: String = "Localizable") throws -> [String: String] {
        let data = try Data(contentsOf: lproj(language).appending(path: "\(table).strings"))
        return try #require(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: String])
    }

    static func stringsdict(_ language: String) throws -> [String: [String: Any]] {
        let data = try Data(contentsOf: lproj(language).appending(path: "Localizable.stringsdict"))
        return try #require(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: [String: Any]])
    }

    /// Format specifiers in argument order (positional ones sorted by position), without `%%`.
    static func specifiers(_ text: String) -> [String] {
        let pattern = /%(?:(\d+)\$)?[-+ #0']*\d*(?:\.\d+)?(hh|h|ll|l|q|L|z|t|j)?([@dDiuUxXoOfFeEgGcCsSpaA%])/
        var found: [(position: Int, spec: String)] = []
        for (index, match) in text.matches(of: pattern).enumerated() where match.3 != "%" {
            found.append((match.1.flatMap { Int($0) } ?? index + 1, "%" + (match.2.map(String.init) ?? "") + match.3))
        }
        return found.sorted { $0.position < $1.position }.map(\.spec)
    }

    @Test func everyKeyExistsInBothLanguages() throws {
        let english = try Set(Self.strings("en").keys), vietnamese = try Set(Self.strings("vi").keys)
        #expect(english.subtracting(vietnamese).sorted() == [], "missing in vi.lproj/Localizable.strings")
        #expect(vietnamese.subtracting(english).sorted() == [], "missing in en.lproj/Localizable.strings")

        let englishPlurals = try Set(Self.stringsdict("en").keys), vietnamesePlurals = try Set(Self.stringsdict("vi").keys)
        #expect(englishPlurals.subtracting(vietnamesePlurals).sorted() == [], "missing in vi.lproj/Localizable.stringsdict")
        #expect(vietnamesePlurals.subtracting(englishPlurals).sorted() == [], "missing in en.lproj/Localizable.stringsdict")
        // A key in both files of one language would silently prefer the plural one.
        #expect(english.intersection(englishPlurals).sorted() == [])

        let englishInfo = try Set(Self.strings("en", table: "InfoPlist").keys)
        #expect(englishInfo == (try Set(Self.strings("vi", table: "InfoPlist").keys)))
    }

    /// A key listed twice keeps only its last value, silently: merged branches that add the same word must share one line.
    @Test func noKeyIsListedTwice() throws {
        let entry = /^"((?:[^"\\]|\\.)*)"\s*=/
        for language in Self.languages {
            let text = try String(contentsOf: Self.lproj(language).appending(path: "Localizable.strings"), encoding: .utf8)
            var seen = Set<String>(), repeated: [String] = []
            for line in text.split(separator: "\n") {
                if let key = line.firstMatch(of: entry)?.1, !seen.insert(String(key)).inserted { repeated.append(String(key)) }
            }
            #expect(repeated == [], "\(language).lproj/Localizable.strings")
        }
    }

    @Test func translationsKeepTheFormatSpecifiers() throws {
        #expect(Self.specifiers("Đã chọn %lld · %@, 50%%") == ["%lld", "%@"])
        #expect(Self.specifiers("%2$@ trong %1$lld") == ["%lld", "%@"])
        #expect(Self.specifiers("%d of %@") != Self.specifiers("%@ of %lld"))
        for language in Self.languages {
            for (key, value) in try Self.strings(language) {
                #expect(Self.specifiers(value) == Self.specifiers(key), "\(language): \"\(key)\" = \"\(value)\"")
            }
        }
    }

    @Test func englishValuesMatchTheSourceText() throws {
        // Keys are the English text in the code, so English values only differ when a key is reworded.
        for (key, value) in try Self.strings("en") {
            #expect(value == key, "en: \"\(key)\" = \"\(value)\"")
        }
    }

    @Test func pluralFormsKeepTheFormatSpecifiers() throws {
        for language in Self.languages {
            for (key, entry) in try Self.stringsdict(language) {
                let format = try #require(entry["NSStringLocalizedFormatKey"] as? String, "\(language): \(key)")
                let variables = entry.compactMapValues { $0 as? [String: String] }
                #expect(!variables.isEmpty, "\(language): \(key) has no plural variable")
                for (name, rule) in variables {
                    #expect(rule["NSStringFormatSpecTypeKey"] == "NSStringPluralRuleType")
                    #expect(rule["other"] != nil, "\(language): \(key) needs an \"other\" form")
                    let forms = rule.filter { ["zero", "one", "two", "few", "many", "other"].contains($0.key) }
                    for (form, text) in forms {
                        var expanded = format.replacingOccurrences(of: "%#@\(name)@", with: text)
                        for (other, otherRule) in variables where other != name {
                            expanded = expanded.replacingOccurrences(of: "%#@\(other)@", with: otherRule["other"] ?? "")
                        }
                        #expect(Self.specifiers(expanded) == Self.specifiers(key), "\(language): \(key) [\(form)] = \"\(expanded)\"")
                    }
                }
            }
        }
    }

    @Test func bundlesResolveStringsAndPlurals() throws {
        let english = try #require(Bundle(url: Self.lproj("en"))), vietnamese = try #require(Bundle(url: Self.lproj("vi")))
        let vi = Locale(identifier: "vi"), en = Locale(identifier: "en")
        #expect(String(localized: "Move to Trash", bundle: vietnamese, locale: vi) == "Đưa vào Thùng rác")
        #expect(String(localized: "Used in the last \(7) days", bundle: vietnamese, locale: vi) == "Dùng trong 7 ngày qua")
        #expect(String(localized: "\(1) items", bundle: english, locale: en) == "1 item")
        #expect(String(localized: "\(3) items", bundle: english, locale: en) == "3 items")
        #expect(String(localized: "\(1) items", bundle: vietnamese, locale: vi) == "1 mục")
        #expect(String(localized: "Move \(1) files to the Trash?", bundle: english, locale: en) == "Move 1 file to the Trash?")
        #expect(String(localized: "Move \(4) files to the Trash?", bundle: vietnamese, locale: vi) == "Đưa 4 tệp vào Thùng rác?")
        // A plural followed by another argument.
        #expect(String(localized: "\(1) items · \("2 GB")", bundle: english, locale: en) == "1 item · 2 GB")
        #expect(String(localized: "\(5) items · \("2 GB")", bundle: english, locale: en) == "5 items · 2 GB")
        #expect(String(localized: "\(5) items · \("2 GB")", bundle: vietnamese, locale: vi) == "5 mục · 2 GB")
        #expect(String(localized: "across \(1) cleans", bundle: english, locale: en) == "across 1 clean")
        #expect(String(localized: "in \(12) duplicates", bundle: vietnamese, locale: vi) == "trong 12 bản trùng")
        #expect(String(localized: "Put back \(2) items.", bundle: vietnamese, locale: vi) == "Đã khôi phục 2 mục.")
    }

    @Test func untranslatedBuildsFallBackToEnglish() {
        // Tests run without DonDep's bundle, as do strings with no entry yet: the English source text shows.
        #expect(Module.largeFiles.title == "Large & Old Files")
        #expect(RemovalPolicy.Refusal.locked.description == "It is locked.")
        let outcome = Cleaner.Outcome(removed: [URL(filePath: "/tmp/a")])
        #expect(Cleaner.summary(of: outcome, freed: 0, verb: "Cleaned").hasPrefix("Cleaned 1 "))
    }
}
