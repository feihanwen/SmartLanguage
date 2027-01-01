import Foundation
import NaturalLanguage
import os

public enum DocumentLanguageOutcome: Equatable, Sendable {
    case detected(languageCode: String, ratio: Double, breakdown: [String: Double])
    case bilingualAmbiguous(breakdown: [String: Double])
    case insufficientText
}

public enum DocumentLanguageAnalyzer {
    private enum ScriptKind: Hashable {
        case han, kana, hangul, latin, cyrillic, arabic, greek, devanagari, thai, hebrew
    }

    private struct LatinChunk {
        var totalLetters: Int = 0
        var units: Double = 0
        var enScore: Int = 0
        var esScore: Int = 0
        var frScore: Int = 0
        var deScore: Int = 0
        var itScore: Int = 0
        var ptScore: Int = 0
        var hasESDiacritic: Bool = false
        var hasFRDiacritic: Bool = false
        var hasDEDiacritic: Bool = false
        var hasPTDiacritic: Bool = false
        var startUTF8: Int = -1
        var endUTF8: Int = -1
        var wordCount: Int = 0
    }

    private struct RecognizerBox: @unchecked Sendable {
        var instance: NLLanguageRecognizer?
    }

    private static let sharedRecognizer = OSAllocatedUnfairLock(initialState: RecognizerBox())

    private static func withRecognizer<T: Sendable>(_ body: @Sendable (NLLanguageRecognizer) -> T) -> T {
        sharedRecognizer.withLock { box in
            let rec = box.instance ?? {
                let created = NLLanguageRecognizer()
                box.instance = created
                return created
            }()
            rec.reset()
            return body(rec)
        }
    }

    private static let minorScriptFallbacks: [(ScriptKind, String)] = [
        (.cyrillic, "ru"),
        (.arabic, "ar"),
        (.greek, "el"),
        (.devanagari, "hi")
    ]

