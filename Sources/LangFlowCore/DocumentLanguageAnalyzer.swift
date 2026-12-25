// Detects the main language of a piece of text and maps it to a keyboard input source.
import Foundation
import NaturalLanguage

/// Result of checking what language a document or screen text uses.
public enum DocumentLanguageOutcome: Equatable, Sendable {
    case detected(languageCode: String, ratio: Double, breakdown: [String: Double])
    case bilingualAmbiguous(breakdown: [String: Double])
    case insufficientText
}

/// Counts different writing systems (Han, Latin, Kana, etc.) to guess the main language.
public enum DocumentLanguageAnalyzer {
    private enum ScriptKind: Hashable {
        case han
        case kana
        case hangul
        case latin
        case cyrillic
        case arabic
        case greek
        case devanagari
        case thai
        case hebrew
    }

    private struct LatinChunk {
        var words: [String] = []
        var totalLetters: Int = 0
        var units: Double = 0
    }

    public static func analyze(
        text: String,
        threshold: Double = DocumentLanguageSettings.defaultThreshold,
        minUnits: Double = 15.0,
        isTitleOnly: Bool = false
    ) -> DocumentLanguageOutcome {
        let clampedThreshold = min(
            DocumentLanguageSettings.maxThreshold,
            max(DocumentLanguageSettings.minThreshold, threshold)
        )
        let effectiveMinUnits = isTitleOnly ? min(minUnits, 4.0) : max(1.0, minUnits)

        let cleaned = stripNoise(from: text)
        guard !cleaned.isEmpty else {
            return .insufficientText
        }

        var hanUnits: Double = 0
        var kanaUnits: Double = 0
        var hangulUnits: Double = 0
        var latinChunks: [LatinChunk] = []
        var currentLatinChunk = LatinChunk()

        var cyrillicTokens: [String] = []
        var cyrillicUnits: Double = 0
        var arabicTokens: [String] = []
        var arabicUnits: Double = 0
        var greekTokens: [String] = []
        var greekUnits: Double = 0
        var devanagariTokens: [String] = []
        var devanagariUnits: Double = 0
        var thaiUnits: Double = 0
        var hebrewUnits: Double = 0

        func flushLatinToken(_ token: String) {
            guard !token.isEmpty else { return }
            let count = token.unicodeScalars.count
            let unitWeight: Double = (count > 16) ? (Double(count) / 3.5) : 1.8
            currentLatinChunk.words.append(token)
            currentLatinChunk.totalLetters += count
            currentLatinChunk.units += unitWeight
        }

        func flushLatinParagraph() {
            if !currentLatinChunk.words.isEmpty {
                latinChunks.append(currentLatinChunk)
                currentLatinChunk = LatinChunk()
            }
        }

        func flushWordBuffer(_ buffer: inout String, kind: ScriptKind?) {
            guard !buffer.isEmpty, let kind else {
                buffer.removeAll(keepingCapacity: true)
                return
            }
            let word = buffer
            buffer.removeAll(keepingCapacity: true)
            let count = word.unicodeScalars.count
            let unitWeight: Double = (count > 16) ? (Double(count) / 3.5) : 1.8
            switch kind {
            case .latin:
                flushLatinToken(word)
            case .cyrillic:
                cyrillicTokens.append(word)
                cyrillicUnits += unitWeight
            case .arabic:
                arabicTokens.append(word)
                arabicUnits += unitWeight
            case .greek:
                greekTokens.append(word)
                greekUnits += unitWeight
            case .devanagari:
                devanagariTokens.append(word)
                devanagariUnits += unitWeight
            default:
                break
            }
        }

        var wordBuffer = ""
        var activeWordScript: ScriptKind?

        for scalar in cleaned.unicodeScalars {
            if scalar.value == 10 || scalar.value == 13 { // \n or \r
                flushWordBuffer(&wordBuffer, kind: activeWordScript)
                activeWordScript = nil
                flushLatinParagraph()
                continue
            }

            if let script = classifyScalar(scalar) {
                switch script {
                case .han:
                    flushWordBuffer(&wordBuffer, kind: activeWordScript)
                    activeWordScript = nil
                    hanUnits += 1.0
                case .kana:
                    flushWordBuffer(&wordBuffer, kind: activeWordScript)
                    activeWordScript = nil
                    kanaUnits += 1.0
                case .hangul:
                    flushWordBuffer(&wordBuffer, kind: activeWordScript)
                    activeWordScript = nil
                    hangulUnits += 1.0
                case .thai:
                    flushWordBuffer(&wordBuffer, kind: activeWordScript)
                    activeWordScript = nil
                    thaiUnits += 0.5
                case .hebrew:
                    flushWordBuffer(&wordBuffer, kind: activeWordScript)
                    activeWordScript = nil
                    hebrewUnits += 0.6
                case .latin, .cyrillic, .arabic, .greek, .devanagari:
                    if activeWordScript == script {
                        wordBuffer.unicodeScalars.append(scalar)
                    } else {
                        flushWordBuffer(&wordBuffer, kind: activeWordScript)
                        activeWordScript = script
                        wordBuffer.unicodeScalars.append(scalar)
                    }
                }
            } else {
                // Treat apostrophe inside a Latin contraction (don't, l'art) as part of the word
                if activeWordScript == .latin && (scalar.value == 39 || scalar.value == 0x2019) && !wordBuffer.isEmpty {
                    wordBuffer.unicodeScalars.append(scalar)
                } else {
                    flushWordBuffer(&wordBuffer, kind: activeWordScript)
                    activeWordScript = nil
                }
            }
        }
        flushWordBuffer(&wordBuffer, kind: activeWordScript)
        flushLatinParagraph()

        var weights: [String: Double] = [:]

        // CJK disambiguation: Chinese vs Japanese
        let cjkTotal = hanUnits + kanaUnits
        if cjkTotal > 0 {
            if kanaUnits > 0 && (kanaUnits / cjkTotal) >= 0.08 {
                weights["ja", default: 0] += cjkTotal
            } else {
                if hanUnits > 0 {
                    weights["zh", default: 0] += hanUnits
                }
                if kanaUnits > 0 {
                    weights["ja", default: 0] += kanaUnits
                }
            }
        }

        if hangulUnits > 0 {
            weights["ko", default: 0] += hangulUnits
        }

        // Latin chunks resolved with NaturalLanguage
        if !latinChunks.isEmpty {
            let totalLatinLetters = latinChunks.reduce(0) { $0 + $1.totalLetters }
            let totalLatinUnits = latinChunks.reduce(0.0) { $0 + $1.units }

            if latinChunks.count == 1 || totalLatinLetters < 40 {
                let joined = latinChunks.flatMap { $0.words }.joined(separator: " ")
                let lang = detectLatinLanguage(text: joined, letterCount: totalLatinLetters)
                weights[lang, default: 0] += totalLatinUnits
            } else {
                // Detect per substantial paragraph so bilingual Latin docs (e.g. EN + ES) are accurate
                var shortBufferWords: [String] = []
                var shortBufferLetters = 0
                var shortBufferUnits: Double = 0
                var dominantFallbackLang: String?
                var maxChunkUnits: Double = 0

                for chunk in latinChunks {
                    if chunk.totalLetters >= 18 && chunk.words.count >= 4 {
                        let sample = chunk.words.joined(separator: " ")
                        let lang = detectLatinLanguage(text: sample, letterCount: chunk.totalLetters)
                        weights[lang, default: 0] += chunk.units
                        if chunk.units > maxChunkUnits {
                            maxChunkUnits = chunk.units
                            dominantFallbackLang = lang
                        }
                    } else {
                        shortBufferWords.append(contentsOf: chunk.words)
                        shortBufferLetters += chunk.totalLetters
                        shortBufferUnits += chunk.units
                    }
                }

                if shortBufferUnits > 0 {
                    let lang: String
                    if let fallback = dominantFallbackLang, shortBufferLetters < 18 {
                        lang = fallback
                    } else {
                        lang = detectLatinLanguage(
                            text: shortBufferWords.joined(separator: " "),
                            letterCount: shortBufferLetters
                        )
                    }
                    weights[lang, default: 0] += shortBufferUnits
                }
            }
        }

        if cyrillicUnits > 0 {
            let lang = detectLanguageWithFallback(tokens: cyrillicTokens, fallback: "ru")
            weights[lang, default: 0] += cyrillicUnits
        }
        if arabicUnits > 0 {
            let lang = detectLanguageWithFallback(tokens: arabicTokens, fallback: "ar")
            weights[lang, default: 0] += arabicUnits
        }
        if greekUnits > 0 {
            let lang = detectLanguageWithFallback(tokens: greekTokens, fallback: "el")
            weights[lang, default: 0] += greekUnits
        }
        if devanagariUnits > 0 {
            let lang = detectLanguageWithFallback(tokens: devanagariTokens, fallback: "hi")
            weights[lang, default: 0] += devanagariUnits
        }
        if thaiUnits > 0 {
            weights["th", default: 0] += thaiUnits
        }
        if hebrewUnits > 0 {
            weights["he", default: 0] += hebrewUnits
        }

        let totalUnits = weights.values.reduce(0, +)
        guard totalUnits >= effectiveMinUnits else {
            return .insufficientText
        }

        var breakdown: [String: Double] = [:]
        breakdown.reserveCapacity(weights.count)
        for (code, value) in weights {
            breakdown[code] = value / totalUnits
        }

        guard let top = breakdown.max(by: { $0.value < $1.value }) else {
            return .insufficientText
        }

        if top.value >= clampedThreshold {
            return .detected(languageCode: top.key, ratio: top.value, breakdown: breakdown)
        }
        return .bilingualAmbiguous(breakdown: breakdown)
    }

