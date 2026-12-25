// Creates short 1-2 letter badges (like EN, 中, あ) for each keyboard input source.
import Foundation

public enum BadgeFormatter {
    /// Returns a short badge label for any macOS keyboard layout or input method.
    public static func shortBadge(id: String, localizedName: String, languages: [String] = []) -> String {
        let lowerID = id.lowercased()
        let lowerName = localizedName.lowercased()
        let normalizedLangs = languages.map { normalizeLanguageTag($0) }
        let primaryLang = normalizedLangs.first ?? ""

        // 1. Third-party & macOS CJK input methods with distinct scripts / modes
        if lowerID.contains("rime") || lowerID.contains("squirrel") || lowerName.contains("鼠须管") {
            return "鼠"
        }

        if isSimplifiedChinese(lowerID: lowerID, lowerName: lowerName, primaryLang: primaryLang, allLangs: normalizedLangs) {
            return "中"
        }

        if isTraditionalChinese(lowerID: lowerID, lowerName: lowerName, primaryLang: primaryLang, allLangs: normalizedLangs) {
            return "繁"
        }

        if isJapanese(lowerID: lowerID, lowerName: lowerName, primaryLang: primaryLang) {
            if lowerID.contains("katakana") || lowerName.contains("katakana") || lowerName.contains("片仮") || lowerName.contains("片假") {
                return "ア"
            }
            if lowerID.contains("roman") || lowerName.contains("romaji") || lowerName.contains("alphanumeric") || lowerName.contains("英数") {
                return "Aあ"
            }
            return "あ"
        }

        if isKorean(lowerID: lowerID, lowerName: lowerName, primaryLang: primaryLang) {
            return "한"
        }

        // 2. General Chinese fallback if tagged plain "zh"
        if primaryLang == "zh" || primaryLang.hasPrefix("zh-") {
            return "中"
        }

        // 3. Universal BCP-47 / ISO-639 language code handling covering ALL macOS languages
        if !primaryLang.isEmpty {
            let base = primaryLang.split(separator: "-").first.map(String.init) ?? primaryLang
            if base == "mul" || base == "und" {
                // Fall through to name-based heuristics
            } else if base.count >= 2 && base.allSatisfy({ $0.isASCII && $0.isLetter }) {
                return String(base.prefix(2)).uppercased()
            }
        }

        // 4. Common English / Latin layout names when languages metadata is absent
        if lowerID.contains(".abc") || lowerName == "abc"
            || lowerID.contains("us") && lowerID.contains("keylayout")
            || lowerName.contains("u.s.") || lowerName.contains("british")
            || lowerName.contains("english") {
            return "EN"
        }

        // 5. Fallback: first 2 letters/characters of localized name
        let filtered = localizedName.filter { $0.isLetter || $0.isNumber }
        if filtered.isEmpty {
            return "IN"
        }
        return String(filtered.prefix(2)).uppercased()
    }

    private static func normalizeLanguageTag(_ tag: String) -> String {
        tag.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "_", with: "-")
            .lowercased()
    }

    private static func isSimplifiedChinese(
        lowerID: String,
        lowerName: String,
        primaryLang: String,
        allLangs: [String]
    ) -> Bool {
        if lowerID.contains("tcim") || lowerName.contains("traditional") || lowerName.contains("繁") || lowerName.contains("注音") || lowerName.contains("倉頡") || lowerName.contains("速成") {
            return false
        }
        return primaryLang == "zh-hans"
            || primaryLang.hasPrefix("zh-hans-")
            || primaryLang == "zh-cn"
            || primaryLang == "zh-sg"
            || allLangs.contains("zh-hans")
            || lowerID.contains("scim")
            || lowerID.contains("sogou")
            || lowerID.contains("wetype")
            || lowerID.contains("wechatinput")
            || lowerID.contains("baidu.inputmethod")
            || lowerID.contains("qqinput")
            || lowerName.contains("simplified")
            || lowerName.contains("简体")
            || lowerName.contains("拼音")
            || lowerName.contains("五笔")
            || lowerName.contains("双拼")
    }

    private static func isTraditionalChinese(
        lowerID: String,
        lowerName: String,
        primaryLang: String,
        allLangs: [String]
    ) -> Bool {
        return primaryLang == "zh-hant"
            || primaryLang.hasPrefix("zh-hant-")
            || primaryLang == "zh-tw"
            || primaryLang == "zh-hk"
            || primaryLang == "zh-mo"
            || allLangs.contains("zh-hant")
            || lowerID.contains("tcim")
            || lowerID.contains("zhuyin")
            || lowerID.contains("cangjie")
            || lowerID.contains("sucheng")
            || lowerID.contains("dayi")
            || lowerName.contains("traditional")
            || lowerName.contains("繁体")
            || lowerName.contains("繁體")
            || lowerName.contains("注音")
            || lowerName.contains("倉頡")
            || lowerName.contains("速成")
    }

    private static func isJapanese(lowerID: String, lowerName: String, primaryLang: String) -> Bool {
        return primaryLang == "ja"
            || primaryLang.hasPrefix("ja-")
            || lowerID.contains("kotoeri")
            || lowerID.contains("japanese")
            || lowerID.contains("atok")
            || lowerID.contains("google.inputmethod.japanese")
            || lowerName.contains("hiragana")
            || lowerName.contains("katakana")
            || lowerName.contains("japanese")
            || lowerName.contains("日本語")
            || lowerName.contains("平仮名")
            || lowerName.contains("片仮名")
    }

    private static func isKorean(lowerID: String, lowerName: String, primaryLang: String) -> Bool {
        return primaryLang == "ko"
            || primaryLang.hasPrefix("ko-")
            || lowerID.contains("korean")
            || lowerID.contains("hangul")
            || lowerID.contains("2set")
            || lowerID.contains("3set")
            || lowerName.contains("korean")
            || lowerName.contains("hangul")
            || lowerName.contains("한글")
            || lowerName.contains("두벌식")
            || lowerName.contains("세벌식")
    }
}