    public static func analyze(
        text: String,
        threshold: Double = DocumentLanguageSettings.defaultThreshold,
        minUnits: Double = 15.0,
        isTitleOnly: Bool = false
    ) -> DocumentLanguageOutcome {
        let clampedThreshold = min(DocumentLanguageSettings.maxThreshold, max(DocumentLanguageSettings.minThreshold, threshold))
        let effectiveMinUnits = isTitleOnly ? min(minUnits, 4.0) : max(1.0, minUnits)
        guard !text.isEmpty else { return .insufficientText }

        var hanUnits: Double = 0
        var kanaUnits: Double = 0
        var hangulUnits: Double = 0
        var thaiUnits: Double = 0
        var hebrewUnits: Double = 0

        var latinChunks: [LatinChunk] = []
        var currentLatin = LatinChunk()
        var scriptWordBuckets: [ScriptKind: (words: [Range<String.Index>], units: Double)] = [:]

        var wordStart: String.Index?
        var wordScalarCount = 0
        var activeScript: ScriptKind?
        var wordHasNonASCII = false
        var wordDiacritics: UInt8 = 0 // bit0: es, bit1: fr, bit2: de, bit3: pt

        @inline(__always)
        func tokenWeight(_ count: Int) -> Double {
            (count > 16) ? (Double(count) / 3.5) : 1.8
        }

        func flushLatinChunk() {
            if currentLatin.wordCount > 0 {
                latinChunks.append(currentLatin)
                currentLatin = LatinChunk()
            }
        }

        func flushWord(end: String.Index) {
            guard let start = wordStart, let kind = activeScript, wordScalarCount > 0 else {
                wordStart = nil
                wordScalarCount = 0
                activeScript = nil
                wordHasNonASCII = false
                wordDiacritics = 0
                return
            }
            let w = tokenWeight(wordScalarCount)
            if kind == .latin {
                currentLatin.wordCount &+= 1
                currentLatin.totalLetters &+= wordScalarCount
                currentLatin.units += w
                let sOff = start.utf16Offset(in: text)
                let eOff = end.utf16Offset(in: text)
                if currentLatin.startUTF8 < 0 { currentLatin.startUTF8 = sOff }
                currentLatin.endUTF8 = eOff
                if wordDiacritics & 1 != 0 { currentLatin.hasESDiacritic = true }
                if wordDiacritics & 2 != 0 { currentLatin.hasFRDiacritic = true }
                if wordDiacritics & 4 != 0 { currentLatin.hasDEDiacritic = true }
                if wordDiacritics & 8 != 0 { currentLatin.hasPTDiacritic = true }
                scoreLatinWord(text[start..<end], hasNonASCII: wordHasNonASCII, into: &currentLatin)
            } else {
                var bucket = scriptWordBuckets[kind] ?? (words: [], units: 0)
                bucket.words.append(start..<end)
                bucket.units += w
                scriptWordBuckets[kind] = bucket
            }
            wordStart = nil
            wordScalarCount = 0
            activeScript = nil
            wordHasNonASCII = false
            wordDiacritics = 0
        }

        let scalars = text.unicodeScalars
        var idx = scalars.startIndex
        let endIdx = scalars.endIndex

        while idx < endIdx {
            let scalar = scalars[idx]
            let v = scalar.value

            if v == 10 || v == 13 {
                flushWord(end: idx)
                flushLatinChunk()
                idx = scalars.index(after: idx)
                continue
            }

            // Skip whitespace-delimited URLs and email addresses inline in a single pass.
            if (v == 104 || v == 72 || v == 119 || v == 87) && wordStart == nil {
                if let skipEnd = matchURLTokenEnd(in: text, from: idx) {
                    idx = skipEnd
                    continue
                }
            }

            if v > 32 && v < 127 && wordStart == nil && isEmailStartCandidate(scalar) {
                // Only scan ahead when an '@' appears before whitespace.
                if let skipEnd = matchEmailTokenEnd(in: text, from: idx) {
                    idx = skipEnd
                    continue
                }
            }

            if let script = classifyScalar(scalar) {
                switch script {
                case .han, .kana, .hangul, .thai, .hebrew:
                    flushWord(end: idx)
                    switch script {
                    case .han: hanUnits += 1.0
                    case .kana: kanaUnits += 1.0
                    case .hangul: hangulUnits += 1.0
                    case .thai: thaiUnits += 0.5
                    case .hebrew: hebrewUnits += 0.6
                    default: break
                    }
                case .latin, .cyrillic, .arabic, .greek, .devanagari:
                    if activeScript != script {
                        flushWord(end: idx)
                        activeScript = script
                        wordStart = idx
                    }
                    wordScalarCount &+= 1
                    if script == .latin && v >= 0x80 {
                        wordHasNonASCII = true
                        wordDiacritics |= diacriticMask(v)
                    }
                }
            } else if activeScript == .latin && (v == 39 || v == 0x2019) && wordScalarCount > 0 {
                wordScalarCount &+= 1
            } else if v == 64 && wordStart != nil {
                // Embedded '@' inside an ASCII token: abort the buffered word and skip the email tail.
                wordStart = nil
                wordScalarCount = 0
                activeScript = nil
                wordHasNonASCII = false
                wordDiacritics = 0
                var scan = scalars.index(after: idx)
                while scan < endIdx {
                    let sv = scalars[scan].value
                    if sv <= 32 || sv >= 127 { break }
                    scan = scalars.index(after: scan)
                }
                idx = scan
                continue
            } else {
                flushWord(end: idx)
            }
            idx = scalars.index(after: idx)
        }
        flushWord(end: endIdx)
        flushLatinChunk()

        var weights: [String: Double] = [:]

        let cjkTotal = hanUnits + kanaUnits
        if cjkTotal > 0 {
            if kanaUnits > 0 && (kanaUnits / cjkTotal) >= 0.08 {
                weights["ja", default: 0] += cjkTotal
            } else {
                if hanUnits > 0 { weights["zh", default: 0] += hanUnits }
                if kanaUnits > 0 { weights["ja", default: 0] += kanaUnits }
            }
        }
        if hangulUnits > 0 { weights["ko", default: 0] += hangulUnits }

        if !latinChunks.isEmpty {
            let totalLatinLetters = latinChunks.reduce(0) { $0 + $1.totalLetters }
            let totalLatinUnits = latinChunks.reduce(0.0) { $0 + $1.units }

            if latinChunks.count == 1 || totalLatinLetters < 40 {
                var merged = latinChunks[0]
                if latinChunks.count > 1 {
                    for chunk in latinChunks.dropFirst() {
                        merged.enScore &+= chunk.enScore
                        merged.esScore &+= chunk.esScore
                        merged.frScore &+= chunk.frScore
                        merged.deScore &+= chunk.deScore
                        merged.itScore &+= chunk.itScore
                        merged.ptScore &+= chunk.ptScore
                        merged.hasESDiacritic = merged.hasESDiacritic || chunk.hasESDiacritic
                        merged.hasFRDiacritic = merged.hasFRDiacritic || chunk.hasFRDiacritic
                        merged.hasDEDiacritic = merged.hasDEDiacritic || chunk.hasDEDiacritic
                        merged.hasPTDiacritic = merged.hasPTDiacritic || chunk.hasPTDiacritic
                        merged.totalLetters &+= chunk.totalLetters
                        merged.units += chunk.units
                    }
                    merged.startUTF8 = latinChunks.first!.startUTF8
                    merged.endUTF8 = latinChunks.last!.endUTF8
                }
                let lang = detectLatinChunk(merged, in: text)
                weights[lang, default: 0] += totalLatinUnits
            } else {
                var shortUnits: Double = 0
                var shortLetters = 0
                var shortMerged = LatinChunk()
                var dominantFallback: String?
                var maxChunkUnits: Double = 0

                for chunk in latinChunks {
                    if chunk.totalLetters >= 18 && chunk.wordCount >= 4 {
                        let lang = detectLatinChunk(chunk, in: text)
                        weights[lang, default: 0] += chunk.units
                        if chunk.units > maxChunkUnits {
                            maxChunkUnits = chunk.units
                            dominantFallback = lang
                        }
                    } else {
                        shortUnits += chunk.units
                        shortLetters &+= chunk.totalLetters
                        shortMerged.enScore &+= chunk.enScore
                        shortMerged.esScore &+= chunk.esScore
                        shortMerged.frScore &+= chunk.frScore
                        shortMerged.deScore &+= chunk.deScore
                        shortMerged.itScore &+= chunk.itScore
                        shortMerged.ptScore &+= chunk.ptScore
                        if shortMerged.startUTF8 < 0 { shortMerged.startUTF8 = chunk.startUTF8 }
                        shortMerged.endUTF8 = chunk.endUTF8
                        shortMerged.totalLetters = shortLetters
                    }
                }
                if shortUnits > 0 {
                    let lang = (dominantFallback != nil && shortLetters < 18)
                        ? dominantFallback!
                        : detectLatinChunk(shortMerged, in: text)
                    weights[lang, default: 0] += shortUnits
                }
            }
        }

        for (kind, fallback) in minorScriptFallbacks {
            if let bucket = scriptWordBuckets[kind], bucket.units > 0 {
                let lang = detectMinorScript(text: text, ranges: bucket.words, fallback: fallback)
                weights[lang, default: 0] += bucket.units
            }
        }
        if thaiUnits > 0 { weights["th", default: 0] += thaiUnits }
        if hebrewUnits > 0 { weights["he", default: 0] += hebrewUnits }

        let totalUnits = weights.values.reduce(0, +)
        guard totalUnits >= effectiveMinUnits else { return .insufficientText }

        var breakdown: [String: Double] = [:]
        breakdown.reserveCapacity(weights.count)
        var topCode = ""
        var topRatio = -1.0
        for (k, v) in weights {
            let ratio = v / totalUnits
            breakdown[k] = ratio
            if ratio > topRatio {
                topRatio = ratio
                topCode = k
            }
        }
        guard !topCode.isEmpty else { return .insufficientText }
        if topRatio >= clampedThreshold {
            return .detected(languageCode: topCode, ratio: topRatio, breakdown: breakdown)
        }
        return .bilingualAmbiguous(breakdown: breakdown)
    }