    private static func stripNoise(from raw: String) -> String {
        var result = raw
        // Strip URLs
        result = result.replacingOccurrences(
            of: #"(?i)(https?://\S+|www\.\S+)"#,
            with: " ",
            options: .regularExpression
        )
        // Strip emails
        result = result.replacingOccurrences(
            of: #"\S+@\S+\.\S+"#,
            with: " ",
            options: .regularExpression
        )
        return result
    }

    private static func detectLatinLanguage(text: String, letterCount: Int) -> String {
        guard letterCount >= 18 else {
            return "en"
        }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        let hypotheses = recognizer.languageHypotheses(withMaximum: 2)
        guard let best = hypotheses.max(by: { $0.value < $1.value }) else {
            return "en"
        }
        let normalized = normalizeLanguageCode(best.key.rawValue)
        guard normalized != "und" else { return "en" }
        // Accept non-English Latin classifications only when confidence is strong enough
        if normalized != "en" && best.value < 0.65 {
            return "en"
        }
        // Reject spurious CJK/non-Latin results on pure Latin text
        let nonLatinCodes: Set<String> = ["zh", "ja", "ko", "ru", "uk", "ar", "fa", "he", "th", "el", "hi"]
        if nonLatinCodes.contains(normalized) {
            return "en"
        }
        return normalized
    }

