import Foundation
import Testing

/// 0.9.12: the strings the input-hook work added exist in the catalog with
/// every shipped language, and each translation keeps the English string's
/// placeholders (%@, %d, %lld, positions ignored, and <token>-style tokens).
/// Only placeholders are compared here; wording is reviewed by a person.
private let packageRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
private let languages = ["de", "fr", "es", "ja", "zh-Hans", "pt-BR", "it", "ko"]

/// Source keys, as Scripts/l10n.py writes them (interpolations as %@).
let inputHookStrings = [
    "%@ is running and watches the keyboard, so an automatic run leaves it alone; close it and the next run upgrades it",
    "An app that watches your keyboard (a dictation, launcher or key-remapping app) is never upgraded while it is open, even with \"Don't quit running apps\" on.",
    "Tankard will quit %@ before upgrading it, because it watches your keyboard, and won't reopen it. Save your work in it first. macOS may ask you to allow it again in Privacy & Security.",
    "Tankard will quit %@ before upgrading them, because they watch your keyboard, and won't reopen them. Save your work in them first. macOS may ask you to allow them again in Privacy & Security.",
    "%@ is running and \"Don't quit running apps during upgrades\" is on, so its upgrade was held. Quit it, then upgrade again.",
    "%@ didn't quit, so its upgrade was held. Quit it yourself, then upgrade again.",
    "%@ was updated and is closed. Reopen it when ready; macOS may ask you to grant Accessibility again.",
    "%@ was closed for its upgrade, which didn't finish, and is still closed. Reopen it when ready.",
    "%@ is running, but Tankard can't tell which app to quit, so its upgrade was held. Quit it yourself, then upgrade again.",
    "%@ upgrade held: Tankard can't safely tell if it's running. Quit it if it's open, then run in Terminal: brew upgrade --cask %@",
    "%@ upgrade held: it is running. Quit it, then run in Terminal: brew upgrade --cask %@",
]

private func placeholders(_ s: String) -> [String] {
    let text = s.replacingOccurrences(of: "%%", with: "")
    let ns = text as NSString
    let spec = try! NSRegularExpression(pattern: #"%(?:\d+\$)?[-+ 0#]*\d*(?:\.\d+)?(?:ll|l|h|hh|z|t|j|L|q)?[@dDiuUxXoOfeEgGcCsSpaA]"#)
    let tok = try! NSRegularExpression(pattern: #"<[A-Za-z][A-Za-z0-9_-]*>"#)
    let r = NSRange(location: 0, length: ns.length)
    return (spec.matches(in: text, range: r) + tok.matches(in: text, range: r)).map {
        ns.substring(with: $0.range).replacingOccurrences(of: #"^%\d+\$"#, with: "%", options: .regularExpression)
    }.sorted()
}

struct V0912InputHookLocalizationTests {
    func catalog() throws -> [String: [String: Any]] {
        let data = try Data(contentsOf: packageRoot.appendingPathComponent("Resources/Localizable.xcstrings"))
        let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        return try #require(json["strings"] as? [String: [String: Any]])
    }

    @Test func everyNewStringIsInTheCatalogWithEveryLanguage() throws {
        let strings = try catalog()
        var problems: [String] = []
        for key in inputHookStrings {
            guard let entry = strings[key] else { problems.append("missing key: \(key.prefix(50))"); continue }
            let locs = entry["localizations"] as? [String: [String: Any]] ?? [:]
            for lang in languages {
                let value = (locs[lang]?["stringUnit"] as? [String: Any])?["value"] as? String
                if value?.isEmpty != false { problems.append("\(lang): \(key.prefix(50))") }
            }
        }
        #expect(problems.isEmpty, "\(problems)")
    }

    @Test func everyTranslationKeepsTheEnglishPlaceholders() throws {
        let strings = try catalog()
        var problems: [String] = []
        var checked = 0
        for key in inputHookStrings {
            let locs = (strings[key]?["localizations"] as? [String: [String: Any]]) ?? [:]
            for lang in languages {
                guard let value = (locs[lang]?["stringUnit"] as? [String: Any])?["value"] as? String else { continue }
                checked += 1
                if placeholders(value) != placeholders(key) { problems.append("\(lang): \(placeholders(value)) vs \(placeholders(key)): \(key.prefix(40))") }
            }
        }
        #expect(checked == inputHookStrings.count * languages.count, "checked \(checked) translations")
        #expect(problems.isEmpty, "\(problems)")
    }

    @Test func theCheckSeesAMissingPlaceholder() {
        #expect(placeholders("%@ was closed") != placeholders("was closed"))
        #expect(placeholders("%1$@ and %2$lld") == placeholders("%lld then %@"))
        #expect(placeholders("Open <app> now") != placeholders("Open now"))
    }
}