    @inline(__always)
    private static func isEmailStartCandidate(_ scalar: Unicode.Scalar) -> Bool {
        let v = scalar.value
        return (v >= 48 && v <= 57) || (v >= 65 && v <= 90) || (v >= 97 && v <= 122)
    }

    private static func matchURLTokenEnd(in text: String, from start: String.Index) -> String.Index? {
        let utf8 = text.utf8
        let remaining = utf8.distance(from: start, to: utf8.endIndex)
        guard remaining >= 8 else { return nil }

        func eqCI(_ offset: Int, _ target: UInt8) -> Bool {
            let i = utf8.index(start, offsetBy: offset)
            let b = utf8[i]
            return ((b >= 65 && b <= 90) ? (b &+ 32) : b) == target
        }

        let isHTTP = eqCI(0, 104) && eqCI(1, 116) && eqCI(2, 116) && eqCI(3, 112)
            && ((eqCI(4, 58) && eqCI(5, 47) && eqCI(6, 47))
                || (eqCI(4, 115) && eqCI(5, 58) && eqCI(6, 47) && eqCI(7, 47)))
        let isWWW = eqCI(0, 119) && eqCI(1, 119) && eqCI(2, 119) && eqCI(3, 46)
        guard isHTTP || isWWW else { return nil }

        var cur = start
        while cur < utf8.endIndex {
            let b = utf8[cur]
            if b <= 32 || b >= 127 { break }
            cur = utf8.index(after: cur)
        }
        return cur
    }