    private static func detectLanguageWithFallback(tokens: [String], fallback: String) -> String {
        let joined = tokens.joined(separator: " ")
        guard joined.count >= 12 else { return fallback }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(joined)
        guard let best = recognizer.languageHypotheses(withMaximum: 1).first,
              best.value >= 0.55 else {
            return fallback
        }
        let normalized = normalizeLanguageCode(best.key.rawValue)
        return normalized == "und" ? fallback : normalized
    }

    public static func normalizeLanguageCode(_ raw: String) -> String {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let sepIndex = lower.firstIndex(where: { $0 == "-" || $0 == "_" }) {
            return String(lower[..<sepIndex])
        }
        return lower
    }

    private static func classifyScalar(_ scalar: Unicode.Scalar) -> ScriptKind? {
        let v = scalar.value
        switch v {
        // Han (CJK Unified Ideographs + Extensions + Compatibility)
        case 0x4E00...0x9FFF,
             0x3400...0x4DBF,
             0xF900...0xFAFF,
             0x20000...0x2A6DF,
             0x2A700...0x2B73F,
             0x2B740...0x2B81F,
             0x2B820...0x2CEAF,
             0x2CEB0...0x2EBEF,
             0x2F800...0x2FA1F:
            return .han
        // Hiragana & Katakana
        case 0x3040...0x309F,
             0x30A0...0x30FF,
             0x31F0...0x31FF,
             0xFF65...0xFF9F:
            return .kana
        // Hangul
        case 0xAC00...0xD7AF,
             0x1100...0x11FF,
             0x3130...0x318F:
            return .hangul
        // Basic Latin letters + Latin-1 Supplement + Latin Extended A/B + Additional
        case 0x0041...0x005A,
             0x0061...0x007A,
             0x00C0...0x00D6,
             0x00D8...0x00F6,
             0x00F8...0x024F,
             0x1E00...0x1EFF:
            return .latin
        // Cyrillic
        case 0x0400...0x04FF,
             0x0500...0x052F:
            return .cyrillic
        // Arabic
        case 0x0600...0x06FF,
             0x0750...0x077F,
             0x08A0...0x08FF:
            return .arabic
        // Greek
        case 0x0370...0x03FF,
             0x1F00...0x1FFF:
            return .greek
        // Devanagari
        case 0x0900...0x097F:
            return .devanagari
        // Thai
        case 0x0E00...0x0E7F:
            return .thai
        // Hebrew
        case 0x0590...0x05FF:
            return .hebrew
        default:
            return nil
        }
    }
}

