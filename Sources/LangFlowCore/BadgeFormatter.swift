import Foundation

public enum BadgeFormatter {
    public static func shortBadge(id: String, localizedName: String, languages: [String] = []) -> String {
        let lowerID = id.lowercased()
        let lowerName = localizedName.lowercased()
        let langs = languages.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "_", with: "-").lowercased() }
        let primary = langs.first ?? ""

        if lowerID.contains("rime") || lowerID.contains("squirrel") || lowerName.contains("鼠须管") { return "鼠" }
        if isSimplifiedChinese(lowerID: lowerID, lowerName: lowerName, primary: primary, all: langs) { return "中" }
        if isTraditionalChinese(lowerID: lowerID, lowerName: lowerName, primary: primary, all: langs) { return "繁" }
        if isJapanese(lowerID: lowerID, lowerName: lowerName, primary: primary) {
            if lowerID.contains("katakana") || lowerName.contains("katakana") || lowerName.contains("片仮") || lowerName.contains("片假") { return "ア" }
            if lowerID.contains("roman") || lowerName.contains("romaji") || lowerName.contains("alphanumeric") || lowerName.contains("英数") { return "Aあ" }
            return "あ"
        }
        if isKorean(lowerID: lowerID, lowerName: lowerName, primary: primary) { return "한" }
        if primary == "zh" || primary.hasPrefix("zh-") { return "中" }

        if !primary.isEmpty {
            let base = primary.split(separator: "-").first.map(String.init) ?? primary
            if base != "mul", base != "und", base.count >= 2, base.allSatisfy({ $0.isASCII && $0.isLetter }) {
                return String(base.prefix(2)).uppercased()
            }
        }
        if lowerID.contains(".abc") || lowerName == "abc" || (lowerID.contains("us") && lowerID.contains("keylayout"))
            || lowerName.contains("u.s.") || lowerName.contains("british") || lowerName.contains("english") {
            return "EN"
        }
        let filtered = localizedName.filter { $0.isLetter || $0.isNumber }
        return filtered.isEmpty ? "IN" : String(filtered.prefix(2)).uppercased()
    }

    private static func isSimplifiedChinese(lowerID: String, lowerName: String, primary: String, all: [String]) -> Bool {
        if lowerID.contains("tcim") || lowerName.contains("traditional") || lowerName.contains("繁")
            || lowerName.contains("注音") || lowerName.contains("倉頡") || lowerName.contains("速成") { return false }
        return primary == "zh-hans" || primary.hasPrefix("zh-hans-") || primary == "zh-cn" || primary == "zh-sg"
            || all.contains("zh-hans") || ["scim", "sogou", "wetype", "wechatinput", "baidu.inputmethod", "qqinput"].contains(where: lowerID.contains)
            || ["simplified", "简体", "拼音", "五笔", "双拼"].contains(where: lowerName.contains)
    }

    private static func isTraditionalChinese(lowerID: String, lowerName: String, primary: String, all: [String]) -> Bool {
        primary == "zh-hant" || primary.hasPrefix("zh-hant-") || primary == "zh-tw" || primary == "zh-hk" || primary == "zh-mo"
            || all.contains("zh-hant") || ["tcim", "zhuyin", "cangjie", "sucheng", "dayi"].contains(where: lowerID.contains)
            || ["traditional", "繁体", "繁體", "注音", "倉頡", "速成"].contains(where: lowerName.contains)
    }

    private static func isJapanese(lowerID: String, lowerName: String, primary: String) -> Bool {
        primary == "ja" || primary.hasPrefix("ja-")
            || ["kotoeri", "japanese", "atok", "google.inputmethod.japanese"].contains(where: lowerID.contains)
            || ["hiragana", "katakana", "japanese", "日本語", "平仮名", "片仮名"].contains(where: lowerName.contains)
    }

    private static func isKorean(lowerID: String, lowerName: String, primary: String) -> Bool {
        primary == "ko" || primary.hasPrefix("ko-")
            || ["korean", "hangul", "2set", "3set"].contains(where: lowerID.contains)
            || ["korean", "hangul", "한글", "두벌식", "세벌식"].contains(where: lowerName.contains)
    }
}