    private static func matchEmailTokenEnd(in text: String, from start: String.Index) -> String.Index? {
        let utf8 = text.utf8
        var cur = start
        var sawAt = false
        var sawDotAfterAt = false
        var charsAfterDot = 0
        while cur < utf8.endIndex {
            let b = utf8[cur]
            if b <= 32 || b >= 127 { break }
            if b == 64 {
                if cur == start { return nil }
                sawAt = true
            } else if sawAt {
                if b == 46 {
                    sawDotAfterAt = true
                    charsAfterDot = 0
                } else if sawDotAfterAt {
                    charsAfterDot &+= 1
                }
            }
            cur = utf8.index(after: cur)
        }
        return (sawAt && sawDotAfterAt && charsAfterDot >= 2) ? cur : nil
    }

    @inline(__always)
    private static func diacriticMask(_ v: UInt32) -> UInt8 {
        switch v {
        case 0x00F1, 0x00D1, 0x00BF, 0x00A1: return 1          // es: ñ ¿ ¡
        case 0x0153, 0x0152, 0x00E8, 0x00EA, 0x00EB, 0x00EE, 0x00EF, 0x00FB, 0x00E0: return 2 // fr
        case 0x00DF, 0x00E4, 0x00F6, 0x00FC, 0x00C4, 0x00D6, 0x00DC: return 4 // de: ß ä ö ü
        case 0x00E3, 0x00F5, 0x00C3, 0x00D5: return 8          // pt: ã õ
        default: return 0
        }
    }

    @inline(__always)
    private static func lowerASCII(_ b: UInt8) -> UInt8 {
        (b >= 65 && b <= 90) ? (b &+ 32) : b
    }