/// Picks the best enabled macOS input source for a detected language code.
public enum LanguageInputSourceMapper {
    public static func resolveInputSourceID(
        forLanguageCode code: String,
        availableSources: [InputSourceDescriptor],
        overrides: [String: String] = [:]
    ) -> String? {
        let normalizedCode = DocumentLanguageAnalyzer.normalizeLanguageCode(code)
        guard !normalizedCode.isEmpty, !availableSources.isEmpty else {
            return nil
        }

        // 1. Explicit user override for this language code
        if let overrideID = overrides[normalizedCode],
           availableSources.contains(where: { $0.id == overrideID }) {
            return overrideID
        }

        // 2. Match enabled input sources by declared language or ID heuristic
        let matches = availableSources.filter { matchesLanguage($0, normalizedCode: normalizedCode) }
        guard !matches.isEmpty else {
            return nil
        }

        // 3. Sensible defaults: prefer non-IME keyboard layout for English/Latin, IME for CJK
        if normalizedCode == "en" {
            if let abc = matches.first(where: { $0.id == "com.apple.keylayout.ABC" }) {
                return abc.id
            }
            if let us = matches.first(where: { $0.id == "com.apple.keylayout.US" }) {
                return us.id
            }
            if let layout = matches.first(where: { !$0.isIME }) {
                return layout.id
            }
        } else if normalizedCode == "zh" || normalizedCode == "ja" || normalizedCode == "ko" {
            if normalizedCode == "zh",
               let scim = matches.first(where: { $0.isIME && $0.id.lowercased().contains("scim") }) {
                return scim.id
            }
            if let ime = matches.first(where: { $0.isIME }) {
                return ime.id
            }
        } else {
            if let layout = matches.first(where: { !$0.isIME }) {
                return layout.id
            }
        }

        return matches.first?.id
    }

    public static func groupedSourcesByLanguage(
        _ sources: [InputSourceDescriptor]
    ) -> [(languageCode: String, sources: [InputSourceDescriptor])] {
        var groups: [String: [InputSourceDescriptor]] = [:]
        for source in sources {
            let primary = primaryLanguageCode(for: source)
            guard let primary, !primary.isEmpty else { continue }
            groups[primary, default: []].append(source)
        }
        return groups.keys.sorted().compactMap { key in
            guard let items = groups[key], !items.isEmpty else { return nil }
            return (languageCode: key, sources: items)
        }
    }

    public static func displayName(forLanguageCode code: String) -> String {
        let normalized = DocumentLanguageAnalyzer.normalizeLanguageCode(code)
        let locale = L10n.currentLocale
        if let localized = locale.localizedString(forLanguageCode: normalized), !localized.isEmpty {
            return localized
        }
        return normalized.uppercased()
    }

    public static func primaryLanguageCode(for descriptor: InputSourceDescriptor) -> String? {
        if let first = descriptor.languages.first {
            let normalized = DocumentLanguageAnalyzer.normalizeLanguageCode(first)
            if !normalized.isEmpty {
                return normalized
            }
        }
        let lowerID = descriptor.id.lowercased()
        if lowerID.contains("scim") || lowerID.contains("tcim") || lowerID.contains("sogou") || lowerID.contains("rime") {
            return "zh"
        }
        if lowerID.contains("keylayout.abc") || lowerID.contains("keylayout.us") {
            return "en"
        }
        if lowerID.contains("kotoeri") || lowerID.contains("japanese") {
            return "ja"
        }
        if lowerID.contains("korean") {
            return "ko"
        }
        return nil
    }

    private static func matchesLanguage(_ descriptor: InputSourceDescriptor, normalizedCode: String) -> Bool {
        for raw in descriptor.languages {
            let lower = raw.lowercased()
            if lower == normalizedCode || lower.hasPrefix(normalizedCode + "-") || lower.hasPrefix(normalizedCode + "_") {
                return true
            }
        }
        let lowerID = descriptor.id.lowercased()
        switch normalizedCode {
        case "zh":
            return lowerID.contains("scim") || lowerID.contains("tcim") || lowerID.contains("sogou") || lowerID.contains("rime")
        case "en":
            return lowerID.contains("keylayout.abc") || lowerID.contains("keylayout.us")
        case "ja":
            return lowerID.contains("kotoeri") || lowerID.contains("japanese")
        case "ko":
            return lowerID.contains("korean")
        default:
            return false
        }
    }
}
