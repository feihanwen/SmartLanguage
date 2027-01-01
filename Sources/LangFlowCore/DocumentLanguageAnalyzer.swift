import Foundation
import NaturalLanguage
import os

public enum DocumentLanguageOutcome: Equatable, Sendable {
    case detected(languageCode: String, ratio: Double, breakdown: [String: Double])
    case bilingualAmbiguous(breakdown: [String: Double])
    case insufficientText
}

public enum DocumentLanguageAnalyzer {
    private enum ScriptKind: Int {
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
        var diacritics: UInt8 = 0
        var startByte: Int = -1
        var endByte: Int = -1
        var wordCount: Int = 0

        var maxScore: Int {
            let es = esScore + ((diacritics & 1 != 0) ? 4 : 0)
            let fr = frScore + ((diacritics & 2 != 0) ? 4 : 0)
            let de = deScore + ((diacritics & 4 != 0) ? 4 : 0)
            let pt = ptScore + ((diacritics & 8 != 0) ? 4 : 0)
            return max(enScore, max(es, max(fr, max(de, max(itScore, pt)))))
        }
    }

    private struct MinorBucket {
        var ranges: [(Int, Int)] = []
        var byteCount: Int = 0
        var units: Double = 0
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

    public static func analyze(
        text: String,
        threshold: Double = DocumentLanguageSettings.defaultThreshold,
        minUnits: Double = 15.0,
        isTitleOnly: Bool = false
    ) -> DocumentLanguageOutcome {
        let clampedThreshold = min(DocumentLanguageSettings.maxThreshold, max(DocumentLanguageSettings.minThreshold, threshold))
        let effectiveMinUnits = isTitleOnly ? min(minUnits, 4.0) : max(1.0, minUnits)
        guard !text.isEmpty else { return .insufficientText }

        var copy = text
        return copy.withUTF8 { buf in
            let len = buf.count
            guard len > 0 else { return .insufficientText }

            var hanUnits: Double = 0
            var kanaUnits: Double = 0
            var hangulUnits: Double = 0
            var thaiUnits: Double = 0
            var hebrewUnits: Double = 0

            var latinChunks: [LatinChunk] = []
            var currentLatin = LatinChunk()

            var cyrillicBucket = MinorBucket()
            var arabicBucket = MinorBucket()
            var greekBucket = MinorBucket()
            var devanagariBucket = MinorBucket()

            var wordStartByte = -1
            var wordScalarCount = 0
            var wordPack: UInt64 = 0
            var wordStopwordEligible = true
            var wordHasNonASCII = false
            var wordDiacritics: UInt8 = 0
            var activeScript: ScriptKind?

            @inline(__always)
            func tokenWeight(_ count: Int) -> Double {
                (count > 16) ? (Double(count) / 3.5) : 1.8
            }

            @inline(__always)
            func resetWord() {
                wordStartByte = -1
                wordScalarCount = 0
                wordPack = 0
                wordStopwordEligible = true
                wordHasNonASCII = false
                wordDiacritics = 0
                activeScript = nil
            }

            @inline(__always)
            func flushLatinChunk() {
                if currentLatin.wordCount > 0 {
                    latinChunks.append(currentLatin)
                    currentLatin = LatinChunk()
                }
            }

            @inline(__always)
            func recordMinor(_ bucket: inout MinorBucket, start: Int, end: Int, weight: Double) {
                bucket.units += weight
                if bucket.byteCount < 160 {
                    bucket.ranges.append((start, end))
                    bucket.byteCount &+= (end &- start) &+ 1
                }
            }

            @inline(__always)
            func flushWord(endByte: Int) {
                guard let kind = activeScript, wordStartByte >= 0, wordScalarCount > 0 else {
                    resetWord()
                    return
                }
                let w = tokenWeight(wordScalarCount)
                switch kind {
                case .latin:
                    currentLatin.wordCount &+= 1
                    currentLatin.totalLetters &+= wordScalarCount
                    currentLatin.units += w
                    if currentLatin.startByte < 0 { currentLatin.startByte = wordStartByte }
                    currentLatin.endByte = endByte
                    currentLatin.diacritics |= wordDiacritics
                    if wordStopwordEligible && !wordHasNonASCII && wordScalarCount >= 2 && wordScalarCount <= 5 {
                        scoreLatinPack(wordPack, len: wordScalarCount, into: &currentLatin)
                    }
                case .cyrillic:
                    recordMinor(&cyrillicBucket, start: wordStartByte, end: endByte, weight: w)
                case .arabic:
                    recordMinor(&arabicBucket, start: wordStartByte, end: endByte, weight: w)
                case .greek:
                    recordMinor(&greekBucket, start: wordStartByte, end: endByte, weight: w)
                case .devanagari:
                    recordMinor(&devanagariBucket, start: wordStartByte, end: endByte, weight: w)
                default:
                    break
                }
                resetWord()
            }

            var i = 0
            while i < len {
                let b = buf[i]
                if b < 0x80 {
                    if (b >= 97 && b <= 122) || (b >= 65 && b <= 90) {
                        if wordStartByte < 0 {
                            if (b == 104 || b == 72 || b == 119 || b == 87),
                               let skipEnd = matchURLTokenEnd(buf, from: i, len: len) {
                                i = skipEnd
                                continue
                            }
                            activeScript = .latin
                            wordStartByte = i
                            wordScalarCount = 1
                            wordPack = UInt64(lowerASCII(b))
                            wordStopwordEligible = true
                            wordHasNonASCII = false
                            wordDiacritics = 0
                        } else if activeScript == .latin {
                            if wordStopwordEligible && wordScalarCount < 6 {
                                wordPack = (wordPack << 8) | UInt64(lowerASCII(b))
                            } else if wordScalarCount >= 6 {
                                wordStopwordEligible = false
                            }
                            wordScalarCount &+= 1
                        } else {
                            flushWord(endByte: i)
                            activeScript = .latin
                            wordStartByte = i
                            wordScalarCount = 1
                            wordPack = UInt64(lowerASCII(b))
                            wordStopwordEligible = true
                            wordHasNonASCII = false
                            wordDiacritics = 0
                        }
                        i &+= 1
                        continue
                    }

                    if b == 10 || b == 13 {
                        if wordStartByte >= 0 { flushWord(endByte: i) }
                        flushLatinChunk()
                        i &+= 1
                        continue
                    }

                    if b == 64 && wordStartByte >= 0 {
                        resetWord()
                        i = skipASCIIToken(buf, from: i &+ 1, len: len)
                        continue
                    }

                    if b == 39 && activeScript == .latin && wordScalarCount > 0 {
                        wordScalarCount &+= 1
                        wordStopwordEligible = false
                        i &+= 1
                        continue
                    }

                    if (b == 46 || b == 95 || b == 45 || b == 43) && activeScript == .latin && !wordHasNonASCII && wordStartByte >= 0 {
                        if let emailEnd = matchEmailTailEnd(buf, from: i &+ 1, len: len) {
                            resetWord()
                            i = emailEnd
                            continue
                        }
                        flushWord(endByte: i)
                        i &+= 1
                        continue
                    }

                    if wordStartByte < 0 && b >= 48 && b <= 57 {
                        if let emailEnd = matchEmailTokenEnd(buf, from: i, len: len) {
                            i = emailEnd
                            continue
                        }
                    }

                    if wordStartByte >= 0 { flushWord(endByte: i) }
                    i &+= 1
                    continue
                }

                let v: UInt32
                let step: Int
                if b >= 0xC2 && b <= 0xDF && i &+ 1 < len {
                    let b1 = buf[i &+ 1]
                    if (b1 & 0xC0) == 0x80 {
                        v = (UInt32(b & 0x1F) << 6) | UInt32(b1 & 0x3F)
                        step = 2
                    } else {
                        if wordStartByte >= 0 { flushWord(endByte: i) }
                        i &+= 1
                        continue
                    }
                } else if b >= 0xE0 && b <= 0xEF && i &+ 2 < len {
                    let b1 = buf[i &+ 1]
                    let b2 = buf[i &+ 2]
                    if (b1 & 0xC0) == 0x80 && (b2 & 0xC0) == 0x80 {
                        v = (UInt32(b & 0x0F) << 12) | (UInt32(b1 & 0x3F) << 6) | UInt32(b2 & 0x3F)
                        step = 3
                    } else {
                        if wordStartByte >= 0 { flushWord(endByte: i) }
                        i &+= 1
                        continue
                    }
                } else if b >= 0xF0 && b <= 0xF7 && i &+ 3 < len {
                    let b1 = buf[i &+ 1]
                    let b2 = buf[i &+ 2]
                    let b3 = buf[i &+ 3]
                    if (b1 & 0xC0) == 0x80 && (b2 & 0xC0) == 0x80 && (b3 & 0xC0) == 0x80 {
                        v = (UInt32(b & 0x07) << 18) | (UInt32(b1 & 0x3F) << 12) | (UInt32(b2 & 0x3F) << 6) | UInt32(b3 & 0x3F)
                        step = 4
                    } else {
                        if wordStartByte >= 0 { flushWord(endByte: i) }
                        i &+= 1
                        continue
                    }
                } else {
                    if wordStartByte >= 0 { flushWord(endByte: i) }
                    i &+= 1
                    continue
                }

                if v >= 0x4E00 && v <= 0x9FFF {
                    if wordStartByte >= 0 { flushWord(endByte: i) }
                    hanUnits += 1.0
                } else if let script = classifyNonASCIIScalar(v) {
                    switch script {
                    case .han:
                        if wordStartByte >= 0 { flushWord(endByte: i) }
                        hanUnits += 1.0
                    case .kana:
                        if wordStartByte >= 0 { flushWord(endByte: i) }
                        kanaUnits += 1.0
                    case .hangul:
                        if wordStartByte >= 0 { flushWord(endByte: i) }
                        hangulUnits += 1.0
                    case .thai:
                        if wordStartByte >= 0 { flushWord(endByte: i) }
                        thaiUnits += 0.5
                    case .hebrew:
                        if wordStartByte >= 0 { flushWord(endByte: i) }
                        hebrewUnits += 0.6
                    case .latin:
                        if activeScript != .latin {
                            if wordStartByte >= 0 { flushWord(endByte: i) }
                            activeScript = .latin
                            wordStartByte = i
                        }
                        wordScalarCount &+= 1
                        wordHasNonASCII = true
                        wordStopwordEligible = false
                        wordDiacritics |= diacriticMask(v)
                    case .cyrillic, .arabic, .greek, .devanagari:
                        if activeScript != script {
                            if wordStartByte >= 0 { flushWord(endByte: i) }
                            activeScript = script
                            wordStartByte = i
                        }
                        wordScalarCount &+= 1
                    }
                } else if activeScript == .latin && v == 0x2019 && wordScalarCount > 0 {
                    wordScalarCount &+= 1
                    wordStopwordEligible = false
                } else if wordStartByte >= 0 {
                    flushWord(endByte: i)
                }
                i &+= step
            }
            if wordStartByte >= 0 { flushWord(endByte: len) }
            flushLatinChunk()

            var weights: [String: Double] = [:]
            weights.reserveCapacity(4)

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
                var totalLatinLetters = 0
                var totalLatinUnits = 0.0
                for chunk in latinChunks {
                    totalLatinLetters &+= chunk.totalLetters
                    totalLatinUnits += chunk.units
                }

                if latinChunks.count == 1 || totalLatinLetters < 40 {
                    var merged = latinChunks[0]
                    var sampleRanges: [(Int, Int)] = []
                    if latinChunks.count > 1 {
                        var sampleBytes = 0
                        for chunk in latinChunks {
                            if sampleBytes < 240 && chunk.startByte >= 0 && chunk.endByte > chunk.startByte {
                                sampleRanges.append((chunk.startByte, chunk.endByte))
                                sampleBytes &+= (chunk.endByte &- chunk.startByte) &+ 1
                            }
                        }
                        for chunk in latinChunks.dropFirst() {
                            merged.enScore &+= chunk.enScore
                            merged.esScore &+= chunk.esScore
                            merged.frScore &+= chunk.frScore
                            merged.deScore &+= chunk.deScore
                            merged.itScore &+= chunk.itScore
                            merged.ptScore &+= chunk.ptScore
                            merged.diacritics |= chunk.diacritics
                            merged.totalLetters &+= chunk.totalLetters
                            merged.units += chunk.units
                        }
                    }
                    let lang = detectLatinChunk(merged, buf: buf, ranges: sampleRanges)
                    weights[lang, default: 0] += totalLatinUnits
                } else {
                    var shortUnits: Double = 0
                    var shortLetters = 0
                    var shortMerged = LatinChunk()
                    var shortRanges: [(Int, Int)] = []
                    var shortSampleBytes = 0
                    var dominantFallback: String?
                    var maxChunkUnits: Double = 0

                    for chunk in latinChunks {
                        if chunk.totalLetters >= 18 && chunk.wordCount >= 4 {
                            let lang = detectLatinChunk(chunk, buf: buf, ranges: [])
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
                            shortMerged.diacritics |= chunk.diacritics
                            shortMerged.totalLetters = shortLetters
                            if shortSampleBytes < 240 && chunk.startByte >= 0 && chunk.endByte > chunk.startByte {
                                shortRanges.append((chunk.startByte, chunk.endByte))
                                shortSampleBytes &+= (chunk.endByte &- chunk.startByte) &+ 1
                            }
                        }
                    }
                    if shortUnits > 0 {
                        let lang: String
                        if let dominantFallback, shortLetters < 18 || (shortMerged.diacritics == 0 && shortMerged.maxScore < 5) {
                            lang = dominantFallback
                        } else {
                            lang = detectLatinChunk(shortMerged, buf: buf, ranges: shortRanges)
                        }
                        weights[lang, default: 0] += shortUnits
                    }
                }
            }

            if cyrillicBucket.units > 0 {
                let lang = detectMinorScript(buf: buf, ranges: cyrillicBucket.ranges, fallback: "ru")
                weights[lang, default: 0] += cyrillicBucket.units
            }
            if arabicBucket.units > 0 {
                let lang = detectMinorScript(buf: buf, ranges: arabicBucket.ranges, fallback: "ar")
                weights[lang, default: 0] += arabicBucket.units
            }
            if greekBucket.units > 0 {
                let lang = detectMinorScript(buf: buf, ranges: greekBucket.ranges, fallback: "el")
                weights[lang, default: 0] += greekBucket.units
            }
            if devanagariBucket.units > 0 {
                let lang = detectMinorScript(buf: buf, ranges: devanagariBucket.ranges, fallback: "hi")
                weights[lang, default: 0] += devanagariBucket.units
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
    }

    @inline(__always)
    private static func lowerASCII(_ b: UInt8) -> UInt8 {
        (b >= 65 && b <= 90) ? (b &+ 32) : b
    }

    @inline(__always)
    private static func skipASCIIToken(_ buf: UnsafeBufferPointer<UInt8>, from start: Int, len: Int) -> Int {
        var cur = start
        while cur < len {
            let b = buf[cur]
            if b <= 32 || b >= 127 { break }
            cur &+= 1
        }
        return cur
    }

    @inline(__always)
    private static func matchURLTokenEnd(_ buf: UnsafeBufferPointer<UInt8>, from start: Int, len: Int) -> Int? {
        guard len &- start >= 8 else { return nil }
        let b0 = lowerASCII(buf[start])
        let isHTTP = b0 == 104
            && lowerASCII(buf[start &+ 1]) == 116
            && lowerASCII(buf[start &+ 2]) == 116
            && lowerASCII(buf[start &+ 3]) == 112
            && ((buf[start &+ 4] == 58 && buf[start &+ 5] == 47 && buf[start &+ 6] == 47)
                || (lowerASCII(buf[start &+ 4]) == 115 && buf[start &+ 5] == 58 && buf[start &+ 6] == 47 && buf[start &+ 7] == 47))
        let isWWW = b0 == 119
            && lowerASCII(buf[start &+ 1]) == 119
            && lowerASCII(buf[start &+ 2]) == 119
            && buf[start &+ 3] == 46
        guard isHTTP || isWWW else { return nil }
        return skipASCIIToken(buf, from: start, len: len)
    }

    @inline(__always)
    private static func matchEmailTailEnd(_ buf: UnsafeBufferPointer<UInt8>, from start: Int, len: Int) -> Int? {
        let limit = min(len, start &+ 40)
        var cur = start
        var sawAt = false
        var sawDotAfterAt = false
        var charsAfterDot = 0
        while cur < limit {
            let b = buf[cur]
            if b <= 32 || b >= 127 { break }
            if b == 64 {
                sawAt = true
            } else if sawAt {
                if b == 46 {
                    sawDotAfterAt = true
                    charsAfterDot = 0
                } else if sawDotAfterAt {
                    charsAfterDot &+= 1
                }
            }
            cur &+= 1
        }
        guard sawAt else { return nil }
        if cur < len && buf[cur] > 32 && buf[cur] < 127 {
            while cur < len {
                let b = buf[cur]
                if b <= 32 || b >= 127 { break }
                if b == 46 {
                    sawDotAfterAt = true
                    charsAfterDot = 0
                } else if sawDotAfterAt {
                    charsAfterDot &+= 1
                }
                cur &+= 1
            }
        }
        return (sawDotAfterAt && charsAfterDot >= 2) ? cur : nil
    }

    @inline(__always)
    private static func matchEmailTokenEnd(_ buf: UnsafeBufferPointer<UInt8>, from start: Int, len: Int) -> Int? {
        let limit = min(len, start &+ 40)
        var cur = start
        var sawAt = false
        var sawDotAfterAt = false
        var charsAfterDot = 0
        while cur < limit {
            let b = buf[cur]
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
            cur &+= 1
        }
        guard sawAt else { return nil }
        if cur < len && buf[cur] > 32 && buf[cur] < 127 {
            while cur < len {
                let b = buf[cur]
                if b <= 32 || b >= 127 { break }
                if b == 46 {
                    sawDotAfterAt = true
                    charsAfterDot = 0
                } else if sawDotAfterAt {
                    charsAfterDot &+= 1
                }
                cur &+= 1
            }
        }
        return (sawDotAfterAt && charsAfterDot >= 2) ? cur : nil
    }

    @inline(__always)
    private static func diacriticMask(_ v: UInt32) -> UInt8 {
        switch v {
        case 0x00F1, 0x00D1, 0x00BF, 0x00A1: return 1
        case 0x0153, 0x0152, 0x00E8, 0x00EA, 0x00EB, 0x00EE, 0x00EF, 0x00FB, 0x00E0: return 2
        case 0x00DF, 0x00E4, 0x00F6, 0x00FC, 0x00C4, 0x00D6, 0x00DC: return 4
        case 0x00E3, 0x00F5, 0x00C3, 0x00D5: return 8
        default: return 0
        }
    }

    @inline(__always)
    private static func scoreLatinPack(_ pack: UInt64, len: Int, into chunk: inout LatinChunk) {
        switch len {
        case 2:
            switch pack {
            case 0x6F66, 0x746F, 0x6973, 0x696E, 0x6F6E, 0x6174, 0x6279, 0x6F72, 0x6173:
                chunk.enScore &+= 2
            case 0x656C, 0x656E, 0x6573:
                chunk.esScore &+= 2
            case 0x6C65, 0x6574, 0x6475, 0x6175, 0x6365, 0x756E:
                chunk.frScore &+= 2
            case 0x6C61:
                chunk.esScore &+= 1; chunk.frScore &+= 1; chunk.itScore &+= 1
            case 0x6465:
                chunk.esScore &+= 1; chunk.frScore &+= 1; chunk.ptScore &+= 1
            case 0x696C, 0x6469:
                chunk.itScore &+= 2
            case 0x7A75, 0x696D:
                chunk.deScore &+= 2
            case 0x646F, 0x6E61, 0x6E6F:
                chunk.ptScore &+= 2
            default:
                break
            }
        case 3:
            switch pack {
            case 0x746865, 0x616E64, 0x666F72, 0x617265, 0x6E6F74, 0x6F7572, 0x686173:
                chunk.enScore &+= 3
            case 0x6C6F73, 0x6C6173, 0x64656C, 0x756E61, 0x706F72:
                chunk.esScore &+= 3
            case 0x6C6573, 0x646573, 0x756E65, 0x657374, 0x617578, 0x737572:
                chunk.frScore &+= 3
            case 0x646572, 0x646965, 0x646173, 0x756E64, 0x697374, 0x766F6E:
                chunk.deScore &+= 3
            case 0x636865, 0x676C69, 0x706572, 0x636F6E:
                chunk.itScore &+= 3
            case 0x717565:
                chunk.esScore &+= 2; chunk.frScore &+= 2; chunk.ptScore &+= 2
            case 0x636F6D, 0x646F73:
                chunk.ptScore &+= 3
            default:
                break
            }
        case 4:
            switch pack {
            case 0x74686973, 0x74686174, 0x77697468, 0x66726F6D, 0x68617665, 0x77696C6C:
                chunk.enScore &+= 4
            case 0x70617261, 0x65737465, 0x65737461, 0x636F6D6F:
                chunk.esScore &+= 3
            case 0x64616E73, 0x706F7572, 0x61766563, 0x736F6E74, 0x706C7573:
                chunk.frScore &+= 4
            case 0x6E696368, 0x65696E65, 0x61756368, 0x73696E64:
                chunk.deScore &+= 4
            case 0x64656C6C, 0x736F6E6F, 0x6E656C6C:
                chunk.itScore &+= 3
            default:
                break
            }
        case 5:
            switch pack {
            case 0x7768696368, 0x7468656972, 0x6F74686572:
                chunk.enScore &+= 4
            case 0x736F627265, 0x656E747265, 0x6861737461:
                chunk.esScore &+= 3
            case 0x6E69636874, 0x65696E6572:
                chunk.deScore &+= 4
            default:
                break
            }
        default:
            break
        }
    }

    private static func detectLatinChunk(
        _ chunk: LatinChunk,
        buf: UnsafeBufferPointer<UInt8>,
        ranges: [(Int, Int)]
    ) -> String {
        guard chunk.totalLetters >= 18 else { return "en" }

        let d = chunk.diacritics
        let scores: [(String, Int)] = [
            ("en", chunk.enScore),
            ("es", chunk.esScore + ((d & 1 != 0) ? 4 : 0)),
            ("fr", chunk.frScore + ((d & 2 != 0) ? 4 : 0)),
            ("de", chunk.deScore + ((d & 4 != 0) ? 4 : 0)),
            ("it", chunk.itScore),
            ("pt", chunk.ptScore + ((d & 8 != 0) ? 4 : 0))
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

        let sample: String
        if !ranges.isEmpty {
            var bytes: [UInt8] = []
            bytes.reserveCapacity(240)
            for (s, e) in ranges {
                let sliceEnd = min(e, s &+ max(0, 240 &- bytes.count))
                guard sliceEnd > s else { break }
                if !bytes.isEmpty { bytes.append(32) }
                bytes.append(contentsOf: buf[s..<sliceEnd])
                if bytes.count >= 240 { break }
            }
            sample = String(decoding: bytes, as: UTF8.self)
        } else if chunk.startByte >= 0 && chunk.endByte > chunk.startByte {
            var maxEnd = min(chunk.endByte, chunk.startByte &+ 240)
            while maxEnd > chunk.startByte && maxEnd < buf.count && (buf[maxEnd] & 0xC0) == 0x80 {
                maxEnd &-= 1
            }
            sample = String(decoding: buf[chunk.startByte..<maxEnd], as: UTF8.self)
        } else {
            return "en"
        }
        guard !sample.isEmpty else { return "en" }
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

    private static func detectMinorScript(
        buf: UnsafeBufferPointer<UInt8>,
        ranges: [(Int, Int)],
        fallback: String
    ) -> String {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(160)
        for (s, e) in ranges {
            if !bytes.isEmpty { bytes.append(32) }
            bytes.append(contentsOf: buf[s..<e])
            if bytes.count >= 160 { break }
        }
        let sample = String(decoding: bytes, as: UTF8.self)
        guard sample.count >= 12 else { return fallback }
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
    private static func classifyNonASCIIScalar(_ v: UInt32) -> ScriptKind? {
        switch v {
        case 0x3400...0x4DBF, 0xF900...0xFAFF,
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