    private static func scoreLatinWord(_ word: Substring, hasNonASCII: Bool, into chunk: inout LatinChunk) {
        if hasNonASCII { return }
        let utf8 = word.utf8
        let len = utf8.count
        guard len >= 2 && len <= 6 else { return }
        let s = utf8.startIndex
        @inline(__always) func b(_ i: Int) -> UInt8 { lowerASCII(utf8[utf8.index(s, offsetBy: i)]) }

        switch len {
        case 2:
            let c0 = b(0), c1 = b(1)
            if (c0 == 111 && c1 == 102) || (c0 == 116 && c1 == 111) || (c0 == 105 && c1 == 115)
                || (c0 == 105 && c1 == 110) || (c0 == 111 && c1 == 110) || (c0 == 97 && c1 == 116)
                || (c0 == 98 && c1 == 121) || (c0 == 111 && c1 == 114) || (c0 == 97 && c1 == 115) {
                chunk.enScore &+= 2
            } else if (c0 == 101 && c1 == 108) || (c0 == 101 && c1 == 110) || (c0 == 101 && c1 == 115) {
                chunk.esScore &+= 2
            } else if (c0 == 108 && c1 == 101) || (c0 == 101 && c1 == 116) || (c0 == 100 && c1 == 117)
                || (c0 == 97 && c1 == 117) || (c0 == 99 && c1 == 101) || (c0 == 117 && c1 == 110) {
                chunk.frScore &+= 2
            } else if (c0 == 108 && c1 == 97) {
                chunk.esScore &+= 1; chunk.frScore &+= 1; chunk.itScore &+= 1
            } else if (c0 == 100 && c1 == 101) {
                chunk.esScore &+= 1; chunk.frScore &+= 1; chunk.ptScore &+= 1
            } else if (c0 == 105 && c1 == 108) || (c0 == 100 && c1 == 105) {
                chunk.itScore &+= 2
            } else if (c0 == 122 && c1 == 117) || (c0 == 105 && c1 == 109) {
                chunk.deScore &+= 2
            } else if (c0 == 100 && c1 == 111) || (c0 == 110 && c1 == 97) || (c0 == 110 && c1 == 111) {
                chunk.ptScore &+= 2
            }
        case 3:
            let c0 = b(0), c1 = b(1), c2 = b(2)
            if (c0 == 116 && c1 == 104 && c2 == 101) || (c0 == 97 && c1 == 110 && c2 == 100)
                || (c0 == 102 && c1 == 111 && c2 == 114) || (c0 == 97 && c1 == 114 && c2 == 101)
                || (c0 == 110 && c1 == 111 && c2 == 116) || (c0 == 111 && c1 == 117 && c2 == 114)
                || (c0 == 104 && c1 == 97 && c2 == 115) {
                chunk.enScore &+= 3
            } else if (c0 == 108 && c1 == 111 && c2 == 115) || (c0 == 108 && c1 == 97 && c2 == 115)
                || (c0 == 100 && c1 == 101 && c2 == 108) || (c0 == 117 && c1 == 110 && c2 == 97)
                || (c0 == 112 && c1 == 111 && c2 == 114) {
                chunk.esScore &+= 3
            } else if (c0 == 108 && c1 == 101 && c2 == 115) || (c0 == 100 && c1 == 101 && c2 == 115)
                || (c0 == 117 && c1 == 110 && c2 == 101) || (c0 == 101 && c1 == 115 && c2 == 116)
                || (c0 == 97 && c1 == 117 && c2 == 120) || (c0 == 115 && c1 == 117 && c2 == 114) {
                chunk.frScore &+= 3
            } else if (c0 == 100 && c1 == 101 && c2 == 114) || (c0 == 100 && c1 == 105 && c2 == 101)
                || (c0 == 100 && c1 == 97 && c2 == 115) || (c0 == 117 && c1 == 110 && c2 == 100)
                || (c0 == 105 && c1 == 115 && c2 == 116) || (c0 == 118 && c1 == 111 && c2 == 110) {
                chunk.deScore &+= 3
            } else if (c0 == 99 && c1 == 104 && c2 == 101) || (c0 == 103 && c1 == 108 && c2 == 105)
                || (c0 == 112 && c1 == 101 && c2 == 114) || (c0 == 99 && c1 == 111 && c2 == 110) {
                chunk.itScore &+= 3
            } else if (c0 == 113 && c1 == 117 && c2 == 101) {
                chunk.esScore &+= 2; chunk.frScore &+= 2; chunk.ptScore &+= 2
            } else if (c0 == 99 && c1 == 111 && c2 == 109) || (c0 == 100 && c1 == 111 && c2 == 115) {
                chunk.ptScore &+= 3
            }
        case 4:
            let w = word.utf8.map(lowerASCII)
            if w == [116, 104, 105, 115] || w == [116, 104, 97, 116] || w == [119, 105, 116, 104] || w == [102, 114, 111, 109] || w == [104, 97, 118, 101] || w == [119, 105, 108, 108] {
                chunk.enScore &+= 4
            } else if w == [112, 97, 114, 97] || w == [101, 115, 116, 101] || w == [101, 115, 116, 97] || w == [99, 111, 109, 111] {
                chunk.esScore &+= 3
            } else if w == [100, 97, 110, 115] || w == [112, 111, 117, 114] || w == [97, 118, 101, 99] || w == [115, 111, 110, 116] || w == [112, 108, 117, 115] {
                chunk.frScore &+= 4
            } else if w == [110, 105, 99, 104] || w == [101, 105, 110, 101] || w == [97, 117, 99, 104] || w == [115, 105, 110, 100] {
                chunk.deScore &+= 4
            } else if w == [100, 101, 108, 108] || w == [115, 111, 110, 111] || w == [110, 101, 108, 108] {
                chunk.itScore &+= 3
            }
        case 5:
            let w = word.utf8.map(lowerASCII)
            if w == [119, 104, 105, 99, 104] || w == [116, 104, 101, 105, 114] || w == [111, 116, 104, 101, 114] {
                chunk.enScore &+= 4
            } else if w == [115, 111, 98, 114, 101] || w == [101, 110, 116, 114, 101] || w == [104, 97, 115, 116, 97] {
                chunk.esScore &+= 3
            } else if w == [110, 105, 99, 104, 116] || w == [101, 105, 110, 101, 114] {
                chunk.deScore &+= 4
            }
        default:
            break
        }
    }

    private static func detectLatinChunk(_ chunk: LatinChunk, in text: String) -> String {
        guard chunk.totalLetters >= 18 else { return "en" }

        let scores: [(String, Int)] = [
            ("en", chunk.enScore),
            ("es", chunk.esScore + (chunk.hasESDiacritic ? 4 : 0)),
            ("fr", chunk.frScore + (chunk.hasFRDiacritic ? 4 : 0)),
            ("de", chunk.deScore + (chunk.hasDEDiacritic ? 4 : 0)),
            ("it", chunk.itScore),
            ("pt", chunk.ptScore + (chunk.hasPTDiacritic ? 4 : 0))
        ]
        var best = ("en", 0)
        var runnerUp = 0
        for item in scores {
            if item.1 > best.1 {
                runnerUp = best.1
                best = item
            } else if item.1 > runnerUp {
                runnerUp = item.1
            }
        }
        if best.1 >= 5 && best.1 >= runnerUp + 3 {
            return best.0
        }

        // Fall back to shared NLLanguageRecognizer on a bounded slice when stopwords are ambiguous.
        guard chunk.startUTF8 >= 0, chunk.endUTF8 > chunk.startUTF8 else { return "en" }
        let start = String.Index(utf16Offset: chunk.startUTF8, in: text)
        let maxEnd = min(chunk.endUTF8, chunk.startUTF8 + 240)
        let end = String.Index(utf16Offset: maxEnd, in: text)
        let sample = String(text[start..<end])
        return detectLatinWithNL(sample)
    }

    private static func detectLatinWithNL(_ sample: String) -> String {
        withRecognizer { recognizer in
            recognizer.processString(sample)
            guard let best = recognizer.languageHypotheses(withMaximum: 2).max(by: { $0.value < $1.value }) else {
                return "en"
            }
            let normalized = normalizeLanguageCode(best.key.rawValue)
            guard normalized != "und" else { return "en" }
            if normalized != "en" && best.value < 0.65 { return "en" }
            let nonLatin: Set<String> = ["zh", "ja", "ko", "ru", "uk", "ar", "fa", "he", "th", "el", "hi"]
            return nonLatin.contains(normalized) ? "en" : normalized
        }
    }

    private static func detectMinorScript(text: String, ranges: [Range<String.Index>], fallback: String) -> String {
        var joined = ""
        joined.reserveCapacity(160)
        for r in ranges {
            if !joined.isEmpty { joined.append(" ") }
            joined.append(contentsOf: text[r])
            if joined.count >= 160 { break }
        }
        guard joined.count >= 12 else { return fallback }
        let sample = joined
        return withRecognizer { recognizer in
            recognizer.processString(sample)
            guard let best = recognizer.languageHypotheses(withMaximum: 1).first, best.value >= 0.55 else {
                return fallback
            }
            let normalized = normalizeLanguageCode(best.key.rawValue)
            return normalized == "und" ? fallback : normalized
        }
    }

    public static func normalizeLanguageCode(_ raw: String) -> String {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let sepIndex = lower.firstIndex(where: { $0 == "-" || $0 == "_" }) {
            return String(lower[..<sepIndex])
        }
        return lower
    }

    @inline(__always)
    private static func classifyScalar(_ scalar: Unicode.Scalar) -> ScriptKind? {
        let v = scalar.value
        if v < 0x80 {
            if (v >= 0x41 && v <= 0x5A) || (v >= 0x61 && v <= 0x7A) { return .latin }
            return nil
        }
        switch v {
        case 0x4E00...0x9FFF, 0x3400...0x4DBF, 0xF900...0xFAFF,
             0x20000...0x2A6DF, 0x2A700...0x2B73F, 0x2B740...0x2B81F,
             0x2B820...0x2CEAF, 0x2CEB0...0x2EBEF, 0x2F800...0x2FA1F:
            return .han
        case 0x3040...0x309F, 0x30A0...0x30FF, 0x31F0...0x31FF, 0xFF65...0xFF9F:
            return .kana
        case 0xAC00...0xD7AF, 0x1100...0x11FF, 0x3130...0x318F:
            return .hangul
        case 0x00C0...0x00D6, 0x00D8...0x00F6, 0x00F8...0x024F, 0x1E00...0x1EFF:
            return .latin
        case 0x0400...0x04FF, 0x0500...0x052F:
            return .cyrillic
        case 0x0600...0x06FF, 0x0750...0x077F, 0x08A0...0x08FF:
            return .arabic
        case 0x0370...0x03FF, 0x1F00...0x1FFF:
            return .greek
        case 0x0900...0x097F:
            return .devanagari
        case 0x0E00...0x0E7F:
            return .thai
        case 0x0590...0x05FF:
            return .hebrew
        default:
            return nil
        }
    }
}

public enum LanguageInputSourceMapper {
    public static func resolveInputSourceID(
        forLanguageCode code: String,
        availableSources: [InputSourceDescriptor],
        overrides: [String: String] = [:]
    ) -> String? {
        let normalizedCode = DocumentLanguageAnalyzer.normalizeLanguageCode(code)
        guard !normalizedCode.isEmpty, !availableSources.isEmpty else { return nil }
        if let overrideID = overrides[normalizedCode], availableSources.contains(where: { $0.id == overrideID }) {
            return overrideID
        }
        let matches = availableSources.filter { matchesLanguage($0, normalizedCode: normalizedCode) }
        guard !matches.isEmpty else { return nil }

        if normalizedCode == "en" {
            if let abc = matches.first(where: { $0.id == "com.apple.keylayout.ABC" }) { return abc.id }
            if let us = matches.first(where: { $0.id == "com.apple.keylayout.US" }) { return us.id }
            if let layout = matches.first(where: { !$0.isIME }) { return layout.id }
        } else if normalizedCode == "zh" || normalizedCode == "ja" || normalizedCode == "ko" {
            if normalizedCode == "zh", let scim = matches.first(where: { $0.isIME && $0.id.lowercased().contains("scim") }) {
                return scim.id
            }
            if let ime = matches.first(where: { $0.isIME }) { return ime.id }
        } else if let layout = matches.first(where: { !$0.isIME }) {
            return layout.id
        }
        return matches.first?.id
    }

    public static func groupedSourcesByLanguage(
        _ sources: [InputSourceDescriptor]
    ) -> [(languageCode: String, sources: [InputSourceDescriptor])] {
        var groups: [String: [InputSourceDescriptor]] = [:]
        for source in sources {
            guard let primary = primaryLanguageCode(for: source), !primary.isEmpty else { continue }
            groups[primary, default: []].append(source)
        }
        return groups.sorted { $0.key < $1.key }.map { (languageCode: $0.key, sources: $0.value) }
    }

    public static func displayName(forLanguageCode code: String) -> String {
        let normalized = DocumentLanguageAnalyzer.normalizeLanguageCode(code)
        if let localized = L10n.currentLocale.localizedString(forLanguageCode: normalized), !localized.isEmpty {
            return localized
        }
        return normalized.uppercased()
    }

    public static func primaryLanguageCode(for descriptor: InputSourceDescriptor) -> String? {
        if let first = descriptor.languages.first {
            let normalized = DocumentLanguageAnalyzer.normalizeLanguageCode(first)
            if !normalized.isEmpty { return normalized }
        }
        return inferredLanguageCodeFromID(descriptor.id)
    }

    private static func inferredLanguageCodeFromID(_ id: String) -> String? {
        let lowerID = id.lowercased()
        if lowerID.contains("scim") || lowerID.contains("tcim") || lowerID.contains("sogou") || lowerID.contains("rime") {
            return "zh"
        }
        if lowerID.contains("keylayout.abc") || lowerID.contains("keylayout.us") { return "en" }
        if lowerID.contains("kotoeri") || lowerID.contains("japanese") { return "ja" }
        if lowerID.contains("korean") { return "ko" }
        return nil
    }

    private static func matchesLanguage(_ descriptor: InputSourceDescriptor, normalizedCode: String) -> Bool {
        for raw in descriptor.languages {
            let lower = raw.lowercased()
            if lower == normalizedCode || lower.hasPrefix(normalizedCode + "-") || lower.hasPrefix(normalizedCode + "_") {
                return true
            }
        }
        return inferredLanguageCodeFromID(descriptor.id) == normalizedCode
    }
}
